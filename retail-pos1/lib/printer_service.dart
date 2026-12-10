import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';
import 'package:image/image.dart' as img;

class ReceiptLine {
  const ReceiptLine({
    required this.name,
    required this.quantity,
    required this.total,
  });

  final String name;
  final int quantity;
  final double total;
}

class ReceiptVoucher {
  const ReceiptVoucher({
    required this.username,
    required this.password,
    required this.profile,
    required this.duration,
    this.expiresAt,
  });

  final String username;
  final String password;
  final String profile;
  final String duration;
  final DateTime? expiresAt;
}

class SaleReceipt {
  const SaleReceipt({
    required this.receiptNumber,
    required this.createdAt,
    required this.storeName,
    required this.storeAddress,
    required this.cashierName,
    required this.lines,
    required this.subtotal,
    required this.discount,
    required this.loyaltyRedeemed,
    required this.total,
    required this.paymentType,
    this.posName = 'POS-1',
    this.templateHeader = 'RETAIL POS',
    this.templateFooter = 'Thank you!',
    this.logoData = '',
    this.hotspotVoucher,
    this.giftChequeNumber,
    this.giftChequeAmount = 0,
    this.giftChequeRemainingBalance,
    this.customerCreditUsed = 0,
    this.taxTotal = 0,
    this.orderType = '',
    this.currencyCode = 'PHP',
    this.referenceLabel = 'Receipt',
  });

  final String receiptNumber;
  final DateTime createdAt;
  final String storeName;
  final String storeAddress;
  final String cashierName;
  final List<ReceiptLine> lines;
  final double subtotal;
  final double discount;
  final double loyaltyRedeemed;
  final double total;
  final String paymentType;
  final String posName;
  final String templateHeader;
  final String templateFooter;
  final String logoData;
  final ReceiptVoucher? hotspotVoucher;
  final String? giftChequeNumber;
  final double giftChequeAmount;
  final double? giftChequeRemainingBalance;
  final double customerCreditUsed;
  final double taxTotal;
  final String orderType;
  final String currencyCode;
  final String referenceLabel;
}

enum LabelPrinterLanguage { tspl, zpl, escPos }

class LabelPrintSettings {
  LabelPrinterLanguage language;
  double widthMm;
  double heightMm;
  double gapMm;
  int copies;
  int density;
  bool printName;
  bool printStoreName;
  bool printStoreAddress;
  bool printSku;
  bool printPrice;
  bool printBarcode;
  bool printQr;
  String barcodeType;

  LabelPrintSettings({
    this.language = LabelPrinterLanguage.tspl,
    this.widthMm = 50,
    this.heightMm = 30,
    this.gapMm = 2,
    this.copies = 1,
    this.density = 8,
    this.printName = true,
    this.printStoreName = true,
    this.printStoreAddress = true,
    this.printSku = true,
    this.printPrice = true,
    this.printBarcode = true,
    this.printQr = true,
    this.barcodeType = 'CODE128',
  });
}

class LabelPrintItem {
  const LabelPrintItem({
    required this.name,
    required this.sku,
    required this.barcode,
    required this.price,
    required this.qrData,
    required this.quantity,
    this.weightKg,
    this.storeName = '',
    this.storeAddress = '',
  });

  final String name;
  final String sku;
  final String barcode;
  final double price;
  final String qrData;
  final int quantity;
  final double? weightKg;
  final String storeName;
  final String storeAddress;
}

/// Android Bluetooth Classic (RFCOMM/SPP) discovery and ESC/POS printing.
/// The printer itself must support the SPP profile and compatible ESC/POS.
class PrinterService extends ChangeNotifier {
  PrinterService({FlutterClassicBluetooth? bluetooth})
    : _bluetooth = bluetooth ?? FlutterClassicBluetooth();

  final FlutterClassicBluetooth _bluetooth;
  final Map<String, BtcDevice> _devices = <String, BtcDevice>{};
  BtcConnection? _connection;
  BtcDevice? _connectedDevice;
  StreamSubscription<BtcConnectionState>? _connectionStateSubscription;
  Future<bool> _sendQueue = Future<bool>.value(false);

  bool _isScanning = false;
  bool _isBusy = false;
  bool _needsAppSettings = false;
  bool _needsLocationSettings = false;
  int _paperWidthMm = 58;
  String? _message;
  bool _enabled = true;
  bool _sunmiV3Enabled = false;
  bool _soonposEnabled = false;
  bool _disposed = false;

  List<BtcDevice> get devices {
    final result = _devices.values.toList()
      ..sort((a, b) => (b.rssi ?? -1000).compareTo(a.rssi ?? -1000));
    return result;
  }

