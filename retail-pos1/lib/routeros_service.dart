import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class RouterOsSettings {
  bool enabled;
  String address;
  int port;
  String username;
  String password;
  String versionMode;
  String hotspotProfile;
  String voucherDuration;
  bool allowSelfSignedCertificate;
  String voucherPrefix;

  RouterOsSettings({
    this.enabled = false,
    this.address = '',
    this.port = 443,
    this.username = '',
    this.password = '',
    this.versionMode = 'AUTO',
    this.hotspotProfile = 'default',
    this.voucherDuration = '1h',
    this.allowSelfSignedCertificate = false,
    this.voucherPrefix = 'POS',
  });

  bool get configured =>
      enabled &&
      address.trim().isNotEmpty &&
      username.trim().isNotEmpty &&
      password.isNotEmpty;
}

class HotspotVoucher {
  final String username;
  final String password;
  final String profile;
  final String duration;
  final DateTime createdAt;
  final DateTime? expiresAt;

  const HotspotVoucher({
    required this.username,
    required this.password,
    required this.profile,
    required this.duration,
    required this.createdAt,
    this.expiresAt,
  });
}

class RouterOsVoucherService {
  static Future<HotspotVoucher> createVoucher({
    required RouterOsSettings settings,
    required String receiptNumber,
  }) async {
    if (!settings.configured) {
      throw const FormatException('RouterOS HotSpot settings are incomplete.');
    }
    final now = DateTime.now();
    final random = Random.secure();
    final suffix = List<String>.generate(
      6,
      (_) => random.nextInt(36).toRadixString(36).toUpperCase(),
    ).join();
    final prefix = settings.voucherPrefix.trim().isEmpty
        ? 'POS'
        : settings.voucherPrefix.trim().toUpperCase();
    final cleanReceipt = receiptNumber.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final username =
        '$prefix-${cleanReceipt.substring(0, cleanReceipt.length > 8 ? 8 : cleanReceipt.length)}-$suffix';
    final password = List<String>.generate(
      8,
      (_) => random.nextInt(36).toRadixString(36).toUpperCase(),
    ).join();
    final voucher = HotspotVoucher(
      username: username,
      password: password,
      profile: settings.hotspotProfile.trim().isEmpty
          ? 'default'
          : settings.hotspotProfile.trim(),
      duration: settings.voucherDuration.trim().isEmpty
          ? '1h'
          : settings.voucherDuration.trim(),
      createdAt: now,
      expiresAt: _expiration(now, settings.voucherDuration),
    );

    final mode = settings.versionMode.toUpperCase();
    if (mode == 'API_SSL' || (mode == 'AUTO' && settings.port == 8729)) {
      await _createViaApiSsl(settings, voucher, receiptNumber);
    } else {
      await _createViaRest(settings, voucher, receiptNumber);
    }
    return voucher;
  }

  static DateTime? _expiration(DateTime start, String raw) {
    final match = RegExp(r'^(\d+)([smhdw])$')
        .firstMatch(raw.trim().toLowerCase());
    if (match == null) return null;
    final amount = int.parse(match.group(1)!);
    return switch (match.group(2)) {
      's' => start.add(Duration(seconds: amount)),
      'm' => start.add(Duration(minutes: amount)),
      'h' => start.add(Duration(hours: amount)),
      'd' => start.add(Duration(days: amount)),
      'w' => start.add(Duration(days: amount * 7)),
      _ => null,
    };
  }

  static Future<void> _createViaRest(
    RouterOsSettings settings,
    HotspotVoucher voucher,
    String receiptNumber,
  ) async {
    if (settings.port < 1 || settings.port > 65535) {
      throw const FormatException(
        'RouterOS REST port must be between 1 and 65535.',
      );
    }
    final address = settings.address.trim();
    final normalizedAddress =
        address.startsWith('http://') || address.startsWith('https://')
        ? address
        : 'https://$address';
    final baseUri = Uri.parse(normalizedAddress);
    if (baseUri.host.isEmpty) {
      throw const FormatException(
        'RouterOS address must include a valid host.',
      );
    }
    final basePath = baseUri.path.replaceFirst(RegExp(r'/+$'), '');
    final uri = baseUri.replace(
      port: baseUri.hasPort ? baseUri.port : settings.port,
      path: '$basePath/rest/ip/hotspot/user',
      query: null,
      fragment: null,
    );
    final client = HttpClient();
    client.badCertificateCallback = settings.allowSelfSignedCertificate
        ? (_, __, ___) => true
        : null;
    try {
      final request = await client
          .putUrl(uri)
          .timeout(const Duration(seconds: 10));
      request.headers
        ..contentType = ContentType.json
        ..set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('${settings.username}:${settings.password}'))}',
        );
      request.add(
        utf8.encode(
          jsonEncode({
            'name': voucher.username,
            'password': voucher.password,
            'profile': voucher.profile,
            'limit-uptime': voucher.duration,
            'comment': 'POS receipt $receiptNumber',
            'shared-users': '1',
          }),
        ),
      );
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'RouterOS REST voucher creation failed (${response.statusCode}): $body',
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _createViaApiSsl(
    RouterOsSettings settings,
    HotspotVoucher voucher,
    String receiptNumber,
  ) async {
    final host = settings.address
        .replaceFirst(RegExp(r'^https?://'), '')
        .split('/')
        .first
        .split(':')
        .first;
    final socket = await SecureSocket.connect(
      host,
      settings.port == 443 ? 8729 : settings.port,
      timeout: const Duration(seconds: 10),
      onBadCertificate: settings.allowSelfSignedCertificate
          ? (_) => true
          : null,
    );
    try {
      final client = _RouterOsApiClient(socket);
      await client.login(settings.username, settings.password);
      await client.command('/ip/hotspot/user/add', {
        'name': voucher.username,
        'password': voucher.password,
        'profile': voucher.profile,
        'limit-uptime': voucher.duration,
        'comment': 'POS receipt $receiptNumber',
        'shared-users': '1',
      });
    } finally {
      await socket.close();
    }
  }
}