  BtcDevice? get connectedDevice => _connectedDevice;
  bool get isConnected => _connection?.isConnected ?? false;
  bool get isScanning => _isScanning;
  bool get isBusy => _isBusy;
  bool get needsAppSettings => _needsAppSettings;
  bool get needsLocationSettings => _needsLocationSettings;
  int get paperWidthMm => _paperWidthMm;
  String? get message => _message;
  bool get enabled => _enabled;
  bool get sunmiV3Enabled => _sunmiV3Enabled;
  bool get soonposEnabled => _soonposEnabled;
  String? get activeBuiltInPrinter => _sunmiV3Enabled
      ? 'SUNMI V3 Standard'
      : _soonposEnabled
      ? 'Soonpos Android Handheld 58mm'
      : null;

  void setSunmiV3Enabled(bool enabled) {
    _sunmiV3Enabled = enabled;
    if (enabled) _soonposEnabled = false;
    _message = enabled
        ? 'SUNMI V3 selected; native SDK validation is pending, so Bluetooth ESC/POS fallback will be used.'
        : 'SUNMI V3 built-in printer disabled.';
    _notify();
  }

  void setSoonposEnabled(bool enabled) {
    _soonposEnabled = enabled;
    if (enabled) _sunmiV3Enabled = false;
    _message = enabled
        ? 'Soonpos selected; no verified native SDK is installed, so Bluetooth ESC/POS fallback will be used.'
        : 'Soonpos built-in printer disabled.';
    _notify();
  }

  void setEnabled(bool enabled) {
    _enabled = enabled;
    _message = enabled
        ? 'Automatic printing enabled.'
        : 'Automatic printing disabled.';
    _notify();
  }

  void setPaperWidth(int? widthMm) {
    if (widthMm != 58 && widthMm != 80) return;
    _paperWidthMm = widthMm!;
    _notify();
  }

  Future<void> scanNearby() async {
    if (_isBusy || _isScanning) return;
    _isScanning = true;
    _isBusy = true;
    _message = null;
    _needsAppSettings = false;
    _needsLocationSettings = false;
    _devices.clear();
    _notify();

    try {
      if (!await _bluetooth.isSupported()) {
        throw StateError('This device does not support Bluetooth Classic.');
      }
      if (!await _ensurePermissions(includeScan: true)) return;

      if (await _bluetooth.isLocationServiceRequired() &&
          !await _bluetooth.isLocationServiceEnabled()) {
        _needsLocationSettings = true;
        _message =
            'On Android 11 and earlier, turn on the system Location setting before scanning.';
        return;
      }

      if (!await _bluetooth.isEnabled() &&
          !await _bluetooth.enableBluetooth()) {
        _message = 'Bluetooth is off. Turn it on and scan again.';
        return;
      }

      final paired = await _bluetooth.getPairedDevices();
      for (final device in paired) {
        _mergeDevice(device);
      }
      _notify();

      final found = await _bluetooth.scan(timeout: const Duration(seconds: 10));
      for (final device in found) {
        _mergeDevice(device);
      }
      _message = _devices.isEmpty
          ? 'No Bluetooth Classic printers found. Turn on the printer and place it in pairing/discovery mode.'
          : 'Found ${_devices.length} Bluetooth device(s). Select a printer to pair or connect.';
    } catch (error) {
      _message = _friendlyError(error);
    } finally {
      _isScanning = false;
      _isBusy = false;
      _notify();
    }
  }

  Future<void> loadPairedDevices() async {
    if (_isBusy) return;
    _isBusy = true;
    _message = null;
    _notify();
    try {
      if (!await _ensurePermissions(includeScan: false)) return;
      final paired = await _bluetooth.getPairedDevices();
      for (final device in paired) {
        _mergeDevice(device);
      }
      _message = paired.isEmpty
          ? 'No paired Bluetooth devices. Scan nearby and pair your printer first.'
          : 'Loaded ${paired.length} paired Bluetooth device(s).';
    } catch (error) {
      _message = _friendlyError(error);
    } finally {
      _isBusy = false;
      _notify();
    }
  }

  Future<bool> _ensurePermissions({required bool includeScan}) async {
    final permissions = <BtcPermission>{BtcPermission.connect};
    if (includeScan) permissions.add(BtcPermission.scan);

    var status = await _bluetooth.checkPermissions(permissions: permissions);
    if (status == BtcPermissionStatus.denied) {
      status = await _bluetooth.requestPermissions(permissions: permissions);
    }
    if (status == BtcPermissionStatus.granted ||
        status == BtcPermissionStatus.notRequired) {
      return true;
    }
    if (status == BtcPermissionStatus.permanentlyDenied) {
      _needsAppSettings = true;
      _message =
          'Bluetooth permission was permanently denied. Open app settings and allow Nearby devices.';
    } else {
      _message =
          'Bluetooth permission is required to find and connect to printers.';
    }
    return false;
  }