class _RouterOsApiClient {
  final SecureSocket socket;
  late final StreamIterator<List<int>> _iterator = StreamIterator<List<int>>(
    socket,
  );
  final List<int> _buffer = <int>[];
  _RouterOsApiClient(this.socket);

  Future<void> login(String username, String password) async {
    await _send(['/login', '=name=$username', '=password=$password']);
    final replies = await _readReplies();
    if (replies.any((r) => r['!trap'] != null))
      throw StateError(replies.first['message'] ?? 'RouterOS login failed.');
  }

  Future<void> command(String command, Map<String, String> values) async {
    await _send([
      command,
      ...values.entries.map((e) => '=${e.key}=${e.value}'),
    ]);
    final replies = await _readReplies();
    final traps = replies.where((r) => r['!trap'] != null).toList();
    if (traps.isNotEmpty)
      throw StateError(traps.first['message'] ?? 'RouterOS command failed.');
  }

  Future<void> _send(List<String> words) async {
    final data = BytesBuilder();
    for (final word in words) {
      final bytes = utf8.encode(word);
      data.add(_encodeLength(bytes.length));
      data.add(bytes);
    }
    data.addByte(0);
    socket.add(data.takeBytes());
    await socket.flush();
  }

  Future<List<Map<String, String>>> _readReplies() async {
    final result = <Map<String, String>>[];
    var sentence = <String>[];
    while (true) {
      final length = await _readLength();
      if (length == 0) {
        if (sentence.isNotEmpty) {
          final map = <String, String>{};
          for (final word in sentence) {
            if (word.startsWith('!'))
              map[word] = word;
            else if (word.startsWith('=') && word.indexOf('=', 1) > 0) {
              final split = word.indexOf('=', 1);
              map[word.substring(1, split)] = word.substring(split + 1);
            }
          }
          result.add(map);
          if (map.containsKey('!done') ||
              map.containsKey('!trap') ||
              map.containsKey('!fatal'))
            return result;
          sentence = [];
        }
        continue;
      }
      final bytes = await _readBytes(length);
      sentence.add(utf8.decode(bytes));
    }
  }

  Future<int> _readLength() async {
    final first = (await _readBytes(1))[0];
    if (first < 0x80) return first;
    if (first < 0xC0) return ((first & 0x3F) << 8) | (await _readBytes(1))[0];
    if (first < 0xE0)
      return ((first & 0x1F) << 16) |
          ((await _readBytes(1))[0] << 8) |
          (await _readBytes(1))[0];
    if (first < 0xF0)
      return ((first & 0x0F) << 24) |
          ((await _readBytes(1))[0] << 16) |
          ((await _readBytes(1))[0] << 8) |
          (await _readBytes(1))[0];
    final bytes = await _readBytes(4);
    return ByteData.sublistView(Uint8List.fromList(bytes)).getUint32(0);
  }

  Future<List<int>> _readBytes(int count) async {
    while (_buffer.length < count) {
      if (!await _iterator.moveNext())
        throw const SocketException('RouterOS connection closed.');
      _buffer.addAll(_iterator.current);
    }
    final output = _buffer.sublist(0, count);
    _buffer.removeRange(0, count);
    return output;
  }

  List<int> _encodeLength(int length) {
    if (length < 0x80) return [length];
    if (length < 0x4000) return [(length >> 8) | 0x80, length & 0xFF];
    if (length < 0x200000)
      return [(length >> 16) | 0xC0, (length >> 8) & 0xFF, length & 0xFF];
    if (length < 0x10000000)
      return [
        (length >> 24) | 0xE0,
        (length >> 16) & 0xFF,
        (length >> 8) & 0xFF,
        length & 0xFF,
      ];
    return [
      0xF0,
      (length >> 24) & 0xFF,
      (length >> 16) & 0xFF,
      (length >> 8) & 0xFF,
      length & 0xFF,
    ];
  }
}