  Future<void> pair(BtcDevice device) async {
    if (_isBusy) return;
    _isBusy = true;
    _message = null;
    _notify();
    try {
      if (!await _ensurePermissions(includeScan: false)) return;
      final paired = await _bluetooth.bondDevice(device.address);
      if (!paired) {
        _message =
            'Pairing was not completed. Confirm the pairing request on Android.';
        return;
      }
      final updated = BtcDevice(
        address: device.address,
        name: device.name,
        alias: device.alias,
        rssi: device.rssi,
        type: device.type,
        bondState: BtcBondState.bonded,
        uuids: device.uuids,
      );
      _mergeDevice(updated);
      _message = 'Paired with ${device.displayName}.';
    } catch (error) {
      _message = _friendlyError(error);
    } finally {
      _isBusy = false;
      _notify();
    }
  }

  Future<bool> connect(BtcDevice device) async {
    if (_isBusy) return false;
    _isBusy = true;
    _message = null;
    _notify();
    try {
      if (!await _ensurePermissions(includeScan: false)) return false;
      if (!await _bluetooth.isEnabled() &&
          !await _bluetooth.enableBluetooth()) {
        _message = 'Bluetooth is off. Turn it on and try again.';
        return false;
      }

      await _disconnectInternal();
      final connection = await _bluetooth.connect(
        address: device.address,
        uuid: BtcUuid.spp,
        secure: true,
        timeout: const Duration(seconds: 20),
      );
      _connection = connection;
      _connectedDevice = device;
      _connectionStateSubscription = connection.stateStream.listen((_) {
        if (!connection.isConnected) {
          _connection = null;
          _connectedDevice = null;
        }
        _notify();
      });
      _message = 'Connected to ${device.displayName}. A test receipt is ready.';
      return true;
    } catch (error) {
      _message = _friendlyError(error);
      return false;
    } finally {
      _isBusy = false;
      _notify();
    }
  }

  Future<void> disconnect() async {
    if (_isBusy) return;
    _isBusy = true;
    _notify();
    try {
      await _disconnectInternal();
      _message = 'Printer disconnected.';
    } catch (error) {
      _message = _friendlyError(error);
    } finally {
      _isBusy = false;
      _notify();
    }
  }

  Future<void> _disconnectInternal() async {
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = null;
    final connection = _connection;
    _connection = null;
    _connectedDevice = null;
    if (connection != null) {
      try {
        await connection.finish();
      } catch (_) {
        await connection.close();
      } finally {
        connection.dispose();
      }
    }
  }

  Future<bool> openAppSettings() => _bluetooth.openAppSettings();
  Future<bool> openLocationSettings() => _bluetooth.openLocationSettings();

  Future<bool> printTestReceipt() async {
    try {
      final now = DateTime.now();
      final profile = await CapabilityProfile.load();
      final generator = _generator(profile);
      final bytes = <int>[
        ...generator.reset(),
        ...generator.text(
          'RETAIL POS',
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
        ...generator.text(
          'BLUETOOTH PRINTER TEST',
          styles: const PosStyles(align: PosAlign.center),
        ),
        ...generator.hr(),
        ...generator.text('Connection: OK'),
        ...generator.text('Paper: ${_paperWidthMm}mm'),
        ...generator.text('Time: ${_formatDate(now)}'),
        ...generator.hr(),
        ...generator.text(
          'If this text is readable, printing works.',
          styles: const PosStyles(align: PosAlign.center),
        ),
        ...generator.feed(3),
        ...generator.cut(),
      ];
      return await _sendTicket(
        bytes,
        successMessage: 'Test receipt sent to printer.',
      );
    } catch (error) {
      _message = 'Test receipt failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  Future<bool> printSaleReceipt(SaleReceipt receipt) async {
    try {
      final profile = await CapabilityProfile.load();
      final generator = _generator(profile);
      final bytes = <int>[
        ...generator.reset(),
        if (receipt.logoData.trim().isNotEmpty)
          ..._logoBytes(generator, receipt.logoData),
        ...generator.text(
          _printerText(receipt.templateHeader),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
        ...generator.text(
          _printerText(receipt.storeName),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
      ];
      if (receipt.storeAddress.trim().isNotEmpty) {
        bytes.addAll(
          generator.text(
            _printerText(receipt.storeAddress),
            styles: const PosStyles(align: PosAlign.center),
          ),
        );
      }
      bytes.addAll(generator.hr());
      bytes.addAll(
        generator.text(
          '${_printerText(receipt.referenceLabel)}: ${receipt.receiptNumber}',
        ),
      );
      bytes.addAll(generator.text('POS: ${_printerText(receipt.posName)}'));
      if (receipt.orderType.trim().isNotEmpty) {
        bytes.addAll(
          generator.text('Order: ${_printerText(receipt.orderType)}'),
        );
      }
      bytes.addAll(generator.text('Date: ${_formatDate(receipt.createdAt)}'));
      bytes.addAll(
        generator.text('Cashier: ${_printerText(receipt.cashierName)}'),
      );
      bytes.addAll(generator.hr());

      for (final line in receipt.lines) {
        bytes.addAll(
          generator.text('${line.quantity} x ${_printerText(line.name)}'),
        );
        bytes.addAll(
          generator.text(
            '  ${_printerText(receipt.currencyCode)} ${_money(line.total)}',
            styles: const PosStyles(align: PosAlign.right),
          ),
        );
      }
      bytes.addAll(generator.hr());
      bytes.addAll(
        generator.text(
          'Subtotal: ${_printerText(receipt.currencyCode)} ${_money(receipt.subtotal)}',
        ),
      );
      if (receipt.taxTotal > 0) {
        bytes.addAll(
          generator.text(
            'Tax: ${_printerText(receipt.currencyCode)} ${_money(receipt.taxTotal)}',
          ),
        );
      }
      bytes.addAll(
        generator.text(
          'Discount: ${_printerText(receipt.currencyCode)} ${_money(receipt.discount)}',
        ),
      );
      if (receipt.customerCreditUsed > 0) {
        bytes.addAll(
          generator.text(
            'Customer credits: -${_printerText(receipt.currencyCode)} ${_money(receipt.customerCreditUsed)}',
          ),
        );
      }
      if (receipt.loyaltyRedeemed > 0) {
        bytes.addAll(
          generator.text(
            'Loyalty: -${_printerText(receipt.currencyCode)} ${_money(receipt.loyaltyRedeemed)}',
          ),
        );
      }
      bytes.addAll(
        generator.text(
          'TOTAL: ${_printerText(receipt.currencyCode)} ${_money(receipt.total)}',
          styles: const PosStyles(bold: true, height: PosTextSize.size2),
        ),
      );
      bytes.addAll(
        generator.text('Payment: ${_printerText(receipt.paymentType)}'),
      );
      if (receipt.giftChequeNumber != null) {
        bytes.addAll(generator.hr());
        bytes.addAll(
          generator.text(
            'Gift cheque: ${_printerText(receipt.giftChequeNumber!)}',
          ),
        );
        bytes.addAll(
          generator.text(
            'Redeemed: ${_printerText(receipt.currencyCode)} ${_money(receipt.giftChequeAmount)}',
          ),
        );
        if (receipt.giftChequeRemainingBalance != null) {
          bytes.addAll(
            generator.text(
              'Balance: ${_printerText(receipt.currencyCode)} ${_money(receipt.giftChequeRemainingBalance!)}',
            ),
          );
        }
      }
      bytes.addAll(generator.hr());
      final voucher = receipt.hotspotVoucher;
      if (voucher != null) {
        bytes.addAll(
          generator.text(
            'WI-FI HOTSPOT VOUCHER',
            styles: const PosStyles(align: PosAlign.center, bold: true),
          ),
        );
        bytes.addAll(
          generator.text('Username: ${_printerText(voucher.username)}'),
        );
        bytes.addAll(
          generator.text('Password: ${_printerText(voucher.password)}'),
        );
        bytes.addAll(
          generator.text('Profile: ${_printerText(voucher.profile)}'),
        );
        bytes.addAll(
          generator.text('Duration: ${_printerText(voucher.duration)}'),
        );
        if (voucher.expiresAt != null) {
          bytes.addAll(
            generator.text('Expires: ${_formatDate(voucher.expiresAt!)}'),
          );
        }
        bytes.addAll(generator.hr());
      }
      bytes.addAll(
        generator.text(
          _printerText(receipt.templateFooter),
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
      );
      bytes.addAll(generator.feed(3));
      bytes.addAll(generator.cut());

      return await _sendTicket(
        bytes,
        successMessage: 'Sale receipt sent to printer.',
      );
    } catch (error) {
      _message = 'Sale receipt failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  Future<bool> printProductLabels({
    required List<LabelPrintItem> items,
    required LabelPrintSettings settings,
  }) async {
    final validItems = items.where((item) => item.quantity > 0).toList();
    if (validItems.isEmpty) {
      _message = 'Select at least one product label to print.';
      _notify();
      return false;
    }
    try {
      final bytes = settings.language == LabelPrinterLanguage.tspl
          ? _tsplLabels(validItems, settings)
          : settings.language == LabelPrinterLanguage.zpl
          ? _zplLabels(validItems, settings)
          : await _escPosLabels(validItems, settings);
      final totalLabels = validItems.fold<int>(
        0,
        (sum, item) => sum + (item.quantity * settings.copies).clamp(1, 9999),
      );
      return await _sendTicket(
        bytes,
        successMessage: '$totalLabels label(s) sent to printer.',
      );
    } catch (error) {
      _message = 'Label printing failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  List<int> _tsplLabels(
    List<LabelPrintItem> items,
    LabelPrintSettings settings,
  ) {
    final out = <int>[];
    final width = _dots(settings.widthMm);
    final height = _dots(settings.heightMm);
    out.addAll(
      utf8.encode(
        'SIZE ${_number(settings.widthMm)} mm,${_number(settings.heightMm)} mm\r\n'
        'GAP ${_number(settings.gapMm)} mm,0\r\n'
        'DENSITY ${settings.density.clamp(0, 15)}\r\nDIRECTION 1\r\n',
      ),
    );
    for (final item in items) {
      final copies = (item.quantity * settings.copies).clamp(1, 9999);
      for (var copy = 0; copy < copies; copy++) {
        out.addAll(utf8.encode('CLS\r\n'));
        var y = 4;
        if (settings.printStoreName && item.storeName.trim().isNotEmpty) {
          out.addAll(
            utf8.encode('TEXT 20,$y,"0",0,1,1,"${_tspl(item.storeName)}"\r\n'),
          );
          y += 18;
        }
        if (settings.printStoreAddress && item.storeAddress.trim().isNotEmpty) {
          out.addAll(
            utf8.encode(
              'TEXT 20,$y,"0",0,1,1,"${_tspl(item.storeAddress)}"\r\n',
            ),
          );
          y += 18;
        }
        if (settings.printName) {
          out.addAll(
            utf8.encode('TEXT 20,$y,"0",0,1,1,"${_tspl(item.name)}"\r\n'),
          );
          y += 22;
        }
        if (settings.printSku && item.sku.trim().isNotEmpty) {
          out.addAll(
            utf8.encode('TEXT 20,$y,"0",0,1,1,"SKU: ${_tspl(item.sku)}"\r\n'),
          );
          y += 20;
        }
        if (settings.printPrice) {
          if (item.weightKg != null) {
            out.addAll(
              utf8.encode(
                'TEXT 20,$y,"0",0,1,1,"W: ${item.weightKg!.toStringAsFixed(3)} kg"\r\n',
              ),
            );
            y += 18;
            final weightedTotal = item.price * item.weightKg!;
            out.addAll(
              utf8.encode(
                'TEXT 20,$y,"0",0,1,1,"PHP ${item.price.toStringAsFixed(2)}/kg = ${weightedTotal.toStringAsFixed(2)}"\r\n',
              ),
            );
            y += 20;
          } else {
            out.addAll(
              utf8.encode(
                'TEXT 20,$y,"0",0,1,1,"PHP ${item.price.toStringAsFixed(2)}"\r\n',
              ),
            );
            y += 20;
          }
        }
        final barcode = item.barcode.trim().isEmpty
            ? item.sku.trim()
            : item.barcode.trim();
        if (settings.printBarcode && barcode.isNotEmpty) {
          var barcodeY = height - 76;
          if (barcodeY < y + 2) barcodeY = y + 2;
          out.addAll(
            utf8.encode(
              'BARCODE 20,$barcodeY,"128",${height > 240 ? 55 : 45},1,0,2,2,"${_tspl(barcode)}"\r\n',
            ),
          );
        }
        if (settings.printQr && item.qrData.trim().isNotEmpty) {
          out.addAll(
            utf8.encode(
              'QRCODE ${width > 400 ? width - 150 : 300},45,L,4,A,0,"${_tspl(item.qrData)}"\r\n',
            ),
          );
        }
        out.addAll(utf8.encode('PRINT 1,1\r\n'));
      }
    }
    return out;
  }

  List<int> _zplLabels(
    List<LabelPrintItem> items,
    LabelPrintSettings settings,
  ) {
    final out = <int>[];
    final width = _dots(settings.widthMm);
    final height = _dots(settings.heightMm);
    for (final item in items) {
      final barcode = item.barcode.trim().isEmpty
          ? item.sku.trim()
          : item.barcode.trim();
      final copies = (item.quantity * settings.copies).clamp(1, 9999);
      for (var copy = 0; copy < copies; copy++) {
        var y = 4;
        final lines = <String>['^XA', '^PW$width', '^LL$height', '^CI28'];
        if (settings.printStoreName && item.storeName.trim().isNotEmpty) {
          lines.add('^FO20,$y^A0N,16,16^FD${_zpl(item.storeName)}^FS');
          y += 18;
        }
        if (settings.printStoreAddress && item.storeAddress.trim().isNotEmpty) {
          lines.add('^FO20,$y^A0N,14,14^FD${_zpl(item.storeAddress)}^FS');
          y += 17;
        }
        if (settings.printName) {
          lines.add('^FO20,$y^A0N,22,22^FD${_zpl(item.name)}^FS');
          y += 24;
        }
        if (settings.printSku && item.sku.trim().isNotEmpty) {
          lines.add('^FO20,$y^A0N,16,16^FDSKU: ${_zpl(item.sku)}^FS');
          y += 19;
        }
        if (settings.printPrice) {
          if (item.weightKg != null) {
            lines.add(
              '^FO20,$y^A0N,16,16^FDW: ${item.weightKg!.toStringAsFixed(3)} kg^FS',
            );
            y += 18;
            lines.add(
              '^FO20,$y^A0N,15,15^FDPHP ${item.price.toStringAsFixed(2)}/kg = ${(item.price * item.weightKg!).toStringAsFixed(2)}^FS',
            );
            y += 18;
          } else {
            lines.add(
              '^FO20,$y^A0N,18,18^FDPHP ${item.price.toStringAsFixed(2)}^FS',
            );
            y += 20;
          }
        }
        if (settings.printBarcode && barcode.isNotEmpty) {
          var barcodeY = height - 75;
          if (barcodeY < y + 2) barcodeY = y + 2;
          lines.add(
            '^FO20,$barcodeY^BY2,2,45^BCN,45,Y,N,N^FD${_zpl(barcode)}^FS',
          );
        }
        if (settings.printQr && item.qrData.trim().isNotEmpty) {
          lines.add(
            '^FO${width > 400 ? width - 150 : 300},45^BQN,2,4^FDLA,${_zpl(item.qrData)}^FS',
          );
        }
        lines.addAll(['^PQ1', '^XZ']);
        out.addAll(utf8.encode('${lines.join()}\r\n'));
      }
    }
    return out;
  }

  Future<List<int>> _escPosLabels(
    List<LabelPrintItem> items,
    LabelPrintSettings settings,
  ) async {
    final profile = await CapabilityProfile.load();
    final generator = _generator(profile);
    final out = <int>[];
    for (final item in items) {
      final barcode = item.barcode.trim().isEmpty
          ? item.sku.trim()
          : item.barcode.trim();
      final copies = (item.quantity * settings.copies).clamp(1, 9999);
      for (var copy = 0; copy < copies; copy++) {
        out.addAll(generator.reset());
        if (settings.printStoreName && item.storeName.trim().isNotEmpty) {
          out.addAll(
            generator.text(
              _printerText(item.storeName),
              styles: const PosStyles(align: PosAlign.center, bold: true),
            ),
          );
        }
        if (settings.printStoreAddress && item.storeAddress.trim().isNotEmpty) {
          out.addAll(
            generator.text(
              _printerText(item.storeAddress),
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
        }
        if (settings.printName) {
          out.addAll(
            generator.text(
              _printerText(item.name),
              styles: const PosStyles(align: PosAlign.center, bold: true),
            ),
          );
        }
        if (settings.printSku && item.sku.trim().isNotEmpty) {
          out.addAll(
            generator.text(
              'SKU: ${_printerText(item.sku)}',
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
        }
        if (settings.printPrice && item.weightKg != null) {
          out.addAll(
            generator.text(
              'WEIGHT ${item.weightKg!.toStringAsFixed(3)} kg',
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
          out.addAll(
            generator.text(
              'PHP ${item.price.toStringAsFixed(2)} / kg',
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
          out.addAll(
            generator.text(
              'TOTAL PHP ${(item.price * item.weightKg!).toStringAsFixed(2)}',
              styles: const PosStyles(align: PosAlign.center, bold: true),
            ),
          );
        } else if (settings.printPrice) {
          out.addAll(
            generator.text(
              'PHP ${item.price.toStringAsFixed(2)}',
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
        }
        if (settings.printBarcode && barcode.isNotEmpty) {
          final cleanBarcode = _printerText(barcode);
          out.addAll(
            generator.barcode(
              Barcode.code128(cleanBarcode.codeUnits),
              height: 55,
              align: PosAlign.center,
            ),
          );
          out.addAll(
            generator.text(
              cleanBarcode,
              styles: const PosStyles(align: PosAlign.center),
            ),
          );
        }
        if (settings.printQr && item.qrData.trim().isNotEmpty) {
          out.addAll(generator.qrcode(item.qrData, align: PosAlign.center));
        }
        out.addAll(generator.feed(2));
        out.addAll(generator.cut());
      }
    }
    return out;
  }

  Future<bool> openCashDrawer() async {
    try {
      return await _sendTicket(const [
        0x1B,
        0x70,
        0x00,
        0x19,
        0xFA,
      ], successMessage: 'Cash drawer opened.');
    } catch (error) {
      _message = 'Cash drawer failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  Future<bool> printShiftClose({
    required String shiftId,
    required String storeName,
    required String posName,
    required String cashierName,
    required DateTime startTime,
    required DateTime endTime,
    required double startingCash,
    required double expectedCash,
    required int transactionCount,
    required double cashSales,
    required double mayaSales,
    required double cardSales,
    required double digitalSales,
    required double totalSales,
    double seniorDiscountTotal = 0,
    double pwdDiscountTotal = 0,
    double refundTotal = 0,
    double loyaltyRedeemed = 0,
    double customerCreditSales = 0,
    double taxTotal = 0,
    Map<double, int> cashBreakdown = const {},
    double actualDrawerCash = 0,
    double cashVariance = 0,
    List<String> cashMovementNotes = const [],
  }) async {
    try {
      final profile = await CapabilityProfile.load();
      final generator = _generator(profile);
      final bytes = <int>[
        ...generator.reset(),
        ...generator.text(
          'SHIFT CLOSE',
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
        ...generator.text(
          _printerText(storeName),
          styles: const PosStyles(align: PosAlign.center),
        ),
        ...generator.hr(),
        ...generator.text('Shift ID: ${_printerText(shiftId)}'),
        ...generator.text('POS: ${_printerText(posName)}'),
        ...generator.text('Cashier: ${_printerText(cashierName)}'),
        ...generator.text('Started: ${_formatDate(startTime)}'),
        ...generator.text('Closed: ${_formatDate(endTime)}'),
        ...generator.hr(),
        ...generator.text('Transactions: $transactionCount'),
        ...generator.text('Starting cash float: PHP ${_money(startingCash)}'),
        ...generator.text('Cash sales: PHP ${_money(cashSales)}'),
        ...generator.text('Maya sales: PHP ${_money(mayaSales)}'),
        ...generator.text('Card sales: PHP ${_money(cardSales)}'),
        ...generator.text('Digital sales: PHP ${_money(digitalSales)}'),
        ...generator.text(
          'Total sales: PHP ${_money(totalSales)}',
          styles: const PosStyles(bold: true),
        ),
        ...generator.text(
          'Senior Citizen discount: PHP ${_money(seniorDiscountTotal)}',
        ),
        ...generator.text('PWD discount: PHP ${_money(pwdDiscountTotal)}'),
        ...generator.text('Loyalty redeemed: PHP ${_money(loyaltyRedeemed)}'),
        ...generator.text(
          'Customer credits: PHP ${_money(customerCreditSales)}',
        ),
        ...generator.text('Tax collected: PHP ${_money(taxTotal)}'),
        ...generator.text('Refunds: PHP ${_money(refundTotal)}'),
        ...generator.hr(),
        ...generator.text('Expected cash: PHP ${_money(expectedCash)}'),
        if (cashBreakdown.isNotEmpty) ...[
          ...generator.text('Drawer cash count:'),
          ...cashBreakdown.entries
              .where((entry) => entry.value > 0)
              .expand(
                (entry) => generator.text(
                  'PHP ${_money(entry.key)} x ${entry.value} = PHP ${_money(entry.key * entry.value)}',
                ),
              ),
          ...generator.text('Actual drawer: PHP ${_money(actualDrawerCash)}'),
          ...generator.text('Variance: PHP ${_money(cashVariance)}'),
        ],
        if (cashMovementNotes.isNotEmpty) ...[
          ...generator.hr(),
          ...generator.text('Cash movements:'),
          ...cashMovementNotes.expand(
            (note) => generator.text(_printerText(note)),
          ),
        ],
        ...generator.feed(3),
        ...generator.cut(),
      ];
      return await _sendTicket(
        bytes,
        successMessage: 'Shift close report sent to printer.',
      );
    } catch (error) {
      _message = 'Shift close print failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  Future<bool> printStockTransfer({
    required String fromStore,
    required String toStore,
    required String status,
    required Map<String, int> quantities,
  }) async {
    try {
      final profile = await CapabilityProfile.load();
      final generator = _generator(profile);
      final bytes = <int>[
        ...generator.reset(),
        ...generator.text(
          'STOCK TRANSFER',
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
        ...generator.text(
          '${_printerText(fromStore)} -> ${_printerText(toStore)}',
        ),
        ...generator.text('Status: ${_printerText(status)}'),
        ...generator.hr(),
        ...quantities.entries.expand(
          (entry) =>
              generator.text('${_printerText(entry.key)} x ${entry.value}'),
        ),
        ...generator.feed(3),
        ...generator.cut(),
      ];
      return await _sendTicket(
        bytes,
        successMessage: 'Stock transfer sent to printer.',
      );
    } catch (error) {
      _message = 'Stock transfer print failed: ${_friendlyError(error)}';
      _notify();
      return false;
    }
  }

  List<int> _logoBytes(Generator generator, String encoded) {
    try {
      final raw = (encoded.contains(',') ? encoded.split(',').last : encoded)
          .replaceAll(RegExp(r'\s+'), '');
      final decoded = img.decodeImage(base64Decode(raw));
      if (decoded == null) return <int>[];
      final maxWidth = _paperWidthMm == 58 ? 384 : 576;
      final resized = decoded.width > maxWidth
          ? img.copyResize(decoded, width: maxWidth)
          : decoded;
      return generator.image(resized);
    } catch (_) {
      return <int>[];
    }
  }

  Generator _generator(CapabilityProfile profile) =>
      Generator(_paperWidthMm == 58 ? PaperSize.mm58 : PaperSize.mm80, profile);

  Future<bool> _sendTicket(
    List<int> bytes, {
    required String successMessage,
  }) {
    final next = _sendQueue.catchError((_) => false).then((_) async {
      if (activeBuiltInPrinter != null) {
        final builtInPrinted = await _sendBuiltInTicket(bytes);
        if (builtInPrinted) {
          _message = '$activeBuiltInPrinter printed the receipt successfully.';
          _notify();
          return true;
        }
      }
      final connection = _connection;
      if (connection == null || !connection.isConnected) {
        _message ??= 'Connect to a Bluetooth printer before printing.';
        _notify();
        return false;
      }

      try {
        const chunkSize = 512;
        for (var offset = 0; offset < bytes.length; offset += chunkSize) {
          final end = (offset + chunkSize < bytes.length)
              ? offset + chunkSize
              : bytes.length;
          await connection.output.add(
            Uint8List.fromList(bytes.sublist(offset, end)),
          );
        }
        _message = successMessage;
        return true;
      } catch (error) {
        _message = 'Print failed: ${_friendlyError(error)}';
        return false;
      } finally {
        _notify();
      }
    });
    _sendQueue = next;
    return next;
  }

  Future<bool> _sendBuiltInTicket(List<int> bytes) async {
    try {
      final result = await const MethodChannel('retail_pos/built_in_printer')
          .invokeMethod<bool>('printEscPos', <String, dynamic>{
            'printer': activeBuiltInPrinter,
            'bytes': Uint8List.fromList(bytes),
          });
      return result == true;
    } catch (_) {
      _message =
          '$activeBuiltInPrinter native bridge is unavailable; Bluetooth fallback will be used.';
      return false;
    }
  }

  void _mergeDevice(BtcDevice device) {
    final existing = _devices[device.address];
    _devices[device.address] = existing == null
        ? device
        : existing.mergedWith(device);
  }

  int _dots(double mm) => (mm * 8).round().clamp(1, 2000);

  String _number(double value) =>
      value.truncateToDouble() == value ? value.toInt().toString() : value.toStringAsFixed(1);

  String _tspl(String value) =>
      _printerText(value).replaceAll('"', '\\"');

  String _zpl(String value) =>
      _printerText(value).replaceAll('^', ' ').replaceAll('~', ' ');

  String _friendlyError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    return text.length > 240 ? '${text.substring(0, 237)}...' : text;
  }

  String _printerText(String value) => value
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(RegExp(r'[^\x20-\x7E]'), '?');

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  String _money(double amount) => amount.toStringAsFixed(2);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_disconnectInternal());
    super.dispose();
  }
}
