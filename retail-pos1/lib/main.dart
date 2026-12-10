import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:barcode/barcode.dart' as barcode;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'printer_service.dart';
import 'routeros_service.dart';
import 'accounting_models.dart';
import 'accounting_screen.dart';
import 'purchasing_models.dart';
import 'purchasing_screen.dart';
import 'gift_cheque_models.dart';
import 'gift_cheque_screen.dart';
import 'warehouse_models.dart';
import 'warehouse_screen.dart';
import 'hr_payroll_models.dart';
import 'hr_payroll_screen.dart';

class AppBuildConfig {
  static const flavor = String.fromEnvironment(
    'APP_FLAVOR',
    defaultValue: 'owner',
  );
  static const firebaseEnabled = bool.fromEnvironment(
    'FIREBASE_ENABLED',
    defaultValue: false,
  );
  static bool get isAdminApp => flavor == 'admin';
  static bool get isCustomerDisplayApp => flavor == 'customer';
  static String get appTitle => isAdminApp
      ? 'Retail POS Admin'
      : (isCustomerDisplayApp
            ? 'Retail POS Customer Display'
            : 'Retail POS Owner');
}

class OwnerNfcReader {
  static Future<String?> readCardNumber({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (await NfcManager.instance.checkAvailability() !=
        NfcAvailability.enabled) {
      return null;
    }
    final result = Completer<String?>();
    var sessionStarted = false;
    try {
      await NfcManager.instance.startSession(
        pollingOptions: const {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
          NfcPollingOption.iso18092,
        },
        onDiscovered: (tag) async {
          // The raw tag map contains the hardware UID on Android.
          // ignore: invalid_use_of_protected_member
          final identifier = _findIdentifier(tag.data);
          if (!result.isCompleted) result.complete(identifier);
          await NfcManager.instance.stopSession();
        },
      );
      sessionStarted = true;
      return await result.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      if (sessionStarted) {
        try {
          await NfcManager.instance.stopSession();
        } catch (_) {}
      }
    }
  }

  static String? _findIdentifier(dynamic value) {
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key.toString().toLowerCase();
        final item = entry.value;
        if (key.contains('identifier') && item is List) {
          final bytes = item.whereType<int>().toList();
          if (bytes.isNotEmpty) {
            return bytes
                .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
                .join(':')
                .toUpperCase();
          }
        }
        final nested = _findIdentifier(item);
        if (nested != null) return nested;
      }
    } else if (value is List) {
      for (final item in value) {
        final nested = _findIdentifier(item);
        if (nested != null) return nested;
      }
    }
    return null;
  }
}

@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  if (AppBuildConfig.firebaseEnabled) {
    await Firebase.initializeApp();
  }
}

class FirebaseService {
  static String? initializationError;
  static bool get isReady =>
      AppBuildConfig.firebaseEnabled && Firebase.apps.isNotEmpty;

  static Future<void> upsertRootDocument({
    required String collection,
    required String documentId,
    required Map<String, dynamic> data,
  }) async {
    if (!isReady || documentId.trim().isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection(collection)
          .doc(documentId)
          .set({
            ...data,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (_) {}
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchStoresForOwner({
    required String ownerId,
    required void Function(Map<String, dynamic>) onStore,
  }) {
    if (!isReady || ownerId.trim().isEmpty) return null;
    try {
      return FirebaseFirestore.instance
          .collection('stores')
          .where('ownerId', isEqualTo: ownerId)
          .snapshots()
          .listen((snapshot) {
            for (final change in snapshot.docChanges) {
              if (change.type == DocumentChangeType.removed) continue;
              final data = change.doc.data();
              if (data != null)
                onStore({...data, 'id': data['id'] ?? change.doc.id});
            }
          });
    } catch (_) {
      return null;
    }
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchAllStores({required void Function(Map<String, dynamic>) onStore}) {
    if (!isReady) return null;
    try {
      return FirebaseFirestore.instance.collection('stores').snapshots().listen(
        (snapshot) {
          for (final change in snapshot.docChanges) {
            if (change.type == DocumentChangeType.removed) continue;
            final data = change.doc.data();
            if (data != null) {
              onStore({...data, 'id': data['id'] ?? change.doc.id});
            }
          }
        },
      );
    } catch (_) {
      return null;
    }
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchOwnersForAdmin({required void Function(Map<String, dynamic>) onOwner}) {
    if (!isReady) return null;
    try {
      return FirebaseFirestore.instance.collection('owners').snapshots().listen(
        (snapshot) {
          for (final change in snapshot.docChanges) {
            if (change.type == DocumentChangeType.removed) continue;
            final data = change.doc.data();
            if (data != null) {
              onOwner({...data, 'id': data['id'] ?? change.doc.id});
            }
          }
        },
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> savePaymentRequest(PaymentRequest request) async {
    if (!isReady || request.id.trim().isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('payment_requests')
          .doc(request.id)
          .set({
            ...request.toJson(),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (_) {}
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchPaymentRequests({
    String? storeId,
    required void Function(Map<String, dynamic>) onRequest,
  }) {
    if (!isReady) return null;
    try {
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance.collection(
        'payment_requests',
      );
      if (storeId != null && storeId.trim().isNotEmpty) {
        query = query.where('storeId', isEqualTo: storeId);
      }
      return query.snapshots().listen((snapshot) {
        for (final change in snapshot.docChanges) {
          if (change.type == DocumentChangeType.removed) continue;
          final data = change.doc.data();
          if (data != null) {
            onRequest({...data, 'id': data['id'] ?? change.doc.id});
          }
        }
      });
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> findOwnerByEmail(String email) async {
    if (!isReady || email.trim().isEmpty) return null;
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('owners')
          .where('email', isEqualTo: email.trim().toLowerCase())
          .limit(1)
          .get();
      if (snapshot.docs.isEmpty) return null;
      final data = snapshot.docs.first.data();
      return {...data, 'id': data['id'] ?? snapshot.docs.first.id};
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveModuleConfig({
    required String ownerId,
    required Map<String, dynamic> values,
    required String updatedBy,
  }) async {
    if (!isReady || ownerId.trim().isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('module_configs')
          .doc(ownerId)
          .set({
            ...values,
            'ownerId': ownerId,
            'updatedBy': updatedBy,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (_) {}
  }

  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  watchModuleConfig({
    required String ownerId,
    required void Function(Map<String, dynamic>) onConfig,
  }) {
    if (!isReady || ownerId.trim().isEmpty) return null;
    try {
      return FirebaseFirestore.instance
          .collection('module_configs')
          .doc(ownerId)
          .snapshots()
          .listen((snapshot) {
            final data = snapshot.data();
            if (data != null) onConfig(data);
          });
    } catch (_) {
      return null;
    }
  }

  static Future<bool> upsertStorePurchasingDocument({
    required String storeId,
    required String collection,
    required String documentId,
    required Map<String, dynamic> data,
  }) async {
    if (!isReady || storeId.trim().isEmpty || documentId.trim().isEmpty)
      return false;
    try {
      await FirebaseFirestore.instance
          .collection('stores')
          .doc(storeId)
          .collection(collection)
          .doc(documentId)
          .set({
            ...data,
            'storeId': collection == 'gift_cheques' && data['storeId'] == '*'
                ? '*'
                : storeId,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
      return true;
    } catch (_) {
      return false;
    }
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchStorePurchasingCollection({
    required String storeId,
    required String collection,
    required void Function(Map<String, dynamic>) onDocument,
  }) {
    if (!isReady || storeId.trim().isEmpty) return null;
    try {
      return FirebaseFirestore.instance
          .collection('stores')
          .doc(storeId)
          .collection(collection)
          .snapshots()
          .listen((snapshot) {
            for (final change in snapshot.docChanges) {
              if (change.type == DocumentChangeType.removed) continue;
              final data = change.doc.data();
              if (data != null)
                onDocument({...data, 'id': data['id'] ?? change.doc.id});
            }
          });
    } catch (_) {
      return null;
    }
  }

  static Future<void> writeSyncEvent({
    required String storeId,
    required String actorId,
    required String actorRole,
    required String type,
    required Map<String, dynamic> payload,
  }) async {
    await writeSyncEventConfirmed(
      storeId: storeId,
      actorId: actorId,
      actorRole: actorRole,
      type: type,
      payload: payload,
    );
  }

  static Future<bool> writeSyncEventConfirmed({
    required String storeId,
    required String actorId,
    required String actorRole,
    required String type,
    required Map<String, dynamic> payload,
    String? eventId,
  }) async {
    if (!isReady || storeId.trim().isEmpty) return false;
    try {
      final event = {
        'storeId': storeId,
        'actorId': actorId,
        'actorRole': actorRole,
        'type': type,
        'payload': payload,
        'createdAt': FieldValue.serverTimestamp(),
      };
      final globalEvents = FirebaseFirestore.instance.collection('sync_events');
      final storeEvents = FirebaseFirestore.instance
          .collection('stores')
          .doc(storeId)
          .collection('sync_events');
      final documentId = eventId ?? globalEvents.doc().id;
      await globalEvents.doc(documentId).set(event);
      await storeEvents.doc(documentId).set(event);
      return true;
    } catch (_) {
      return false;
    }
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchStoreEvents({
    required String storeId,
    required String deviceId,
    required void Function(Map<String, dynamic>) onEvent,
  }) {
    if (!isReady || storeId.trim().isEmpty) return null;
    try {
      return FirebaseFirestore.instance
          .collection('stores')
          .doc(storeId)
          .collection('sync_events')
          .orderBy('createdAt', descending: true)
          .limit(50)
          .snapshots()
          .listen((snapshot) {
            for (final change in snapshot.docChanges) {
              if (change.type == DocumentChangeType.removed) continue;
              final data = change.doc.data();
              if (data == null || data['actorId']?.toString() == deviceId)
                continue;
              onEvent(data);
            }
          });
    } catch (_) {
      return null;
    }
  }

  static Future<void> initialize() async {
    initializationError = null;
    if (!AppBuildConfig.firebaseEnabled) return;
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: true,
      );
      FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);
    } catch (error) {
      initializationError = error.toString();
    }
  }

  static Future<UserCredential?> signIn(String email, String password) async {
    if (!AppBuildConfig.firebaseEnabled) return null;
    try {
      return await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> setNotificationsEnabled(bool enabled) async {
    if (!AppBuildConfig.firebaseEnabled || !enabled) return;
    try {
      await FirebaseMessaging.instance.requestPermission();
    } catch (_) {
      // Notification permission is optional and must never block login.
    }
  }

  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  watchNotifications({
    required String recipientId,
    required void Function(String id, String text) onNotification,
  }) {
    if (!AppBuildConfig.firebaseEnabled) return null;
    try {
      return FirebaseFirestore.instance
          .collection('notifications')
          .where('recipientId', isEqualTo: recipientId)
          .snapshots()
          .listen((snapshot) {
            for (final change in snapshot.docChanges) {
              if (change.type == DocumentChangeType.removed) continue;
              final text = change.doc.data()?['text']?.toString() ?? '';
              if (text.isNotEmpty) onNotification(change.doc.id, text);
            }
          });
    } catch (_) {
      return null;
    }
  }

  static Future<void> publishNotification({
    required String recipientId,
    required String text,
    String type = 'GENERAL',
  }) async {
    if (!AppBuildConfig.firebaseEnabled || recipientId.trim().isEmpty) return;
    try {
      await FirebaseFirestore.instance.collection('notifications').add({
        'recipientId': recipientId,
        'text': text,
        'type': type,
        'createdAt': FieldValue.serverTimestamp(),
        'read': false,
      });
    } catch (_) {}
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirebaseService.initialize();
  if (AppBuildConfig.isCustomerDisplayApp) {
    runApp(const CustomerDisplayReceiverApp());
    return;
  }
  runApp(
    MultiProvider(
      providers: [ChangeNotifierProvider(create: (_) => AppState())],
      child: const LoyverseApp(),
    ),
  );
}

// -----------------------------------------------------------------------------
// MODELS
// -----------------------------------------------------------------------------
class Store {
  final String id;
  String name;
  String address;
  String phone;
  String country;
  String ownerId;
  String proofImagePath;
  String paymentReference;
  String paymentBankName;
  bool secondaryMonitorBluetoothEnabled;
  bool secondaryMonitorUsbHdmiEnabled;
  String secondaryMonitorOrientation;
  double secondaryMonitorScale;
  DateTime? paymentAt;
  bool active;

  Store({
    required this.id,
    required this.name,
    required this.address,
    required this.phone,
    this.country = 'Philippines',
    this.ownerId = 'owner-1',
    this.proofImagePath = '',
    this.paymentReference = '',
    this.paymentBankName = '',
    this.secondaryMonitorBluetoothEnabled = true,
    this.secondaryMonitorUsbHdmiEnabled = true,
    this.secondaryMonitorOrientation = 'LANDSCAPE',
    this.secondaryMonitorScale = 0.5,
    this.paymentAt,
    this.active = true,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'address': address,
    'phone': phone,
    'country': country,
    'ownerId': ownerId,
    'proofImagePath': proofImagePath,
    'paymentReference': paymentReference,
    'paymentBankName': paymentBankName,
    'secondaryMonitorBluetoothEnabled': secondaryMonitorBluetoothEnabled,
    'secondaryMonitorUsbHdmiEnabled': secondaryMonitorUsbHdmiEnabled,
    'secondaryMonitorOrientation': secondaryMonitorOrientation,
    'secondaryMonitorScale': secondaryMonitorScale,
    'paymentAt': paymentAt?.toIso8601String(),
    'active': active,
  };
  factory Store.fromJson(Map<String, dynamic> json) => Store(
    id: json['id'],
    name: json['name'],
    address: json['address'],
    phone: json['phone'],
    country: json['country'] ?? 'Philippines',
    ownerId: json['ownerId'] ?? 'owner-1',
    proofImagePath: json['proofImagePath'] ?? '',
    paymentReference: json['paymentReference'] ?? '',
    paymentBankName: json['paymentBankName'] ?? '',
    secondaryMonitorBluetoothEnabled:
        json['secondaryMonitorBluetoothEnabled'] ?? true,
    secondaryMonitorUsbHdmiEnabled:
        json['secondaryMonitorUsbHdmiEnabled'] ?? true,
    secondaryMonitorOrientation:
        json['secondaryMonitorOrientation'] ?? 'LANDSCAPE',
    secondaryMonitorScale:
        (json['secondaryMonitorScale'] as num?)?.toDouble() ?? 0.5,
    paymentAt: json['paymentAt'] == null
        ? null
        : DateTime.tryParse(json['paymentAt']),
    active: json['active'] as bool? ?? true,
  );
}

class PosTerminal {
  final String id;
  final String storeId;
  String name;
  bool active;
  bool kioskEnabled;
  bool secondaryMonitorEnabled;
  String? employeeId;
  PosTerminal({
    required this.id,
    required this.storeId,
    required this.name,
    this.active = true,
    this.kioskEnabled = true,
    this.secondaryMonitorEnabled = true,
    this.employeeId,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'name': name,
    'active': active,
    'kioskEnabled': kioskEnabled,
    'secondaryMonitorEnabled': secondaryMonitorEnabled,
    'employeeId': employeeId,
  };

  factory PosTerminal.fromJson(Map<String, dynamic> json) => PosTerminal(
    id: '${json['id'] ?? ''}',
    storeId: '${json['storeId'] ?? ''}',
    name: '${json['name'] ?? 'POS-1'}',
    active: json['active'] as bool? ?? true,
    kioskEnabled: json['kioskEnabled'] as bool? ?? true,
    secondaryMonitorEnabled: json['secondaryMonitorEnabled'] as bool? ?? true,
    employeeId: json['employeeId']?.toString(),
  );
}

class StoreOwnerAccount {
  final String id;
  String fullName;
  String address;
  String email;
  String username;
  String password;
  String rfidCardNumber;
  String accessRole;
  double storageQuotaMb;
  double storageUsedMb;
  bool active;
  StoreOwnerAccount({
    required this.id,
    required this.fullName,
    this.address = '',
    required this.email,
    required this.username,
    required this.password,
    this.rfidCardNumber = '',
    this.accessRole = 'Store Owner',
    this.storageQuotaMb = 50.0,
    this.storageUsedMb = 0.0,
    this.active = true,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'address': address,
    'email': email,
    'username': username,
    'password': password,
    'rfidCardNumber': rfidCardNumber,
    'accessRole': accessRole,
    'storageQuotaMb': storageQuotaMb,
    'storageUsedMb': storageUsedMb,
    'active': active,
  };

  factory StoreOwnerAccount.fromJson(Map<String, dynamic> json) =>
      StoreOwnerAccount(
        id: json['id']?.toString() ?? '',
        fullName:
            json['fullName']?.toString() ??
            json['displayName']?.toString() ??
            '',
        address: json['address']?.toString() ?? '',
        email: json['email']?.toString() ?? '',
        username: json['username']?.toString() ?? '',
        password: json['password']?.toString() ?? '',
        rfidCardNumber: json['rfidCardNumber']?.toString() ?? '',
        accessRole: json['accessRole']?.toString() ?? 'Store Owner',
        storageQuotaMb: (json['storageQuotaMb'] as num?)?.toDouble() ?? 50.0,
        storageUsedMb: (json['storageUsedMb'] as num?)?.toDouble() ?? 0.0,
        active: json['active'] as bool? ?? false,
      );
}

class AdminAccount {
  final String id;
  String fullName;
  String email;
  String username;
  String password;
  String roleName;
  bool active;
  AdminAccount({
    required this.id,
    required this.fullName,
    required this.email,
    required this.username,
    required this.password,
    this.roleName = 'Admin',
    this.active = true,
  });
}

class AdminAppSettings {
  String appName;
  String address;
  String emailAddress;
  String currency;
  String language;
  String smtpHost;
  int smtpPort;
  String smtpUsername;
  String smtpPassword;
  bool notifyNewRegistrations;
  bool registrationNotificationRequired;
  bool smtpEnabled;
  bool firebaseEnabled;
  bool inventoryEnabled;
  bool ecommerceKioskEnabled;
  bool barcodeQrLabelsEnabled;
  bool weighingScaleEnabled;
  bool customerDisplayEnabled;
  bool purchasingEnabled;
  bool giftChequesEnabled;
  bool warehousesEnabled;
  bool accountingJournalEnabled;
  bool loyaltyCustomersEnabled;
  bool loyaltyCustomerFeatureEnabled;
  bool seniorPwdFeatureEnabled;
  bool customerCreditsFeatureEnabled;
  bool hrPayrollEnabled;
  Map<String, String> moduleAssignments;
  AdminAppSettings({
    this.appName = 'Retail POS',
    this.address = '',
    this.emailAddress = '',
    this.currency = 'PHP',
    this.language = 'English',
    this.smtpHost = '',
    this.smtpPort = 587,
    this.smtpUsername = '',
    this.smtpPassword = '',
    this.notifyNewRegistrations = true,
    this.registrationNotificationRequired = false,
    this.smtpEnabled = false,
    this.firebaseEnabled = false,
    this.inventoryEnabled = true,
    this.ecommerceKioskEnabled = true,
    this.barcodeQrLabelsEnabled = true,
    this.weighingScaleEnabled = true,
    this.customerDisplayEnabled = true,
    this.purchasingEnabled = true,
    this.giftChequesEnabled = true,
    this.warehousesEnabled = true,
    this.accountingJournalEnabled = true,
    this.loyaltyCustomersEnabled = true,
    this.loyaltyCustomerFeatureEnabled = true,
    this.seniorPwdFeatureEnabled = true,
    this.customerCreditsFeatureEnabled = true,
    this.hrPayrollEnabled = true,
    Map<String, String>? moduleAssignments,
  }) : moduleAssignments = Map<String, String>.from(
         moduleAssignments ?? const {},
       );
}

class SaleLineRecord {
  final String productId;
  final String productName;
  final int quantity;
  final double total;
  final double? weightKg;
  final int unitsPerSale;
  final String sellingUnit;
  const SaleLineRecord({
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.total,
    this.weightKg,
    this.unitsPerSale = 1,
    this.sellingUnit = '',
  });
  Map<String, dynamic> toJson() => {
    'productId': productId,
    'productName': productName,
    'quantity': quantity,
    'total': total,
    'weightKg': weightKg,
    'unitsPerSale': unitsPerSale,
    'sellingUnit': sellingUnit,
  };

  factory SaleLineRecord.fromJson(Map<String, dynamic> json) => SaleLineRecord(
    productId: '${json['productId'] ?? ''}',
    productName: '${json['productName'] ?? ''}',
    quantity: (json['quantity'] as num?)?.toInt() ?? 0,
    total: (json['total'] as num?)?.toDouble() ?? 0,
    weightKg: (json['weightKg'] as num?)?.toDouble(),
    unitsPerSale: (json['unitsPerSale'] as num?)?.toInt() ?? 1,
    sellingUnit: '${json['sellingUnit'] ?? ''}',
  );
}

class Role {
  static const Map<String, String> permissionLabels = {
    'POS_REGISTER': 'POS register',
    'STORE_LOCATION_MANAGER': 'Store location manager',
    'ACCESS_ROLES': 'Access roles and permissions',
    'PRODUCTS_CATALOG': 'Products catalog',
    'PRODUCTS_EDIT': 'Create, edit, and remove products',
    'CATEGORIES_MANAGER': 'Categories manager',
    'DISCOUNT_MANAGER': 'Discount manager',
    'LOYALTY_CUSTOMERS': 'Loyalty customers and categories',
    'SHIFT_REGISTER': 'Shift register control',
    'BLUETOOTH_PRINTER': 'Bluetooth printer',
    'EMPLOYEE_CASHIERS': 'Employee cashiers',
    'SALES_ANALYTICS': 'Sales analytics',
    'PAYMENT_APPROVAL': 'Payment approval',
    'UPGRADE_POS_PRICING': 'Upgrade POS pricing',
    'STORE_OWNERS': 'Store owners and usernames',
    'ADMIN_SETTINGS': 'Admin app settings',
    'STORE_SETTINGS': 'Store settings',
    'BRANCH_POS': 'Branch POS management',
    'RECEIPTS': 'Receipts',
    'REFUNDS': 'Refunds',
    'POS_TERMINALS': 'POS terminals',
    'STOCK_TRANSFERS': 'Stock transfers',
    'STOCK_ADJUSTMENTS': 'Stock adjustments',
    'STOCK_RECONCILIATION': 'Stock reconciliation',
    'STOCK_ADJUSTMENT_REASONS': 'Stock adjustment reasons',
    'ADMIN_USERS': 'Admin users and credentials',
    'ADMIN_ROLES': 'Admin role permissions',
    'ADMIN_NOTIFICATIONS': 'Admin registration notifications',
    'KIOSK_ORDERS': 'Kiosk orders',
    'LABEL_PRINTING': 'Barcode and QR label printing',
    'WEIGHING_SCALE': 'ESP32 weighing scale',
    'CUSTOMER_DISPLAY': 'Customer secondary display',
    'PURCHASE_ORDERS': 'Supplier purchase orders and invoices',
    'SUPPLIERS': 'Supplier directory and records',
    'SUPPLIER_VIEW': 'View suppliers and purchasing records',
    'SUPPLIER_EDIT': 'Create and edit supplier records',
    'SUPPLIER_TRANSACTIONS': 'Create and process supplier transactions',
    'HR': 'Human resources and employee records',
    'ACCOUNTING': 'Accounting and financial reports',
    'GIFT_CHEQUES': 'Gift cheque issuance and redemption',
    'WAREHOUSE_MANAGEMENT': 'Warehouse locations and stock movements',
  };

  static List<String> get allPermissionKeys =>
      permissionLabels.keys.toList(growable: false);

  final String id;
  String name;
  List<String> permissions;

  Role({required this.id, required this.name, required this.permissions});

  bool has(String permission) =>
      permissions.contains('ALL') || permissions.contains(permission);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'permissions': permissions,
  };
  factory Role.fromJson(Map<String, dynamic> json) => Role(
    id: json['id'],
    name: json['name'],
    permissions: List<String>.from(json['permissions']),
  );
}

class Category {
  final String id;
  String name;

  Category({required this.id, required this.name});

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory Category.fromJson(Map<String, dynamic> json) =>
      Category(id: json['id'], name: json['name']);
}

class Tax {
  final String id;
  String name;
  double rate;
  String type;
  bool includedInPrice;
  Tax({
    required this.id,
    required this.name,
    required this.rate,
    this.type = 'VAT',
    this.includedInPrice = false,
  });
}

class StockTransfer {
  final String id;
  String fromStoreId;
  String toStoreId;
  String direction;
  String status;
  String notes;
  DateTime createdAt;
  DateTime? inTransitAt;
  DateTime? receivedAt;
  Map<String, int> quantities;
  Map<String, int> receivedQuantities;
  String createdByName;
  String createdByRole;
  String lastAction;
  String lastActionByName;
  String lastActionByRole;
  DateTime? lastActionAt;
  bool senderStockDeducted;
  String fromWarehouseId;
  Map<String, double> unitCosts;
  Map<String, double> retailPrices;
  Map<String, double> wholesalePrices;
  StockTransfer({
    required this.id,
    required this.fromStoreId,
    required this.toStoreId,
    required this.direction,
    required this.quantities,
    this.receivedQuantities = const <String, int>{},
    this.status = 'DRAFT',
    this.notes = '',
    DateTime? createdAt,
    this.inTransitAt,
    this.receivedAt,
    this.createdByName = '',
    this.createdByRole = '',
    this.lastAction = 'DRAFT',
    this.lastActionByName = '',
    this.lastActionByRole = '',
    this.lastActionAt,
    this.senderStockDeducted = false,
    this.fromWarehouseId = '',
    this.unitCosts = const <String, double>{},
    this.retailPrices = const <String, double>{},
    this.wholesalePrices = const <String, double>{},
  }) : createdAt = createdAt ?? DateTime.now();

  double get totalCost => quantities.entries.fold<double>(
    0,
    (sum, entry) => sum + entry.value * (unitCosts[entry.key] ?? 0),
  );
  double get totalRetailValue => quantities.entries.fold<double>(
    0,
    (sum, entry) => sum + entry.value * (retailPrices[entry.key] ?? 0),
  );
  double get totalWholesaleValue => quantities.entries.fold<double>(
    0,
    (sum, entry) => sum + entry.value * (wholesalePrices[entry.key] ?? 0),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'fromStoreId': fromStoreId,
    'toStoreId': toStoreId,
    'direction': direction,
    'status': status,
    'notes': notes,
    'createdAt': createdAt.toIso8601String(),
    'inTransitAt': inTransitAt?.toIso8601String(),
    'receivedAt': receivedAt?.toIso8601String(),
    'quantities': quantities,
    'receivedQuantities': receivedQuantities,
    'createdByName': createdByName,
    'createdByRole': createdByRole,
    'lastAction': lastAction,
    'lastActionByName': lastActionByName,
    'lastActionByRole': lastActionByRole,
    'lastActionAt': lastActionAt?.toIso8601String(),
    'senderStockDeducted': senderStockDeducted,
    'fromWarehouseId': fromWarehouseId,
    'unitCosts': unitCosts,
    'retailPrices': retailPrices,
    'wholesalePrices': wholesalePrices,
  };

  factory StockTransfer.fromJson(Map<String, dynamic> json) => StockTransfer(
    id: '${json['id'] ?? ''}',
    fromStoreId: '${json['fromStoreId'] ?? ''}',
    toStoreId: '${json['toStoreId'] ?? ''}',
    direction: '${json['direction'] ?? 'TRANSFER'}',
    quantities:
        (json['quantities'] as Map?)?.map(
          (key, value) => MapEntry(key.toString(), (value as num).toInt()),
        ) ??
        <String, int>{},
    receivedQuantities:
        (json['receivedQuantities'] as Map?)?.map(
          (key, value) => MapEntry(key.toString(), (value as num).toInt()),
        ) ??
        <String, int>{},
    status: '${json['status'] ?? 'DRAFT'}',
    notes: '${json['notes'] ?? ''}',
    createdAt:
        DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
    inTransitAt: json['inTransitAt'] == null
        ? null
        : DateTime.tryParse('${json['inTransitAt']}'),
    receivedAt: json['receivedAt'] == null
        ? null
        : DateTime.tryParse('${json['receivedAt']}'),
    createdByName: '${json['createdByName'] ?? ''}',
    createdByRole: '${json['createdByRole'] ?? ''}',
    lastAction: '${json['lastAction'] ?? 'DRAFT'}',
    lastActionByName: '${json['lastActionByName'] ?? ''}',
    lastActionByRole: '${json['lastActionByRole'] ?? ''}',
    lastActionAt: json['lastActionAt'] == null
        ? null
        : DateTime.tryParse('${json['lastActionAt']}'),
    senderStockDeducted: json['senderStockDeducted'] as bool? ?? false,
    fromWarehouseId: '${json['fromWarehouseId'] ?? ''}',
    unitCosts: _doubleMap(json['unitCosts']),
    retailPrices: _doubleMap(json['retailPrices']),
    wholesalePrices: _doubleMap(json['wholesalePrices']),
  );
}

Map<String, double> _doubleMap(dynamic value) => value is Map
    ? value.map(
        (key, item) => MapEntry(key.toString(), (item as num).toDouble()),
      )
    : <String, double>{};

class StockAdjustmentReason {
  final String id;
  String name;
  bool active;
  StockAdjustmentReason({
    required this.id,
    required this.name,
    this.active = true,
  });
}

class StockAdjustment {
  final String id;
  String storeId;
  String productId;
  int previousQuantity;
  int adjustmentQuantity;
  int newQuantity;
  String reasonId;
  String notes;
  String status;
  String createdByName;
  String createdByRole;
  DateTime createdAt;
  DateTime? appliedAt;
  StockAdjustment({
    required this.id,
    required this.storeId,
    required this.productId,
    required this.previousQuantity,
    required this.adjustmentQuantity,
    required this.newQuantity,
    required this.reasonId,
    this.notes = '',
    this.status = 'DRAFT',
    this.createdByName = '',
    this.createdByRole = '',
    DateTime? createdAt,
    this.appliedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'productId': productId,
    'previousQuantity': previousQuantity,
    'adjustmentQuantity': adjustmentQuantity,
    'newQuantity': newQuantity,
    'reasonId': reasonId,
    'notes': notes,
    'status': status,
    'createdByName': createdByName,
    'createdByRole': createdByRole,
    'createdAt': createdAt.toIso8601String(),
    'appliedAt': appliedAt?.toIso8601String(),
  };

  factory StockAdjustment.fromJson(Map<String, dynamic> json) =>
      StockAdjustment(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        productId: '${json['productId'] ?? ''}',
        previousQuantity: (json['previousQuantity'] as num?)?.toInt() ?? 0,
        adjustmentQuantity: (json['adjustmentQuantity'] as num?)?.toInt() ?? 0,
        newQuantity: (json['newQuantity'] as num?)?.toInt() ?? 0,
        reasonId: '${json['reasonId'] ?? ''}',
        notes: '${json['notes'] ?? ''}',
        status: '${json['status'] ?? 'DRAFT'}',
        createdByName: '${json['createdByName'] ?? ''}',
        createdByRole: '${json['createdByRole'] ?? ''}',
        createdAt:
            DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
        appliedAt: json['appliedAt'] == null
            ? null
            : DateTime.tryParse('${json['appliedAt']}'),
      );
}

class StockReconciliationLine {
  final String productId;
  int systemQuantity;
  int countedQuantity;
  String reasonId;
  String notes;
  StockReconciliationLine({
    required this.productId,
    required this.systemQuantity,
    required this.countedQuantity,
    required this.reasonId,
    this.notes = '',
  });

  int get variance => countedQuantity - systemQuantity;
}

class StockReconciliation {
  final String id;
  String storeId;
  String status;
  List<StockReconciliationLine> lines;
  String createdByName;
  String createdByRole;
  DateTime createdAt;
  DateTime? appliedAt;
  StockReconciliation({
    required this.id,
    required this.storeId,
    required this.lines,
    this.status = 'DRAFT',
    this.createdByName = '',
    this.createdByRole = '',
    DateTime? createdAt,
    this.appliedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'status': status,
    'lines': lines
        .map(
          (line) => {
            'productId': line.productId,
            'systemQuantity': line.systemQuantity,
            'countedQuantity': line.countedQuantity,
            'reasonId': line.reasonId,
            'notes': line.notes,
          },
        )
        .toList(),
    'createdByName': createdByName,
    'createdByRole': createdByRole,
    'createdAt': createdAt.toIso8601String(),
    'appliedAt': appliedAt?.toIso8601String(),
  };

  factory StockReconciliation.fromJson(Map<String, dynamic> json) =>
      StockReconciliation(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        status: '${json['status'] ?? 'DRAFT'}',
        lines: (json['lines'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (line) => StockReconciliationLine(
                productId: '${line['productId'] ?? ''}',
                systemQuantity: (line['systemQuantity'] as num?)?.toInt() ?? 0,
                countedQuantity:
                    (line['countedQuantity'] as num?)?.toInt() ?? 0,
                reasonId: '${line['reasonId'] ?? ''}',
                notes: '${line['notes'] ?? ''}',
              ),
            )
            .toList(),
        createdByName: '${json['createdByName'] ?? ''}',
        createdByRole: '${json['createdByRole'] ?? ''}',
        createdAt:
            DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
        appliedAt: json['appliedAt'] == null
            ? null
            : DateTime.tryParse('${json['appliedAt']}'),
      );
}

class Discount {
  final String id;
  String name;
  double percentage; // e.g. 10.0 for 10%

  Discount({required this.id, required this.name, required this.percentage});

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'percentage': percentage,
  };
  factory Discount.fromJson(Map<String, dynamic> json) => Discount(
    id: json['id'],
    name: json['name'],
    percentage: (json['percentage'] as num).toDouble(),
  );
}

class Product {
  final String id;
  String name;
  double price;
  double wholesalePrice;
  double retailPrice;
  String priceType;
  String retailUnit;
  String wholesaleUnit;
  int wholesaleUnitQuantity;
  String categoryId;
  String? discountId;
  String? taxId;
  int stock;
  String imageUrl;
  String barcode;
  String sku;
  String variation;
  String size;
  String warranty;
  String itemType;
  String serialNumber;
  bool isWeightBased;
  String weightUnit;
  double pricePerKg;
  double stockWeightKg;
  double tareWeightKg;
  double minWeightKg;
  double maxWeightKg;
  double weightIncrementKg;
  Map<String, int> stockByStore;
  Map<String, double> stockWeightByStore;
  Set<String> catalogStoreIds;

  Product({
    required this.id,
    required this.name,
    required this.price,
    double? wholesalePrice,
    double? retailPrice,
    this.priceType = 'RETAIL',
    this.retailUnit = 'pc',
    this.wholesaleUnit = 'pack',
    this.wholesaleUnitQuantity = 1,
    required this.categoryId,
    this.discountId,
    this.taxId,
    required this.stock,
    required this.imageUrl,
    this.barcode = '',
    this.sku = '',
    this.variation = '',
    this.size = '',
    this.warranty = '',
    this.itemType = 'PHYSICAL',
    this.serialNumber = '',
    this.isWeightBased = false,
    this.weightUnit = 'kg',
    double? pricePerKg,
    this.stockWeightKg = 0,
    this.tareWeightKg = 0,
    this.minWeightKg = 0.001,
    this.maxWeightKg = 20,
    this.weightIncrementKg = 0.001,
    Map<String, int>? stockByStore,
    Map<String, double>? stockWeightByStore,
    Set<String>? catalogStoreIds,
  }) : wholesalePrice = wholesalePrice ?? price,
       retailPrice = retailPrice ?? price,
       pricePerKg = pricePerKg ?? price,
       stockByStore = Map<String, int>.from(stockByStore ?? const {}),
       stockWeightByStore = Map<String, double>.from(
         stockWeightByStore ?? const {},
       ),
       catalogStoreIds = Set<String>.from(catalogStoreIds ?? const {});

  bool isCatalogAvailableForStore(String storeId) =>
      catalogStoreIds.isEmpty || catalogStoreIds.contains(storeId);

  int get unitsPerSale =>
      !isWeightBased && priceType.toUpperCase() == 'WHOLESALE'
      ? (wholesaleUnitQuantity < 1 ? 1 : wholesaleUnitQuantity)
      : 1;

  String get saleUnitLabel => isWeightBased
      ? 'kg'
      : priceType.toUpperCase() == 'WHOLESALE'
      ? wholesaleUnit
      : retailUnit;

  int stockForStore(String storeId) {
    if (stockByStore.containsKey(storeId)) return stockByStore[storeId]!;
    // Legacy products keep their original global quantity until branch-scoped.
    // Once scoped, a missing branch entry explicitly means zero stock.
    return stockByStore.isEmpty ? stock : 0;
  }

  void setStockForStore(String storeId, int value) {
    stockByStore[storeId] = value < 0 ? 0 : value;
  }

  double stockWeightForStore(String storeId) {
    if (stockWeightByStore.containsKey(storeId)) {
      return stockWeightByStore[storeId]!;
    }
    return stockWeightByStore.isEmpty ? stockWeightKg : 0;
  }

  void setStockWeightForStore(String storeId, double value) {
    final double normalized = value < 0 ? 0.0 : value;
    stockWeightByStore[storeId] = normalized;
    stockByStore[storeId] = normalized.round();
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'price': price,
    'wholesalePrice': wholesalePrice,
    'retailPrice': retailPrice,
    'priceType': priceType,
    'retailUnit': retailUnit,
    'wholesaleUnit': wholesaleUnit,
    'wholesaleUnitQuantity': wholesaleUnitQuantity,
    'categoryId': categoryId,
    'discountId': discountId,
    'taxId': taxId,
    'stock': stock,
    'stockByStore': stockByStore,
    'stockWeightByStore': stockWeightByStore,
    'catalogStoreIds': catalogStoreIds.toList(),
    'imageUrl': imageUrl,
    'barcode': barcode,
    'sku': sku,
    'variation': variation,
    'size': size,
    'warranty': warranty,
    'itemType': itemType,
    'serialNumber': serialNumber,
    'isWeightBased': isWeightBased,
    'weightUnit': weightUnit,
    'pricePerKg': pricePerKg,
    'stockWeightKg': stockWeightKg,
    'tareWeightKg': tareWeightKg,
    'minWeightKg': minWeightKg,
    'maxWeightKg': maxWeightKg,
    'weightIncrementKg': weightIncrementKg,
  };

  factory Product.fromJson(Map<String, dynamic> json) => Product(
    id: json['id'],
    name: json['name'],
    price: (json['price'] as num).toDouble(),
    wholesalePrice: (json['wholesalePrice'] as num?)?.toDouble(),
    retailPrice: (json['retailPrice'] as num?)?.toDouble(),
    priceType: json['priceType'] ?? 'RETAIL',
    retailUnit: json['retailUnit']?.toString() ?? 'pc',
    wholesaleUnit: json['wholesaleUnit']?.toString() ?? 'pack',
    wholesaleUnitQuantity:
        (json['wholesaleUnitQuantity'] as num?)?.toInt() ?? 1,
    categoryId: json['categoryId'],
    discountId: json['discountId'],
    taxId: json['taxId'],
    stock: json['stock'],
    stockByStore: (json['stockByStore'] as Map?)?.map(
      (key, value) => MapEntry(key.toString(), (value as num).toInt()),
    ),
    stockWeightByStore: (json['stockWeightByStore'] as Map?)?.map(
      (key, value) => MapEntry(key.toString(), (value as num).toDouble()),
    ),
    catalogStoreIds: (json['catalogStoreIds'] as List?)
        ?.map((value) => value.toString())
        .toSet(),
    imageUrl: json['imageUrl'] ?? '',
    barcode: json['barcode'] ?? '',
    sku: json['sku'] ?? '',
    variation: json['variation'] ?? '',
    size: json['size'] ?? '',
    warranty: json['warranty'] ?? '',
    itemType: json['itemType'] ?? 'PHYSICAL',
    serialNumber: json['serialNumber'] ?? '',
    isWeightBased: json['isWeightBased'] ?? false,
    weightUnit: json['weightUnit'] ?? 'kg',
    pricePerKg: (json['pricePerKg'] as num?)?.toDouble(),
    stockWeightKg: (json['stockWeightKg'] as num?)?.toDouble() ?? 0,
    tareWeightKg: (json['tareWeightKg'] as num?)?.toDouble() ?? 0,
    minWeightKg: (json['minWeightKg'] as num?)?.toDouble() ?? 0.001,
    maxWeightKg: (json['maxWeightKg'] as num?)?.toDouble() ?? 20,
    weightIncrementKg: (json['weightIncrementKg'] as num?)?.toDouble() ?? 0.001,
  );
}

class CartItem {
  final Product product;
  int quantity;
  double? weightKg;
  final int unitsPerSale;
  final String sellingUnit;
  final double sellingPrice;
  CartItem({
    required this.product,
    this.quantity = 1,
    this.weightKg,
    int? unitsPerSale,
    String? sellingUnit,
    double? sellingPrice,
  }) : unitsPerSale = unitsPerSale ?? product.unitsPerSale,
       sellingUnit = sellingUnit ?? product.saleUnitLabel,
       sellingPrice =
           sellingPrice ??
           (product.isWeightBased ? product.pricePerKg : product.price);
  double get measuredWeightKg => weightKg ?? 0;
  int get baseUnitQuantity => quantity * unitsPerSale;
  double get baseTotal => product.isWeightBased && weightKg != null
      ? sellingPrice * weightKg!
      : sellingPrice * quantity;
}

class ParkedCart {
  final String id;
  final String customerName;
  final List<CartItem> items;
  final String? kioskOrderId;
  final String? expectedReceiptNumber;
  final double? expectedTotal;

  ParkedCart({
    required this.id,
    required this.customerName,
    required this.items,
    this.kioskOrderId,
    this.expectedReceiptNumber,
    this.expectedTotal,
  });
}

class KioskOrder {
  final String id;
  final String receiptNumber;
  final DateTime createdAt;
  final List<CartItem> items;
  final double total;
  final String paymentType;
  final String customerName;
  String status;
  final String orderType;
  final String storeId;
  final String posId;
  final String posName;
  String? completedReceiptNumber;

  KioskOrder({
    required this.id,
    required this.receiptNumber,
    required this.createdAt,
    required this.items,
    required this.total,
    required this.paymentType,
    required this.customerName,
    this.status = 'PARKED_ONLINE',
    this.orderType = 'TAKE_OUT',
    this.storeId = '',
    this.posId = '',
    this.posName = '',
    this.completedReceiptNumber,
  });
  Map<String, dynamic> toJson() => {
    'id': id,
    'receiptNumber': receiptNumber,
    'createdAt': createdAt.toIso8601String(),
    'items': items
        .map(
          (x) => {
            'productId': x.product.id,
            'quantity': x.quantity,
            'weightKg': x.weightKg,
            'unitsPerSale': x.unitsPerSale,
            'sellingUnit': x.sellingUnit,
            'sellingPrice': x.sellingPrice,
          },
        )
        .toList(),
    'total': total,
    'paymentType': paymentType,
    'customerName': customerName,
    'status': status,
    'orderType': orderType,
    'storeId': storeId,
    'posId': posId,
    'posName': posName,
    'completedReceiptNumber': completedReceiptNumber,
  };
}

class ScaleReading {
  const ScaleReading({
    required this.deviceId,
    required this.weightKg,
    required this.stable,
    required this.tareKg,
    required this.timestamp,
    this.batteryPercent,
  });

  final String deviceId;
  final double weightKg;
  final bool stable;
  final double tareKg;
  final DateTime timestamp;
  final int? batteryPercent;

  factory ScaleReading.fromJson(Map<String, dynamic> json) {
    final unit = (json['unit'] ?? 'kg').toString().toLowerCase();
    final raw = (json['weight'] as num?)?.toDouble() ?? 0;
    final tare = (json['tare'] as num?)?.toDouble() ?? 0;
    final factor = unit == 'g' || unit == 'gram' || unit == 'grams' ? 0.001 : 1;
    return ScaleReading(
      deviceId: (json['deviceId'] ?? '').toString(),
      weightKg: raw * factor,
      stable: json['stable'] == true,
      tareKg: tare * factor,
      timestamp:
          DateTime.tryParse((json['timestamp'] ?? '').toString()) ??
          DateTime.now(),
      batteryPercent: (json['battery'] as num?)?.round(),
    );
  }
}

class Esp32ScaleClient {
  Esp32ScaleClient({required this.baseUrl});

  String baseUrl;
  final HttpClient _client = HttpClient();

  Uri _uri(String path) {
    final normalized = baseUrl.trim().replaceFirst(RegExp(r'/$'), '');
    return Uri.parse('$normalized$path');
  }

  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final request = await _client
        .openUrl(method, _uri(path))
        .timeout(const Duration(seconds: 5));
    request.headers.contentType = ContentType.json;
    if (body != null) request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 5));
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('Scale returned HTTP ${response.statusCode}: $text');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>)
      throw const FormatException('Invalid scale response.');
    return decoded;
  }

  Future<Map<String, dynamic>> status() => _request('/status');
  Future<ScaleReading> read() async =>
      ScaleReading.fromJson(await _request('/read'));
  Future<void> tare() async {
    await _request('/tare', method: 'POST');
  }

  Future<void> zero() async {
    await _request('/zero', method: 'POST');
  }

  Future<void> calibrate(double knownWeightGrams) async {
    await _request(
      '/calibrate',
      method: 'POST',
      body: {'knownWeightGrams': knownWeightGrams},
    );
  }

  void dispose() => _client.close(force: true);
}

class BluetoothScaleService extends ChangeNotifier {
  BluetoothScaleService({FlutterClassicBluetooth? bluetooth})
    : _bluetooth = bluetooth ?? FlutterClassicBluetooth();

  static const _deviceNameHint = 'RetailPOS-SCALE';
  final FlutterClassicBluetooth _bluetooth;
  final List<BtcDevice> devices = <BtcDevice>[];
  BtcDevice? connectedDevice;
  BtcConnection? _connection;
  StreamSubscription<Uint8List>? _inputSubscription;
  String _buffer = '';
  bool scanning = false;
  String? message;

  bool get isConnected => _connection?.isConnected == true;

  Future<void> discover() async {
    scanning = true;
    message = null;
    notifyListeners();
    try {
      final found = await _bluetooth.scan(timeout: const Duration(seconds: 8));
      devices
        ..clear()
        ..addAll(
          found.where((device) {
            final name = device.displayName.toUpperCase();
            return name.contains(_deviceNameHint) || device.uuids.isNotEmpty;
          }),
        );
      if (devices.isEmpty) devices.addAll(found);
      message = '${devices.length} Bluetooth device(s) found.';
    } catch (error) {
      message = 'Bluetooth discovery failed: $error';
    } finally {
      scanning = false;
      notifyListeners();
    }
  }

  Future<void> connect(BtcDevice device) async {
    await disconnect();
    try {
      final permissions = await _bluetooth.requestPermissions();
      if (permissions != BtcPermissionStatus.granted &&
          permissions != BtcPermissionStatus.notRequired) {
        throw StateError('Bluetooth permission was not granted.');
      }
      if (device.bondState != BtcBondState.bonded) {
        await _bluetooth.bondDevice(device.address);
      }
      final connection = await _bluetooth.connect(
        address: device.address,
        uuid: BtcUuid.spp,
        timeout: const Duration(seconds: 10),
      );
      _connection = connection;
      connectedDevice = device;
      _inputSubscription = connection.input.listen(_handleInput);
      message = 'Connected to ${device.displayName} over Bluetooth SPP.';
      await send({'cmd': 'read'});
    } catch (error) {
      message = 'Bluetooth scale connection failed: $error';
      await disconnect();
    }
    notifyListeners();
  }

  void _handleInput(Uint8List data) {
    _buffer += utf8.decode(data, allowMalformed: true);
    final lines = _buffer.split('\n');
    _buffer = lines.removeLast();
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic> && decoded['weight'] != null) {
          latestReading = ScaleReading.fromJson(decoded);
          notifyListeners();
        }
      } catch (_) {
        // Ignore diagnostic text from the controller and keep the stream alive.
      }
    }
  }

  ScaleReading? latestReading;

  Future<void> send(Map<String, dynamic> command) async {
    final connection = _connection;
    if (connection == null || !connection.isConnected) {
      throw StateError('Bluetooth scale is not connected.');
    }
    await connection.output.add(
      Uint8List.fromList(utf8.encode('${jsonEncode(command)}\n')),
    );
  }

  Future<void> tare() => send({'cmd': 'tare'});
  Future<void> zero() => send({'cmd': 'zero'});
  Future<void> calibrate(double grams) =>
      send({'cmd': 'calibrate', 'knownWeightGrams': grams});

  Future<void> disconnect() async {
    await _inputSubscription?.cancel();
    _inputSubscription = null;
    final connection = _connection;
    _connection = null;
    connectedDevice = null;
    if (connection != null) {
      try {
        await connection.finish();
      } catch (_) {
        await connection.close();
      }
      connection.dispose();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _inputSubscription?.cancel();
    _inputSubscription = null;
    final connection = _connection;
    _connection = null;
    connectedDevice = null;
    if (connection != null) {
      unawaited(
        connection.close().catchError((_) {}).whenComplete(connection.dispose),
      );
    }
    super.dispose();
  }
}

class BluetoothCustomerDisplayService extends ChangeNotifier {
  BluetoothCustomerDisplayService({FlutterClassicBluetooth? bluetooth})
    : _bluetooth = bluetooth ?? FlutterClassicBluetooth();

  final FlutterClassicBluetooth _bluetooth;
  final List<BtcDevice> devices = <BtcDevice>[];
  BtcDevice? connectedDevice;
  BtcConnection? _connection;
  bool scanning = false;
  String? message;
  bool get isConnected => _connection?.isConnected == true;

  Future<void> discover() async {
    scanning = true;
    notifyListeners();
    try {
      devices
        ..clear()
        ..addAll(await _bluetooth.scan(timeout: const Duration(seconds: 8)));
      message = '${devices.length} Bluetooth device(s) found.';
    } catch (error) {
      message = 'Customer display discovery failed: $error';
    } finally {
      scanning = false;
      notifyListeners();
    }
  }

  Future<void> connect(BtcDevice device) async {
    await disconnect();
    try {
      final permission = await _bluetooth.requestPermissions();
      if (permission != BtcPermissionStatus.granted &&
          permission != BtcPermissionStatus.notRequired) {
        throw StateError('Bluetooth permission was not granted.');
      }
      if (device.bondState != BtcBondState.bonded) {
        await _bluetooth.bondDevice(device.address);
      }
      _connection = await _bluetooth.connect(
        address: device.address,
        uuid: BtcUuid.spp,
        timeout: const Duration(seconds: 10),
      );
      connectedDevice = device;
      message = 'Connected to ${device.displayName}.';
    } catch (error) {
      message = 'Customer display connection failed: $error';
      await disconnect();
    }
    notifyListeners();
  }

  Future<void> sendPayload(Map<String, dynamic> payload) async {
    final connection = _connection;
    if (connection == null || !connection.isConnected) {
      throw StateError('Customer display is not connected.');
    }
    await connection.output.add(
      Uint8List.fromList(utf8.encode('${jsonEncode(payload)}\n')),
    );
  }

  Future<void> disconnect() async {
    final connection = _connection;
    _connection = null;
    connectedDevice = null;
    if (connection != null) {
      try {
        await connection.finish();
      } catch (_) {
        await connection.close();
      }
      connection.dispose();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    final connection = _connection;
    _connection = null;
    connectedDevice = null;
    if (connection != null) {
      unawaited(
        connection.close().catchError((_) {}).whenComplete(connection.dispose),
      );
    }
    super.dispose();
  }
}

class NativeCustomerDisplayService extends ChangeNotifier {
  static const _channel = MethodChannel('retail_pos/native_customer_display');
  final List<Map<String, dynamic>> displays = <Map<String, dynamic>>[];
  Map<String, dynamic>? activeDisplay;
  bool busy = false;
  String? message;

  bool get isActive => activeDisplay != null;

  Future<void> discover() async {
    busy = true;
    message = null;
    notifyListeners();
    try {
      final result = await _channel.invokeMethod<List<dynamic>>('getDisplays');
      displays
        ..clear()
        ..addAll(
          (result ?? const <dynamic>[]).whereType<Map>().map(
            (item) => Map<String, dynamic>.from(item),
          ),
        );
      message = displays.isEmpty
          ? 'No external Android Presentation display was detected.'
          : '${displays.length} native display(s) found.';
    } on PlatformException catch (error) {
      message = error.message ?? 'Native display discovery failed.';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> activate(Map<String, dynamic> display) async {
    final id = display['id'];
    if (id is! num) return;
    busy = true;
    notifyListeners();
    try {
      await _channel.invokeMethod<bool>('show', {'displayId': id.toInt()});
      activeDisplay = display;
      message = 'Native customer display activated.';
    } on PlatformException catch (error) {
      message = error.message ?? 'Native display activation failed.';
      activeDisplay = null;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> update(Map<String, dynamic> payload) async {
    if (!isActive) return;
    try {
      await _channel.invokeMethod<bool>('update', {'payload': payload});
    } catch (_) {
      // The external display may disconnect. The next explicit discovery can recover it.
    }
  }

  Future<void> hide() async {
    try {
      await _channel.invokeMethod<bool>('hide');
    } catch (_) {}
    activeDisplay = null;
    message = 'Native customer display disconnected.';
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(() async {
      try {
        await _channel.invokeMethod<bool>('hide');
      } catch (_) {}
    }());
    super.dispose();
  }
}

class StorageSettings {
  String provider;
  bool enabled;
  String endpoint;
  String bucket;
  String accessKey;
  String secretKey;
  DateTime? lastSync;
  int localTransactionCount;
  double subscriptionPricePerMb;
  StorageSettings({
    this.provider = 'LOCAL',
    this.enabled = true,
    this.endpoint = '',
    this.bucket = '',
    this.accessKey = '',
    this.secretKey = '',
    this.lastSync,
    this.localTransactionCount = 0,
    this.subscriptionPricePerMb = 10.0,
  });
}

class SpecialDiscount {
  final String id;
  String fullName;
  String address;
  DateTime? dateOfBirth;
  String type;
  double percentage;
  bool active;
  SpecialDiscount({
    required this.id,
    required this.fullName,
    this.address = '',
    this.dateOfBirth,
    required this.type,
    required this.percentage,
    this.active = true,
  });
}

class RefundRecord {
  final String receiptId;
  final DateTime refundedAt;
  final String cashierName;
  final double total;
  final String note;
  final List<SaleLineRecord> lines;
  final double loyaltyRestoredCash;
  final double loyaltyPointsReversed;
  final double customerCreditRestored;
  final double cashRefundAmount;
  final String refundedBy;
  final String authorizationMethod;
  RefundRecord({
    required this.receiptId,
    required this.refundedAt,
    required this.cashierName,
    required this.total,
    required this.note,
    required this.lines,
    this.loyaltyRestoredCash = 0,
    this.loyaltyPointsReversed = 0,
    this.customerCreditRestored = 0,
    this.cashRefundAmount = 0,
    this.refundedBy = '',
    this.authorizationMethod = '',
  });
  Map<String, dynamic> toJson() => {
    'receiptId': receiptId,
    'refundedAt': refundedAt.toIso8601String(),
    'cashierName': cashierName,
    'total': total,
    'note': note,
    'lines': lines.map((line) => line.toJson()).toList(),
    'loyaltyRestoredCash': loyaltyRestoredCash,
    'loyaltyPointsReversed': loyaltyPointsReversed,
    'customerCreditRestored': customerCreditRestored,
    'cashRefundAmount': cashRefundAmount,
    'refundedBy': refundedBy,
    'authorizationMethod': authorizationMethod,
  };
}

class RefundAuthorization {
  final String approverId;
  final String approverName;
  final String approverRole;
  final String method;

  const RefundAuthorization({
    required this.approverId,
    required this.approverName,
    required this.approverRole,
    required this.method,
  });
}

class Customer {
  final String id;
  String name;
  String address;
  DateTime? dateOfBirth;
  String loyaltyCode;
  double loyaltyPoints;
  double customerCredit;
  String? specialDiscountId;
  String oscaNumber;
  String rfidCardNumber;
  String email;
  String password;
  String? loyaltyCategoryId;
  bool seniorCitizen;
  bool pwd;

  Customer({
    required this.id,
    required this.name,
    this.address = '',
    this.dateOfBirth,
    this.loyaltyCode = '',
    this.loyaltyPoints = 0.0,
    this.customerCredit = 0.0,
    this.specialDiscountId,
    this.oscaNumber = '',
    this.rfidCardNumber = '',
    this.email = '',
    this.password = '',
    this.loyaltyCategoryId,
    this.seniorCitizen = false,
    this.pwd = false,
  });

  String get qrPayload => 'RETAILPOS|$loyaltyCode|$id';
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'address': address,
    'dateOfBirth': dateOfBirth?.toIso8601String(),
    'loyaltyCode': loyaltyCode,
    'loyaltyPoints': loyaltyPoints,
    'customerCredit': customerCredit,
    'specialDiscountId': specialDiscountId,
    'oscaNumber': oscaNumber,
    'rfidCardNumber': rfidCardNumber,
    'email': email,
    'password': password,
    'loyaltyCategoryId': loyaltyCategoryId,
    'seniorCitizen': seniorCitizen,
    'pwd': pwd,
  };

  Map<String, dynamic> toCloudJson() => toJson()..remove('password');

  factory Customer.fromJson(Map<String, dynamic> json) => Customer(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    address: '${json['address'] ?? ''}',
    dateOfBirth: json['dateOfBirth'] == null
        ? null
        : DateTime.tryParse('${json['dateOfBirth']}'),
    loyaltyCode: '${json['loyaltyCode'] ?? ''}',
    loyaltyPoints: (json['loyaltyPoints'] as num?)?.toDouble() ?? 0,
    customerCredit: (json['customerCredit'] as num?)?.toDouble() ?? 0,
    specialDiscountId: json['specialDiscountId']?.toString(),
    oscaNumber: '${json['oscaNumber'] ?? ''}',
    rfidCardNumber: '${json['rfidCardNumber'] ?? ''}',
    email: '${json['email'] ?? ''}',
    password: '${json['password'] ?? ''}',
    loyaltyCategoryId: json['loyaltyCategoryId']?.toString(),
    seniorCitizen: json['seniorCitizen'] as bool? ?? false,
    pwd: json['pwd'] as bool? ?? false,
  );
}

class LoyaltyCategory {
  final String id;
  String name;
  double minimumPoints;
  double maximumPoints;
  double maxRedeemableCash;
  LoyaltyCategory({
    required this.id,
    required this.name,
    required this.minimumPoints,
    required this.maximumPoints,
    required this.maxRedeemableCash,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'minimumPoints': minimumPoints,
    'maximumPoints': maximumPoints,
    'maxRedeemableCash': maxRedeemableCash,
  };

  factory LoyaltyCategory.fromJson(Map<String, dynamic> json) =>
      LoyaltyCategory(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        minimumPoints: (json['minimumPoints'] as num?)?.toDouble() ?? 0,
        maximumPoints: (json['maximumPoints'] as num?)?.toDouble() ?? 0,
        maxRedeemableCash: (json['maxRedeemableCash'] as num?)?.toDouble() ?? 0,
      );
}

class Employee {
  final String id;
  String fullName;
  String address;
  DateTime? dateOfBirth;
  DateTime? startDate;
  String assignedStoreId;
  String phone;
  String role;
  String username;
  String password;
  String? assignedPosId;
  String rfidCardNumber;
  String email;
  double monthlyBasicSalary;
  Employee({
    required this.id,
    required this.fullName,
    this.address = '',
    this.dateOfBirth,
    this.startDate,
    required this.assignedStoreId,
    this.phone = '',
    this.role = 'Cashier',
    this.username = '',
    this.password = '',
    this.assignedPosId,
    this.rfidCardNumber = '',
    this.email = '',
    this.monthlyBasicSalary = 0,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'address': address,
    'dateOfBirth': dateOfBirth?.toIso8601String(),
    'startDate': startDate?.toIso8601String(),
    'assignedStoreId': assignedStoreId,
    'phone': phone,
    'role': role,
    'username': username,
    'password': password,
    'assignedPosId': assignedPosId,
    'rfidCardNumber': rfidCardNumber,
    'email': email,
    'monthlyBasicSalary': monthlyBasicSalary,
  };

  factory Employee.fromJson(Map<String, dynamic> json) => Employee(
    id: '${json['id'] ?? ''}',
    fullName: '${json['fullName'] ?? ''}',
    address: '${json['address'] ?? ''}',
    dateOfBirth: json['dateOfBirth'] == null
        ? null
        : DateTime.tryParse('${json['dateOfBirth']}'),
    startDate: json['startDate'] == null
        ? null
        : DateTime.tryParse('${json['startDate']}'),
    assignedStoreId: '${json['assignedStoreId'] ?? json['storeId'] ?? ''}',
    phone: '${json['phone'] ?? ''}',
    role: '${json['role'] ?? 'Cashier'}',
    username: '${json['username'] ?? ''}',
    password: '${json['password'] ?? ''}',
    assignedPosId: json['assignedPosId']?.toString(),
    rfidCardNumber: '${json['rfidCardNumber'] ?? ''}',
    email: '${json['email'] ?? ''}',
    monthlyBasicSalary: (json['monthlyBasicSalary'] as num?)?.toDouble() ?? 0,
  );
}

class SaleRecord {
  final String id;
  final DateTime createdAt;
  final String storeId;
  final String cashierName;
  final double total;
  final double subtotal;
  final double discount;
  final String paymentType;
  final String posId;
  final List<SaleLineRecord> lines;
  final double loyaltyRedeemedCash;
  final double loyaltyPointsEarned;
  final double customerCreditUsed;
  final double taxTotal;
  final String? customerId;
  final String orderType;
  SaleRecord({
    required this.id,
    required this.createdAt,
    required this.storeId,
    required this.cashierName,
    required this.total,
    this.subtotal = 0,
    this.discount = 0,
    required this.paymentType,
    this.posId = 'POS-1',
    this.lines = const [],
    this.loyaltyRedeemedCash = 0,
    this.loyaltyPointsEarned = 0,
    this.customerCreditUsed = 0,
    this.taxTotal = 0,
    this.customerId,
    this.orderType = '',
  });
  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'storeId': storeId,
    'cashierName': cashierName,
    'total': total,
    'subtotal': subtotal,
    'discount': discount,
    'paymentType': paymentType,
    'posId': posId,
    'lines': lines.map((line) => line.toJson()).toList(),
    'loyaltyRedeemedCash': loyaltyRedeemedCash,
    'loyaltyPointsEarned': loyaltyPointsEarned,
    'customerCreditUsed': customerCreditUsed,
    'taxTotal': taxTotal,
    'customerId': customerId,
    'orderType': orderType,
  };

  factory SaleRecord.fromJson(Map<String, dynamic> json) => SaleRecord(
    id: '${json['id'] ?? ''}',
    createdAt:
        DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
    storeId: '${json['storeId'] ?? ''}',
    cashierName: '${json['cashierName'] ?? ''}',
    total: (json['total'] as num?)?.toDouble() ?? 0,
    subtotal: (json['subtotal'] as num?)?.toDouble() ?? 0,
    discount: (json['discount'] as num?)?.toDouble() ?? 0,
    paymentType: '${json['paymentType'] ?? ''}',
    posId: '${json['posId'] ?? 'POS-1'}',
    lines: (json['lines'] as List? ?? const [])
        .whereType<Map>()
        .map((line) => SaleLineRecord.fromJson(Map<String, dynamic>.from(line)))
        .toList(),
    loyaltyRedeemedCash: (json['loyaltyRedeemedCash'] as num?)?.toDouble() ?? 0,
    loyaltyPointsEarned: (json['loyaltyPointsEarned'] as num?)?.toDouble() ?? 0,
    customerCreditUsed: (json['customerCreditUsed'] as num?)?.toDouble() ?? 0,
    taxTotal: (json['taxTotal'] as num?)?.toDouble() ?? 0,
    customerId: json['customerId']?.toString(),
    orderType: '${json['orderType'] ?? ''}',
  );
}

List<AccountingJournalLine> buildSaleAccountingLines({
  required SaleRecord sale,
  required AccountingAccount settlementAccount,
}) {
  if (!sale.total.isFinite ||
      !sale.taxTotal.isFinite ||
      sale.total <= 0 ||
      sale.taxTotal < -.01 ||
      sale.taxTotal > sale.total + .01) {
    return const [];
  }
  final tax = sale.taxTotal.clamp(0, sale.total).toDouble();
  final revenue = sale.total - tax;
  return [
    AccountingJournalLine(
      accountCode: settlementAccount.code,
      accountName: settlementAccount.name,
      debit: sale.total,
    ),
    if (revenue > 0)
      AccountingJournalLine(
        accountCode: '4000',
        accountName: 'Sales Revenue',
        credit: revenue,
      ),
    if (tax > 0)
      AccountingJournalLine(
        accountCode: '2100',
        accountName: 'Taxes Payable',
        credit: tax,
      ),
  ];
}

class PaymentRequest {
  final String id;
  final String storeId;
  final double amount;
  final String description;
  String status;
  final DateTime createdAt;
  final String? requestedStoreName;
  final String? requestedStoreAddress;
  final String? requestedStorePhone;
  final int requestedPosCount;
  final String requestType;
  final String? targetStoreId;
  final String requestedPosName;
  final String paymentMethod;
  final String paymentReference;
  final double requestedStorageMb;
  final String proofImagePath;
  final String paymentBankName;
  final DateTime? paymentAt;
  PaymentRequest({
    required this.id,
    required this.storeId,
    required this.amount,
    required this.description,
    this.status = 'PENDING',
    this.requestedStoreName,
    this.requestedStoreAddress,
    this.requestedStorePhone,
    this.requestedPosCount = 1,
    this.requestType = 'BRANCH',
    this.targetStoreId,
    this.requestedPosName = '',
    this.paymentMethod = 'MANUAL',
    this.paymentReference = '',
    this.requestedStorageMb = 0.0,
    this.proofImagePath = '',
    this.paymentBankName = '',
    this.paymentAt,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'amount': amount,
    'description': description,
    'status': status,
    'requestedStoreName': requestedStoreName,
    'requestedStoreAddress': requestedStoreAddress,
    'requestedStorePhone': requestedStorePhone,
    'requestedPosCount': requestedPosCount,
    'requestType': requestType,
    'targetStoreId': targetStoreId,
    'requestedPosName': requestedPosName,
    'paymentMethod': paymentMethod,
    'paymentReference': paymentReference,
    'requestedStorageMb': requestedStorageMb,
    'proofImagePath': proofImagePath,
    'paymentBankName': paymentBankName,
    'paymentAt': paymentAt?.toIso8601String(),
    'createdAt': createdAt.toIso8601String(),
  };

  factory PaymentRequest.fromJson(Map<String, dynamic> json) => PaymentRequest(
    id: json['id']?.toString() ?? '',
    storeId: json['storeId']?.toString() ?? '',
    amount: (json['amount'] as num?)?.toDouble() ?? 0,
    description: json['description']?.toString() ?? '',
    status: json['status']?.toString() ?? 'PENDING',
    requestedStoreName: json['requestedStoreName']?.toString(),
    requestedStoreAddress: json['requestedStoreAddress']?.toString(),
    requestedStorePhone: json['requestedStorePhone']?.toString(),
    requestedPosCount: (json['requestedPosCount'] as num?)?.toInt() ?? 1,
    requestType: json['requestType']?.toString() ?? 'BRANCH',
    targetStoreId: json['targetStoreId']?.toString(),
    requestedPosName: json['requestedPosName']?.toString() ?? '',
    paymentMethod: json['paymentMethod']?.toString() ?? 'MANUAL',
    paymentReference: json['paymentReference']?.toString() ?? '',
    requestedStorageMb: (json['requestedStorageMb'] as num?)?.toDouble() ?? 0,
    proofImagePath: json['proofImagePath']?.toString() ?? '',
    paymentBankName: json['paymentBankName']?.toString() ?? '',
    paymentAt: DateTime.tryParse(json['paymentAt']?.toString() ?? ''),
    createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
  );
}

class Shift {
  final String id;
  String cashierName;
  String employeeId;
  String storeName;
  String posName;
  DateTime startTime;
  DateTime? endTime;
  double startingCash;
  double payIn;
  double payOut;
  double cashSales;
  double mayaSales;
  double cardSales;
  double digitalSales;
  double loyaltyRedeemedCash;
  double customerCreditSales;
  double taxTotal;
  double seniorDiscountTotal;
  double pwdDiscountTotal;
  double refundTotal;
  double cashRefundTotal;
  List<CashMovement> cashMovements;
  Map<double, int> closingCashBreakdown;
  double actualDrawerCash;
  double cashVariance;
  bool isOpen;

  Shift({
    required this.id,
    required this.cashierName,
    this.employeeId = '',
    this.storeName = '',
    this.posName = 'POS-1',
    required this.startTime,
    this.endTime,
    required this.startingCash,
    this.payIn = 0.0,
    this.payOut = 0.0,
    this.cashSales = 0.0,
    this.mayaSales = 0.0,
    this.cardSales = 0.0,
    this.digitalSales = 0.0,
    this.loyaltyRedeemedCash = 0.0,
    this.customerCreditSales = 0.0,
    this.taxTotal = 0.0,
    this.seniorDiscountTotal = 0.0,
    this.pwdDiscountTotal = 0.0,
    this.refundTotal = 0.0,
    this.cashRefundTotal = 0.0,
    this.cashMovements = const [],
    Map<double, int>? closingCashBreakdown,
    this.actualDrawerCash = 0.0,
    this.cashVariance = 0.0,
    this.isOpen = true,
  }) : closingCashBreakdown = Map<double, int>.from(
         closingCashBreakdown ?? const {},
       );
}

class CashMovement {
  final double amount;
  final String note;
  final DateTime createdAt;
  final bool isPayIn;
  const CashMovement({
    required this.amount,
    required this.note,
    required this.createdAt,
    required this.isPayIn,
  });
}

class PrinterTemplate {
  String name;
  String header;
  String footer;
  String logoData;
  PrinterTemplate({
    this.name = 'Default 58mm',
    this.header = 'RETAIL POS',
    this.footer = 'Thank you!',
    this.logoData = '',
  });
}

class PaymentGatewaySettings {
  String mayaMerchantId;
  String mayaApiKey;
  String mayaSecretKey;
  String gcashMerchantId;
  String gcashApiKey;
  String gcashSecretKey;
  String selectedGateway;
  String environment;
  String mayaSuccessUrl;
  String mayaFailureUrl;
  String mayaCancelUrl;
  bool payToCashierEnabled;
  bool codEnabled;
  bool digitalPaymentsEnabled;
  PaymentGatewaySettings({
    this.mayaMerchantId = '',
    this.mayaApiKey = '',
    this.mayaSecretKey = '',
    this.gcashMerchantId = '',
    this.gcashApiKey = '',
    this.gcashSecretKey = '',
    this.selectedGateway = 'MAYA',
    this.environment = 'SANDBOX',
    this.mayaSuccessUrl = '',
    this.mayaFailureUrl = '',
    this.mayaCancelUrl = '',
    this.payToCashierEnabled = true,
    this.codEnabled = false,
    this.digitalPaymentsEnabled = true,
  });
  bool get configured => selectedGateway == 'MAYA'
      ? mayaApiKey.isNotEmpty
      : gcashMerchantId.isNotEmpty &&
            gcashApiKey.isNotEmpty &&
            gcashSecretKey.isNotEmpty;
}

class MayaCheckoutResult {
  final String checkoutId;
  final String redirectUrl;
  const MayaCheckoutResult({
    required this.checkoutId,
    required this.redirectUrl,
  });
}

class MayaCheckoutService {
  static String _apiBase(String environment) => environment == 'LIVE'
      ? 'https://pg.maya.ph'
      : 'https://pg-sandbox.paymaya.com';

  static String _authorization(String publicKey) =>
      'Basic ${base64Encode(utf8.encode('$publicKey:'))}';

  static Future<MayaCheckoutResult> createCheckout({
    required PaymentGatewaySettings settings,
    required double amount,
    required String requestReferenceNumber,
    required List<CartItem> items,
  }) async {
    if (settings.mayaApiKey.trim().isEmpty) {
      throw const FormatException('Maya Public API Key is required.');
    }
    final reference = requestReferenceNumber.length > 36
        ? requestReferenceNumber.substring(0, 36)
        : requestReferenceNumber;
    final body = <String, dynamic>{
      'totalAmount': {'currency': 'PHP', 'value': amount.toStringAsFixed(2)},
      'requestReferenceNumber': reference,
      'items': items
          .map(
            (item) => {
              'name': item.product.name,
              'code': item.product.sku.isEmpty
                  ? item.product.id
                  : item.product.sku,
              'description': item.product.variation.isEmpty
                  ? item.product.name
                  : item.product.variation,
              'quantity': item.quantity.toString(),
              'amount': {'value': item.product.price.toStringAsFixed(2)},
              'totalAmount': {'value': item.baseTotal.toStringAsFixed(2)},
            },
          )
          .toList(),
    };
    final redirectUrl = <String, String>{};
    if (settings.mayaSuccessUrl.trim().isNotEmpty) {
      redirectUrl['success'] = settings.mayaSuccessUrl.trim();
    }
    if (settings.mayaFailureUrl.trim().isNotEmpty) {
      redirectUrl['failure'] = settings.mayaFailureUrl.trim();
    }
    if (settings.mayaCancelUrl.trim().isNotEmpty) {
      redirectUrl['cancel'] = settings.mayaCancelUrl.trim();
    }
    if (redirectUrl.isNotEmpty) body['redirectUrl'] = redirectUrl;

    final client = HttpClient();
    try {
      final request = await client.postUrl(
        Uri.parse('${_apiBase(settings.environment)}/checkout/v1/checkouts'),
      );
      request.headers
        ..contentType = ContentType.json
        ..set('Accept', 'application/json')
        ..set('Authorization', _authorization(settings.mayaApiKey.trim()));
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close();
      final responseBody = await utf8.decoder.bind(response).join();
      final decoded = responseBody.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(responseBody) as Map<String, dynamic>;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Maya checkout failed (${response.statusCode}): ${decoded['message'] ?? responseBody}',
        );
      }
      final checkoutId = decoded['checkoutId']?.toString() ?? '';
      final redirect = decoded['redirectUrl']?.toString() ?? '';
      if (checkoutId.isEmpty || redirect.isEmpty) {
        throw const FormatException(
          'Maya returned an incomplete checkout response.',
        );
      }
      return MayaCheckoutResult(checkoutId: checkoutId, redirectUrl: redirect);
    } finally {
      client.close(force: true);
    }
  }

  static Future<String> getPaymentStatus({
    required PaymentGatewaySettings settings,
    required String paymentId,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse(
          '${_apiBase(settings.environment)}/payments/v1/payments/$paymentId/status',
        ),
      );
      request.headers
        ..set('Accept', 'application/json')
        ..set('Authorization', _authorization(settings.mayaApiKey.trim()));
      final response = await request.close();
      final responseBody = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Maya status lookup failed (${response.statusCode}): $responseBody',
        );
      }
      if (responseBody.trim().isEmpty) return 'UNKNOWN';
      final decoded = jsonDecode(responseBody);
      if (decoded is Map<String, dynamic>) {
        return (decoded['status'] ?? decoded['paymentStatus'] ?? 'UNKNOWN')
            .toString();
      }
      return decoded.toString();
    } finally {
      client.close(force: true);
    }
  }
}

enum PosAccountRole { admin, storeOwner }

class PosSessionUser {
  const PosSessionUser({
    required this.email,
    required this.displayName,
    required this.role,
    required this.assignedStoreId,
    this.accountId = 'owner-1',
    this.roleName,
  });

  final String email;
  final String accountId;
  final String displayName;
  final PosAccountRole role;
  final String assignedStoreId;
  final String? roleName;

  bool get isAdmin =>
      role == PosAccountRole.admin ||
      roleName == 'Admin' ||
      roleName == 'Superadmin';
  String get effectiveRoleName =>
      roleName ?? (isAdmin ? 'Superadmin' : 'Store Owner');
  String get roleLabel => effectiveRoleName;
}

class PosDemoAccounts {
  static const adminEmail = 'admin@retailpos.demo';
  static const adminPassword = 'Admin123!';
  static const ownerEmail = 'owner@retailpos.demo';
  static const ownerPassword = 'Owner123!';
}

// -----------------------------------------------------------------------------
// STATE MANAGEMENT
// -----------------------------------------------------------------------------
class AppState extends ChangeNotifier implements WidgetsBindingObserver {
  PosSessionUser? currentUser;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _notificationSubscription;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _moduleConfigSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _storeSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _storesSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _ownerSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _paymentRequestSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _employeeSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _terminalSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _roleSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _supplierSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _purchaseOrderSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _accountingJournalSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _supplierInvoiceSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _giftChequeSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _giftChequeRedemptionSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _warehouseSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _warehouseMovementSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _stockTransferSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _stockAdjustmentSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _stockReconciliationSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _productSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _loyaltyCustomerSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _loyaltyCategorySyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _customerDisplaySettingsSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _kioskOrderSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _biometricDeviceSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _biometricEmployeeLinkSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _attendanceLogSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _payrollAllowanceSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _payrollDeductionSyncSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _payrollRecordSyncSubscription;
  Timer? _firestoreSyncDebounce;
  bool _applyingRemoteSync = false;
  Future<void> _accountingPersistenceQueue = Future<void>.value();
  final Set<String> _receivedNotificationIds = <String>{};
  final List<String> realtimeNotifications = <String>[];
  final PrinterService printer = PrinterService();
  final LabelPrintSettings labelPrintSettings = LabelPrintSettings();
  String scaleBaseUrl = 'http://192.168.4.1';
  Esp32ScaleClient? _scaleClient;
  final BluetoothScaleService bluetoothScale = BluetoothScaleService();
  final BluetoothCustomerDisplayService customerDisplay =
      BluetoothCustomerDisplayService();
  final NativeCustomerDisplayService nativeCustomerDisplay =
      NativeCustomerDisplayService();
  String scaleConnectionMode = 'WIFI';
  ScaleReading? latestScaleReading;
  bool scaleBusy = false;
  String? scaleMessage;
  final Set<String> scaleAssignedTerminalIds = <String>{};

  Esp32ScaleClient get scaleClient =>
      _scaleClient ??= Esp32ScaleClient(baseUrl: scaleBaseUrl);

  void setScaleConnectionMode(String mode) {
    scaleConnectionMode = mode == 'BLUETOOTH' ? 'BLUETOOTH' : 'WIFI';
    notifyListeners();
  }

  void setScaleBaseUrl(String value) {
    scaleBaseUrl = value.trim().replaceFirst(RegExp(r'/$'), '');
    _scaleClient?.dispose();
    _scaleClient = null;
    notifyListeners();
  }

  Future<void> readScale() async {
    if (scaleBusy || (scaleConnectionMode == 'WIFI' && scaleBaseUrl.isEmpty))
      return;
    scaleBusy = true;
    scaleMessage = null;
    notifyListeners();
    try {
      ScaleReading? reading;
      if (scaleConnectionMode == 'BLUETOOTH') {
        await bluetoothScale.send({'cmd': 'read'});
        await Future<void>.delayed(const Duration(milliseconds: 120));
        reading = bluetoothScale.latestReading;
      } else {
        reading = await scaleClient.read();
      }
      if (reading == null)
        throw StateError('No reading received from Bluetooth scale.');
      latestScaleReading = reading;
      scaleMessage = reading.stable
          ? 'Stable reading received.'
          : 'Reading is moving; wait for stable weight.';
    } catch (error) {
      scaleMessage = 'Scale connection failed: $error';
    } finally {
      scaleBusy = false;
      notifyListeners();
    }
  }

  Future<void> tareScale() async => _scaleAction(
    'Tare',
    () => scaleConnectionMode == 'BLUETOOTH'
        ? bluetoothScale.tare()
        : scaleClient.tare(),
  );
  Future<void> zeroScale() async => _scaleAction(
    'Zero',
    () => scaleConnectionMode == 'BLUETOOTH'
        ? bluetoothScale.zero()
        : scaleClient.zero(),
  );

  Future<void> calibrateScale(double grams) async => _scaleAction(
    'Calibration',
    () => scaleConnectionMode == 'BLUETOOTH'
        ? bluetoothScale.calibrate(grams)
        : scaleClient.calibrate(grams),
  );

  Future<void> _scaleAction(String name, Future<void> Function() action) async {
    try {
      await action();
      scaleMessage = '$name command sent.';
    } catch (error) {
      scaleMessage = '$name failed: $error';
    }
    notifyListeners();
  }

  // Configs
  List<Store> stores = [];
  Map<String, int> posCounts = {'s1': 1, 's2': 1};
  List<PosTerminal> terminals = [];
  List<StoreOwnerAccount> ownerAccounts = [];
  List<AdminAccount> adminAccounts = [];
  final AdminAppSettings adminSettings = AdminAppSettings();
  final Set<String> refundedReceiptIds = <String>{};
  final List<String> adminNotifications = <String>[];
  final PrinterTemplate printerTemplate = PrinterTemplate();
  final RouterOsSettings routerOsSettings = RouterOsSettings();
  String? routerOsMessage;
  HotspotVoucher? lastHotspotVoucher;
  Timer? posLockTimer;
  DateTime lastPosActivity = DateTime.now();
  bool posLocked = false;
  String customerDisplayPaymentStatus = 'Ready for your next purchase';
  double posAddonPrice = 499.0;
  double storeAddonPrice = 999.0;
  String currentPosId = 'POS-1';
  bool kioskMode = false;
  String barcodeScannerType = 'BUILT_IN_CAMERA';
  String cashDrawerType = 'BLUETOOTH_ESC_POS';
  bool cashDrawerEnabled = true;
  bool secondaryMonitorBluetoothEnabled = true;
  bool secondaryMonitorUsbHdmiEnabled = true;
  String secondaryMonitorOrientation = 'LANDSCAPE';
  double secondaryMonitorScale = 0.5;
  String customerDisplayAdImageData = '';
  List<String> customerDisplayAdImagesData = <String>[];
  final PaymentGatewaySettings paymentGateway = PaymentGatewaySettings();
  bool cashPaymentEnabled = true;
  bool mayaPaymentEnabled = true;
  bool giftChequePaymentEnabled = true;
  bool customerCreditsPaymentEnabled = true;
  final StorageSettings storageSettings = StorageSettings();
  final List<RefundRecord> refundRecords = [];
  List<SpecialDiscount> specialDiscounts = [
    SpecialDiscount(
      id: 'senior-default',
      fullName: 'Default Senior Citizen',
      type: 'Senior Citizen',
      percentage: 20,
    ),
    SpecialDiscount(
      id: 'pwd-default',
      fullName: 'Default PWD',
      type: 'PWD',
      percentage: 20,
    ),
  ];
  Store? currentStore;
  List<Role> roles = [];
  List<Role> adminRoles = [];
  final Map<String, List<String>> ownerNotifications = {};

  // Catalog
  List<Category> categories = [];
  List<Discount> discounts = [];
  List<Tax> taxes = [];
  List<Product> products = [];
  List<StockTransfer> stockTransfers = [];
  List<Warehouse> warehouses = [];
  List<WarehouseMovement> warehouseMovements = [];
  List<StockAdjustmentReason> stockAdjustmentReasons = [];
  List<StockAdjustment> stockAdjustments = [];
  List<StockReconciliation> stockReconciliations = [];
  List<Supplier> suppliers = [];
  List<PurchaseOrder> purchaseOrders = [];
  List<SupplierInvoice> supplierInvoices = [];
  final List<AccountingJournalEntry> accountingJournalEntries = [];
  List<GiftCheque> giftCheques = [];
  List<GiftChequeRedemption> giftChequeRedemptions = [];

  // Register & Cart
  List<CartItem> cart = [];
  List<ParkedCart> parkedCarts = [];
  final List<KioskOrder> kioskOrders = [];
  String? activeKioskOrderId;
  String currentOrderType = '';
  Customer? selectedCustomer;
  List<Customer> customers = [
    Customer(
      id: 'c1',
      name: 'John Doe',
      address: 'Quezon City',
      loyaltyCode: 'LP-JOHN-001',
      loyaltyPoints: 250.0,
    ),
    Customer(
      id: 'c2',
      name: 'Maria Santos',
      address: 'Makati City',
      loyaltyCode: 'LP-MARIA-002',
      loyaltyPoints: 50.0,
    ),
  ];
  List<LoyaltyCategory> loyaltyCategories = [
    LoyaltyCategory(
      id: 'lc1',
      name: 'Silver',
      minimumPoints: 0,
      maximumPoints: 499,
      maxRedeemableCash: 100,
    ),
    LoyaltyCategory(
      id: 'lc2',
      name: 'Gold',
      minimumPoints: 500,
      maximumPoints: 4999,
      maxRedeemableCash: 500,
    ),
  ];
  List<Employee> employees = [];
  List<BiometricDevice> biometricDevices = [];
  List<BiometricEmployeeLink> biometricEmployeeLinks = [];
  List<AttendanceLog> attendanceLogs = [];
  List<PayrollAllowance> payrollAllowances = [];
  List<PayrollDeduction> payrollDeductions = [];
  List<PayrollRecord> payrollRecords = [];
  List<SaleRecord> sales = [];
  List<PaymentRequest> paymentRequests = [];
  SaleReceipt? lastReceipt;
  double lastChangeDue = 0;
  bool storageInsufficient = false;

  void saveBiometricDevice(BiometricDevice device) {
    if (currentStore?.id != device.storeId || !hasPermission('HR')) return;
    final index = biometricDevices.indexWhere((item) => item.id == device.id);
    if (index < 0) {
      biometricDevices.add(device);
    } else {
      biometricDevices[index] = device;
    }
    _syncPurchasing(
      'biometric_devices',
      device.id,
      device.toJson(),
      'BIOMETRIC_DEVICE_UPDATED',
    );
    notifyListeners();
  }

  void saveBiometricEmployeeLink(BiometricEmployeeLink link) {
    if (currentStore?.id != link.storeId || !hasPermission('HR')) return;
    final index = biometricEmployeeLinks.indexWhere(
      (item) => item.id == link.id,
    );
    if (index < 0) {
      biometricEmployeeLinks.add(link);
    } else {
      biometricEmployeeLinks[index] = link;
    }
    _syncPurchasing(
      'biometric_employee_links',
      link.id,
      link.toJson(),
      'BIOMETRIC_EMPLOYEE_LINK_UPDATED',
    );
    notifyListeners();
  }

  void importAttendancePayload(BiometricDevice device, String payload) {
    if (currentStore?.id != device.storeId || !hasPermission('HR')) return;
    final links = <String, BiometricEmployeeLink>{
      for (final link in biometricEmployeeLinks)
        '${link.deviceId}|${link.deviceUserId}': link,
    };
    for (final log in ZkAttendanceParser.parse(
      payload: payload,
      device: device,
      linksByDeviceUser: links,
    )) {
      if (attendanceLogs.any(
        (item) => item.deduplicationKey == log.deduplicationKey,
      ))
        continue;
      attendanceLogs.add(log);
      _syncPurchasing(
        'attendance_events',
        log.id,
        log.toJson(),
        'ATTENDANCE_EVENT_IMPORTED',
      );
    }
    device.lastSyncAt = DateTime.now();
    saveBiometricDevice(device);
    notifyListeners();
  }

  void savePayrollAllowance(PayrollAllowance item) {
    if (currentStore?.id != item.storeId || !hasPermission('HR')) return;
    final index = payrollAllowances.indexWhere((value) => value.id == item.id);
    if (index < 0)
      payrollAllowances.add(item);
    else
      payrollAllowances[index] = item;
    _syncPurchasing(
      'payroll_allowances',
      item.id,
      item.toJson(),
      'PAYROLL_ALLOWANCE_UPDATED',
    );
    notifyListeners();
  }

  void savePayrollDeduction(PayrollDeduction item) {
    if (currentStore?.id != item.storeId || !hasPermission('HR')) return;
    final index = payrollDeductions.indexWhere((value) => value.id == item.id);
    if (index < 0)
      payrollDeductions.add(item);
    else
      payrollDeductions[index] = item;
    _syncPurchasing(
      'payroll_deductions',
      item.id,
      item.toJson(),
      'PAYROLL_DEDUCTION_UPDATED',
    );
    notifyListeners();
  }

  void savePayrollRecord(PayrollRecord item) {
    if ((!isAdmin && currentStore?.id != item.storeId) || !hasPermission('HR'))
      return;
    final index = payrollRecords.indexWhere((value) => value.id == item.id);
    if (index < 0) {
      payrollRecords.add(item);
    } else {
      payrollRecords[index] = item;
    }
    _syncPurchasing(
      'payroll_items',
      item.id,
      item.toJson(),
      'PAYROLL_RECORD_UPDATED',
    );
    notifyListeners();
  }

  void approvePayroll(String id, bool approve) {
    if (!isAdmin) return;
    final item = payrollRecords.where((value) => value.id == id).firstOrNull;
    if (item == null || item.approvalStatus != 'PENDING') return;
    item.approvalStatus = approve ? 'APPROVED' : 'REJECTED';
    item.approvedAt = approve ? DateTime.now() : null;
    savePayrollRecord(item);
  }

  void setPayrollPaymentStatus(String id, bool paid) {
    if (!isAdmin) return;
    final item = payrollRecords.where((value) => value.id == id).firstOrNull;
    if (item == null || item.approvalStatus != 'APPROVED') return;
    item.paymentStatus = paid ? 'PAID' : 'UNPAID';
    item.paidAt = paid ? DateTime.now() : null;
    savePayrollRecord(item);
  }

  double employeeMonthlyBasicPay(String employeeId) {
    final employee = employees
        .where((item) => item.id == employeeId)
        .firstOrNull;
    return employee?.monthlyBasicSalary ?? 0;
  }

  AttendanceWorkComputation employeeAttendanceWork(
    String employeeId, {
    required DateTime periodStart,
    required DateTime periodEnd,
    double minimumHoursPerDay = 8,
  }) {
    final byDate = <String, List<AttendanceLog>>{};
    for (final log in attendanceLogs.where(
      (item) =>
          item.employeeId == employeeId &&
          !item.punchedAt.isBefore(periodStart) &&
          item.punchedAt.isBefore(periodEnd),
    )) {
      final date = DateTime(
        log.punchedAt.year,
        log.punchedAt.month,
        log.punchedAt.day,
      );
      byDate.putIfAbsent(date.toIso8601String(), () => []).add(log);
    }
    double worked = 0;
    double regular = 0;
    double undertime = 0;
    double overtime = 0;
    double restHours = 0;
    double restOvertime = 0;
    var days = 0;
    var restDays = 0;
    final minimum = minimumHoursPerDay.clamp(0, 24).toDouble();
    for (final logs in byDate.values) {
      logs.sort((a, b) => a.punchedAt.compareTo(b.punchedAt));
      var dayHours = 0.0;
      DateTime? inAt;
      for (final log in logs) {
        final type = log.punchType.toUpperCase();
        if (type == 'IN' || type == 'CHECK_IN') {
          inAt ??= log.punchedAt;
        } else if ((type == 'OUT' || type == 'CHECK_OUT') && inAt != null) {
          if (log.punchedAt.isAfter(inAt!)) {
            dayHours += log.punchedAt.difference(inAt!).inMinutes / 60;
          }
          inAt = null;
        }
      }
      // Some ZKTeco exports omit punch types; pair sequential timestamps.
      if (dayHours == 0 && logs.length >= 2) {
        for (var i = 0; i + 1 < logs.length; i += 2) {
          final hours =
              logs[i + 1].punchedAt.difference(logs[i].punchedAt).inMinutes /
              60;
          if (hours > 0) dayHours += hours;
        }
      }
      if (dayHours <= 0) continue;
      final date = DateTime.parse(
        byDate.keys.elementAt(byDate.values.toList().indexOf(logs)),
      );
      final isRestDay =
          date.weekday == DateTime.saturday || date.weekday == DateTime.sunday;
      worked += dayHours;
      days++;
      if (isRestDay) {
        restDays++;
        restHours += dayHours;
        restOvertime += (dayHours - minimum).clamp(0, double.infinity);
      } else {
        regular += dayHours.clamp(0, minimum);
        undertime += (minimum - dayHours).clamp(0, double.infinity);
        overtime += (dayHours - minimum).clamp(0, double.infinity);
      }
    }
    return AttendanceWorkComputation(
      workedHours: worked,
      regularHours: regular,
      undertimeHours: undertime,
      overtimeHours: overtime,
      restDayHours: restHours,
      restDayOvertimeHours: restOvertime,
      daysWorked: days,
      restDaysWorked: restDays,
    );
  }

  PayrollCalculation calculateEmployeePayroll(
    String employeeId,
    double basicPay,
  ) => PhilippinePayrollCalculator.calculate(
    basicPay: basicPay,
    allowances: payrollAllowances.where(
      (item) => item.employeeId == employeeId,
    ),
    deductions: payrollDeductions.where(
      (item) => item.employeeId == employeeId,
    ),
  );

  GiftCheque? findGiftCheque(String value) {
    final key = value.trim().toLowerCase();
    return giftCheques
        .where(
          (x) =>
              (x.storeId == '*' || x.storeId == currentStore?.id) &&
              (x.number.toLowerCase() == key || x.barcode.toLowerCase() == key),
        )
        .firstOrNull;
  }

  bool issueGiftCheque({
    required double value,
    String customerName = '',
    int validityMonths = 12,
    String? targetStoreId,
  }) {
    if (!hasPermission('GIFT_CHEQUES') ||
        !value.isFinite ||
        value <= 0 ||
        currentStore == null)
      return false;
    final scope = targetStoreId ?? currentStore!.id;
    if (scope != '*' && !ownerStores.any((store) => store.id == scope)) {
      return false;
    }
    final now = DateTime.now();
    final number = 'GC-${now.microsecondsSinceEpoch}';
    final cheque = GiftCheque(
      id: number,
      number: number,
      originalValue: value,
      remainingBalance: value,
      issuedAt: now,
      expiresAt: DateTime(now.year, now.month + validityMonths, now.day),
      issuedBy: currentUser?.displayName ?? 'Owner',
      storeId: scope,
      customerName: customerName.trim(),
      barcode: number,
    );
    giftCheques.add(cheque);
    notifyListeners();
    _syncGiftCheque(
      'gift_cheques',
      cheque.id,
      cheque.toJson(),
      'GIFT_CHEQUE_ISSUED',
    );
    return true;
  }

  bool redeemGiftCheque({
    required String number,
    required double amount,
    required String saleId,
  }) {
    final cheque = findGiftCheque(number);
    if (!hasPermission('GIFT_CHEQUES') ||
        cheque == null ||
        !amount.isFinite ||
        amount <= 0 ||
        !cheque.isUsable ||
        amount > cheque.remainingBalance + .01)
      return false;
    cheque.remainingBalance = (cheque.remainingBalance - amount).clamp(
      0,
      double.infinity,
    );
    if (cheque.remainingBalance <= .01) {
      cheque.remainingBalance = 0;
      cheque.status = 'REDEEMED';
    }
    final redemption = GiftChequeRedemption(
      id: 'gcr-${DateTime.now().microsecondsSinceEpoch}',
      chequeId: cheque.id,
      chequeNumber: cheque.number,
      saleId: saleId,
      amount: amount,
      storeId: currentStore?.id ?? cheque.storeId,
      cashierName: currentUser?.displayName ?? 'Cashier',
      createdAt: DateTime.now(),
    );
    giftChequeRedemptions.add(redemption);
    notifyListeners();
    _syncGiftCheque(
      'gift_cheques',
      cheque.id,
      cheque.toJson(),
      'GIFT_CHEQUE_REDEEMED',
    );
    _syncGiftCheque(
      'gift_cheque_transactions',
      redemption.id,
      redemption.toJson(),
      'GIFT_CHEQUE_REDEMPTION',
    );
    return true;
  }

  bool updateGiftCheque(GiftCheque updated) {
    if (!hasPermission('GIFT_CHEQUES')) return false;
    final existing = giftCheques.where((x) => x.id == updated.id).firstOrNull;
    if (existing == null ||
        (existing.storeId != '*' &&
            !ownerStores.any((store) => store.id == existing.storeId)) ||
        updated.customerName.trim().isEmpty ||
        updated.number.trim().isEmpty ||
        updated.barcode != updated.number ||
        giftCheques.any(
          (cheque) =>
              cheque.id != existing.id &&
              cheque.number.toLowerCase() == updated.number.toLowerCase(),
        ) ||
        updated.originalValue != existing.originalValue ||
        updated.remainingBalance != existing.remainingBalance ||
        updated.status != existing.status ||
        updated.issuedBy != existing.issuedBy ||
        updated.issuedAt != existing.issuedAt ||
        updated.storeId != existing.storeId ||
        (updated.number != existing.number &&
            giftChequeRedemptions.any((r) => r.chequeId == existing.id)) ||
        updated.expiresAt.isBefore(existing.issuedAt) ||
        (updated.expiresAt != existing.expiresAt &&
            updated.expiresAt.isBefore(DateTime.now())))
      return false;
    if (giftChequeRedemptions.any((r) => r.chequeId == existing.id) &&
        updated.expiresAt != existing.expiresAt)
      return false;
    existing.customerName = updated.customerName.trim();
    existing.number = updated.number.trim();
    existing.barcode = updated.number.trim();
    existing.expiresAt = updated.expiresAt;
    notifyListeners();
    _syncGiftCheque(
      'gift_cheques',
      existing.id,
      existing.toJson(),
      'GIFT_CHEQUE_UPDATED',
    );
    return true;
  }

  bool setGiftChequeStatus(String id, String status) {
    final cheque = giftCheques.where((x) => x.id == id).firstOrNull;
    if (!hasPermission('GIFT_CHEQUES') ||
        cheque == null ||
        !{'ACTIVE', 'VOID'}.contains(status))
      return false;
    if (status == 'ACTIVE' && cheque.remainingBalance <= 0) return false;
    cheque.status = status;
    notifyListeners();
    _syncGiftCheque(
      'gift_cheques',
      cheque.id,
      cheque.toJson(),
      'GIFT_CHEQUE_$status',
    );
    return true;
  }

  void _syncGiftCheque(
    String collection,
    String id,
    Map<String, dynamic> data,
    String type,
  ) {
    final scope = data['storeId']?.toString() ?? currentStore?.id ?? '';
    final targetStores = scope == '*'
        ? ownerStores
        : ownerStores.where((store) => store.id == scope);
    for (final store in targetStores) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: store.id,
          collection: collection,
          documentId: id,
          data: data,
        ),
      );
      unawaited(
        FirebaseService.writeSyncEvent(
          storeId: store.id,
          actorId: currentUser?.accountId ?? '',
          actorRole: currentRoleName,
          type: type,
          payload: data,
        ),
      );
    }
  }

  bool saveWarehouse({
    required String name,
    String location = '',
    String facilityType = 'WAREHOUSE',
  }) {
    if (!hasPermission('WAREHOUSE_MANAGEMENT') ||
        name.trim().isEmpty ||
        currentStore == null)
      return false;
    final isUniversal = facilityType == 'OFFICE';
    final storeId = isUniversal ? '*' : currentStore!.id;
    if (warehouses.any(
      (item) =>
          item.storeId == storeId &&
          item.name.trim().toLowerCase() == name.trim().toLowerCase(),
    ))
      return false;
    final warehouse = Warehouse(
      id: 'warehouse-${DateTime.now().microsecondsSinceEpoch}',
      storeId: storeId,
      name: name.trim(),
      location: location.trim(),
      facilityType: isUniversal ? 'OFFICE' : 'WAREHOUSE',
      isUniversal: isUniversal,
    );
    warehouses.add(warehouse);
    notifyListeners();
    _syncPurchasing(
      'warehouses',
      warehouse.id,
      warehouse.toJson(),
      'WAREHOUSE_CREATED',
    );
    return true;
  }

  bool updateWarehouse({
    required String warehouseId,
    required String name,
    required String location,
  }) {
    final warehouse = warehouses
        .where(
          (item) =>
              item.id == warehouseId &&
              (item.isUniversal || item.storeId == currentStore?.id),
        )
        .firstOrNull;
    if (!hasPermission('WAREHOUSE_MANAGEMENT') ||
        warehouse == null ||
        name.trim().isEmpty ||
        warehouses.any(
          (item) =>
              item.id != warehouseId &&
              item.storeId == warehouse.storeId &&
              item.name.trim().toLowerCase() == name.trim().toLowerCase(),
        )) {
      return false;
    }
    warehouse.name = name.trim();
    warehouse.location = location.trim();
    notifyListeners();
    _syncPurchasing(
      'warehouses',
      warehouse.id,
      warehouse.toJson(),
      'WAREHOUSE_UPDATED',
    );
    return true;
  }

  bool receiveWarehouseStock({
    required String warehouseId,
    required String productId,
    required int quantity,
    String note = '',
    String reference = '',
  }) {
    final warehouse = warehouses
        .where(
          (item) =>
              item.id == warehouseId &&
              (item.isUniversal || item.storeId == currentStore?.id) &&
              item.active,
        )
        .firstOrNull;
    if (!hasPermission('WAREHOUSE_MANAGEMENT') ||
        warehouse == null ||
        products.where((item) => item.id == productId).firstOrNull == null ||
        quantity <= 0)
      return false;
    warehouse.quantities[productId] =
        warehouse.quantityFor(productId) + quantity;
    final movement = WarehouseMovement(
      id: 'whm-${DateTime.now().microsecondsSinceEpoch}',
      storeId: warehouse.storeId,
      warehouseId: warehouse.id,
      type: 'RECEIVE',
      productId: productId,
      quantity: quantity,
      createdAt: DateTime.now(),
      actor: currentUser?.displayName ?? 'User',
      note: note,
      reference: reference,
    );
    warehouseMovements.add(movement);
    notifyListeners();
    _syncWarehouseRecord(
      'warehouses',
      warehouse.id,
      warehouse.toJson(),
      'WAREHOUSE_STOCK_RECEIVED',
    );
    _syncWarehouseRecord(
      'warehouse_movements',
      movement.id,
      movement.toJson(),
      'WAREHOUSE_STOCK_RECEIVED',
    );
    return true;
  }

  bool transferWarehouseItems({
    required String warehouseId,
    required String destinationStoreId,
    required Map<String, int> quantities,
    String note = '',
    String? assignedRole,
  }) {
    final source = currentStore;
    final warehouse = warehouses
        .where(
          (w) =>
              w.id == warehouseId &&
              (w.isUniversal || w.storeId == source?.id) &&
              w.active,
        )
        .firstOrNull;
    final destinationPool = warehouse?.isUniversal == true
        ? stores
        : ownerStores;
    final destination = destinationPool
        .where((store) => store.id == destinationStoreId)
        .firstOrNull;
    if (!hasPermission('WAREHOUSE_MANAGEMENT') ||
        source == null ||
        warehouse == null ||
        destination == null ||
        destination.id == source.id ||
        (!warehouse.isUniversal && destination.ownerId != source.ownerId) ||
        quantities.isEmpty ||
        quantities.values.any((q) => q <= 0))
      return false;
    final productsById = <String, Product>{};
    for (final entry in quantities.entries) {
      final product = products.where((p) => p.id == entry.key).firstOrNull;
      if (product == null || warehouse.quantityFor(entry.key) < entry.value)
        return false;
      productsById[entry.key] = product;
    }
    final now = DateTime.now();
    final transfer = StockTransfer(
      id: 'transfer-${now.microsecondsSinceEpoch}',
      fromStoreId: source.id,
      toStoreId: destination.id,
      fromWarehouseId: warehouse.id,
      direction: 'WAREHOUSE_TRANSFER',
      quantities: Map<String, int>.from(quantities),
      notes:
          '${note.trim()}${note.trim().isEmpty ? '' : ' • '}Role: ${(assignedRole?.trim().isNotEmpty ?? false) ? assignedRole!.trim() : _auditRole}',
      createdByName: _auditName,
      createdByRole: _auditRole,
      unitCosts: {
        for (final entry in productsById.entries)
          entry.key: entry.value.wholesalePrice,
      },
      retailPrices: {
        for (final entry in productsById.entries)
          entry.key: entry.value.retailPrice,
      },
      wholesalePrices: {
        for (final entry in productsById.entries)
          entry.key: entry.value.wholesalePrice,
      },
    );
    if (!saveStockTransfer(transfer)) return false;
    return markTransferInTransit(transfer.id);
  }

  bool transferWarehouseStock({
    required String warehouseId,
    required String productId,
    required String destinationStoreId,
    required int quantity,
    String note = '',
  }) {
    final warehouse = warehouses
        .where(
          (item) =>
              item.id == warehouseId &&
              (item.isUniversal || item.storeId == currentStore?.id) &&
              item.active,
        )
        .firstOrNull;
    final destination = stores
        .where((store) => store.id == destinationStoreId)
        .firstOrNull;
    final source = currentStore;
    final product = products.where((item) => item.id == productId).firstOrNull;
    if (!hasPermission('WAREHOUSE_MANAGEMENT') ||
        warehouse == null ||
        destination == null ||
        source == null ||
        destination.id == source.id ||
        (!warehouse.isUniversal && destination.ownerId != source.ownerId) ||
        product == null ||
        quantity <= 0 ||
        warehouse.quantityFor(productId) < quantity)
      return false;
    warehouse.quantities[productId] =
        warehouse.quantityFor(productId) - quantity;
    if (product.stockByStore.isEmpty) {
      product.setStockForStore(source.id, product.stock);
    }
    product.setStockForStore(
      destinationStoreId,
      product.stockForStore(destinationStoreId) + quantity,
    );
    final movement = WarehouseMovement(
      id: 'whm-${DateTime.now().microsecondsSinceEpoch}',
      storeId: source.id,
      warehouseId: warehouse.id,
      type: 'TRANSFER',
      productId: productId,
      quantity: quantity,
      createdAt: DateTime.now(),
      actor: currentUser?.displayName ?? 'User',
      destinationStoreId: destinationStoreId,
      note: note,
    );
    warehouseMovements.add(movement);
    notifyListeners();
    _syncWarehouseRecord(
      'warehouses',
      warehouse.id,
      warehouse.toJson(),
      'WAREHOUSE_STOCK_TRANSFERRED',
    );
    _syncPurchasing(
      'warehouse_movements',
      movement.id,
      movement.toJson(),
      'WAREHOUSE_STOCK_TRANSFERRED',
    );
    _syncPurchasing(
      'warehouse_movements',
      movement.id,
      movement.toJson(),
      'WAREHOUSE_STOCK_TRANSFERRED',
      storeIdOverride: destinationStoreId,
    );
    _syncProductRecordToStores(
      product,
      'WAREHOUSE_STOCK_RECEIVED_FROM_BRANCH',
      storeIds: [destinationStoreId],
    );
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: destinationStoreId,
        actorId: currentUser?.accountId ?? '',
        actorRole: currentRoleName,
        type: 'WAREHOUSE_STOCK_RECEIVED_FROM_BRANCH',
        payload: movement.toJson(),
      ),
    );
    return true;
  }

  // Loyalty Rules
  double pointsPerCurrency = 0.001; // Earn 1 point for every ₱1000 spent
  double pointsToCashConversionRate = 1.0; // 1 Point = ₱1.00 Cash
  String? scannedLoyaltyCode;

  // Shifts are isolated by store + POS register. This prevents one active register
  // from blocking another register while still preventing duplicate opens on the same register.
  final Map<String, Shift> _activeShifts = <String, Shift>{};
  String _shiftKey([String? storeId, String? posName]) =>
      '${storeId ?? currentStore?.id ?? ''}|${posName ?? currentPosId}';
  Shift? get currentShift => _activeShifts[_shiftKey()];

  // Printer Bluetooth
  Map<String, dynamic> _nativeDisplayPayload() => {
    'ad': 'Thank you for shopping with us',
    'adImageData': customerDisplayAdImagesData.isNotEmpty
        ? customerDisplayAdImagesData.first
        : customerDisplayAdImageData,
    'adImagesData': customerDisplayAdImagesData.isNotEmpty
        ? List<String>.from(customerDisplayAdImagesData)
        : (customerDisplayAdImageData.isEmpty
              ? <String>[]
              : <String>[customerDisplayAdImageData]),
    'storeId': currentStore?.id ?? '',
    'storeName': currentStore?.name ?? '',
    'posId': currentPosId,
    'cashierId': currentUser?.accountId ?? '',
    'cashierName': currentUser?.displayName ?? '',
    'items': cart
        .map(
          (item) => {
            'name': item.product.name,
            'quantity': item.quantity,
            'total': item.baseTotal,
          },
        )
        .toList(),
    'total': cartGrandTotal,
    'paymentStatus': cart.isEmpty
        ? customerDisplayPaymentStatus
        : 'Review your items',
  };

  bool saveCustomerDisplayAds(List<String> images) {
    if (!hasPermission('STORE_SETTINGS') || currentStore == null) return false;
    final clean = images.where((image) => image.trim().isNotEmpty).toList();
    if (clean.length > 12 || utf8.encode(jsonEncode(clean)).length > 700 * 1024)
      return false;
    try {
      for (final image in clean) {
        base64Decode(image);
      }
    } catch (_) {
      return false;
    }
    customerDisplayAdImagesData = clean;
    customerDisplayAdImageData = clean.firstOrNull ?? '';
    _syncPurchasing('store_settings', 'customer_display', {
      'id': 'customer_display',
      'adImagesData': clean,
      'adImageData': customerDisplayAdImageData,
    }, 'CUSTOMER_DISPLAY_ADS_UPDATED');
    notifyListeners();
    unawaited(pushNativeDisplayUpdate());
    return true;
  }

  Future<void> pushNativeDisplayUpdate() async {
    final payload = _nativeDisplayPayload();
    await nativeCustomerDisplay.update(payload);
    if (secondaryMonitorBluetoothEnabled && customerDisplay.isConnected) {
      try {
        await customerDisplay.sendPayload({
          'type': 'CUSTOMER_DISPLAY_UPDATE',
          ...payload,
        });
      } catch (_) {}
    }
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _queueFirestoreStateSync();
    if (nativeCustomerDisplay.isActive ||
        (secondaryMonitorBluetoothEnabled && customerDisplay.isConnected)) {
      unawaited(pushNativeDisplayUpdate());
    }
  }

  void _syncRealtimeNotifications() {
    _notificationSubscription?.cancel();
    _notificationSubscription = null;
    _moduleConfigSubscription?.cancel();
    _moduleConfigSubscription = null;
    _storeSyncSubscription?.cancel();
    _storeSyncSubscription = null;
    _storesSyncSubscription?.cancel();
    _ownerSyncSubscription?.cancel();
    _ownerSyncSubscription = null;
    _paymentRequestSyncSubscription?.cancel();
    _paymentRequestSyncSubscription = null;
    _employeeSyncSubscription?.cancel();
    _terminalSyncSubscription?.cancel();
    _roleSyncSubscription?.cancel();
    _supplierSyncSubscription?.cancel();
    _purchaseOrderSyncSubscription?.cancel();
    _accountingJournalSyncSubscription?.cancel();
    _supplierInvoiceSyncSubscription?.cancel();
    _giftChequeSyncSubscription?.cancel();
    _giftChequeRedemptionSyncSubscription?.cancel();
    _warehouseSyncSubscription?.cancel();
    _warehouseMovementSyncSubscription?.cancel();
    _productSyncSubscription?.cancel();
    _loyaltyCustomerSyncSubscription?.cancel();
    _loyaltyCategorySyncSubscription?.cancel();
    _customerDisplaySettingsSyncSubscription?.cancel();
    _receivedNotificationIds.clear();
    _stockTransferSyncSubscription?.cancel();
    _stockAdjustmentSyncSubscription?.cancel();
    _stockReconciliationSyncSubscription?.cancel();
    _biometricDeviceSyncSubscription?.cancel();
    _biometricEmployeeLinkSyncSubscription?.cancel();
    _attendanceLogSyncSubscription?.cancel();
    _payrollAllowanceSyncSubscription?.cancel();
    _payrollDeductionSyncSubscription?.cancel();
    _payrollRecordSyncSubscription?.cancel();
    if (currentUser == null) return;
    _replayUnacknowledgedLocalSales();
    unawaited(_flushFirestoreOutbox());
    _notificationSubscription = FirebaseService.watchNotifications(
      recipientId: currentUser!.accountId,
      onNotification: (id, text) {
        if (_receivedNotificationIds.add(id)) {
          realtimeNotifications.insert(0, text);
          if (realtimeNotifications.length > 100)
            realtimeNotifications.removeLast();
          notifyListeners();
        }
      },
    );
    _paymentRequestSyncSubscription = FirebaseService.watchPaymentRequests(
      storeId: isAdmin ? null : currentStore?.id,
      onRequest: _applyRemotePaymentRequest,
    );
    if (isAdmin) {
      _ownerSyncSubscription = FirebaseService.watchOwnersForAdmin(
        onOwner: _applyRemoteOwner,
      );
    }
    if (!isAdmin) {
      final ownerId = currentStore?.ownerId ?? currentUser!.accountId;
      _moduleConfigSubscription = FirebaseService.watchModuleConfig(
        ownerId: ownerId,
        onConfig: _applyRemoteModuleConfig,
      );
    }
    final ownerId = currentStore?.ownerId ?? currentUser!.accountId;
    _storesSyncSubscription = isAdmin
        ? FirebaseService.watchAllStores(
            onStore: (data) {
              final remote = Store.fromJson(data);
              final index = stores.indexWhere((item) => item.id == remote.id);
              if (index < 0) {
                stores.add(remote);
              } else {
                stores[index] = remote;
              }
              notifyListeners();
            },
          )
        : FirebaseService.watchStoresForOwner(
            ownerId: ownerId,
            onStore: (data) {
              final remote = Store.fromJson(data);
              final index = stores.indexWhere((item) => item.id == remote.id);
              if (index < 0)
                stores.add(remote);
              else
                stores[index] = remote;
              if (currentStore?.id == remote.id) {
                currentStore = remote;
              } else if (currentUser != null &&
                  !currentUser!.isAdmin &&
                  currentStore == null &&
                  remote.ownerId == currentUser!.accountId) {
                currentStore = remote;
                _syncRealtimeNotifications();
                _scheduleCartSnapshotRestore();
                return;
              }
              notifyListeners();
            },
          );
    if (currentStore != null) {
      _employeeSyncSubscription =
          FirebaseService.watchStorePurchasingCollection(
            storeId: currentStore!.id,
            collection: 'employees',
            onDocument: (data) {
              final remote = Employee.fromJson(data);
              final index = employees.indexWhere(
                (item) => item.id == remote.id,
              );
              if (index < 0)
                employees.add(remote);
              else
                employees[index] = remote;
              notifyListeners();
            },
          );
      _terminalSyncSubscription =
          FirebaseService.watchStorePurchasingCollection(
            storeId: currentStore!.id,
            collection: 'pos_terminals',
            onDocument: (data) {
              final remote = PosTerminal.fromJson(data);
              final index = terminals.indexWhere(
                (item) => item.id == remote.id,
              );
              if (index < 0)
                terminals.add(remote);
              else
                terminals[index] = remote;
              posCounts[remote.storeId] = terminalsForStore(remote.storeId)
                  .length;
              notifyListeners();
            },
          );
      _roleSyncSubscription = FirebaseService.watchStorePurchasingCollection(
        storeId: currentStore!.id,
        collection: 'roles',
        onDocument: (data) {
          final remote = Role.fromJson(data);
          if ((remote.name.toLowerCase() == 'manager' ||
                  remote.name.toLowerCase() == 'supervisor') &&
              remote.has('PRODUCTS_CATALOG') &&
              !remote.permissions.contains('PRODUCTS_EDIT')) {
            remote.permissions.add('PRODUCTS_EDIT');
          }
          final index = roles.indexWhere((item) => item.id == remote.id);
          if (index < 0)
            roles.add(remote);
          else
            roles[index] = remote;
          notifyListeners();
        },
      );
      _storeSyncSubscription = FirebaseService.watchStoreEvents(
        storeId: currentStore!.id,
        deviceId: currentUser!.accountId,
        onEvent: _applyRemoteSyncEvent,
      );
      _syncPurchasingListeners();
    }
  }

  void _applyRemoteOwner(Map<String, dynamic> data) {
    final remote = StoreOwnerAccount.fromJson(data);
    if (remote.id.trim().isEmpty) return;
    final index = ownerAccounts.indexWhere((item) => item.id == remote.id);
    if (index < 0) {
      ownerAccounts.add(remote);
    } else {
      ownerAccounts[index] = remote;
    }
    notifyListeners();
  }

  void _applyRemotePaymentRequest(Map<String, dynamic> data) {
    final remote = PaymentRequest.fromJson(data);
    if (remote.id.trim().isEmpty) return;
    final index = paymentRequests.indexWhere((item) => item.id == remote.id);
    if (index < 0) {
      paymentRequests.add(remote);
      if (remote.status == 'APPROVED') {
        _applyApprovedPosUpgrade(remote, notify: false);
      }
    } else {
      final previousStatus = paymentRequests[index].status;
      paymentRequests[index].status = remote.status;
      if (previousStatus != 'APPROVED' && remote.status == 'APPROVED') {
        _applyApprovedPosUpgrade(remote, notify: false);
      }
    }
    notifyListeners();
  }

  void _applyRemoteModuleConfig(Map<String, dynamic> data) {
    _applyingRemoteSync = true;
    try {
      if (data['inventoryEnabled'] is bool)
        adminSettings.inventoryEnabled = data['inventoryEnabled'] as bool;
      if (data['ecommerceKioskEnabled'] is bool)
        adminSettings.ecommerceKioskEnabled =
            data['ecommerceKioskEnabled'] as bool;
      if (data['barcodeQrLabelsEnabled'] is bool)
        adminSettings.barcodeQrLabelsEnabled =
            data['barcodeQrLabelsEnabled'] as bool;
      if (data['weighingScaleEnabled'] is bool)
        adminSettings.weighingScaleEnabled =
            data['weighingScaleEnabled'] as bool;
      if (data['customerDisplayEnabled'] is bool)
        adminSettings.customerDisplayEnabled =
            data['customerDisplayEnabled'] as bool;
      if (data['purchasingEnabled'] is bool)
        adminSettings.purchasingEnabled = data['purchasingEnabled'] as bool;
      if (data['giftChequesEnabled'] is bool)
        adminSettings.giftChequesEnabled = data['giftChequesEnabled'] as bool;
      if (data['warehousesEnabled'] is bool)
        adminSettings.warehousesEnabled = data['warehousesEnabled'] as bool;
      if (data['accountingJournalEnabled'] is bool)
        adminSettings.accountingJournalEnabled =
            data['accountingJournalEnabled'] as bool;
      if (data['loyaltyCustomersEnabled'] is bool)
        adminSettings.loyaltyCustomersEnabled =
            data['loyaltyCustomersEnabled'] as bool;
      if (data['loyaltyCustomerFeatureEnabled'] is bool)
        adminSettings.loyaltyCustomerFeatureEnabled =
            data['loyaltyCustomerFeatureEnabled'] as bool;
      if (data['seniorPwdFeatureEnabled'] is bool)
        adminSettings.seniorPwdFeatureEnabled =
            data['seniorPwdFeatureEnabled'] as bool;
      if (data['customerCreditsFeatureEnabled'] is bool)
        adminSettings.customerCreditsFeatureEnabled =
            data['customerCreditsFeatureEnabled'] as bool;
      if (data['hrPayrollEnabled'] is bool)
        adminSettings.hrPayrollEnabled = data['hrPayrollEnabled'] as bool;
      final assignments = data['moduleAssignments'];
      if (assignments is Map)
        adminSettings.moduleAssignments = assignments.map(
          (key, value) => MapEntry(key.toString(), value.toString()),
        );
      notifyListeners();
    } finally {
      _applyingRemoteSync = false;
    }
  }

  void _applyRemoteSyncEvent(Map<String, dynamic> event) {
    final type = event['type']?.toString() ?? 'SYNC_UPDATE';
    realtimeNotifications.insert(
      0,
      'Synchronized $type from ${event['actorRole'] ?? 'another device'}.',
    );
    if (realtimeNotifications.length > 100) realtimeNotifications.removeLast();
    notifyListeners();
  }

  Map<String, dynamic> _syncStatePayload() => {
    'storeId': currentStore?.id ?? '',
    'storeName': currentStore?.name ?? '',
    'posId': currentPosId,
    'cashierId': currentUser?.accountId ?? '',
    'cashierName': currentUser?.displayName ?? '',
    'cartTotal': cartGrandTotal,
    'cartItemCount': cart.length,
    'lastReceiptId': lastReceipt?.receiptNumber,
  };

  void _queueFirestoreStateSync() {
    if (_applyingRemoteSync ||
        !FirebaseService.isReady ||
        currentUser == null ||
        currentStore == null)
      return;
    _firestoreSyncDebounce?.cancel();
    _firestoreSyncDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(
        FirebaseService.writeSyncEvent(
          storeId: currentStore!.id,
          actorId: currentUser!.accountId,
          actorRole: currentRoleName,
          type: 'STATE_UPDATED',
          payload: _syncStatePayload(),
        ),
      );
    });
  }

  static const _cartSessionSnapshotFile = 'pos_cart_session_snapshot.json';
  final List<Map<String, dynamic>> _firestoreWriteOutbox = [];
  Future<void> _outboxWriteQueue = Future<void>.value();
  Timer? _outboxRetryTimer;
  bool _outboxFlushInProgress = false;
  bool _outboxFlushRequested = false;
  final Map<String, Future<void>> _localJournalWrites = {};
  final Set<String> _cloudAcknowledgedSaleKeys = <String>{};
  bool _localSalesLoaded = false;
  bool _localSalesLoading = false;
  bool _saleCompletionInProgress = false;
  bool _restoringCartSnapshot = false;
  bool _snapshotWriteInProgress = false;
  bool _snapshotWriteQueued = false;
  Timer? _cartSnapshotRestoreTimer;

  AppState() {
    WidgetsBinding.instance.addObserver(this);
    _loadInitialData();
    unawaited(_loadLocalSales());
    unawaited(_loadFirestoreOutbox());
    _outboxRetryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_localSalesLoaded) unawaited(_loadLocalSales());
      unawaited(_flushFirestoreOutbox());
    });
    unawaited(_loadCartSessionSnapshot());
    unawaited(_loadAccountingJournalsLocally());
    unawaited(_loadCustomerProfilesLocally());
    unawaited(_loadPaymentMethodsLocally());
    unawaited(_loadAdminModuleSettingsLocally());
    posLockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (currentUser != null &&
          !isAdmin &&
          !posLocked &&
          DateTime.now().difference(lastPosActivity).inMinutes >= 10) {
        posLocked = true;
        unawaited(_saveCartSessionSnapshot());
        notifyListeners();
      }
    });
  }

  String _cartSnapshotScope() =>
      '${currentUser?.accountId ?? ''}|${currentStore?.id ?? ''}|$currentPosId';

  Future<File> _cartSnapshotFile() async {
    late Directory directory;
    try {
      directory = await getApplicationDocumentsDirectory();
    } catch (_) {
      directory = Directory.systemTemp;
    }
    return File('${directory.path}/$_cartSessionSnapshotFile');
  }

  Map<String, dynamic> _cartItemSnapshot(CartItem item) => {
    'productId': item.product.id,
    'product': item.product.toJson(),
    'quantity': item.quantity,
    'weightKg': item.weightKg,
    'unitsPerSale': item.unitsPerSale,
    'sellingUnit': item.sellingUnit,
    'sellingPrice': item.sellingPrice,
  };

  Future<void> _saveCartSessionSnapshot() async {
    if (_restoringCartSnapshot) return;
    if (_snapshotWriteInProgress) {
      _snapshotWriteQueued = true;
      return;
    }
    final user = currentUser;
    final store = currentStore;
    if (user == null || store == null) return;
    _snapshotWriteInProgress = true;
    try {
      final file = await _cartSnapshotFile();
      if (cart.isEmpty &&
          selectedCustomer == null &&
          parkedCarts.isEmpty &&
          !posLocked &&
          activeKioskOrderId == null) {
        if (await file.exists()) await file.delete();
        return;
      }
      final payload = <String, dynamic>{
        'scope': _cartSnapshotScope(),
        'savedAt': DateTime.now().toIso8601String(),
        'accountId': user.accountId,
        'storeId': store.id,
        'posId': currentPosId,
        'items': cart.map(_cartItemSnapshot).toList(),
        'parkedCarts': parkedCarts
            .map(
              (pc) => {
                'id': pc.id,
                'customerName': pc.customerName,
                'kioskOrderId': pc.kioskOrderId,
                'expectedReceiptNumber': pc.expectedReceiptNumber,
                'expectedTotal': pc.expectedTotal,
                'items': pc.items.map(_cartItemSnapshot).toList(),
              },
            )
            .toList(),
        'selectedCustomerId': selectedCustomer?.id,
        'activeKioskOrderId': activeKioskOrderId,
        'currentOrderType': currentOrderType,
        'posLocked': posLocked,
      };
      await file.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {
      // A local snapshot is best-effort; it must never block a POS sale.
    } finally {
      _snapshotWriteInProgress = false;
      if (_snapshotWriteQueued) {
        _snapshotWriteQueued = false;
        unawaited(_saveCartSessionSnapshot());
      }
    }
  }

  Future<void> _loadCartSessionSnapshot() async {
    try {
      final file = await _cartSnapshotFile();
      if (!await file.exists()) return;
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map) return;
      final savedScope = raw['scope']?.toString() ?? '';
      // Restore only after login/store selection, and never leak one user's or
      // branch's cart into another POS session.
      if (savedScope.isEmpty || savedScope != _cartSnapshotScope()) return;
      final savedAt = DateTime.tryParse(raw['savedAt']?.toString() ?? '');
      if (savedAt == null || DateTime.now().difference(savedAt).inDays > 2) {
        await file.delete();
        return;
      }
      final rawItems = raw['items'];
      if (rawItems is! List) return;
      _restoringCartSnapshot = true;
      List<CartItem> restoreItems(dynamic values) {
        final restored = <CartItem>[];
        if (values is! List) return restored;
        for (final value in values.whereType<Map>()) {
          final productId = value['productId']?.toString() ?? '';
          final current = products
              .where((item) => item.id == productId)
              .firstOrNull;
          final productJson = value['product'];
          final product =
              current ??
              (productJson is Map
                  ? Product.fromJson(Map<String, dynamic>.from(productJson))
                  : null);
          final quantity = (value['quantity'] as num?)?.toInt() ?? 1;
          if (product == null || quantity <= 0) continue;
          restored.add(
            CartItem(
              product: product,
              quantity: quantity,
              weightKg: (value['weightKg'] as num?)?.toDouble(),
              unitsPerSale: (value['unitsPerSale'] as num?)?.toInt(),
              sellingUnit: value['sellingUnit']?.toString(),
              sellingPrice: (value['sellingPrice'] as num?)?.toDouble(),
            ),
          );
        }
        return restored;
      }

      cart = restoreItems(rawItems);
      final rawParked = raw['parkedCarts'];
      if (rawParked is List) {
        parkedCarts = rawParked
            .whereType<Map>()
            .map((value) {
              return ParkedCart(
                id: value['id']?.toString() ?? '',
                customerName:
                    value['customerName']?.toString() ?? 'Parked ticket',
                items: restoreItems(value['items']),
                kioskOrderId: value['kioskOrderId']?.toString(),
                expectedReceiptNumber: value['expectedReceiptNumber']
                    ?.toString(),
                expectedTotal: (value['expectedTotal'] as num?)?.toDouble(),
              );
            })
            .where((pc) => pc.id.isNotEmpty)
            .toList();
      }
      final customerId = raw['selectedCustomerId']?.toString();
      selectedCustomer = customerId == null
          ? null
          : customers.where((item) => item.id == customerId).firstOrNull;
      activeKioskOrderId = raw['activeKioskOrderId']?.toString();
      currentOrderType = raw['currentOrderType']?.toString() ?? '';
      if (raw['posLocked'] == true) posLocked = true;
      _restoringCartSnapshot = false;
      if (cart.isNotEmpty || selectedCustomer != null) notifyListeners();
    } catch (_) {
      _restoringCartSnapshot = false;
    }
  }

  void _scheduleCartSnapshotRestore() {
    _cartSnapshotRestoreTimer?.cancel();
    _cartSnapshotRestoreTimer = Timer(const Duration(milliseconds: 400), () {
      if (currentUser != null && currentStore != null && cart.isEmpty) {
        unawaited(_loadCartSessionSnapshot());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      if (state != AppLifecycleState.detached &&
          currentUser != null &&
          !isAdmin &&
          !posLocked) {
        posLocked = true;
        notifyListeners();
      }
      unawaited(_saveCartSessionSnapshot());
    } else if (state == AppLifecycleState.resumed && cart.isEmpty) {
      _scheduleCartSnapshotRestore();
    }
  }

  void _loadInitialData() {
    ownerAccounts = [
      StoreOwnerAccount(
        id: 'owner-1',
        fullName: 'Store Owner',
        address: 'Quezon City',
        email: PosDemoAccounts.ownerEmail,
        username: 'owner',
        password: PosDemoAccounts.ownerPassword,
      ),
    ];
    adminAccounts = [
      AdminAccount(
        id: 'admin-1',
        fullName: 'System Administrator',
        email: PosDemoAccounts.adminEmail,
        username: 'admin',
        password: PosDemoAccounts.adminPassword,
        roleName: 'Admin',
      ),
    ];
    stores = [
      Store(
        id: 's1',
        name: 'Main Branch - Quezon City',
        address: '123 Katipunan Ave',
        phone: '09171234567',
      ),
      Store(
        id: 's2',
        name: 'Express Kiosk - Makati',
        address: '456 Ayala Ave',
        phone: '09179876543',
      ),
    ];
    warehouses = stores
        .map(
          (store) => Warehouse(
            id: 'warehouse-${store.id}-main',
            storeId: store.id,
            name: 'Main Warehouse',
            location: store.name,
          ),
        )
        .toList();
    terminals = [
      PosTerminal(id: 'pos-s1-1', storeId: 's1', name: 'POS-1'),
      PosTerminal(id: 'pos-s2-1', storeId: 's2', name: 'POS-1'),
    ];
    currentStore = stores.first;

    final ownerPermissions = Role.allPermissionKeys
        .where((key) => !key.startsWith('ADMIN_') && key != 'STORE_OWNERS')
        .toList(growable: false);
    roles = [
      Role(
        id: 'r1',
        name: 'Store Owner',
        permissions: List.from(ownerPermissions),
      ),
      Role(
        id: 'r2',
        name: 'Admin',
        permissions: List.from(
          ownerPermissions.where((key) => key != 'ACCESS_ROLES'),
        ),
      ),
      Role(
        id: 'r4',
        name: 'Supervisor',
        permissions: [
          'POS_REGISTER',
          'STORE_LOCATION_MANAGER',
          'PRODUCTS_CATALOG',
          'PRODUCTS_EDIT',
          'CATEGORIES_MANAGER',
          'DISCOUNT_MANAGER',
          'LOYALTY_CUSTOMERS',
          'SHIFT_REGISTER',
          'BLUETOOTH_PRINTER',
          'EMPLOYEE_CASHIERS',
          'SALES_ANALYTICS',
          'STORE_SETTINGS',
          'BRANCH_POS',
          'RECEIPTS',
          'REFUNDS',
          'POS_TERMINALS',
          'STOCK_TRANSFERS',
          'STOCK_ADJUSTMENTS',
          'STOCK_RECONCILIATION',
          'STOCK_ADJUSTMENT_REASONS',
          'WAREHOUSE_MANAGEMENT',
        ],
      ),
      Role(
        id: 'r5',
        name: 'Manager',
        permissions: [
          'POS_REGISTER',
          'STORE_LOCATION_MANAGER',
          'ACCESS_ROLES',
          'PRODUCTS_CATALOG',
          'PRODUCTS_EDIT',
          'CATEGORIES_MANAGER',
          'DISCOUNT_MANAGER',
          'LOYALTY_CUSTOMERS',
          'SHIFT_REGISTER',
          'BLUETOOTH_PRINTER',
          'EMPLOYEE_CASHIERS',
          'SALES_ANALYTICS',
          'STORE_SETTINGS',
          'BRANCH_POS',
          'RECEIPTS',
          'REFUNDS',
          'POS_TERMINALS',
          'STOCK_TRANSFERS',
          'STOCK_ADJUSTMENTS',
          'STOCK_RECONCILIATION',
          'STOCK_ADJUSTMENT_REASONS',
          'WAREHOUSE_MANAGEMENT',
        ],
      ),
      Role(
        id: 'r6',
        name: 'Cashier',
        permissions: [
          'POS_REGISTER',
          'SHIFT_REGISTER',
          'LOYALTY_CUSTOMERS',
          'RECEIPTS',
        ],
      ),
      Role(
        id: 'r7',
        name: 'Purchase Order',
        permissions: [
          'PURCHASE_ORDERS',
          'SUPPLIER_VIEW',
          'SUPPLIER_TRANSACTIONS',
          'PRODUCTS_CATALOG',
        ],
      ),
      Role(id: 'r8', name: 'Supplier', permissions: ['SUPPLIER_VIEW']),
      Role(id: 'r9', name: 'HR', permissions: ['HR', 'EMPLOYEE_CASHIERS']),
      Role(
        id: 'r10',
        name: 'Accounting',
        permissions: ['ACCOUNTING', 'SALES_ANALYTICS', 'PURCHASE_ORDERS'],
      ),
      Role(
        id: 'r11',
        name: 'Warehouse Manager',
        permissions: [
          'WAREHOUSE_MANAGEMENT',
          'STOCK_TRANSFERS',
          'STOCK_ADJUSTMENTS',
          'PRODUCTS_CATALOG',
        ],
      ),
    ];
    adminRoles = [
      Role(
        id: 'admin-role-1',
        name: 'Superadmin',
        permissions: List.from(Role.allPermissionKeys),
      ),
      Role(
        id: 'admin-role-2',
        name: 'Admin',
        permissions: [
          'ADMIN_USERS',
          'ADMIN_ROLES',
          'ADMIN_NOTIFICATIONS',
          'PAYMENT_APPROVAL',
          'UPGRADE_POS_PRICING',
          'STORE_OWNERS',
          'ADMIN_SETTINGS',
          'SALES_ANALYTICS',
          'EMPLOYEE_CASHIERS',
          'STOCK_TRANSFERS',
          'STOCK_ADJUSTMENTS',
          'STOCK_RECONCILIATION',
          'STOCK_ADJUSTMENT_REASONS',
        ],
      ),
    ];

    categories = [
      Category(id: 'cat1', name: 'Beverages'),
      Category(id: 'cat2', name: 'Snacks'),
    ];

    taxes = [
      Tax(
        id: 'tax-vat12',
        name: 'VAT 12%',
        rate: 12,
        type: 'VAT',
        includedInPrice: false,
      ),
    ];
    stockAdjustmentReasons = [
      StockAdjustmentReason(id: 'damage', name: 'Damaged goods'),
      StockAdjustmentReason(id: 'expired', name: 'Expired or spoiled goods'),
      StockAdjustmentReason(id: 'loss', name: 'Theft or unexplained loss'),
      StockAdjustmentReason(id: 'count', name: 'Physical count correction'),
      StockAdjustmentReason(id: 'found', name: 'Found stock'),
      StockAdjustmentReason(id: 'opening', name: 'Opening balance correction'),
      StockAdjustmentReason(id: 'internal', name: 'Internal use or sample'),
      StockAdjustmentReason(id: 'supplier', name: 'Supplier quantity variance'),
      StockAdjustmentReason(id: 'other', name: 'Other'),
    ];

    discounts = [
      Discount(id: 'd1', name: 'Senior / PWD', percentage: 20.0),
      Discount(id: 'd2', name: 'Promo 10%', percentage: 10.0),
    ];

    products = [
      Product(
        id: 'p1',
        name: 'Iced Latte',
        price: 150.0,
        categoryId: 'cat1',
        stock: 100,
        taxId: 'tax-vat12',
        stockByStore: {'s1': 100, 's2': 0},
        imageUrl: '',
        barcode: '480000000001',
      ),
      Product(
        id: 'p2',
        name: 'Club Sandwich',
        price: 180.0,
        categoryId: 'cat2',
        discountId: 'd2',
        stock: 45,
        taxId: 'tax-vat12',
        stockByStore: {'s1': 45, 's2': 0},
        imageUrl: '',
        barcode: '480000000002',
      ),
    ];

    notifyListeners();
  }

  bool get isAdmin => currentUser?.isAdmin ?? false;
  String get currentRoleName => currentUser?.effectiveRoleName ?? '';
  Role? get currentRole => (isAdmin ? adminRoles : roles)
      .where((r) => r.name == currentRoleName)
      .firstOrNull;
  bool hasPermission(String permission) {
    final user = currentUser;
    if (user == null) return false;
    if (!isAdmin &&
        currentStore?.id != user.assignedStoreId &&
        !ownerStores.any((store) => store.id == currentStore?.id))
      return false;
    final employee = employees
        .where((item) => item.id == user.accountId)
        .firstOrNull;
    if (employee != null) {
      if (employee.assignedStoreId != currentStore?.id) return false;
      if (employee.assignedPosId != null &&
          !terminals.any(
            (terminal) =>
                terminal.id == employee.assignedPosId &&
                terminal.storeId == currentStore?.id &&
                terminal.name == currentPosId &&
                terminal.active,
          ))
        return false;
    }
    return currentRole?.has(permission) ?? false;
  }

  bool productHasPosStock(Product product) {
    final storeId = currentStore?.id ?? '';
    if (!product.isCatalogAvailableForStore(storeId)) return false;
    return product.isWeightBased
        ? product.stockWeightForStore(storeId) > 0
        : product.stockForStore(storeId) > 0;
  }

  bool get canViewSupplierPurchasing =>
      hasPermission('SUPPLIER_VIEW') ||
      hasPermission('SUPPLIER_EDIT') ||
      hasPermission('SUPPLIER_TRANSACTIONS') ||
      hasPermission('SUPPLIERS') ||
      hasPermission('PURCHASE_ORDERS');
  bool get canEditSupplierRecords =>
      hasPermission('SUPPLIER_EDIT') || hasPermission('SUPPLIERS');
  bool get canTransactWithSuppliers =>
      hasPermission('SUPPLIER_TRANSACTIONS') ||
      hasPermission('PURCHASE_ORDERS');

  void refreshCatalog() => notifyListeners();

  static const Map<int, String> screenPermissions = {
    0: 'POS_REGISTER',
    1: 'STORE_LOCATION_MANAGER',
    2: 'ACCESS_ROLES',
    3: 'PRODUCTS_CATALOG',
    4: 'CATEGORIES_MANAGER',
    5: 'DISCOUNT_MANAGER',
    6: 'LOYALTY_CUSTOMERS',
    7: 'SHIFT_REGISTER',
    8: 'BLUETOOTH_PRINTER',
    9: 'EMPLOYEE_CASHIERS',
    10: 'SALES_ANALYTICS',
    11: 'PAYMENT_APPROVAL',
    12: 'UPGRADE_POS_PRICING',
    13: 'STORE_OWNERS',
    14: 'ADMIN_SETTINGS',
    15: 'REFUNDS',
    16: 'POS_TERMINALS',
    17: 'DISCOUNT_MANAGER',
    19: 'STOCK_TRANSFERS',
    20: 'STOCK_ADJUSTMENTS',
    21: 'STOCK_RECONCILIATION',
    22: 'STOCK_ADJUSTMENT_REASONS',
    23: 'KIOSK_ORDERS',
    24: 'LABEL_PRINTING',
    25: 'WEIGHING_SCALE',
    26: 'CUSTOMER_DISPLAY',
    27: 'SUPPLIER_VIEW',
    28: 'GIFT_CHEQUES',
    29: 'WAREHOUSE_MANAGEMENT',
    30: 'ACCOUNTING',
    31: 'HR',
  };

  String? moduleKeyForScreen(int index) => switch (index) {
    6 => 'loyaltyCustomers',
    19 || 20 || 21 || 22 => 'inventory',
    23 => 'ecommerceKiosk',
    24 => 'barcodeQrLabels',
    25 => 'weighingScale',
    26 => 'customerDisplay',
    27 => 'purchasing',
    28 => 'giftCheques',
    29 => 'warehouses',
    30 => 'accountingJournal',
    31 => 'hrPayroll',
    _ => null,
  };

  bool moduleAssignedToCurrentOwner(String moduleKey) {
    final assignment = adminSettings.moduleAssignments[moduleKey];
    if (assignment == null || assignment == 'ALL' || assignment == 'ALL_STORES')
      return true;
    return assignment
        .split(',')
        .map((value) => value.trim())
        .contains(currentStore?.id);
  }

  bool canAccessScreen(int index) {
    var permission = screenPermissions[index];
    if (permission == null || currentUser == null) return false;
    if (!isAdmin) {
      final moduleKey = moduleKeyForScreen(index);
      if (moduleKey != null && !moduleAssignedToCurrentOwner(moduleKey))
        return false;
      if (((index >= 19 && index <= 22) || index == 29) &&
          !adminSettings.inventoryEnabled)
        return false;
      if (index == 23 && !adminSettings.ecommerceKioskEnabled) return false;
      if (index == 24 && !adminSettings.barcodeQrLabelsEnabled) return false;
      if (index == 25 && !adminSettings.weighingScaleEnabled) return false;
      if (index == 26 && !adminSettings.customerDisplayEnabled) return false;
      if (index == 27 && !adminSettings.purchasingEnabled) return false;
      if (index == 28 && !adminSettings.giftChequesEnabled) return false;
      if (index == 6 &&
          (!adminSettings.loyaltyCustomersEnabled ||
              !adminSettings.loyaltyCustomerFeatureEnabled))
        return false;
      if (index == 29 && !adminSettings.warehousesEnabled) return false;
      if (index == 30 && !adminSettings.accountingJournalEnabled) return false;
      if (index == 31 && !adminSettings.hrPayrollEnabled) return false;
    }
    if (index == 30 && isAdmin) return false;
    if (isAdmin &&
        const {
          0,
          1,
          3,
          4,
          5,
          6,
          7,
          8,
          15,
          16,
          17,
          19,
          20,
          21,
          22,
          29,
        }.contains(index)) {
      return false;
    }
    if (isAdmin) {
      permission = switch (index) {
        2 => 'ADMIN_ROLES',
        9 => 'ADMIN_USERS',
        11 => 'PAYMENT_APPROVAL',
        12 => 'UPGRADE_POS_PRICING',
        13 => 'STORE_OWNERS',
        14 => 'ADMIN_SETTINGS',
        18 => 'ADMIN_SETTINGS',
        _ => permission,
      };
    }
    if (!isAdmin && const {15, 18}.contains(index)) return false;
    if (isAdmin && index == 23) return false;
    if (isAdmin && index == 24) return false;
    if (isAdmin && index == 25) return false;
    if (isAdmin && index == 26) return false;
    if (isAdmin && index == 9) return false;
    if (index == 12 && !isAdmin) return hasPermission('STORE_SETTINGS');
    if (index == 13 && !isAdmin) return false;
    if (index == 14 && !isAdmin) return hasPermission('RECEIPTS');
    if (index == 18 && !isAdmin) return false;
    if (index == 27) return canViewSupplierPurchasing;
    return hasPermission(permission);
  }

  bool registerStoreOwner({
    required String storeName,
    required String email,
    required String password,
    String address = '',
    String phone = '',
    String rfidCardNumber = '',
  }) {
    final normalized = email.trim().toLowerCase();
    if (storeName.trim().isEmpty ||
        normalized.isEmpty ||
        password.length < 6 ||
        ownerAccounts.any((a) => a.email.toLowerCase() == normalized)) {
      return false;
    }
    final ownerId = 'owner-${DateTime.now().microsecondsSinceEpoch}';
    ownerAccounts.add(
      StoreOwnerAccount(
        id: ownerId,
        fullName: storeName.trim(),
        address: address.trim(),
        email: normalized,
        username: normalized,
        password: password,
        rfidCardNumber: rfidCardNumber.trim().toUpperCase(),
        active: false,
      ),
    );
    final storeId = 'store-${DateTime.now().microsecondsSinceEpoch}';
    stores.add(
      Store(
        id: storeId,
        name: storeName.trim(),
        address: address.trim(),
        phone: phone.trim(),
        ownerId: ownerId,
      ),
    );
    final terminalId = 'pos-$storeId-1';
    terminals.add(PosTerminal(id: terminalId, storeId: storeId, name: 'POS-1'));
    final cashierId = 'employee-${DateTime.now().microsecondsSinceEpoch}';
    final baseUsername = normalized
        .split('@')
        .first
        .replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '');
    final cashierUsername =
        '${baseUsername.isEmpty ? 'owner' : baseUsername}.cashier';
    const cashierPassword = 'Cashier123!';
    employees.add(
      Employee(
        id: cashierId,
        fullName: '${storeName.trim()} Cashier',
        assignedStoreId: storeId,
        role: 'Cashier',
        username: cashierUsername,
        password: cashierPassword,
      ),
    );
    terminals.last.employeeId = cashierId;
    posCounts[storeId] = 1;
    unawaited(
      FirebaseService.upsertRootDocument(
        collection: 'owners',
        documentId: ownerId,
        data: {
          'id': ownerId,
          'email': normalized,
          'displayName': storeName.trim(),
          'username': normalized,
          'accessRole': 'Store Owner',
          'active': false,
          'assignedStoreIds': [storeId],
          'registrationStatus': 'PENDING_ADMIN_APPROVAL',
        },
      ),
    );
    unawaited(
      FirebaseService.upsertRootDocument(
        collection: 'stores',
        documentId: storeId,
        data: stores.last.toJson(),
      ),
    );
    unawaited(
      FirebaseService.saveModuleConfig(
        ownerId: ownerId,
        updatedBy: ownerId,
        values: {
          'inventoryEnabled': adminSettings.inventoryEnabled,
          'ecommerceKioskEnabled': adminSettings.ecommerceKioskEnabled,
          'barcodeQrLabelsEnabled': adminSettings.barcodeQrLabelsEnabled,
          'weighingScaleEnabled': adminSettings.weighingScaleEnabled,
          'customerDisplayEnabled': adminSettings.customerDisplayEnabled,
          'purchasingEnabled': adminSettings.purchasingEnabled,
          'giftChequesEnabled': adminSettings.giftChequesEnabled,
          'warehousesEnabled': adminSettings.warehousesEnabled,
          'accountingJournalEnabled': adminSettings.accountingJournalEnabled,
          'loyaltyCustomersEnabled': adminSettings.loyaltyCustomersEnabled,
          'loyaltyCustomerFeatureEnabled':
              adminSettings.loyaltyCustomerFeatureEnabled,
          'seniorPwdFeatureEnabled': adminSettings.seniorPwdFeatureEnabled,
          'customerCreditsFeatureEnabled':
              adminSettings.customerCreditsFeatureEnabled,
        },
      ),
    );
    unawaited(
      FirebaseService.upsertStorePurchasingDocument(
        storeId: storeId,
        collection: 'employees',
        documentId: cashierId,
        data: employees.last.toJson(),
      ),
    );
    unawaited(
      FirebaseService.upsertStorePurchasingDocument(
        storeId: storeId,
        collection: 'pos_terminals',
        documentId: terminalId,
        data: terminals.last.toJson(),
      ),
    );
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: storeId,
        actorId: ownerId,
        actorRole: 'Store Owner',
        type: 'OWNER_REGISTRATION_SUBMITTED',
        payload: {'ownerId': ownerId, 'storeId': storeId},
      ),
    );
    ownerNotifications[ownerId] = [
      'Registration received for ${storeName.trim()}. Waiting for Admin activation.',
    ];
    if (adminSettings.notifyNewRegistrations) {
      adminNotifications.add(
        'New store registration: ${storeName.trim()} <$normalized> with default cashier $cashierUsername',
      );
      if (adminSettings.smtpEnabled &&
          adminSettings.smtpHost.trim().isNotEmpty) {
        adminNotifications.add(
          'SMTP registration notification queued for $normalized via ${adminSettings.smtpHost}:${adminSettings.smtpPort}.',
        );
      }
      if (adminSettings.firebaseEnabled && AppBuildConfig.firebaseEnabled) {
        adminNotifications.add(
          'Firebase registration notification queued for $normalized.',
        );
      }
    }
    notifyListeners();
    return true;
  }

  void activateOwner(String ownerId) {
    if (!isAdmin) return;
    final owner = ownerAccounts.where((a) => a.id == ownerId).firstOrNull;
    if (owner == null) return;
    owner.active = true;
    ownerNotifications
        .putIfAbsent(ownerId, () => [])
        .add(
          'Your store owner account has been activated by Admin. You may now sign in.',
        );
    unawaited(
      FirebaseService.upsertRootDocument(
        collection: 'owners',
        documentId: ownerId,
        data: {
          'id': owner.id,
          'email': owner.email,
          'displayName': owner.fullName,
          'username': owner.username,
          'accessRole': owner.accessRole,
          'active': true,
          'registrationStatus': 'APPROVED',
          'assignedStoreIds': stores
              .where((store) => store.ownerId == ownerId)
              .map((store) => store.id)
              .toList(),
        },
      ),
    );
    unawaited(
      FirebaseService.publishNotification(
        recipientId: ownerId,
        text: 'Your store owner account has been activated by Admin.',
        type: 'OWNER_APPROVED',
      ),
    );
    adminNotifications.add('Store owner ${owner.email} activated.');
    notifyListeners();
  }

  List<String> notificationsForOwner(String ownerId) =>
      List.unmodifiable(ownerNotifications[ownerId] ?? const []);

  bool signIn({
    required String email,
    required String password,
    required PosAccountRole role,
    String? requestedRoleName,
  }) {
    final normalizedEmail = email.trim().toLowerCase();
    PosSessionUser? user;
    if (role == PosAccountRole.admin) {
      final admin = adminAccounts.where((account) {
        final login =
            account.email.toLowerCase() == normalizedEmail ||
            account.username.toLowerCase() == normalizedEmail;
        return account.active &&
            login &&
            account.password == password &&
            {
              'admin',
              'superadmin',
            }.contains(account.roleName.trim().toLowerCase()) &&
            (requestedRoleName == null ||
                requestedRoleName.trim().toLowerCase() ==
                    account.roleName.trim().toLowerCase() ||
                {
                  'admin',
                  'superadmin',
                }.contains(requestedRoleName.trim().toLowerCase()));
      }).firstOrNull;
      if (admin != null) {
        user = PosSessionUser(
          email: admin.email,
          displayName: admin.fullName,
          role: PosAccountRole.admin,
          roleName: admin.roleName,
          assignedStoreId: 's1',
          accountId: admin.id,
        );
      }
    } else if (role == PosAccountRole.storeOwner) {
      final account = ownerAccounts
          .where(
            (a) =>
                a.active &&
                (a.email.toLowerCase() == normalizedEmail ||
                    a.username.toLowerCase() == normalizedEmail) &&
                a.password == password &&
                (requestedRoleName == null ||
                    requestedRoleName == a.accessRole ||
                    (a.accessRole == 'Store Owner' &&
                        requestedRoleName == 'Store Owner')),
          )
          .firstOrNull;
      if (account != null) {
        final assigned =
            stores.where((store) => store.ownerId == account.id).firstOrNull ??
            stores.first;
        user = PosSessionUser(
          email: account.email,
          displayName: account.fullName,
          role: PosAccountRole.storeOwner,
          roleName: account.accessRole,
          assignedStoreId: assigned.id,
          accountId: account.id,
        );
      }
      if (user == null) {
        final employee = employees.where((e) {
          final login = e.username.trim().toLowerCase();
          final emailLogin = e.email.trim().toLowerCase();
          return ((login.isNotEmpty && login == normalizedEmail) ||
                  (emailLogin.isNotEmpty && emailLogin == normalizedEmail)) &&
              e.password == password;
        }).firstOrNull;
        if (employee != null) {
          final assigned = stores
              .where((store) => store.id == employee.assignedStoreId)
              .firstOrNull;
          // The login selector chooses the app/account class (Store Owner vs
          // Admin), not the employee's permissions profile. Employees always
          // enter through Store Owner; their own role is applied after auth.
          // Never fall back to another branch for a broken assignment.
          if (assigned != null) {
            user = PosSessionUser(
              email: employee.email.isEmpty
                  ? employee.username
                  : employee.email,
              displayName: employee.fullName,
              role: PosAccountRole.storeOwner,
              roleName: employee.role,
              assignedStoreId: assigned.id,
              accountId: employee.id,
            );
          }
        }
      }
    }
    if (user == null) return false;

    currentUser = user;
    if (!user.isAdmin) {
      currentStore = stores.firstWhere(
        (store) => store.id == user!.assignedStoreId,
        orElse: () => stores.first,
      );
    }
    unawaited(_loadCartSessionSnapshot());
    _syncRealtimeNotifications();
    notifyListeners();
    return true;
  }

  bool signInOwnerWithCard({required String cardNumber}) {
    final normalized = cardNumber.trim().toUpperCase();
    if (normalized.isEmpty) return false;
    final account = ownerAccounts
        .where(
          (a) =>
              a.active && a.rfidCardNumber.trim().toUpperCase() == normalized,
        )
        .firstOrNull;
    if (account == null) {
      final employee = employees
          .where((e) => e.rfidCardNumber.trim().toUpperCase() == normalized)
          .firstOrNull;
      if (employee == null) return false;
      final assigned =
          stores
              .where((store) => store.id == employee.assignedStoreId)
              .firstOrNull ??
          stores.first;
      // Store employee RFID cards can never grant platform-admin privileges.
      currentUser = PosSessionUser(
        email: employee.email.isEmpty ? employee.username : employee.email,
        displayName: employee.fullName,
        role: PosAccountRole.storeOwner,
        roleName: employee.role,
        assignedStoreId: assigned.id,
        accountId: employee.id,
      );
      currentStore = assigned;
      unawaited(_loadCartSessionSnapshot());
      _syncRealtimeNotifications();
      notifyListeners();
      return true;
    }
    final assigned =
        stores.where((store) => store.ownerId == account.id).firstOrNull ??
        stores.first;
    currentUser = PosSessionUser(
      email: account.email,
      displayName: account.fullName,
      role: PosAccountRole.storeOwner,
      roleName: account.accessRole,
      assignedStoreId: assigned.id,
      accountId: account.id,
    );
    currentStore = assigned;
    unawaited(_loadCartSessionSnapshot());
    _syncRealtimeNotifications();
    notifyListeners();
    return true;
  }

  bool signInWithFirebaseIdentity({
    required String email,
    required PosAccountRole role,
    String? requestedRoleName,
    Map<String, dynamic>? remoteOwnerData,
  }) {
    final normalizedEmail = email.trim().toLowerCase();
    final localOwner = ownerAccounts
        .where((account) => account.email.toLowerCase() == normalizedEmail)
        .firstOrNull;
    final localAdmin = adminAccounts
        .where((account) => account.email.toLowerCase() == normalizedEmail)
        .firstOrNull;
    if (role == PosAccountRole.admin && localAdmin != null) {
      currentUser = PosSessionUser(
        email: localAdmin.email,
        displayName: localAdmin.fullName,
        role: PosAccountRole.admin,
        roleName: localAdmin.roleName,
        assignedStoreId: 's1',
        accountId: localAdmin.id,
      );
    } else if (role == PosAccountRole.storeOwner && remoteOwnerData != null) {
      final remoteOwner = StoreOwnerAccount.fromJson(remoteOwnerData);
      if (!remoteOwner.active) return false;
      final existingIndex = ownerAccounts.indexWhere(
        (account) => account.id == remoteOwner.id,
      );
      if (existingIndex < 0) {
        ownerAccounts.add(remoteOwner);
      } else {
        ownerAccounts[existingIndex] = remoteOwner;
      }
      final assigned = stores
          .where((store) => store.ownerId == remoteOwner.id)
          .firstOrNull;
      currentUser = PosSessionUser(
        email: remoteOwner.email,
        displayName: remoteOwner.fullName,
        role: PosAccountRole.storeOwner,
        roleName: remoteOwner.accessRole,
        assignedStoreId:
            assigned?.id ??
            ((remoteOwnerData['assignedStoreIds'] as List?)?.firstOrNull
                    ?.toString() ??
                ''),
        accountId: remoteOwner.id,
      );
    } else if (role == PosAccountRole.storeOwner && localOwner != null) {
      final assigned = stores
          .where((store) => store.ownerId == localOwner.id)
          .firstOrNull;
      currentUser = PosSessionUser(
        email: localOwner.email,
        displayName: localOwner.fullName,
        role: PosAccountRole.storeOwner,
        roleName: localOwner.accessRole,
        assignedStoreId: assigned?.id ?? '',
        accountId: localOwner.id,
      );
    } else if (role == PosAccountRole.admin) {
      currentUser = PosSessionUser(
        email: normalizedEmail,
        displayName: normalizedEmail,
        role: role,
        roleName:
            requestedRoleName ??
            (role == PosAccountRole.admin ? 'Administrator' : 'Store Owner'),
        assignedStoreId: 's1',
        accountId: 'firebase:$normalizedEmail',
      );
    } else {
      return false;
    }
    if (!currentUser!.isAdmin) {
      currentStore = currentUser!.assignedStoreId.isEmpty
          ? null
          : stores
                .where((store) => store.id == currentUser!.assignedStoreId)
                .firstOrNull;
    }
    unawaited(_loadCartSessionSnapshot());
    _syncRealtimeNotifications();
    notifyListeners();
    return true;
  }

  void signOut() {
    _notificationSubscription?.cancel();
    _notificationSubscription = null;
    _moduleConfigSubscription?.cancel();
    _moduleConfigSubscription = null;
    _storeSyncSubscription?.cancel();
    _storeSyncSubscription = null;
    _storesSyncSubscription?.cancel();
    _ownerSyncSubscription?.cancel();
    _ownerSyncSubscription = null;
    _paymentRequestSyncSubscription?.cancel();
    _paymentRequestSyncSubscription = null;
    _employeeSyncSubscription?.cancel();
    _terminalSyncSubscription?.cancel();
    _roleSyncSubscription?.cancel();
    _supplierSyncSubscription?.cancel();
    _purchaseOrderSyncSubscription?.cancel();
    _accountingJournalSyncSubscription?.cancel();
    _supplierInvoiceSyncSubscription?.cancel();
    _giftChequeSyncSubscription?.cancel();
    _giftChequeRedemptionSyncSubscription?.cancel();
    _warehouseSyncSubscription?.cancel();
    _warehouseMovementSyncSubscription?.cancel();
    _stockTransferSyncSubscription?.cancel();
    _stockAdjustmentSyncSubscription?.cancel();
    _stockReconciliationSyncSubscription?.cancel();
    _productSyncSubscription?.cancel();
    _loyaltyCustomerSyncSubscription?.cancel();
    _loyaltyCategorySyncSubscription?.cancel();
    _firestoreSyncDebounce?.cancel();
    realtimeNotifications.clear();
    currentUser = null;
    unawaited(printer.disconnect());
    notifyListeners();
  }

  List<Store> get ownerStores => isAdmin
      ? stores
      : stores
            .where(
              (store) =>
                  store.ownerId == currentUser?.accountId ||
                  store.id == currentUser?.assignedStoreId,
            )
            .toList();
  StoreOwnerAccount? get currentOwnerAccount {
    if (isAdmin) return null;
    final account = ownerAccounts
        .where((a) => a.id == currentUser?.accountId)
        .firstOrNull;
    if (account != null) return account;
    final store = stores
        .where((s) => s.id == currentUser?.assignedStoreId)
        .firstOrNull;
    return store == null
        ? null
        : ownerAccounts.where((a) => a.id == store.ownerId).firstOrNull;
  }

  double get storageRemainingMb {
    final account = currentOwnerAccount;
    if (account == null) return double.infinity;
    return (account.storageQuotaMb - account.storageUsedMb)
        .clamp(0, double.infinity)
        .toDouble();
  }

  bool canStoreBytes(int bytes) {
    if (!storageSettings.enabled) return true;
    final account = currentOwnerAccount;
    if (account == null) return true;
    return storageRemainingMb >= bytes / (1024 * 1024);
  }

  void _recordStorageBytes(int bytes) {
    final account = currentOwnerAccount;
    if (account == null) return;
    account.storageUsedMb += bytes / (1024 * 1024);
  }

  List<PosTerminal> terminalsForStore(String storeId) =>
      terminals.where((p) => p.storeId == storeId && p.active).toList();
  void selectStore(String storeId) {
    final store = stores.where((s) => s.id == storeId).firstOrNull;
    if (store == null ||
        (!isAdmin && !ownerStores.any((item) => item.id == storeId)))
      return;
    currentStore = store;
    final first = terminalsForStore(store.id).firstOrNull;
    if (first != null) currentPosId = first.name;
    if (currentUser != null) {
      _storeSyncSubscription?.cancel();
      _storeSyncSubscription = FirebaseService.watchStoreEvents(
        storeId: store.id,
        deviceId: currentUser!.accountId,
        onEvent: _applyRemoteSyncEvent,
      );
      _syncPurchasingListeners();
      _scheduleCartSnapshotRestore();
    }
    notifyListeners();
  }

  void selectPos(String posName) {
    currentPosId = posName;
    notifyListeners();
  }

  bool canAssignPos(String terminalId, String? employeeId) {
    final terminal = terminals.where((p) => p.id == terminalId).firstOrNull;
    return terminal != null &&
        (terminal.employeeId == null || terminal.employeeId == employeeId);
  }

  bool assignEmployeeToPos(String storeId, String posName, String? employeeId) {
    final terminal = terminals
        .where((p) => p.storeId == storeId && p.name == posName)
        .firstOrNull;
    if (terminal == null || !canAssignPos(terminal.id, employeeId)) {
      return false;
    }
    // A cashier can belong to one register at a time; clear only this cashier's old terminal.
    for (final other in terminals.where(
      (p) => p.employeeId == employeeId && p.id != terminal.id,
    )) {
      other.employeeId = null;
    }
    terminal.employeeId = employeeId;
    final employee = employees.where((e) => e.id == employeeId).firstOrNull;
    if (employee != null) {
      employee.assignedStoreId = storeId;
      employee.assignedPosId = terminal.id;
    }
    notifyListeners();
    _syncAccessRecord(
      'pos_terminals',
      terminal.id,
      terminal.toJson(),
      'POS_TERMINAL_ASSIGNMENT_UPDATED',
      storeId: storeId,
    );
    if (employee != null) {
      _syncAccessRecord(
        'employees',
        employee.id,
        employee.toJson(),
        'EMPLOYEE_POS_ASSIGNMENT_UPDATED',
        storeId: storeId,
      );
    }
    return true;
  }

  void unassignEmployeeFromPos(String employeeId) {
    for (final terminal in terminals.where((p) => p.employeeId == employeeId)) {
      terminal.employeeId = null;
    }
    for (final employee in employees.where((e) => e.id == employeeId)) {
      employee.assignedPosId = null;
    }
    notifyListeners();
  }

  void addOwner(StoreOwnerAccount account) {
    if (!isAdmin) return;
    ownerAccounts.add(account);
    notifyListeners();
  }

  bool saveOwnerAndStore({
    required StoreOwnerAccount account,
    required String storeName,
    required String storePhone,
  }) {
    if (!isAdmin || storeName.trim().isEmpty) return false;
    final duplicate = ownerAccounts.any(
      (existing) =>
          existing.id != account.id &&
          (existing.email.toLowerCase() == account.email.toLowerCase() ||
              existing.username.toLowerCase() ==
                  account.username.toLowerCase()),
    );
    if (duplicate) return false;
    final ownerIndex = ownerAccounts.indexWhere((a) => a.id == account.id);
    if (ownerIndex == -1) {
      ownerAccounts.add(account);
    } else {
      ownerAccounts[ownerIndex] = account;
    }
    final existingStore = stores
        .where((store) => store.ownerId == account.id)
        .firstOrNull;
    if (existingStore == null) {
      final storeId = 'store-${DateTime.now().microsecondsSinceEpoch}';
      stores.add(
        Store(
          id: storeId,
          name: storeName.trim(),
          address: account.address,
          phone: storePhone.trim(),
          ownerId: account.id,
        ),
      );
      posCounts[storeId] = 1;
      terminals.add(
        PosTerminal(id: 'pos-$storeId-1', storeId: storeId, name: 'POS-1'),
      );
    } else {
      existingStore.name = storeName.trim();
      existingStore.address = account.address;
      existingStore.phone = storePhone.trim();
    }
    ownerNotifications
        .putIfAbsent(account.id, () => [])
        .add('Owner and store profile saved by Admin and synchronized.');
    final savedStore = stores
        .where((store) => store.ownerId == account.id)
        .firstOrNull;
    if (savedStore != null) {
      unawaited(
        FirebaseService.upsertRootDocument(
          collection: 'owners',
          documentId: account.id,
          data: {
            'id': account.id,
            'email': account.email,
            'displayName': account.fullName,
            'username': account.username,
            'active': account.active,
            'assignedStoreIds': stores
                .where((store) => store.ownerId == account.id)
                .map((store) => store.id)
                .toList(),
          },
        ),
      );
      unawaited(
        FirebaseService.upsertRootDocument(
          collection: 'stores',
          documentId: savedStore.id,
          data: savedStore.toJson(),
        ),
      );
      for (final terminal in terminals.where(
        (item) => item.storeId == savedStore.id,
      )) {
        _syncAccessRecord(
          'pos_terminals',
          terminal.id,
          terminal.toJson(),
          'POS_TERMINAL_SYNCED',
          storeId: savedStore.id,
        );
      }
    }
    if (adminSettings.firebaseEnabled && AppBuildConfig.firebaseEnabled) {
      adminNotifications.add(
        'Owner/store profile synchronization queued for ${account.email}.',
      );
    }
    notifyListeners();
    return true;
  }

  void updateOwner(StoreOwnerAccount account) {
    if (!isAdmin) return;
    final i = ownerAccounts.indexWhere((a) => a.id == account.id);
    if (i >= 0) ownerAccounts[i] = account;
    notifyListeners();
  }

  void deleteOwner(String id) {
    if (!isAdmin) return;
    ownerAccounts.removeWhere((a) => a.id == id);
    notifyListeners();
  }

  void createPosUpgradeRequest({
    required String storeId,
    required int requestedCount,
    String requestedPosName = '',
    String paymentMethod = 'MANUAL',
    String paymentReference = '',
    String proofImagePath = '',
    String paymentBankName = '',
  }) {
    final current = currentUser;
    final store = stores.where((item) => item.id == storeId).firstOrNull;
    if (current == null ||
        current.isAdmin ||
        store == null ||
        !ownerStores.any((item) => item.id == storeId) ||
        !hasPermission('UPGRADE_POS_PRICING') ||
        requestedCount < 2 ||
        requestedCount <= (posCounts[storeId] ?? 1) ||
        paymentRequests.any(
          (item) =>
              item.storeId == storeId &&
              item.requestType == 'POS_UPGRADE' &&
              item.status == 'PENDING',
        )) {
      return;
    }
    final extra = requestedCount - (posCounts[storeId] ?? 1);
    final request = PaymentRequest(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      storeId: storeId,
      amount: extra * posAddonPrice,
      description: 'POS upgrade: $extra add-on POS for $storeId',
      requestedPosCount: requestedCount,
      requestType: 'POS_UPGRADE',
      targetStoreId: storeId,
      requestedPosName: requestedPosName.trim(),
      paymentMethod: paymentMethod,
      paymentReference: paymentReference.trim(),
      proofImagePath: proofImagePath,
      paymentBankName: paymentBankName,
      paymentAt: DateTime.now(),
    );
    paymentRequests.add(request);
    unawaited(FirebaseService.savePaymentRequest(request));
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: storeId,
        actorId: currentUser?.accountId ?? storeId,
        actorRole: currentRoleName.isEmpty ? 'Store Owner' : currentRoleName,
        type: 'POS_UPGRADE_REQUESTED',
        payload: request.toJson(),
      ),
    );
    adminNotifications.add(
      'POS upgrade payment submitted for $storeId: $paymentMethod${paymentReference.trim().isEmpty ? '' : ' / ${paymentReference.trim()}'}',
    );
    notifyListeners();
  }

  void setPosAddonPrice(double value) {
    if (value < 0) return;
    posAddonPrice = value;
    notifyListeners();
  }

  void setStoreAddonPrice(double value) {
    if (value < 0) return;
    storeAddonPrice = value;
    notifyListeners();
  }

  void saveAdminSettings({
    required String appName,
    required String address,
    required String email,
    String? smtpHost,
    int? smtpPort,
    String? smtpUsername,
    String? smtpPassword,
    bool? notifyNewRegistrations,
    bool? registrationNotificationRequired,
    bool? smtpEnabled,
    bool? firebaseEnabled,
    bool? inventoryEnabled,
    bool? ecommerceKioskEnabled,
    bool? barcodeQrLabelsEnabled,
    bool? weighingScaleEnabled,
    bool? customerDisplayEnabled,
    bool? purchasingEnabled,
    bool? giftChequesEnabled,
    bool? warehousesEnabled,
    bool? accountingJournalEnabled,
    bool? loyaltyCustomersEnabled,
    bool? loyaltyCustomerFeatureEnabled,
    bool? seniorPwdFeatureEnabled,
    bool? customerCreditsFeatureEnabled,
    bool? hrPayrollEnabled,
    Map<String, String>? moduleAssignments,
  }) {
    adminSettings.appName = appName;
    adminSettings.address = address;
    adminSettings.emailAddress = email;
    if (smtpHost != null) adminSettings.smtpHost = smtpHost;
    if (smtpPort != null) adminSettings.smtpPort = smtpPort;
    if (smtpUsername != null) adminSettings.smtpUsername = smtpUsername;
    if (smtpPassword != null) adminSettings.smtpPassword = smtpPassword;
    if (notifyNewRegistrations != null) {
      adminSettings.notifyNewRegistrations = notifyNewRegistrations;
    }
    if (registrationNotificationRequired != null) {
      adminSettings.registrationNotificationRequired =
          registrationNotificationRequired;
    }
    if (smtpEnabled != null) adminSettings.smtpEnabled = smtpEnabled;
    if (firebaseEnabled != null) {
      adminSettings.firebaseEnabled = firebaseEnabled;
    }
    if (inventoryEnabled != null)
      adminSettings.inventoryEnabled = inventoryEnabled;
    if (ecommerceKioskEnabled != null)
      adminSettings.ecommerceKioskEnabled = ecommerceKioskEnabled;
    if (barcodeQrLabelsEnabled != null)
      adminSettings.barcodeQrLabelsEnabled = barcodeQrLabelsEnabled;
    if (weighingScaleEnabled != null)
      adminSettings.weighingScaleEnabled = weighingScaleEnabled;
    if (customerDisplayEnabled != null)
      adminSettings.customerDisplayEnabled = customerDisplayEnabled;
    if (purchasingEnabled != null)
      adminSettings.purchasingEnabled = purchasingEnabled;
    if (giftChequesEnabled != null)
      adminSettings.giftChequesEnabled = giftChequesEnabled;
    if (warehousesEnabled != null)
      adminSettings.warehousesEnabled = warehousesEnabled;
    if (accountingJournalEnabled != null)
      adminSettings.accountingJournalEnabled = accountingJournalEnabled;
    if (loyaltyCustomersEnabled != null)
      adminSettings.loyaltyCustomersEnabled = loyaltyCustomersEnabled;
    if (loyaltyCustomerFeatureEnabled != null)
      adminSettings.loyaltyCustomerFeatureEnabled =
          loyaltyCustomerFeatureEnabled;
    if (seniorPwdFeatureEnabled != null)
      adminSettings.seniorPwdFeatureEnabled = seniorPwdFeatureEnabled;
    if (customerCreditsFeatureEnabled != null)
      adminSettings.customerCreditsFeatureEnabled =
          customerCreditsFeatureEnabled;
    if (hrPayrollEnabled != null)
      adminSettings.hrPayrollEnabled = hrPayrollEnabled;
    if (moduleAssignments != null) {
      adminSettings.moduleAssignments = Map<String, String>.from(
        moduleAssignments,
      );
    }
    unawaited(_saveAdminModuleSettingsLocally());
    if (adminSettings.firebaseEnabled && AppBuildConfig.firebaseEnabled) {
      final ownerIds = <String>{
        ...ownerAccounts.map((owner) => owner.id),
        ...stores.map((store) => store.ownerId),
      }..removeWhere((id) => id.trim().isEmpty);
      for (final ownerId in ownerIds) {
        unawaited(
          FirebaseService.saveModuleConfig(
            ownerId: ownerId,
            updatedBy: currentUser?.accountId ?? 'admin',
            values: {
              'inventoryEnabled': adminSettings.inventoryEnabled,
              'ecommerceKioskEnabled': adminSettings.ecommerceKioskEnabled,
              'barcodeQrLabelsEnabled': adminSettings.barcodeQrLabelsEnabled,
              'weighingScaleEnabled': adminSettings.weighingScaleEnabled,
              'customerDisplayEnabled': adminSettings.customerDisplayEnabled,
              'purchasingEnabled': adminSettings.purchasingEnabled,
              'giftChequesEnabled': adminSettings.giftChequesEnabled,
              'warehousesEnabled': adminSettings.warehousesEnabled,
              'accountingJournalEnabled':
                  adminSettings.accountingJournalEnabled,
              'loyaltyCustomersEnabled': adminSettings.loyaltyCustomersEnabled,
              'loyaltyCustomerFeatureEnabled':
                  adminSettings.loyaltyCustomerFeatureEnabled,
              'seniorPwdFeatureEnabled': adminSettings.seniorPwdFeatureEnabled,
              'customerCreditsFeatureEnabled':
                  adminSettings.customerCreditsFeatureEnabled,
              'hrPayrollEnabled': adminSettings.hrPayrollEnabled,
              'moduleAssignments': adminSettings.moduleAssignments,
            },
          ),
        );
      }
      adminNotifications.add(
        'Owner module access configuration synchronized through Firebase-ready channel.',
      );
    }
    notifyListeners();
  }

  Future<void> _saveAdminModuleSettingsLocally() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/admin_owner_modules.json');
      await file.writeAsString(
        jsonEncode({
          'inventoryEnabled': adminSettings.inventoryEnabled,
          'ecommerceKioskEnabled': adminSettings.ecommerceKioskEnabled,
          'barcodeQrLabelsEnabled': adminSettings.barcodeQrLabelsEnabled,
          'weighingScaleEnabled': adminSettings.weighingScaleEnabled,
          'customerDisplayEnabled': adminSettings.customerDisplayEnabled,
          'purchasingEnabled': adminSettings.purchasingEnabled,
          'giftChequesEnabled': adminSettings.giftChequesEnabled,
          'warehousesEnabled': adminSettings.warehousesEnabled,
          'accountingJournalEnabled': adminSettings.accountingJournalEnabled,
          'loyaltyCustomersEnabled': adminSettings.loyaltyCustomersEnabled,
          'loyaltyCustomerFeatureEnabled':
              adminSettings.loyaltyCustomerFeatureEnabled,
          'seniorPwdFeatureEnabled': adminSettings.seniorPwdFeatureEnabled,
          'customerCreditsFeatureEnabled':
              adminSettings.customerCreditsFeatureEnabled,
          'hrPayrollEnabled': adminSettings.hrPayrollEnabled,
          'moduleAssignments': adminSettings.moduleAssignments,
        }),
        flush: true,
      );
    } catch (_) {}
  }

  Future<void> _loadAdminModuleSettingsLocally() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/admin_owner_modules.json');
      if (!await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return;
      adminSettings.inventoryEnabled =
          data['inventoryEnabled'] as bool? ?? adminSettings.inventoryEnabled;
      adminSettings.ecommerceKioskEnabled =
          data['ecommerceKioskEnabled'] as bool? ??
          adminSettings.ecommerceKioskEnabled;
      adminSettings.barcodeQrLabelsEnabled =
          data['barcodeQrLabelsEnabled'] as bool? ??
          adminSettings.barcodeQrLabelsEnabled;
      adminSettings.weighingScaleEnabled =
          data['weighingScaleEnabled'] as bool? ??
          adminSettings.weighingScaleEnabled;
      adminSettings.customerDisplayEnabled =
          data['customerDisplayEnabled'] as bool? ??
          adminSettings.customerDisplayEnabled;
      adminSettings.purchasingEnabled =
          data['purchasingEnabled'] as bool? ?? adminSettings.purchasingEnabled;
      adminSettings.giftChequesEnabled =
          data['giftChequesEnabled'] as bool? ??
          adminSettings.giftChequesEnabled;
      adminSettings.warehousesEnabled =
          data['warehousesEnabled'] as bool? ?? adminSettings.warehousesEnabled;
      adminSettings.accountingJournalEnabled =
          data['accountingJournalEnabled'] as bool? ??
          adminSettings.accountingJournalEnabled;
      adminSettings.loyaltyCustomersEnabled =
          data['loyaltyCustomersEnabled'] as bool? ??
          adminSettings.loyaltyCustomersEnabled;
      adminSettings.loyaltyCustomerFeatureEnabled =
          data['loyaltyCustomerFeatureEnabled'] as bool? ??
          adminSettings.loyaltyCustomerFeatureEnabled;
      adminSettings.seniorPwdFeatureEnabled =
          data['seniorPwdFeatureEnabled'] as bool? ??
          adminSettings.seniorPwdFeatureEnabled;
      adminSettings.customerCreditsFeatureEnabled =
          data['customerCreditsFeatureEnabled'] as bool? ??
          adminSettings.customerCreditsFeatureEnabled;
      adminSettings.hrPayrollEnabled =
          data['hrPayrollEnabled'] as bool? ?? adminSettings.hrPayrollEnabled;
      final assignments = data['moduleAssignments'];
      if (assignments is Map)
        adminSettings.moduleAssignments = assignments.map(
          (key, value) => MapEntry(key.toString(), value.toString()),
        );
      notifyListeners();
    } catch (_) {}
  }

  void recordPosActivity() {
    lastPosActivity = DateTime.now();
    if (!posLocked) return;
    notifyListeners();
  }

  bool unlockPos(String pin) {
    final normalized = pin.trim();
    final valid = employees.any(
      (e) => e.assignedStoreId == currentStore?.id && e.password == normalized,
    );
    if (!valid) return false;
    posLocked = false;
    lastPosActivity = DateTime.now();
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
    return true;
  }

  void lockPos() {
    posLocked = true;
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
  }

  bool unlockPosWithCard(String cardNumber) {
    final normalized = cardNumber.trim().toUpperCase();
    if (normalized.isEmpty) return false;
    final valid = employees.any(
      (e) =>
          e.assignedStoreId == currentStore?.id &&
          e.rfidCardNumber.trim().toUpperCase() == normalized,
    );
    if (!valid) return false;
    posLocked = false;
    lastPosActivity = DateTime.now();
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
    return true;
  }

  RefundAuthorization? authorizeRefund({String? pin, String? cardNumber}) {
    if (currentStore == null) return null;
    final normalizedPin = pin?.trim() ?? '';
    final normalizedCard = cardNumber?.trim().toUpperCase() ?? '';
    final employee = employees.where((employee) {
      if (employee.assignedStoreId != currentStore!.id) return false;
      final credentialMatches = normalizedPin.isNotEmpty
          ? employee.password == normalizedPin
          : normalizedCard.isNotEmpty &&
                employee.rfidCardNumber.trim().toUpperCase() == normalizedCard;
      if (!credentialMatches) return false;
      final role = employee.role.trim().toLowerCase();
      final configuredRole = roles
          .where((item) => item.name.trim().toLowerCase() == role)
          .firstOrNull;
      return role == 'supervisor' ||
          role == 'manager' ||
          configuredRole?.has('REFUNDS') == true;
    }).firstOrNull;
    if (employee != null) {
      return RefundAuthorization(
        approverId: employee.id,
        approverName: employee.fullName,
        approverRole: employee.role,
        method: normalizedPin.isNotEmpty ? 'PIN/PASSWORD' : 'NFC/RFID',
      );
    }
    final owner = ownerAccounts.where((account) {
      final ownsBranch = stores.any(
        (store) => store.id == currentStore!.id && store.ownerId == account.id,
      );
      final credentialMatches = normalizedPin.isNotEmpty
          ? account.password == normalizedPin
          : normalizedCard.isNotEmpty &&
                account.rfidCardNumber.trim().toUpperCase() == normalizedCard;
      return account.active && ownsBranch && credentialMatches;
    }).firstOrNull;
    if (owner != null) {
      return RefundAuthorization(
        approverId: owner.id,
        approverName: owner.fullName,
        approverRole: owner.accessRole,
        method: normalizedPin.isNotEmpty ? 'PIN/PASSWORD' : 'NFC/RFID',
      );
    }
    return null;
  }

  Customer? findCustomerByLoyaltyCard(String cardNumber) {
    final normalized = cardNumber.trim().toUpperCase();
    if (normalized.isEmpty) return null;
    return customers
        .where(
          (customer) =>
              customer.rfidCardNumber.trim().toUpperCase() == normalized,
        )
        .firstOrNull;
  }

  Customer? findCustomerByLoyaltyCardOrCode(String value) {
    final normalized = value.trim().toUpperCase();
    if (normalized.isEmpty) return null;
    return customers
        .where(
          (customer) =>
              customer.rfidCardNumber.trim().toUpperCase() == normalized ||
              customer.loyaltyCode.trim().toUpperCase() == normalized,
        )
        .firstOrNull;
  }

  void savePrinterTemplate({
    required String name,
    required String header,
    required String footer,
    String logoData = '',
  }) {
    printerTemplate.name = name;
    printerTemplate.header = header;
    printerTemplate.footer = footer;
    printerTemplate.logoData = logoData;
    final storeId = currentStore?.id;
    if (storeId != null && storeId.isNotEmpty) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: storeId,
          collection: 'store_settings',
          documentId: 'printer_template',
          data: {
            'name': name,
            'header': header,
            'footer': footer,
            'logoData': logoData,
          },
        ),
      );
    }
    notifyListeners();
  }

  Future<bool> testRouterOsConnection() async {
    try {
      final voucher = await RouterOsVoucherService.createVoucher(
        settings: routerOsSettings,
        receiptNumber: 'TEST-${DateTime.now().millisecondsSinceEpoch}',
      );
      routerOsMessage =
          'RouterOS connection successful. Test voucher ${voucher.username} created.';
      notifyListeners();
      return true;
    } catch (error) {
      routerOsMessage = 'RouterOS connection failed: $error';
      notifyListeners();
      return false;
    }
  }

  void addPosTerminal({required String storeId, required String name}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        terminals.any(
          (p) =>
              p.storeId == storeId &&
              p.name.toLowerCase() == trimmed.toLowerCase(),
        )) {
      return;
    }
    terminals.add(
      PosTerminal(
        id: 'pos-${DateTime.now().microsecondsSinceEpoch}',
        storeId: storeId,
        name: trimmed,
      ),
    );
    posCounts[storeId] = terminalsForStore(storeId).length;
    _syncAccessRecord(
      'pos_terminals',
      terminals.last.id,
      terminals.last.toJson(),
      'POS_TERMINAL_CREATED',
      storeId: storeId,
    );
    notifyListeners();
  }

  // --- Store Operations---
  bool createStoreForOwner({
    required String name,
    required String address,
    required String phone,
    String country = 'Philippines',
    int terminalCount = 1,
  }) {
    final owner = currentUser;
    if (owner == null || owner.isAdmin || name.trim().isEmpty) return false;
    final ownerId = currentStore?.ownerId ?? owner.accountId;
    final storeId = 'store-${DateTime.now().microsecondsSinceEpoch}';
    final store = Store(
      id: storeId,
      name: name.trim(),
      address: address.trim(),
      phone: phone.trim(),
      country: country.trim().isEmpty ? 'Philippines' : country.trim(),
      ownerId: ownerId,
      active: true,
    );
    stores.add(store);
    final count = terminalCount.clamp(1, 100).toInt();
    posCounts[storeId] = count;
    for (var i = 1; i <= count; i++) {
      final terminal = PosTerminal(
        id: 'pos-$storeId-$i',
        storeId: storeId,
        name: 'POS-$i',
        active: true,
      );
      terminals.add(terminal);
      _syncAccessRecord(
        'pos_terminals',
        terminal.id,
        terminal.toJson(),
        'POS_TERMINAL_CREATED_WITH_STORE',
        storeId: storeId,
      );
    }
    unawaited(
      FirebaseService.upsertRootDocument(
        collection: 'stores',
        documentId: store.id,
        data: store.toJson(),
      ),
    );
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: store.id,
        actorId: owner.accountId,
        actorRole: currentRoleName,
        type: 'STORE_CREATED_BY_OWNER',
        payload: {
          'storeId': store.id,
          'ownerId': store.ownerId,
          'terminalCount': count,
        },
      ),
    );
    currentStore = store;
    notifyListeners();
    return true;
  }

  void addStore(Store s) {
    if (!isAdmin) return;
    stores.add(s);
    unawaited(
      FirebaseService.upsertRootDocument(
        collection: 'stores',
        documentId: s.id,
        data: s.toJson(),
      ),
    );
    _syncAccessRecord(
      'store_metadata',
      s.id,
      s.toJson(),
      'STORE_CREATED',
      storeId: s.id,
    );
    notifyListeners();
  }

  void editStore(
    String id,
    String name,
    String address,
    String phone, {
    String? country,
  }) {
    if (!isAdmin && currentUser?.assignedStoreId != id) return;
    int idx = stores.indexWhere((element) => element.id == id);
    if (idx != -1) {
      stores[idx].name = name;
      stores[idx].address = address;
      stores[idx].phone = phone;
      if (country != null && country.trim().isNotEmpty) {
        stores[idx].country = country.trim();
      }
      unawaited(
        FirebaseService.upsertRootDocument(
          collection: 'stores',
          documentId: stores[idx].id,
          data: stores[idx].toJson(),
        ),
      );
      _syncAccessRecord(
        'store_metadata',
        stores[idx].id,
        stores[idx].toJson(),
        'STORE_UPDATED',
        storeId: stores[idx].id,
      );
      notifyListeners();
    }
  }

  void deleteStore(String id) {
    if (!isAdmin || stores.length <= 1) return;
    stores.removeWhere((element) => element.id == id);
    if (currentStore?.id == id && stores.isNotEmpty) {
      currentStore = stores.first;
    }
    notifyListeners();
  }

  // --- Role Operations ---
  void addRole(Role r) {
    if (currentUser == null || r.name.trim().isEmpty) return;
    (isAdmin ? adminRoles : roles).add(r);
    if (!isAdmin && currentStore != null) {
      _syncAccessRecord(
        'roles',
        r.id,
        r.toJson(),
        'ROLE_CREATED',
        storeId: currentStore!.id,
      );
    }
    notifyListeners();
  }

  void editRole(String id, String name, List<String> perms) {
    if (currentUser == null) return;
    final target = isAdmin ? adminRoles : roles;
    int idx = target.indexWhere((element) => element.id == id);
    if (idx != -1) {
      target[idx].name = name;
      target[idx].permissions = perms;
      if (!isAdmin && currentStore != null) {
        _syncAccessRecord(
          'roles',
          target[idx].id,
          target[idx].toJson(),
          'ROLE_UPDATED',
          storeId: currentStore!.id,
        );
      }
      notifyListeners();
    }
  }

  void deleteRole(String id) {
    if (currentUser == null) return;
    final target = isAdmin ? adminRoles : roles;
    target.removeWhere(
      (element) => element.id == id && element.name != 'Store Owner',
    );
    notifyListeners();
  }

  // --- Category Operations ---
  void addCategory(Category c) {
    categories.add(c);
    notifyListeners();
  }

  void editCategory(String id, String name) {
    int idx = categories.indexWhere((element) => element.id == id);
    if (idx != -1) {
      categories[idx].name = name;
      notifyListeners();
    }
  }

  void deleteCategory(String id) {
    categories.removeWhere((element) => element.id == id);
    for (var p in products) {
      if (p.categoryId == id) p.categoryId = '';
    }
    notifyListeners();
  }

  // --- Discount Operations ---
  void addDiscount(Discount d) {
    discounts.add(d);
    notifyListeners();
  }

  void editDiscount(String id, String name, double pct) {
    int idx = discounts.indexWhere((element) => element.id == id);
    if (idx != -1) {
      discounts[idx].name = name;
      discounts[idx].percentage = pct;
      notifyListeners();
    }
  }

  void deleteDiscount(String id) {
    discounts.removeWhere((element) => element.id == id);
    for (var p in products) {
      if (p.discountId == id) p.discountId = null;
    }
    notifyListeners();
  }

  // --- Product Operations ---
  void addProduct(Product p) {
    if (!hasPermission('PRODUCTS_EDIT')) return;
    products.add(p);
    notifyListeners();
    _syncProductRecordToStores(
      p,
      'PRODUCT_CREATED',
      storeIds: p.catalogStoreIds.isEmpty ? null : p.catalogStoreIds,
    );
  }

  void editProduct(Product updated) {
    if (!hasPermission('PRODUCTS_EDIT')) return;
    int idx = products.indexWhere((element) => element.id == updated.id);
    if (idx != -1) {
      final previous = products[idx];
      final ownerStores = isAdmin
          ? stores
          : stores.where((store) => store.ownerId == currentStore?.ownerId);
      final previousScope = previous.catalogStoreIds.isEmpty
          ? ownerStores.map((store) => store.id).toSet()
          : previous.catalogStoreIds;
      final nextScope = updated.catalogStoreIds.isEmpty
          ? ownerStores.map((store) => store.id).toSet()
          : updated.catalogStoreIds;
      products[idx] = updated;
      notifyListeners();
      _syncProductRecordToStores(
        updated,
        'PRODUCT_UPDATED',
        storeIds: {...previousScope, ...nextScope},
      );
    }
  }

  void _syncProductRecordToStores(
    Product product,
    String eventType, {
    Iterable<String>? storeIds,
  }) {
    final ownerId = currentStore?.ownerId;
    final targets = storeIds == null && isAdmin
        ? stores
        : storeIds == null
        ? stores.where((store) => store.ownerId == ownerId)
        : stores.where((store) => storeIds.contains(store.id));
    final scopedUnitStock = product.stockByStore.isNotEmpty;
    final legacyUnitStock = product.stock;
    final scopedWeightStock = product.stockWeightByStore.isNotEmpty;
    final legacyWeightStock = product.stockWeightKg;
    for (final store in targets) {
      final branchStock =
          product.stockByStore[store.id] ??
          (scopedUnitStock ? 0 : legacyUnitStock);
      final branchWeightStock =
          product.stockWeightByStore[store.id] ??
          (scopedWeightStock ? 0 : legacyWeightStock);
      product.stockByStore[store.id] = branchStock;
      product.stockWeightByStore[store.id] = branchWeightStock;
      final branchData = product.toJson();
      branchData['stock'] = branchStock;
      branchData['stockByStore'] = {store.id: branchStock};
      branchData['stockWeightKg'] = branchWeightStock;
      branchData['stockWeightByStore'] = {store.id: branchWeightStock};
      branchData['catalogStoreIds'] = product.catalogStoreIds.toList();
      branchData['deleted'] = false;
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: store.id,
          collection: 'products',
          documentId: product.id,
          data: branchData,
        ),
      );
      unawaited(
        FirebaseService.writeSyncEvent(
          storeId: store.id,
          actorId: currentUser?.accountId ?? '',
          actorRole: currentRoleName,
          type: eventType,
          payload: branchData,
        ),
      );
    }
  }

  void deleteProduct(String id) {
    if (!hasPermission('PRODUCTS_EDIT')) return;
    final product = products.where((item) => item.id == id).firstOrNull;
    if (product != null) {
      final targets = isAdmin
          ? stores
          : stores.where((store) => store.ownerId == currentStore?.ownerId);
      for (final store in targets) {
        unawaited(
          FirebaseService.upsertStorePurchasingDocument(
            storeId: store.id,
            collection: 'products',
            documentId: product.id,
            data: {'id': product.id, 'deleted': true},
          ),
        );
      }
    }
    products.removeWhere((element) => element.id == id);
    notifyListeners();
  }

  // --- Loyalty, employees, payments, and analytics ---
  Customer? findCustomerByQrOrCode(String value) {
    final parts = value.trim().split('|');
    final code = parts.length >= 2 ? parts[1] : value.trim();
    return findCustomerByCode(code);
  }

  Customer? findCustomerByCode(String code) =>
      customers.cast<Customer?>().firstWhere(
        (c) => c!.loyaltyCode.toLowerCase() == code.trim().toLowerCase(),
        orElse: () => null,
      );
  void saveCustomer(Customer customer) {
    if (!hasPermission('LOYALTY_CUSTOMERS')) return;
    final i = customers.indexWhere((c) => c.id == customer.id);
    if (i == -1) {
      customers.add(customer);
    } else {
      customers[i] = customer;
    }
    unawaited(_queueCustomerProfilesPersistence());
    if (!_applyingRemoteSync && currentStore != null) {
      final cloudCustomer = customer.toCloudJson();
      _syncPurchasing(
        'loyalty_customers',
        customer.id,
        cloudCustomer,
        'LOYALTY_CUSTOMER_SAVED',
      );
    }
    if (!_applyingRemoteSync) {
      unawaited(
        _persistJsonLine('customer_credit_ledger.jsonl', {
          'customerId': customer.id,
          'amount': customer.customerCredit,
          'balance': customer.customerCredit,
          'event': 'PROFILE_SAVED',
          'createdAt': DateTime.now().toIso8601String(),
        }),
      );
    }
    notifyListeners();
  }

  Future<void> _loadCustomerProfilesLocally() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/customer_profiles.json');
      if (!await file.exists()) return;
      final rows = jsonDecode(await file.readAsString());
      if (rows is! List) return;
      for (final row in rows.whereType<Map>()) {
        final customer = Customer.fromJson(Map<String, dynamic>.from(row));
        if (customer.id.isEmpty) continue;
        final index = customers.indexWhere((item) => item.id == customer.id);
        if (index < 0)
          customers.add(customer);
        else
          customers[index] = customer;
      }
      notifyListeners();
      _scheduleCartSnapshotRestore();
    } catch (_) {}
  }

  Future<void> _queueCustomerProfilesPersistence() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final rows = jsonEncode(
        customers.map((customer) => customer.toJson()).toList(),
      );
      await File('${directory.path}/customer_profiles.json')
          .writeAsString(rows, flush: true);
    } catch (_) {}
  }

  Future<void> _loadPaymentMethodsLocally() async {
    try {
      final storeId = currentStore?.id;
      if (storeId == null || storeId.isEmpty) return;
      cashPaymentEnabled = true;
      mayaPaymentEnabled = true;
      giftChequePaymentEnabled = true;
      customerCreditsPaymentEnabled = true;
      final directory = await getApplicationDocumentsDirectory();
      final key = base64Url.encode(utf8.encode(storeId)).replaceAll('=', '');
      final file = File('${directory.path}/pos_payment_methods_$key.json');
      if (!await file.exists() || currentStore?.id != storeId) return;
      final data = jsonDecode(await file.readAsString());
      if (data is Map && currentStore?.id == storeId) {
        cashPaymentEnabled = data['cash'] as bool? ?? true;
        mayaPaymentEnabled = data['maya'] as bool? ?? true;
        giftChequePaymentEnabled = data['giftCheque'] as bool? ?? true;
        customerCreditsPaymentEnabled =
            data['customerCredits'] as bool? ?? true;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> savePaymentMethod(String key, bool enabled) async {
    switch (key) {
      case 'cash':
        cashPaymentEnabled = enabled;
        break;
      case 'maya':
        mayaPaymentEnabled = enabled;
        break;
      case 'giftCheque':
        giftChequePaymentEnabled = enabled;
        break;
      case 'customerCredits':
        customerCreditsPaymentEnabled = enabled;
        break;
    }
    final storeId = currentStore?.id;
    if (storeId != null && storeId.isNotEmpty) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: storeId,
          collection: 'store_settings',
          documentId: 'pos_payment_methods',
          data: {
            'cash': cashPaymentEnabled,
            'maya': mayaPaymentEnabled,
            'giftCheque': giftChequePaymentEnabled,
            'customerCredits': customerCreditsPaymentEnabled,
          },
        ),
      );
    }
    notifyListeners();
    try {
      if (storeId != null && storeId.isNotEmpty) {
        final directory = await getApplicationDocumentsDirectory();
        final key = base64Url.encode(utf8.encode(storeId)).replaceAll('=', '');
        await File('${directory.path}/pos_payment_methods_$key.json')
            .writeAsString(
              jsonEncode({
                'cash': cashPaymentEnabled,
                'maya': mayaPaymentEnabled,
                'giftCheque': giftChequePaymentEnabled,
                'customerCredits': customerCreditsPaymentEnabled,
              }),
              flush: true,
            );
      }
    } catch (_) {}
  }

  void addLoyaltyCategory(LoyaltyCategory category) {
    if (!hasPermission('LOYALTY_CUSTOMERS')) return;
    loyaltyCategories.add(category);
    if (currentStore != null) {
      _syncPurchasing(
        'loyalty_categories',
        category.id,
        category.toJson(),
        'LOYALTY_CATEGORY_CREATED',
      );
    }
    notifyListeners();
  }

  void updateLoyaltyCategory(LoyaltyCategory category) {
    if (!hasPermission('LOYALTY_CUSTOMERS')) return;
    final i = loyaltyCategories.indexWhere((c) => c.id == category.id);
    if (i != -1) {
      loyaltyCategories[i] = category;
      if (currentStore != null) {
        _syncPurchasing(
          'loyalty_categories',
          category.id,
          category.toJson(),
          'LOYALTY_CATEGORY_UPDATED',
        );
      }
    }
    notifyListeners();
  }

  void addEmployee(Employee employee) {
    employees.add(employee);
    notifyListeners();
  }

  void updateEmployee(Employee employee) {
    final i = employees.indexWhere((e) => e.id == employee.id);
    if (i != -1) employees[i] = employee;
    notifyListeners();
  }

  void createPaymentRequest({
    required String storeId,
    required double amount,
    required String description,
    String? requestedStoreName,
    String? requestedStoreAddress,
    String? requestedStorePhone,
    int requestedPosCount = 1,
    String requestType = 'BRANCH',
    String? targetStoreId,
    double requestedStorageMb = 0.0,
    String paymentMethod = 'MANUAL',
    String paymentReference = '',
    String proofImagePath = '',
    String paymentBankName = '',
    DateTime? paymentAt,
  }) {
    final current = currentUser;
    final store = stores.where((item) => item.id == storeId).firstOrNull;
    if (current == null ||
        store == null ||
        (!current.isAdmin && !ownerStores.any((item) => item.id == storeId)) ||
        amount <= 0 ||
        requestedPosCount < 1 ||
        paymentRequests.any(
          (item) =>
              item.storeId == storeId &&
              item.requestType == requestType &&
              item.status == 'PENDING',
        )) {
      return;
    }
    final request = PaymentRequest(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      storeId: storeId,
      amount: amount,
      description: description,
      requestedStoreName: requestedStoreName,
      requestedStoreAddress: requestedStoreAddress,
      requestedStorePhone: requestedStorePhone,
      requestedPosCount: requestedPosCount,
      requestType: requestType,
      targetStoreId: targetStoreId,
      requestedStorageMb: requestedStorageMb,
      paymentMethod: paymentMethod,
      paymentReference: paymentReference.trim(),
      proofImagePath: proofImagePath,
      paymentBankName: paymentBankName,
      paymentAt: paymentAt,
    );
    paymentRequests.add(request);
    unawaited(FirebaseService.savePaymentRequest(request));
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: storeId,
        actorId: currentUser?.accountId ?? storeId,
        actorRole: currentRoleName.isEmpty ? 'Store Owner' : currentRoleName,
        type: requestType == 'BRANCH'
            ? 'BRANCH_UPGRADE_REQUESTED'
            : 'PAYMENT_REQUESTED',
        payload: request.toJson(),
      ),
    );
    adminNotifications.add(
      '$requestType payment submitted for $storeId: $paymentMethod${paymentReference.trim().isEmpty ? '' : ' / ${paymentReference.trim()}'}',
    );
    notifyListeners();
  }

  void createStorageSubscriptionRequest({
    required double megabytes,
    required String paymentMethod,
    required String paymentReference,
    String proofImagePath = '',
    String paymentBankName = '',
  }) {
    final account = currentOwnerAccount;
    if (account == null || megabytes <= 0) return;
    createPaymentRequest(
      storeId: currentUser?.assignedStoreId ?? '',
      amount: megabytes * storageSettings.subscriptionPricePerMb,
      description: 'Storage subscription: ${megabytes.toStringAsFixed(2)} MB',
      requestType: 'STORAGE_SUBSCRIPTION',
      requestedStorageMb: megabytes,
      paymentMethod: paymentMethod,
      paymentReference: paymentReference,
      proofImagePath: proofImagePath,
      paymentBankName: paymentBankName,
      paymentAt: DateTime.now(),
    );
  }

  void approvePayment(String id, bool approve) {
    if (!isAdmin) return;
    final p = paymentRequests.where((r) => r.id == id).firstOrNull;
    if (p == null || p.status != 'PENDING') return;
    p.status = approve ? 'APPROVED' : 'DECLINED';
    unawaited(FirebaseService.savePaymentRequest(p));
    final requestStore = stores
        .where((store) => store.id == p.storeId)
        .firstOrNull;
    final requestOwnerId = requestStore?.ownerId;
    if (requestOwnerId != null) {
      unawaited(
        FirebaseService.publishNotification(
          recipientId: requestOwnerId,
          text: '${p.requestType} request ${p.status.toLowerCase()}.',
          type: 'PAYMENT_REQUEST_${p.status}',
        ),
      );
    }
    if (approve && p.requestType == 'POS_UPGRADE' && p.targetStoreId != null) {
      _applyApprovedPosUpgrade(p, notify: false);
      adminNotifications.add(
        'POS upgrade approved for ${p.targetStoreId}; ${p.requestedPosCount} terminals are now active.',
      );
    } else if (approve && p.requestType == 'STORAGE_SUBSCRIPTION') {
      final store = stores.where((s) => s.id == p.storeId).firstOrNull;
      final owner = ownerAccounts
          .where((a) => a.id == (store?.ownerId ?? p.storeId))
          .firstOrNull;
      if (owner != null) {
        owner.storageQuotaMb += p.requestedStorageMb;
        adminNotifications.add(
          'Storage approved for ${owner.username}: ${p.requestedStorageMb.toStringAsFixed(2)} MB added.',
        );
      }
    } else if (approve && p.requestedStoreName != null) {
      final ownerStore = stores.where((s) => s.id == p.storeId).firstOrNull;
      final branch = Store(
        id: 's-${DateTime.now().microsecondsSinceEpoch}',
        name: p.requestedStoreName!,
        address: p.requestedStoreAddress ?? '',
        phone: p.requestedStorePhone ?? '',
        ownerId: ownerStore?.ownerId ?? p.storeId,
        proofImagePath: p.proofImagePath,
        paymentReference: p.paymentReference,
        paymentBankName: p.paymentBankName,
        paymentAt: p.paymentAt,
      );
      stores.add(branch);
      posCounts[branch.id] = p.requestedPosCount;
      for (var i = 1; i <= p.requestedPosCount; i++) {
        terminals.add(
          PosTerminal(
            id: 'pos-${branch.id}-$i',
            storeId: branch.id,
            name: 'POS-$i',
          ),
        );
        _syncAccessRecord(
          'pos_terminals',
          terminals.last.id,
          terminals.last.toJson(),
          'BRANCH_TERMINAL_CREATED',
          storeId: branch.id,
        );
      }
      unawaited(
        FirebaseService.upsertRootDocument(
          collection: 'stores',
          documentId: branch.id,
          data: branch.toJson(),
        ),
      );
    }
    notifyListeners();
  }

  void _applyApprovedPosUpgrade(PaymentRequest request, {bool notify = true}) {
    final storeId = request.targetStoreId;
    if (request.requestType != 'POS_UPGRADE' ||
        storeId == null ||
        request.requestedPosCount < 1)
      return;
    final existingCount = terminalsForStore(storeId).length;
    final oldCount =
        posCounts[storeId] ?? (existingCount < 1 ? 1 : existingCount);
    if (request.requestedPosCount <= oldCount) return;
    posCounts[storeId] = request.requestedPosCount;
    for (var i = oldCount + 1; i <= request.requestedPosCount; i++) {
      final terminalId = 'pos-$storeId-$i';
      if (terminals.any((item) => item.id == terminalId)) continue;
      final terminal = PosTerminal(
        id: terminalId,
        storeId: storeId,
        name: i == oldCount + 1 && request.requestedPosName.isNotEmpty
            ? request.requestedPosName
            : 'POS-$i',
      );
      terminals.add(terminal);
      _syncAccessRecord(
        'pos_terminals',
        terminal.id,
        terminal.toJson(),
        'POS_UPGRADE_TERMINAL_CREATED',
        storeId: storeId,
      );
    }
    if (notify) notifyListeners();
  }

  double get salesToday => sales
      .where(
        (s) =>
            s.createdAt.day == DateTime.now().day &&
            s.createdAt.month == DateTime.now().month &&
            s.createdAt.year == DateTime.now().year,
      )
      .fold(0, (sum, s) => sum + s.total);
  double get salesThisMonth => sales
      .where(
        (s) =>
            s.createdAt.year == DateTime.now().year &&
            s.createdAt.month == DateTime.now().month,
      )
      .fold(0, (sum, s) => sum + s.total);

  // --- POS Cart Computations ---
  double get cartSubtotal =>
      cart.fold<double>(0.0, (sum, item) => sum + item.baseTotal);

  SpecialDiscount? get activeSpecialDiscount {
    if (!adminSettings.seniorPwdFeatureEnabled) return null;
    final id = selectedCustomer?.specialDiscountId;
    if (id == null) return null;
    return specialDiscounts
        .where((discount) => discount.id == id && discount.active)
        .firstOrNull;
  }

  double get cartSpecialDiscount {
    final discount = activeSpecialDiscount;
    if (discount == null) return 0;
    final base = cartSubtotal - _productDiscountTotal;
    return base * discount.percentage / 100;
  }

  double get _productDiscountTotal {
    double totalD = 0;
    for (var item in cart) {
      if (item.product.discountId != null) {
        Discount? d = discounts.firstWhere(
          (element) => element.id == item.product.discountId,
          orElse: () => Discount(id: '', name: '', percentage: 0),
        );
        totalD += (item.baseTotal * (d.percentage / 100));
      }
    }
    return totalD;
  }

  double get cartTotalDiscount => _productDiscountTotal + cartSpecialDiscount;
  double get cartTaxTotal {
    final productDiscountedSubtotal = cartSubtotal - _productDiscountTotal;
    return cart.fold<double>(0, (sum, item) {
      final tax = taxes.where((t) => t.id == item.product.taxId).firstOrNull;
      if (tax == null) return sum;
      final discount =
          discounts
              .where((d) => d.id == item.product.discountId)
              .firstOrNull
              ?.percentage ??
          0;
      final afterProductDiscount =
          item.baseTotal - (item.baseTotal * discount / 100);
      final specialShare = productDiscountedSubtotal <= 0
          ? 0
          : cartSpecialDiscount *
                afterProductDiscount /
                productDiscountedSubtotal;
      final taxable = (afterProductDiscount - specialShare)
          .clamp(0, double.infinity)
          .toDouble();
      final taxAmount = tax.includedInPrice
          ? taxable * tax.rate / (100 + tax.rate)
          : taxable * tax.rate / 100;
      return sum + taxAmount;
    });
  }

  double get cartTaxAddedTotal {
    final productDiscountedSubtotal = cartSubtotal - _productDiscountTotal;
    return cart.fold<double>(0, (sum, item) {
      final tax = taxes.where((t) => t.id == item.product.taxId).firstOrNull;
      if (tax == null || tax.includedInPrice) return sum;
      final discount =
          discounts
              .where((d) => d.id == item.product.discountId)
              .firstOrNull
              ?.percentage ??
          0;
      final afterProductDiscount =
          item.baseTotal - (item.baseTotal * discount / 100);
      final specialShare = productDiscountedSubtotal <= 0
          ? 0
          : cartSpecialDiscount *
                afterProductDiscount /
                productDiscountedSubtotal;
      final taxable = (afterProductDiscount - specialShare)
          .clamp(0, double.infinity)
          .toDouble();
      return sum + taxable * tax.rate / 100;
    });
  }

  double get cartGrandTotal =>
      cartSubtotal - cartTotalDiscount + cartTaxAddedTotal;

  bool addToCart(Product p) {
    if (!hasPermission('POS_REGISTER')) return false;
    if (p.isWeightBased) return false;
    final idx = cart.indexWhere((element) => element.product.id == p.id);
    final inCart = idx == -1 ? 0 : cart[idx].baseUnitQuantity;
    if (p.stockForStore(currentStore?.id ?? '') < inCart + p.unitsPerSale) {
      return false;
    }
    if (idx != -1) {
      cart[idx].quantity++;
    } else {
      cart.add(CartItem(product: p));
    }
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
    return true;
  }

  bool addWeightedToCart(
    Product product,
    double weightKg, {
    String? parkedCartId,
  }) {
    if (!hasPermission('POS_REGISTER')) return false;
    if (!product.isWeightBased || !weightKg.isFinite || weightKg <= 0)
      return false;
    if (weightKg < product.minWeightKg ||
        weightKg > product.maxWeightKg ||
        weightKg > 20)
      return false;
    final increment = product.weightIncrementKg <= 0
        ? 0.001
        : product.weightIncrementKg;
    final steps = (weightKg / increment).round();
    if ((steps * increment - weightKg).abs() > 0.00001) return false;
    final target = parkedCartId == null
        ? null
        : parkedCarts.where((item) => item.id == parkedCartId).firstOrNull;
    if (parkedCartId != null && target == null) return false;
    final items = target?.items ?? cart;
    final existing = items
        .where((item) => item.product.id == product.id)
        .firstOrNull;
    final available =
        product.stockWeightForStore(currentStore?.id ?? '') +
        (existing?.weightKg ?? 0);
    if (available < weightKg) return false;
    items.removeWhere((item) => item.product.id == product.id);
    items.add(CartItem(product: product, quantity: 1, weightKg: weightKg));
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
    return true;
  }

  void removeFromCart(Product p) {
    int idx = cart.indexWhere((element) => element.product.id == p.id);
    if (idx != -1) {
      if (cart[idx].quantity > 1) {
        cart[idx].quantity--;
      } else {
        cart.removeAt(idx);
      }
      unawaited(_saveCartSessionSnapshot());
      notifyListeners();
    }
  }

  void clearCart({String? paymentStatus}) {
    final kioskOrder = activeKioskOrderId == null
        ? null
        : kioskOrderFor(activeKioskOrderId!);
    if (kioskOrder != null && kioskOrder.status == 'IN_POS') {
      kioskOrder.status = 'CANCELLED';
      _syncPurchasing(
        'kiosk_orders',
        kioskOrder.id,
        kioskOrder.toJson(),
        'KIOSK_ORDER_CANCELLED_IN_POS',
      );
    }
    cart.clear();
    selectedCustomer = null;
    activeKioskOrderId = null;
    currentOrderType = '';
    customerDisplayPaymentStatus =
        paymentStatus ?? 'Ready for your next purchase';
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
  }

  // --- Park Cart ---
  void parkCurrentCart(String name) {
    if (cart.isEmpty) return;
    parkedCarts.add(
      ParkedCart(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        customerName: name,
        items: List.from(cart),
      ),
    );
    cart.clear();
    selectedCustomer = null;
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
  }

  bool createKioskOrder({
    required String customerName,
    required String paymentType,
    String orderType = 'TAKE_OUT',
    String? storeId,
    String? posId,
  }) {
    final targetStoreId = storeId ?? currentStore?.id ?? '';
    final targetStore = ownerStores
        .where((s) => s.id == targetStoreId)
        .firstOrNull;
    final terminal = terminals
        .where(
          (t) =>
              (posId == null ? t.name == currentPosId : t.id == posId) &&
              t.storeId == targetStoreId &&
              t.active,
        )
        .firstOrNull;
    final employee = employees
        .where((item) => item.id == currentUser?.accountId)
        .firstOrNull;
    if (cart.isEmpty ||
        targetStore == null ||
        terminal == null ||
        currentStore?.id != targetStoreId ||
        (employee != null &&
            (employee.assignedStoreId != targetStoreId ||
                (employee.assignedPosId != null &&
                    employee.assignedPosId != terminal.id))))
      return false;
    final normalizedPayment = paymentType.toUpperCase();
    final allowed = normalizedPayment == 'PAY_TO_CASHIER'
        ? paymentGateway.payToCashierEnabled
        : normalizedPayment == 'COD' && paymentGateway.codEnabled;
    if (!allowed) return false;
    final now = DateTime.now();
    final receipt = 'KSK-${now.millisecondsSinceEpoch}';
    final order = KioskOrder(
      id: receipt,
      receiptNumber: receipt,
      createdAt: now,
      items: cart
          .map(
            (item) => CartItem(
              product: item.product,
              quantity: item.quantity,
              weightKg: item.weightKg,
              unitsPerSale: item.unitsPerSale,
              sellingUnit: item.sellingUnit,
              sellingPrice: item.sellingPrice,
            ),
          )
          .toList(),
      total: cartGrandTotal,
      paymentType: normalizedPayment,
      customerName: customerName.trim().isEmpty
          ? 'Kiosk customer'
          : customerName.trim(),
      orderType: orderType,
      storeId: targetStoreId,
      posId: terminal.id,
      posName: terminal.name,
    );
    kioskOrders.add(order);
    _syncPurchasing(
      'kiosk_orders',
      order.id,
      order.toJson(),
      'KIOSK_ORDER_CREATED',
    );
    parkedCarts.add(
      ParkedCart(
        id: order.id,
        customerName: order.customerName,
        items: order.items,
        kioskOrderId: order.id,
        expectedReceiptNumber: order.receiptNumber,
        expectedTotal: order.total,
      ),
    );
    cart.clear();
    selectedCustomer = null;
    currentOrderType = '';
    activeKioskOrderId = null;
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
    return true;
  }

  KioskOrder? kioskOrderFor(String id) =>
      kioskOrders.where((order) => order.id == id).firstOrNull;

  bool validateKioskOrder({
    required String orderId,
    required String receiptNumber,
    required double total,
  }) {
    final order = kioskOrderFor(orderId);
    if (order == null || order.status != 'PARKED_ONLINE') return false;
    if (order.receiptNumber.trim().toUpperCase() !=
        receiptNumber.trim().toUpperCase()) {
      return false;
    }
    return (order.total - total).abs() < 0.01;
  }

  void restoreParkedCart(ParkedCart pc) {
    cart = List.from(pc.items);
    parkedCarts.removeWhere((element) => element.id == pc.id);
    if (pc.kioskOrderId != null) {
      final order = kioskOrderFor(pc.kioskOrderId!);
      if (order != null) {
        activeKioskOrderId = order.id;
        currentOrderType = order.orderType;
        order.status = 'IN_POS';
        _syncPurchasing(
          'kiosk_orders',
          order.id,
          order.toJson(),
          'KIOSK_ORDER_ACCEPTED_BY_POS',
        );
      }
    }
    unawaited(_saveCartSessionSnapshot());
    notifyListeners();
  }

  // --- Shift Management ---
  bool startShift(
    String cashier,
    double startingCash, {
    String? employeeId,
    String? posName,
    String? storeName,
  }) {
    final storeId = currentStore?.id ?? '';
    final register = posName ?? currentPosId;
    final key = _shiftKey(storeId, register);
    if (_activeShifts[key]?.isOpen == true) return false;
    _activeShifts[key] = Shift(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      cashierName: cashier,
      employeeId: employeeId ?? '',
      storeName: storeName ?? currentStore?.name ?? '',
      posName: register,
      startTime: DateTime.now(),
      startingCash: startingCash,
    );
    notifyListeners();
    return true;
  }

  void recordPayIn(double amount, {String note = ''}) {
    final shift = currentShift;
    if (shift != null && shift.isOpen && amount >= 0) {
      shift.payIn += amount;
      shift.cashMovements = [
        ...shift.cashMovements,
        CashMovement(
          amount: amount,
          note: note.trim().isEmpty ? 'Cash pay-in' : note.trim(),
          createdAt: DateTime.now(),
          isPayIn: true,
        ),
      ];
      notifyListeners();
    }
  }

  void recordPayOut(double amount, {String note = ''}) {
    final shift = currentShift;
    if (shift != null && shift.isOpen && amount >= 0) {
      shift.payOut += amount;
      shift.cashMovements = [
        ...shift.cashMovements,
        CashMovement(
          amount: amount,
          note: note.trim().isEmpty ? 'Cash pay-out' : note.trim(),
          createdAt: DateTime.now(),
          isPayIn: false,
        ),
      ];
      notifyListeners();
    }
  }

  void closeShift({Map<double, int> cashBreakdown = const {}}) {
    final shift = currentShift;
    if (shift == null || !shift.isOpen) return;
    final closedAt = DateTime.now();
    final expectedCash =
        shift.startingCash +
        shift.cashSales +
        shift.payIn -
        shift.payOut -
        shift.cashRefundTotal;
    final actualCash = cashBreakdown.entries.fold<double>(
      0,
      (sum, entry) => sum + entry.key * entry.value,
    );
    // Sale records are the synchronized source of truth for transaction and
    // item counts. Restrict them to this store/register and this shift window.
    final shiftSales = sales
        .where((sale) {
          return sale.storeId == (currentStore?.id ?? '') &&
              sale.posId == shift.posName &&
              !sale.createdAt.isBefore(shift.startTime) &&
              !sale.createdAt.isAfter(closedAt);
        })
        .toList(growable: false);
    shift.closingCashBreakdown = Map<double, int>.from(cashBreakdown);
    shift.actualDrawerCash = actualCash;
    shift.cashVariance = actualCash - expectedCash;
    shift.isOpen = false;
    shift.endTime = closedAt;
    _activeShifts.remove(_shiftKey());
    if (printer.enabled && printer.isConnected) {
      unawaited(
        printer.printShiftClose(
          shiftId: shift.id,
          storeName: shift.storeName,
          posName: shift.posName,
          cashierName: shift.cashierName,
          startTime: shift.startTime,
          endTime: shift.endTime!,
          startingCash: shift.startingCash,
          expectedCash: expectedCash,
          transactionCount: shiftSales.length,
          cashSales: shift.cashSales,
          mayaSales: shift.mayaSales,
          cardSales: shift.cardSales,
          digitalSales: shift.digitalSales,
          totalSales:
              shift.cashSales +
              shift.mayaSales +
              shift.cardSales +
              shift.digitalSales +
              shift.loyaltyRedeemedCash +
              shift.customerCreditSales,
          seniorDiscountTotal: shift.seniorDiscountTotal,
          pwdDiscountTotal: shift.pwdDiscountTotal,
          refundTotal: shift.refundTotal,
          loyaltyRedeemed: shift.loyaltyRedeemedCash,
          customerCreditSales: shift.customerCreditSales,
          taxTotal: shift.taxTotal,
          cashBreakdown: shift.closingCashBreakdown,
          actualDrawerCash: shift.actualDrawerCash,
          cashVariance: shift.cashVariance,
          cashMovementNotes: shift.cashMovements
              .map(
                (m) =>
                    '${m.isPayIn ? 'IN' : 'OUT'} PHP ${m.amount.toStringAsFixed(2)} • ${m.note}',
              )
              .toList(),
        ),
      );
    }
    notifyListeners();
  }

  void addTax(Tax tax) {
    if (tax.name.trim().isEmpty || tax.rate < 0) return;
    taxes.add(tax);
    notifyListeners();
  }

  void updateTax(Tax tax) {
    final i = taxes.indexWhere((t) => t.id == tax.id);
    if (i >= 0) {
      taxes[i] = tax;
      notifyListeners();
    }
  }

  void deleteTax(String id) {
    taxes.removeWhere((t) => t.id == id);
    for (final p in products) {
      if (p.taxId == id) p.taxId = null;
    }
    notifyListeners();
  }

  String get _auditName => currentUser?.displayName ?? 'System';
  String get _auditRole => currentRoleName.isEmpty
      ? (isAdmin ? 'Admin' : 'Store Owner')
      : currentRoleName;

  void _syncAccessRecord(
    String collection,
    String id,
    Map<String, dynamic> data,
    String eventType, {
    required String storeId,
  }) {
    unawaited(
      FirebaseService.upsertStorePurchasingDocument(
        storeId: storeId,
        collection: collection,
        documentId: id,
        data: data,
      ),
    );
    unawaited(
      FirebaseService.writeSyncEvent(
        storeId: storeId,
        actorId: currentUser?.accountId ?? '',
        actorRole: _auditRole,
        type: eventType,
        payload: data,
      ),
    );
  }

  void _syncWarehouseRecord(
    String collection,
    String id,
    Map<String, dynamic> data,
    String eventType, {
    String? storeIdOverride,
  }) {
    final universal = data['isUniversal'] == true || data['storeId'] == '*';
    final targets = storeIdOverride != null
        ? stores.where((store) => store.id == storeIdOverride)
        : universal
        ? stores
        : ownerStores.where(
            (store) => store.id == (data['storeId'] ?? currentStore?.id),
          );
    for (final store in targets) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: store.id,
          collection: collection,
          documentId: id,
          data: data,
        ),
      );
      unawaited(
        FirebaseService.writeSyncEvent(
          storeId: store.id,
          actorId: currentUser?.accountId ?? '',
          actorRole: _auditRole,
          type: eventType,
          payload: data,
        ),
      );
    }
  }

  void _syncPurchasing(
    String collection,
    String id,
    Map<String, dynamic> data,
    String eventType, {
    String? storeIdOverride,
  }) {
    final storeId = storeIdOverride ?? currentStore?.id;
    if (storeId == null || storeId.isEmpty) return;
    unawaited(
      _enqueueFirestoreWrite(
        storeId: storeId,
        collection: collection,
        documentId: id,
        data: data,
        eventType: eventType,
      ),
    );
  }

  Future<File> _firestoreOutboxFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/firestore_write_outbox.json');
  }

  Future<void> _persistFirestoreOutbox() {
    _outboxWriteQueue = _outboxWriteQueue.catchError((_) {}).then((_) async {
      try {
        final file = await _firestoreOutboxFile();
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(
          jsonEncode(_firestoreWriteOutbox),
          flush: true,
        );
        await temporary.rename(file.path);
      } catch (_) {
        // Each completed sale is also appended to the local transactions journal.
      }
    });
    return _outboxWriteQueue;
  }

  Future<void> _loadFirestoreOutbox() async {
    try {
      final file = await _firestoreOutboxFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return;
      for (final rawEntry in decoded.whereType<Map>()) {
        final entry = Map<String, dynamic>.from(rawEntry);
        final key = entry['key'];
        if (!_firestoreWriteOutbox.any((pending) => pending['key'] == key)) {
          _firestoreWriteOutbox.add(entry);
        }
      }
      for (final entry in _firestoreWriteOutbox) {
        final data = entry['data'];
        if (data is! Map) continue;
        final payload = Map<String, dynamic>.from(data);
        final collection = entry['collection']?.toString();
        if (collection == 'purchase_orders') {
          final item = PurchaseOrder.fromJson(payload);
          final index = purchaseOrders.indexWhere((x) => x.id == item.id);
          if (index < 0)
            purchaseOrders.add(item);
          else
            purchaseOrders[index] = item;
        } else if (collection == 'supplier_invoices') {
          final item = SupplierInvoice.fromJson(payload);
          final index = supplierInvoices.indexWhere((x) => x.id == item.id);
          if (index < 0)
            supplierInvoices.add(item);
          else
            supplierInvoices[index] = item;
        } else if (collection == 'suppliers') {
          final item = Supplier.fromJson(payload);
          if (!suppliers.any((x) => x.id == item.id)) suppliers.add(item);
        }
      }
      if (_firestoreWriteOutbox.isNotEmpty) notifyListeners();
      unawaited(_flushFirestoreOutbox());
    } catch (_) {}
  }

  Future<void> _enqueueFirestoreWrite({
    required String storeId,
    required String collection,
    required String documentId,
    required Map<String, dynamic> data,
    required String eventType,
  }) async {
    final actorId = currentUser?.accountId ?? '';
    if (storeId.isEmpty || documentId.isEmpty) return;
    final key = '$storeId|$collection|$documentId';
    final entry = <String, dynamic>{
      'key': key,
      'storeId': storeId,
      'collection': collection,
      'documentId': documentId,
      'data': data,
      'eventType': eventType,
      'actorId': actorId,
      'actorRole': _auditRole,
      'queuedAt': DateTime.now().toIso8601String(),
    };
    final existing = _firestoreWriteOutbox.indexWhere((x) => x['key'] == key);
    if (existing < 0) {
      _firestoreWriteOutbox.add(entry);
    } else {
      _firestoreWriteOutbox[existing] = entry;
    }
    await _persistFirestoreOutbox();
    await _flushFirestoreOutbox();
  }

  Future<void> _flushFirestoreOutbox() async {
    if (!FirebaseService.isReady ||
        currentUser == null ||
        currentStore == null) {
      return;
    }
    if (_outboxFlushInProgress) {
      _outboxFlushRequested = true;
      return;
    }
    _outboxFlushInProgress = true;
    try {
      do {
        _outboxFlushRequested = false;
        for (final entry in List<Map<String, dynamic>>.from(
          _firestoreWriteOutbox,
        )) {
          if (entry['actorId'] != currentUser?.accountId ||
              entry['storeId'] != currentStore?.id) {
            continue;
          }
          final data = entry['data'];
          if (data is! Map) continue;
          try {
            final ok = await FirebaseService.upsertStorePurchasingDocument(
              storeId: entry['storeId'].toString(),
              collection: entry['collection'].toString(),
              documentId: entry['documentId'].toString(),
              data: Map<String, dynamic>.from(data),
            ).timeout(const Duration(seconds: 8), onTimeout: () => false);
            if (!ok) break;
            final eventSaved = await FirebaseService.writeSyncEventConfirmed(
              storeId: entry['storeId'].toString(),
              actorId: entry['actorId'].toString(),
              actorRole: entry['actorRole'].toString(),
              type: entry['eventType'].toString(),
              payload: Map<String, dynamic>.from(data),
              eventId: base64Url
                  .encode(utf8.encode(entry['key'].toString()))
                  .replaceAll('=', ''),
            ).timeout(const Duration(seconds: 8), onTimeout: () => false);
            if (!eventSaved) break;
            if (entry['collection'] == 'sales') {
              final acknowledged = await _markSaleCloudAcknowledged(
                entry['storeId'].toString(),
                entry['documentId'].toString(),
              );
              if (!acknowledged) break;
            }
            _firestoreWriteOutbox.removeWhere(
              (item) => item['key'] == entry['key'],
            );
            await _persistFirestoreOutbox();
          } catch (_) {
            break;
          }
        }
      } while (_outboxFlushRequested);
    } finally {
      _outboxFlushInProgress = false;
      if (_outboxFlushRequested) unawaited(_flushFirestoreOutbox());
    }
  }

  void _syncInventoryRecord(
    String collection,
    String id,
    Map<String, dynamic> data,
    String eventType,
    Iterable<String> storeIds,
  ) {
    for (final storeId in storeIds.toSet().where((value) => value.isNotEmpty)) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: storeId,
          collection: collection,
          documentId: id,
          data: data,
        ),
      );
      unawaited(
        FirebaseService.writeSyncEvent(
          storeId: storeId,
          actorId: currentUser?.accountId ?? '',
          actorRole: _auditRole,
          type: eventType,
          payload: data,
        ),
      );
    }
  }

  void _syncPurchasingListeners() {
    _supplierSyncSubscription?.cancel();
    _purchaseOrderSyncSubscription?.cancel();
    _accountingJournalSyncSubscription?.cancel();
    _supplierInvoiceSyncSubscription?.cancel();
    _giftChequeSyncSubscription?.cancel();
    _giftChequeRedemptionSyncSubscription?.cancel();
    _warehouseSyncSubscription?.cancel();
    _warehouseMovementSyncSubscription?.cancel();
    _stockTransferSyncSubscription?.cancel();
    _stockAdjustmentSyncSubscription?.cancel();
    _stockReconciliationSyncSubscription?.cancel();
    _productSyncSubscription?.cancel();
    _loyaltyCustomerSyncSubscription?.cancel();
    _loyaltyCategorySyncSubscription?.cancel();
    _customerDisplaySettingsSyncSubscription?.cancel();
    _kioskOrderSyncSubscription?.cancel();
    _biometricDeviceSyncSubscription?.cancel();
    _biometricEmployeeLinkSyncSubscription?.cancel();
    _attendanceLogSyncSubscription?.cancel();
    _payrollAllowanceSyncSubscription?.cancel();
    _payrollDeductionSyncSubscription?.cancel();
    _payrollRecordSyncSubscription?.cancel();
    final storeId = currentStore?.id;
    if (storeId == null || storeId.isEmpty) return;
    cashPaymentEnabled = true;
    mayaPaymentEnabled = true;
    giftChequePaymentEnabled = true;
    customerCreditsPaymentEnabled = true;
    if (!FirebaseService.isReady) {
      unawaited(_loadLoyaltyRulesLocally(storeId));
      unawaited(_loadPaymentMethodsLocally());
    }
    _biometricDeviceSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'biometric_devices',
          onDocument: (data) {
            final item = BiometricDevice.fromJson(data);
            final index = biometricDevices.indexWhere(
              (value) => value.id == item.id,
            );
            if (index < 0)
              biometricDevices.add(item);
            else
              biometricDevices[index] = item;
            notifyListeners();
          },
        );
    _biometricEmployeeLinkSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'biometric_employee_links',
          onDocument: (data) {
            final item = BiometricEmployeeLink.fromJson(data);
            final index = biometricEmployeeLinks.indexWhere(
              (value) => value.id == item.id,
            );
            if (index < 0)
              biometricEmployeeLinks.add(item);
            else
              biometricEmployeeLinks[index] = item;
            notifyListeners();
          },
        );
    _attendanceLogSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'attendance_events',
          onDocument: (data) {
            final item = AttendanceLog.fromJson(data);
            if (!attendanceLogs.any(
              (value) => value.deduplicationKey == item.deduplicationKey,
            ))
              attendanceLogs.add(item);
            notifyListeners();
          },
        );
    _payrollAllowanceSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'payroll_allowances',
          onDocument: (data) {
            final item = PayrollAllowance.fromJson(data);
            final index = payrollAllowances.indexWhere(
              (value) => value.id == item.id,
            );
            if (index < 0)
              payrollAllowances.add(item);
            else
              payrollAllowances[index] = item;
            notifyListeners();
          },
        );
    _payrollDeductionSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'payroll_deductions',
          onDocument: (data) {
            final item = PayrollDeduction.fromJson(data);
            final index = payrollDeductions.indexWhere(
              (value) => value.id == item.id,
            );
            if (index < 0)
              payrollDeductions.add(item);
            else
              payrollDeductions[index] = item;
            notifyListeners();
          },
        );
    _payrollRecordSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'payroll_items',
          onDocument: (data) {
            final item = PayrollRecord.fromJson(data);
            final index = payrollRecords.indexWhere(
              (value) => value.id == item.id,
            );
            if (index < 0)
              payrollRecords.add(item);
            else
              payrollRecords[index] = item;
            notifyListeners();
          },
        );
    _customerDisplaySettingsSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'store_settings',
          onDocument: (data) {
            final settingId = data['id']?.toString() ?? '';
            _applyingRemoteSync = true;
            try {
              if (settingId == 'customer_display') {
                final images = (data['adImagesData'] as List? ?? const [])
                    .map((value) => value.toString())
                    .where((value) => value.isNotEmpty)
                    .toList();
                customerDisplayAdImagesData = images;
                customerDisplayAdImageData =
                    data['adImageData']?.toString() ?? images.firstOrNull ?? '';
              } else if (settingId == 'pos_payment_methods') {
                cashPaymentEnabled =
                    data['cash'] as bool? ?? cashPaymentEnabled;
                mayaPaymentEnabled =
                    data['maya'] as bool? ?? mayaPaymentEnabled;
                giftChequePaymentEnabled =
                    data['giftCheque'] as bool? ?? giftChequePaymentEnabled;
                customerCreditsPaymentEnabled =
                    data['customerCredits'] as bool? ??
                    customerCreditsPaymentEnabled;
              } else if (settingId == 'loyalty_rules') {
                final earningRate = (data['pointsPerCurrency'] as num?)
                    ?.toDouble();
                final redemptionRate =
                    (data['pointsToCashConversionRate'] as num?)?.toDouble();
                if (earningRate != null &&
                    earningRate.isFinite &&
                    earningRate > 0 &&
                    redemptionRate != null &&
                    redemptionRate.isFinite &&
                    redemptionRate >= 0) {
                  pointsPerCurrency = earningRate;
                  pointsToCashConversionRate = redemptionRate;
                  unawaited(_persistLoyaltyRulesLocally(storeId, data));
                }
              } else if (settingId == 'pos_display') {
                kioskMode = data['kioskMode'] as bool? ?? kioskMode;
              } else if (settingId == 'printer_template') {
                printerTemplate.name =
                    data['name']?.toString() ?? printerTemplate.name;
                printerTemplate.header =
                    data['header']?.toString() ?? printerTemplate.header;
                printerTemplate.footer =
                    data['footer']?.toString() ?? printerTemplate.footer;
                printerTemplate.logoData =
                    data['logoData']?.toString() ?? printerTemplate.logoData;
              } else {
                return;
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _supplierSyncSubscription = FirebaseService.watchStorePurchasingCollection(
      storeId: storeId,
      collection: 'suppliers',
      onDocument: (data) {
        _applyingRemoteSync = true;
        try {
          final x = Supplier.fromJson(data);
          final i = suppliers.indexWhere((v) => v.id == x.id);
          if (i < 0)
            suppliers.add(x);
          else
            suppliers[i] = x;
          notifyListeners();
        } finally {
          _applyingRemoteSync = false;
        }
      },
    );
    _purchaseOrderSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'purchase_orders',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final x = PurchaseOrder.fromJson(data);
              final i = purchaseOrders.indexWhere((v) => v.id == x.id);
              if (i < 0)
                purchaseOrders.add(x);
              else
                purchaseOrders[i] = x;
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _accountingJournalSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'accounting_journals',
          onDocument: (data) {
            final entry = AccountingJournalEntry.fromJson(data);
            if (entry.storeId != storeId) return;
            _applyingRemoteSync = true;
            try {
              final index = accountingJournalEntries.indexWhere(
                (item) => item.id == entry.id,
              );
              if (index < 0) {
                if (entry.status != 'DELETED')
                  accountingJournalEntries.add(entry);
              } else if (_isNewerAccountingJournal(
                entry,
                accountingJournalEntries[index],
              )) {
                if (entry.status == 'DELETED') {
                  accountingJournalEntries.removeAt(index);
                } else {
                  accountingJournalEntries[index] = entry;
                }
              }
              unawaited(_queueAccountingJournalPersistence());
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _supplierInvoiceSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'supplier_invoices',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final x = SupplierInvoice.fromJson(data);
              final i = supplierInvoices.indexWhere((v) => v.id == x.id);
              if (i < 0)
                supplierInvoices.add(x);
              else
                supplierInvoices[i] = x;
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _giftChequeSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'gift_cheques',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final x = GiftCheque.fromJson(data);
              final i = giftCheques.indexWhere((v) => v.id == x.id);
              if (i < 0)
                giftCheques.add(x);
              else
                giftCheques[i] = x;
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _giftChequeRedemptionSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'gift_cheque_transactions',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final x = GiftChequeRedemption.fromJson(data);
              if (!giftChequeRedemptions.any((item) => item.id == x.id))
                giftChequeRedemptions.add(x);
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _warehouseSyncSubscription = FirebaseService.watchStorePurchasingCollection(
      storeId: storeId,
      collection: 'warehouses',
      onDocument: (data) {
        _applyingRemoteSync = true;
        try {
          final x = Warehouse.fromJson(data);
          final i = warehouses.indexWhere((v) => v.id == x.id);
          if (i < 0)
            warehouses.add(x);
          else
            warehouses[i] = x;
          notifyListeners();
        } finally {
          _applyingRemoteSync = false;
        }
      },
    );
    _warehouseMovementSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'warehouse_movements',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final x = WarehouseMovement.fromJson(data);
              if (!warehouseMovements.any((item) => item.id == x.id))
                warehouseMovements.add(x);
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _stockTransferSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'stock_transfers',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final item = StockTransfer.fromJson(data);
              final index = stockTransfers.indexWhere(
                (value) => value.id == item.id,
              );
              if (index < 0) {
                stockTransfers.add(item);
              } else if (stockTransfers[index].lastActionAt == null ||
                  (item.lastActionAt != null &&
                      item.lastActionAt!.isAfter(
                        stockTransfers[index].lastActionAt!,
                      ))) {
                stockTransfers[index] = item;
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _stockAdjustmentSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'stock_adjustments',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final item = StockAdjustment.fromJson(data);
              final index = stockAdjustments.indexWhere(
                (value) => value.id == item.id,
              );
              if (index < 0) {
                stockAdjustments.add(item);
              } else {
                stockAdjustments[index] = item;
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _stockReconciliationSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'stock_reconciliations',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final item = StockReconciliation.fromJson(data);
              final index = stockReconciliations.indexWhere(
                (value) => value.id == item.id,
              );
              if (index < 0) {
                stockReconciliations.add(item);
              } else {
                stockReconciliations[index] = item;
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _loyaltyCustomerSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'loyalty_customers',
          onDocument: (data) {
            final incoming = Customer.fromJson(data);
            if (incoming.id.isEmpty) return;
            _applyingRemoteSync = true;
            try {
              final index = customers.indexWhere(
                (item) => item.id == incoming.id,
              );
              if (index < 0) {
                customers.add(incoming);
              } else {
                incoming.password = customers[index].password;
                customers[index] = incoming;
              }
              unawaited(_queueCustomerProfilesPersistence());
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _loyaltyCategorySyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'loyalty_categories',
          onDocument: (data) {
            final incoming = LoyaltyCategory.fromJson(data);
            if (incoming.id.isEmpty) return;
            _applyingRemoteSync = true;
            try {
              final index = loyaltyCategories.indexWhere(
                (item) => item.id == incoming.id,
              );
              if (index < 0) {
                loyaltyCategories.add(incoming);
              } else {
                loyaltyCategories[index] = incoming;
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _kioskOrderSyncSubscription =
        FirebaseService.watchStorePurchasingCollection(
          storeId: storeId,
          collection: 'kiosk_orders',
          onDocument: (data) {
            _applyingRemoteSync = true;
            try {
              final id = '${data['id'] ?? ''}';
              if (id.isEmpty) return;
              final items = <CartItem>[];
              for (final raw in (data['items'] as List? ?? const [])) {
                if (raw is! Map) continue;
                final map = Map<String, dynamic>.from(raw);
                final product = products
                    .where((p) => p.id == '${map['productId'] ?? ''}')
                    .firstOrNull;
                if (product != null)
                  items.add(
                    CartItem(
                      product: product,
                      quantity: (map['quantity'] as num?)?.toInt() ?? 1,
                      weightKg: (map['weightKg'] as num?)?.toDouble(),
                      unitsPerSale: (map['unitsPerSale'] as num?)?.toInt(),
                      sellingUnit: map['sellingUnit']?.toString(),
                      sellingPrice: (map['sellingPrice'] as num?)?.toDouble(),
                    ),
                  );
              }
              final existing = kioskOrderFor(id);
              if (existing == null && items.isNotEmpty) {
                final order = KioskOrder(
                  id: id,
                  receiptNumber: '${data['receiptNumber'] ?? id}',
                  createdAt:
                      DateTime.tryParse('${data['createdAt'] ?? ''}') ??
                      DateTime.now(),
                  items: items,
                  total: (data['total'] as num?)?.toDouble() ?? 0,
                  paymentType: '${data['paymentType'] ?? 'PAY_TO_CASHIER'}',
                  customerName: '${data['customerName'] ?? 'Kiosk customer'}',
                  status: '${data['status'] ?? 'PARKED_ONLINE'}',
                  orderType: '${data['orderType'] ?? 'TAKE_OUT'}',
                  storeId: '${data['storeId'] ?? storeId}',
                  posId: '${data['posId'] ?? ''}',
                  posName: '${data['posName'] ?? ''}',
                  completedReceiptNumber: data['completedReceiptNumber']
                      ?.toString(),
                );
                kioskOrders.add(order);
                final activePosId = terminals
                    .where(
                      (p) => p.storeId == storeId && p.name == currentPosId,
                    )
                    .firstOrNull
                    ?.id;
                if (order.status == 'PARKED_ONLINE' &&
                    (order.posId.isEmpty || order.posId == activePosId) &&
                    !parkedCarts.any((x) => x.kioskOrderId == id)) {
                  parkedCarts.add(
                    ParkedCart(
                      id: id,
                      customerName: order.customerName,
                      items: items,
                      kioskOrderId: id,
                      expectedReceiptNumber: order.receiptNumber,
                      expectedTotal: order.total,
                    ),
                  );
                }
              } else if (existing != null) {
                existing.status = '${data['status'] ?? existing.status}';
                existing.completedReceiptNumber =
                    data['completedReceiptNumber']?.toString() ??
                    existing.completedReceiptNumber;
                if (existing.status != 'PARKED_ONLINE') {
                  parkedCarts.removeWhere((x) => x.kioskOrderId == id);
                }
              }
              notifyListeners();
            } finally {
              _applyingRemoteSync = false;
            }
          },
        );
    _productSyncSubscription = FirebaseService.watchStorePurchasingCollection(
      storeId: storeId,
      collection: 'products',
      onDocument: (data) {
        _applyingRemoteSync = true;
        try {
          final remoteId = data['id']?.toString() ?? '';
          if (data['deleted'] == true) {
            products.removeWhere((product) => product.id == remoteId);
            notifyListeners();
            return;
          }
          final x = Product.fromJson(data);
          final i = products.indexWhere((product) => product.id == x.id);
          final remoteStoreId = data['storeId']?.toString() ?? storeId;
          final explicitCatalogScope = data['catalogStoreIds'] is List;
          if (!explicitCatalogScope && remoteStoreId.isNotEmpty) {
            x.catalogStoreIds = {...x.catalogStoreIds, remoteStoreId};
          }
          if (i < 0) {
            products.add(x);
          } else {
            final existing = products[i];
            final remoteUnits = x.stockForStore(remoteStoreId);
            final remoteWeight = x.stockWeightForStore(remoteStoreId);
            x.stockByStore = {
              ...existing.stockByStore,
              remoteStoreId: remoteUnits,
            };
            x.stockWeightByStore = {
              ...existing.stockWeightByStore,
              remoteStoreId: remoteWeight,
            };
            if (!explicitCatalogScope) {
              x.catalogStoreIds = {
                ...existing.catalogStoreIds,
                ...x.catalogStoreIds,
              };
            }
            products[i] = x;
          }
          notifyListeners();
          _scheduleCartSnapshotRestore();
        } finally {
          _applyingRemoteSync = false;
        }
      },
    );
  }

  bool saveSupplier(Supplier supplier) {
    if (!canEditSupplierRecords || supplier.name.trim().isEmpty) return false;
    final i = suppliers.indexWhere((x) => x.id == supplier.id);
    if (i < 0)
      suppliers.add(supplier);
    else
      suppliers[i] = supplier;
    notifyListeners();
    _syncPurchasing(
      'suppliers',
      supplier.id,
      supplier.toJson(),
      'SUPPLIER_UPDATED',
    );
    return true;
  }

  bool _isNewerAccountingJournal(
    AccountingJournalEntry candidate,
    AccountingJournalEntry current,
  ) {
    final candidateAt =
        candidate.updatedAt ?? candidate.postedAt ?? candidate.createdAt;
    final currentAt =
        current.updatedAt ?? current.postedAt ?? current.createdAt;
    if (candidateAt == null) return false;
    if (currentAt == null) return true;
    if (candidateAt.isAfter(currentAt)) return true;
    if (candidateAt.isBefore(currentAt)) return false;
    // On a timestamp tie, never downgrade lifecycle state.
    const rank = {'DRAFT': 0, 'DELETED': 1, 'POSTED': 2, 'REVERSED': 3};
    return (rank[candidate.status] ?? 0) > (rank[current.status] ?? 0);
  }

  Future<void> _loadAccountingJournalsLocally() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/accounting_journals.json');
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return;
      for (final row in decoded.whereType<Map>()) {
        final entry = AccountingJournalEntry.fromJson(
          Map<String, dynamic>.from(row),
        );
        if (entry.id.isEmpty ||
            entry.storeId.isEmpty ||
            entry.status == 'DELETED')
          continue;
        final index = accountingJournalEntries.indexWhere(
          (item) => item.id == entry.id,
        );
        if (index < 0) {
          accountingJournalEntries.add(entry);
        } else if (_isNewerAccountingJournal(
          entry,
          accountingJournalEntries[index],
        )) {
          accountingJournalEntries[index] = entry;
        }
      }
      notifyListeners();
    } catch (_) {
      // Corrupt or unavailable local cache should not prevent app startup.
    }
  }

  Future<void> _queueAccountingJournalPersistence() {
    final snapshot = jsonEncode(
      accountingJournalEntries.map((entry) => entry.toJson()).toList(),
    );
    _accountingPersistenceQueue = _accountingPersistenceQueue.then((_) async {
      try {
        final directory = await getApplicationDocumentsDirectory();
        await File('${directory.path}/accounting_journals.json')
            .writeAsString(snapshot, flush: true);
      } catch (_) {
        // Firebase sync and the UI remain available if the device cache fails.
      }
    });
    return _accountingPersistenceQueue;
  }

  bool _canManageAccounting() => !isAdmin && hasPermission('ACCOUNTING');

  bool saveAccountingJournalDraft(AccountingJournalEntry entry) {
    final storeId = currentStore?.id;
    if (!_canManageAccounting() ||
        storeId == null ||
        storeId.isEmpty ||
        entry.entryNumber.trim().isEmpty ||
        entry.memo.trim().isEmpty ||
        entry.lines.length < 2 ||
        entry.status != 'DRAFT')
      return false;
    if (entry.lines.any(
      (line) =>
          AccountingAccount.byCode(line.accountCode) == null ||
          line.debit < 0 ||
          line.credit < 0 ||
          !line.debit.isFinite ||
          !line.credit.isFinite ||
          (line.debit > 0 && line.credit > 0),
    ))
      return false;
    if (accountingJournalEntries.any(
      (other) =>
          other.storeId == storeId &&
          other.id != entry.id &&
          other.status != 'DELETED' &&
          other.entryNumber.toLowerCase() == entry.entryNumber.toLowerCase(),
    ))
      return false;
    entry.storeId = storeId;
    entry.createdAt ??= DateTime.now();
    entry.updatedAt = DateTime.now();
    entry.createdBy = entry.createdBy.isEmpty ? _auditName : entry.createdBy;
    final index = accountingJournalEntries.indexWhere(
      (item) => item.id == entry.id,
    );
    if (index < 0) {
      accountingJournalEntries.add(entry);
    } else {
      if (accountingJournalEntries[index].status != 'DRAFT') return false;
      accountingJournalEntries[index] = entry;
    }
    unawaited(_queueAccountingJournalPersistence());
    unawaited(_persistJsonLine('accounting_journals.jsonl', entry.toJson()));
    _syncPurchasing(
      'accounting_journals',
      entry.id,
      entry.toJson(),
      'ACCOUNTING_JOURNAL_DRAFT_SAVED',
    );
    notifyListeners();
    return true;
  }

  int createAccountingDraftsFromTransactions() {
    if (!_canManageAccounting() || currentStore == null) return 0;
    final storeId = currentStore!.id;
    final existingReferences = accountingJournalEntries
        .where((entry) => entry.storeId == storeId && entry.status != 'DELETED')
        .map((entry) => entry.reference)
        .where((reference) => reference.isNotEmpty)
        .toSet();
    final drafts = <AccountingJournalEntry>[];
    void addDraft({
      required String reference,
      required String entryNumber,
      required DateTime date,
      required String memo,
      required List<AccountingJournalLine> lines,
    }) {
      if (existingReferences.contains(reference) || lines.length < 2) return;
      final entry = AccountingJournalEntry(
        id: 'journal-import-${DateTime.now().microsecondsSinceEpoch}-${drafts.length}',
        storeId: storeId,
        entryNumber: entryNumber,
        entryDate: date,
        memo: memo,
        reference: reference,
        lines: lines,
        status: 'DRAFT',
        createdBy: _auditName,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      if (!entry.isBalanced) return;
      drafts.add(entry);
      existingReferences.add(reference);
    }

    for (final sale in sales.where(
      (sale) => sale.storeId == storeId && sale.total > 0,
    )) {
      final paymentType = sale.paymentType.toUpperCase();
      final cashAccount =
          {
            'CARD',
            'CREDIT CARD',
            'EWALLET',
            'E-WALLET',
            'TRANSFER',
            'BANK',
          }.contains(paymentType)
          ? AccountingAccount.byCode('1010')!
          : AccountingAccount.byCode('1000')!;
      addDraft(
        reference: 'SALE:${sale.id}',
        entryNumber: 'SALE-${sale.id}',
        date: sale.createdAt,
        memo: 'POS sale • ${sale.paymentType} • ${sale.cashierName}',
        lines: buildSaleAccountingLines(
          sale: sale,
          settlementAccount: cashAccount,
        ),
      );
    }

    for (final refund in refundRecords.where(
      (record) =>
          record.total > 0 &&
          sales.any(
            (sale) => sale.storeId == storeId && sale.id == record.receiptId,
          ),
    )) {
      addDraft(
        reference:
            'REFUND:${refund.receiptId}:${refund.refundedAt.microsecondsSinceEpoch}',
        entryNumber: 'REFUND-${refund.receiptId}',
        date: refund.refundedAt,
        memo: 'Refund • ${refund.note}',
        lines: [
          AccountingJournalLine(
            accountCode: '4000',
            accountName: 'Sales Revenue',
            debit: refund.total,
          ),
          AccountingJournalLine(
            accountCode: '1000',
            accountName: 'Cash on Hand',
            credit: refund.total,
          ),
        ],
      );
    }

    for (final invoice in supplierInvoices.where(
      (invoice) => invoice.storeId == storeId && invoice.total > 0,
    )) {
      final inventoryValue =
          (invoice.subtotal - invoice.discount + invoice.shipping)
              .clamp(0, double.infinity)
              .toDouble();
      final payable = invoice.balance.clamp(0, invoice.total).toDouble();
      final paid = invoice.amountPaid.clamp(0, invoice.total).toDouble();
      final lines = <AccountingJournalLine>[];
      if (inventoryValue > 0) {
        lines.add(
          AccountingJournalLine(
            accountCode: '1200',
            accountName: 'Inventory',
            debit: inventoryValue,
          ),
        );
      }
      if (invoice.tax > 0) {
        lines.add(
          AccountingJournalLine(
            accountCode: '1300',
            accountName: 'Input Tax',
            debit: invoice.tax,
          ),
        );
      }
      if (payable > 0) {
        lines.add(
          AccountingJournalLine(
            accountCode: '2000',
            accountName: 'Accounts Payable',
            credit: payable,
          ),
        );
      }
      if (paid > 0) {
        lines.add(
          AccountingJournalLine(
            accountCode: '1000',
            accountName: 'Cash on Hand',
            credit: paid,
          ),
        );
      }
      addDraft(
        reference: 'SUPPLIER_INVOICE:${invoice.id}',
        entryNumber: 'INV-${invoice.invoiceNumber}',
        date: invoice.invoiceDate,
        memo: 'Supplier invoice • ${invoice.supplierName}',
        lines: lines,
      );
    }

    for (final entry in drafts) {
      accountingJournalEntries.add(entry);
      unawaited(_persistJsonLine('accounting_journals.jsonl', entry.toJson()));
      _syncPurchasing(
        'accounting_journals',
        entry.id,
        entry.toJson(),
        'ACCOUNTING_TRANSACTION_DRAFT_IMPORTED',
      );
    }
    if (drafts.isNotEmpty) {
      unawaited(_queueAccountingJournalPersistence());
      notifyListeners();
    }
    return drafts.length;
  }

  bool postAccountingJournalEntry(String id) {
    if (!_canManageAccounting()) return false;
    final entry = accountingJournalEntries
        .where((item) => item.id == id && item.storeId == currentStore?.id)
        .firstOrNull;
    if (entry == null ||
        entry.status != 'DRAFT' ||
        entry.lines.length < 2 ||
        !entry.isBalanced)
      return false;
    if (entry.lines.any(
      (line) =>
          line.debit < 0 ||
          line.credit < 0 ||
          !line.debit.isFinite ||
          !line.credit.isFinite ||
          (line.debit > 0 && line.credit > 0) ||
          AccountingAccount.byCode(line.accountCode) == null,
    ))
      return false;
    entry.status = 'POSTED';
    entry.postedBy = _auditName;
    entry.postedAt = DateTime.now();
    entry.updatedAt = entry.postedAt;
    unawaited(_queueAccountingJournalPersistence());
    unawaited(_persistJsonLine('accounting_journals.jsonl', entry.toJson()));
    _syncPurchasing(
      'accounting_journals',
      entry.id,
      entry.toJson(),
      'ACCOUNTING_JOURNAL_POSTED',
    );
    notifyListeners();
    return true;
  }

  bool deleteAccountingJournalDraft(String id) {
    if (!_canManageAccounting()) return false;
    final index = accountingJournalEntries.indexWhere(
      (item) =>
          item.id == id &&
          item.storeId == currentStore?.id &&
          item.status == 'DRAFT',
    );
    if (index < 0) return false;
    final entry = accountingJournalEntries.removeAt(index);
    entry.status = 'DELETED';
    entry.updatedAt = DateTime.now();
    final payload = entry.toJson();
    unawaited(_queueAccountingJournalPersistence());
    unawaited(_persistJsonLine('accounting_journals.jsonl', payload));
    _syncPurchasing(
      'accounting_journals',
      entry.id,
      payload,
      'ACCOUNTING_JOURNAL_DRAFT_DELETED',
    );
    notifyListeners();
    return true;
  }

  bool reverseAccountingJournalEntry(String id) {
    if (!_canManageAccounting()) return false;
    final entry = accountingJournalEntries
        .where((item) => item.id == id && item.storeId == currentStore?.id)
        .firstOrNull;
    if (entry == null ||
        entry.status != 'POSTED' ||
        entry.reversedBy.isNotEmpty)
      return false;
    final now = DateTime.now();
    final reversalId = 'journal-reversal-${now.microsecondsSinceEpoch}';
    final reversal = AccountingJournalEntry(
      id: reversalId,
      storeId: entry.storeId,
      entryNumber: 'REV-${entry.entryNumber}-${now.millisecondsSinceEpoch}',
      entryDate: now,
      memo: 'Reversal of ${entry.entryNumber}: ${entry.memo}',
      reference: entry.entryNumber,
      lines: entry.lines
          .map(
            (line) => AccountingJournalLine(
              accountCode: line.accountCode,
              accountName: line.accountName,
              description: line.description,
              debit: line.credit,
              credit: line.debit,
            ),
          )
          .toList(),
      status: 'POSTED',
      createdBy: _auditName,
      createdAt: now,
      postedBy: _auditName,
      postedAt: now,
      reversalOf: entry.id,
    );
    if (!reversal.isBalanced) return false;
    entry.status = 'REVERSED';
    entry.reversedBy = reversal.id;
    entry.updatedAt = now;
    reversal.updatedAt = now;
    accountingJournalEntries.add(reversal);
    unawaited(_queueAccountingJournalPersistence());
    for (final changed in [entry, reversal]) {
      unawaited(
        _persistJsonLine('accounting_journals.jsonl', changed.toJson()),
      );
      _syncPurchasing(
        'accounting_journals',
        changed.id,
        changed.toJson(),
        'ACCOUNTING_JOURNAL_REVERSED',
      );
    }
    notifyListeners();
    return true;
  }

  bool savePurchaseOrder(PurchaseOrder order) {
    if (!canTransactWithSuppliers ||
        order.storeId != currentStore?.id ||
        order.supplierId.isEmpty ||
        order.lines.isEmpty ||
        warehouses
                .where(
                  (w) =>
                      w.id == order.receivingWarehouseId &&
                      (w.storeId == order.storeId || w.isUniversal) &&
                      w.active,
                )
                .firstOrNull ==
            null ||
        order.poNumber.trim().isEmpty ||
        order.currency.trim().isEmpty ||
        order.discount < 0 ||
        order.discount >
            order.lines.fold<double>(
              0,
              (sum, line) => sum + line.netSubtotal,
            ) ||
        order.lines.map((x) => x.productId).toSet().length !=
            order.lines.length ||
        order.lines.any(
          (x) =>
              x.productId.isEmpty ||
              x.orderedQuantity <= 0 ||
              x.unitCost < 0 ||
              !x.unitCost.isFinite ||
              x.discountPercent < 0 ||
              x.discountPercent > 100,
        ) ||
        order.status != 'DRAFT')
      return false;
    order.createdBy = order.createdBy.isEmpty ? _auditName : order.createdBy;
    final i = purchaseOrders.indexWhere((x) => x.id == order.id);
    if (i < 0)
      purchaseOrders.add(order);
    else
      purchaseOrders[i] = order;
    notifyListeners();
    _syncPurchasing(
      'purchase_orders',
      order.id,
      order.toJson(),
      'PURCHASE_ORDER_UPDATED',
    );
    return true;
  }

  bool submitPurchaseOrder(String id) {
    final x = purchaseOrders.where((v) => v.id == id).firstOrNull;
    if (!canTransactWithSuppliers || x == null || x.status != 'DRAFT')
      return false;
    x.status = 'SUBMITTED';
    notifyListeners();
    _syncPurchasing(
      'purchase_orders',
      x.id,
      x.toJson(),
      'PURCHASE_ORDER_SUBMITTED',
    );
    return true;
  }

  bool approvePurchaseOrder(String id) {
    final x = purchaseOrders.where((v) => v.id == id).firstOrNull;
    if (!canTransactWithSuppliers || x == null || x.status != 'SUBMITTED')
      return false;
    x.status = 'APPROVED';
    x.approvedAt = DateTime.now();
    x.supplierValidatedBy = _auditName;
    x.supplierValidatedAt = x.approvedAt;
    notifyListeners();
    _syncPurchasing(
      'purchase_orders',
      x.id,
      x.toJson(),
      'PURCHASE_ORDER_APPROVED',
    );
    return true;
  }

  bool receivePurchaseOrder(
    String id,
    Map<String, int> quantities, {
    Map<String, double>? unitCosts,
  }) {
    final x = purchaseOrders.where((v) => v.id == id).firstOrNull;
    if (!canTransactWithSuppliers ||
        x == null ||
        !{'APPROVED', 'PARTIALLY_RECEIVED'}.contains(x.status) ||
        quantities.isEmpty)
      return false;
    final warehouse = warehouses
        .where(
          (w) =>
              w.id == x.receivingWarehouseId &&
              (w.storeId == x.storeId || w.isUniversal) &&
              w.active,
        )
        .firstOrNull;
    if (warehouse == null || x.lines.isEmpty) return false;
    for (final e in quantities.entries) {
      final line = x.lines.where((v) => v.productId == e.key).firstOrNull;
      final product = products.where((v) => v.id == e.key).firstOrNull;
      final newCost = unitCosts?[e.key] ?? line?.unitCost ?? 0;
      if (line == null ||
          product == null ||
          e.value <= 0 ||
          e.value > line.remainingQuantity ||
          !newCost.isFinite ||
          newCost < 0)
        return false;
    }
    final now = DateTime.now();
    final receiptNumber = x.receiptNumber.isEmpty
        ? 'GRN-${now.millisecondsSinceEpoch}'
        : x.receiptNumber;
    for (final e in quantities.entries) {
      final line = x.lines.firstWhere((v) => v.productId == e.key);
      line.receivedQuantity += e.value;
      final cost = unitCosts?[e.key];
      if (cost != null) line.unitCost = cost;
      warehouse.quantities[e.key] = warehouse.quantityFor(e.key) + e.value;
      final movement = WarehouseMovement(
        id: 'whm-${DateTime.now().microsecondsSinceEpoch}-${e.key}',
        storeId: x.storeId,
        warehouseId: warehouse.id,
        type: 'PURCHASE_ORDER_RECEIPT',
        productId: e.key,
        quantity: e.value,
        createdAt: now,
        actor: _auditName,
        note: 'PO ${x.poNumber}; receipt $receiptNumber',
        reference: 'PO:${x.id};RECEIPT:$receiptNumber',
      );
      warehouseMovements.add(movement);
      _syncPurchasing(
        'warehouse_movements',
        movement.id,
        movement.toJson(),
        'PURCHASE_ORDER_RECEIPT',
      );
    }
    x.receiptNumber = receiptNumber;
    x.receivedBy = _auditName;
    x.supplierValidatedBy = _auditName;
    x.supplierValidatedAt ??= now;
    x.receivedAt = now;
    x.status = x.fullyReceived ? 'RECEIVED' : 'PARTIALLY_RECEIVED';
    final receiptCost = quantities.entries.fold<double>(0, (sum, entry) {
      final line = x.lines.firstWhere((item) => item.productId == entry.key);
      return sum + entry.value * line.unitCost;
    });
    if (receiptCost > 0 &&
        !accountingJournalEntries.any(
          (entry) => entry.reference == 'PO_RECEIPT:$receiptNumber',
        )) {
      final journal = AccountingJournalEntry(
        id: 'journal-po-receipt-${x.id}-${receiptNumber}',
        storeId: x.storeId,
        entryNumber: 'GRN-$receiptNumber',
        entryDate: now,
        memo: 'Purchase order receipt • ${x.poNumber}',
        reference: 'PO_RECEIPT:$receiptNumber',
        lines: [
          AccountingJournalLine(
            accountCode: '1200',
            accountName: 'Inventory',
            debit: receiptCost,
          ),
          AccountingJournalLine(
            accountCode: '2000',
            accountName: 'Accounts Payable',
            credit: receiptCost,
          ),
        ],
        status: 'DRAFT',
        createdBy: _auditName,
        createdAt: now,
        updatedAt: now,
      );
      accountingJournalEntries.add(journal);
      unawaited(_queueAccountingJournalPersistence());
      _syncPurchasing(
        'accounting_journals',
        journal.id,
        journal.toJson(),
        'PURCHASE_RECEIPT_JOURNAL_CREATED',
      );
    }
    notifyListeners();
    _syncPurchasing(
      'warehouses',
      warehouse.id,
      warehouse.toJson(),
      'PURCHASE_ORDER_RECEIPT',
    );
    _syncPurchasing(
      'purchase_orders',
      x.id,
      x.toJson(),
      'PURCHASE_RECEIVED_STOCK_UPDATED',
    );
    return true;
  }

  bool saveSupplierInvoice(SupplierInvoice invoice) {
    if (!canTransactWithSuppliers ||
        invoice.storeId != currentStore?.id ||
        invoice.invoiceNumber.trim().isEmpty ||
        !invoice.total.isFinite ||
        invoice.total < 0 ||
        [
          invoice.subtotal,
          invoice.tax,
          invoice.shipping,
          invoice.discount,
          invoice.amountPaid,
        ].any((value) => !value.isFinite || value < 0) ||
        invoice.amountPaid > invoice.total + .01)
      return false;
    if (supplierInvoices.any(
      (x) =>
          x.id != invoice.id &&
          x.invoiceNumber.trim().toLowerCase() ==
              invoice.invoiceNumber.trim().toLowerCase(),
    ))
      return false;
    final i = supplierInvoices.indexWhere((x) => x.id == invoice.id);
    if (i < 0)
      supplierInvoices.add(invoice);
    else
      supplierInvoices[i] = invoice;
    notifyListeners();
    _syncPurchasing(
      'supplier_invoices',
      invoice.id,
      invoice.toJson(),
      'SUPPLIER_INVOICE_UPDATED',
    );
    createAccountingDraftsFromTransactions();
    return true;
  }

  bool recordSupplierPayment(String id, double amount) {
    final x = supplierInvoices.where((v) => v.id == id).firstOrNull;
    if (!canTransactWithSuppliers ||
        x == null ||
        !amount.isFinite ||
        amount <= 0 ||
        amount > x.balance + .01)
      return false;
    x.amountPaid += amount;
    x.status = x.balance <= .01 ? 'PAID' : 'PARTIALLY_PAID';
    notifyListeners();
    _syncPurchasing(
      'supplier_invoices',
      x.id,
      x.toJson(),
      'SUPPLIER_PAYMENT_RECORDED',
    );
    return true;
  }

  bool saveStockTransfer(StockTransfer transfer) {
    final canTransfer =
        hasPermission('STOCK_TRANSFERS') ||
        (transfer.fromWarehouseId.isNotEmpty &&
            hasPermission('WAREHOUSE_MANAGEMENT'));
    if (!canTransfer ||
        transfer.fromStoreId == transfer.toStoreId ||
        transfer.quantities.isEmpty ||
        transfer.quantities.values.any((quantity) => quantity <= 0)) {
      return false;
    }
    final now = DateTime.now();
    if (transfer.createdByName.isEmpty) {
      transfer.createdByName = _auditName;
      transfer.createdByRole = _auditRole;
    }
    transfer.lastAction = 'DRAFT';
    transfer.lastActionByName = _auditName;
    transfer.lastActionByRole = _auditRole;
    transfer.lastActionAt = now;
    final i = stockTransfers.indexWhere((t) => t.id == transfer.id);
    if (i < 0) {
      stockTransfers.add(transfer);
    } else if (stockTransfers[i].status == 'DRAFT') {
      stockTransfers[i] = transfer;
    } else {
      return false;
    }
    notifyListeners();
    _syncInventoryRecord(
      'stock_transfers',
      transfer.id,
      transfer.toJson(),
      'STOCK_TRANSFER_DRAFT_SAVED',
      [transfer.fromStoreId, transfer.toStoreId],
    );
    return true;
  }

  bool deleteStockTransfer(String id) {
    if (!hasPermission('STOCK_TRANSFERS')) return false;
    final before = stockTransfers.length;
    stockTransfers.removeWhere((t) => t.id == id && t.status == 'DRAFT');
    if (before != stockTransfers.length) notifyListeners();
    return before != stockTransfers.length;
  }

  bool markTransferInTransit(String id) {
    final transfer = stockTransfers.where((x) => x.id == id).firstOrNull;
    final canTransfer =
        hasPermission('STOCK_TRANSFERS') ||
        (transfer?.fromWarehouseId.isNotEmpty == true &&
            hasPermission('WAREHOUSE_MANAGEMENT'));
    if (!canTransfer) return false;
    if (transfer == null || transfer.status != 'DRAFT') return false;
    final warehouse = transfer.fromWarehouseId.isEmpty
        ? null
        : warehouses
              .where(
                (item) =>
                    item.id == transfer.fromWarehouseId &&
                    (item.isUniversal ||
                        item.storeId == transfer.fromStoreId) &&
                    item.active,
              )
              .firstOrNull;
    if (transfer.fromWarehouseId.isNotEmpty && warehouse == null) return false;
    if (!transfer.quantities.entries.every((entry) {
      final product = products.where((p) => p.id == entry.key).firstOrNull;
      if (product == null) return false;
      return warehouse != null
          ? warehouse.quantityFor(entry.key) >= entry.value
          : product.stockForStore(transfer.fromStoreId) >= entry.value;
    })) {
      return false;
    }
    for (final entry in transfer.quantities.entries) {
      final product = products.where((p) => p.id == entry.key).firstOrNull!;
      if (warehouse != null) {
        warehouse.quantities[entry.key] =
            warehouse.quantityFor(entry.key) - entry.value;
        final movement = WarehouseMovement(
          id: '${transfer.id}-${entry.key}',
          storeId: transfer.fromStoreId,
          warehouseId: warehouse.id,
          type: 'TRANSFER',
          productId: entry.key,
          quantity: entry.value,
          createdAt: DateTime.now(),
          actor: _auditName,
          destinationStoreId: transfer.toStoreId,
          note: transfer.notes,
          reference: transfer.id,
        );
        warehouseMovements.add(movement);
        _syncPurchasing(
          'warehouse_movements',
          movement.id,
          movement.toJson(),
          'WAREHOUSE_TRANSFER_DISPATCHED',
        );
        _syncPurchasing(
          'warehouse_movements',
          movement.id,
          movement.toJson(),
          'WAREHOUSE_TRANSFER_DISPATCHED',
          storeIdOverride: transfer.toStoreId,
        );
      } else {
        product.setStockForStore(
          transfer.fromStoreId,
          product.stockForStore(transfer.fromStoreId) - entry.value,
        );
        if (currentStore?.id == transfer.fromStoreId) {
          product.stock = product.stockForStore(transfer.fromStoreId);
        }
      }
    }
    final now = DateTime.now();
    transfer.senderStockDeducted = true;
    transfer.status = 'IN_TRANSIT';
    transfer.inTransitAt = now;
    transfer.lastAction = 'IN_TRANSIT';
    transfer.lastActionByName = _auditName;
    transfer.lastActionByRole = _auditRole;
    transfer.lastActionAt = now;
    notifyListeners();
    _syncInventoryRecord(
      'stock_transfers',
      transfer.id,
      transfer.toJson(),
      'STOCK_TRANSFER_IN_TRANSIT',
      [transfer.fromStoreId, transfer.toStoreId],
    );
    if (warehouse != null) {
      _syncWarehouseRecord(
        'warehouses',
        warehouse.id,
        warehouse.toJson(),
        'WAREHOUSE_TRANSFER_DISPATCHED',
      );
    }
    if (warehouse == null) {
      for (final productId in transfer.quantities.keys) {
        final product = products
            .where((item) => item.id == productId)
            .firstOrNull;
        if (product != null) {
          _syncProductRecordToStores(
            product,
            'BRANCH_STOCK_TRANSFERRED',
            storeIds: [transfer.fromStoreId, transfer.toStoreId],
          );
        }
      }
    }
    return true;
  }

  bool receiveStockTransfer(String id, Map<String, int> received) {
    final transfer = stockTransfers.where((x) => x.id == id).firstOrNull;
    final canTransfer =
        hasPermission('STOCK_TRANSFERS') ||
        (transfer?.fromWarehouseId.isNotEmpty == true &&
            hasPermission('WAREHOUSE_MANAGEMENT'));
    if (!canTransfer) return false;
    if (transfer == null || transfer.status != 'IN_TRANSIT') return false;
    if (received.isEmpty ||
        received.length != transfer.quantities.length ||
        transfer.quantities.keys.any((key) => !received.containsKey(key)) ||
        received.entries.any(
          (entry) =>
              entry.value <= 0 ||
              !transfer.quantities.containsKey(entry.key) ||
              entry.value > transfer.quantities[entry.key]!,
        )) {
      return false;
    }
    for (final entry in received.entries) {
      final product = products.where((p) => p.id == entry.key).firstOrNull;
      if (product == null) return false;
      if (product.stockByStore.isEmpty) {
        product.setStockForStore(transfer.fromStoreId, product.stock);
      }
      product.setStockForStore(
        transfer.toStoreId,
        product.stockForStore(transfer.toStoreId) + entry.value,
      );
      if (currentStore?.id == transfer.toStoreId) {
        product.stock = product.stockForStore(transfer.toStoreId);
      }
    }
    final now = DateTime.now();
    transfer.receivedQuantities = Map<String, int>.from(received);
    transfer.status = 'RECEIVED';
    transfer.receivedAt = now;
    transfer.lastAction = 'RECEIVED';
    transfer.lastActionByName = _auditName;
    transfer.lastActionByRole = _auditRole;
    transfer.lastActionAt = now;
    notifyListeners();
    _syncInventoryRecord(
      'stock_transfers',
      transfer.id,
      transfer.toJson(),
      'STOCK_TRANSFER_RECEIVED',
      [transfer.fromStoreId, transfer.toStoreId],
    );
    for (final productId in received.keys) {
      final product = products
          .where((item) => item.id == productId)
          .firstOrNull;
      if (product != null) {
        _syncProductRecordToStores(
          product,
          'BRANCH_STOCK_RECEIVED',
          storeIds: [transfer.toStoreId],
        );
      }
    }
    return true;
  }

  StockAdjustmentReason? adjustmentReason(String id) => stockAdjustmentReasons
      .where((reason) => reason.id == id && reason.active)
      .firstOrNull;

  bool saveAdjustmentReason(StockAdjustmentReason reason) {
    if (!hasPermission('STOCK_ADJUSTMENT_REASONS') ||
        reason.name.trim().isEmpty) {
      return false;
    }
    final index = stockAdjustmentReasons.indexWhere(
      (item) => item.id == reason.id,
    );
    if (index < 0) {
      stockAdjustmentReasons.add(reason);
    } else {
      stockAdjustmentReasons[index] = reason;
    }
    notifyListeners();
    return true;
  }

  bool deleteAdjustmentReason(String id) {
    if (!hasPermission('STOCK_ADJUSTMENT_REASONS')) return false;
    if (stockAdjustments.any((adjustment) => adjustment.reasonId == id) ||
        stockReconciliations.any(
          (reconciliation) =>
              reconciliation.lines.any((line) => line.reasonId == id),
        )) {
      return false;
    }
    stockAdjustmentReasons.removeWhere((reason) => reason.id == id);
    notifyListeners();
    return true;
  }

  bool saveStockAdjustment(StockAdjustment adjustment) {
    if (!hasPermission('STOCK_ADJUSTMENTS') ||
        adjustment.storeId.isEmpty ||
        adjustment.adjustmentQuantity == 0 ||
        adjustmentReason(adjustment.reasonId) == null) {
      return false;
    }
    final product = products
        .where((item) => item.id == adjustment.productId)
        .firstOrNull;
    if (product == null) return false;
    if (adjustment.status != 'DRAFT') return false;
    adjustment.previousQuantity = product.stockForStore(adjustment.storeId);
    adjustment.newQuantity =
        adjustment.previousQuantity + adjustment.adjustmentQuantity;
    if (adjustment.newQuantity < 0) return false;
    if (adjustment.createdByName.isEmpty) {
      adjustment.createdByName = _auditName;
      adjustment.createdByRole = _auditRole;
    }
    final index = stockAdjustments.indexWhere(
      (item) => item.id == adjustment.id,
    );
    if (index < 0) {
      stockAdjustments.add(adjustment);
    } else if (stockAdjustments[index].status == 'DRAFT') {
      stockAdjustments[index] = adjustment;
    } else {
      return false;
    }
    notifyListeners();
    _syncInventoryRecord(
      'stock_adjustments',
      adjustment.id,
      adjustment.toJson(),
      'STOCK_ADJUSTMENT_DRAFT_SAVED',
      [adjustment.storeId],
    );
    return true;
  }

  bool applyStockAdjustment(String id) {
    if (!hasPermission('STOCK_ADJUSTMENTS')) return false;
    final adjustment = stockAdjustments
        .where((item) => item.id == id)
        .firstOrNull;
    if (adjustment == null || adjustment.status != 'DRAFT') return false;
    final product = products
        .where((item) => item.id == adjustment.productId)
        .firstOrNull;
    if (product == null || adjustmentReason(adjustment.reasonId) == null)
      return false;
    final current = product.stockForStore(adjustment.storeId);
    final updated = current + adjustment.adjustmentQuantity;
    if (updated < 0) return false;
    product.setStockForStore(adjustment.storeId, updated);
    if (currentStore?.id == adjustment.storeId) product.stock = updated;
    adjustment.previousQuantity = current;
    adjustment.newQuantity = updated;
    adjustment.status = 'APPLIED';
    adjustment.appliedAt = DateTime.now();
    notifyListeners();
    _syncInventoryRecord(
      'stock_adjustments',
      adjustment.id,
      adjustment.toJson(),
      'STOCK_ADJUSTMENT_APPLIED',
      [adjustment.storeId],
    );
    _syncProductRecordToStores(
      product,
      'STOCK_ADJUSTMENT_APPLIED',
      storeIds: [adjustment.storeId],
    );
    return true;
  }

  bool deleteStockAdjustment(String id) {
    if (!hasPermission('STOCK_ADJUSTMENTS')) return false;
    final before = stockAdjustments.length;
    stockAdjustments.removeWhere(
      (item) => item.id == id && item.status == 'DRAFT',
    );
    if (before != stockAdjustments.length) notifyListeners();
    return before != stockAdjustments.length;
  }

  bool saveStockReconciliation(StockReconciliation reconciliation) {
    if (!hasPermission('STOCK_RECONCILIATION') ||
        reconciliation.storeId.isEmpty ||
        reconciliation.lines.isEmpty ||
        reconciliation.lines.any((line) => line.countedQuantity < 0)) {
      return false;
    }
    for (final line in reconciliation.lines) {
      final product = products
          .where((item) => item.id == line.productId)
          .firstOrNull;
      if (product == null) return false;
      line.systemQuantity = product.stockForStore(reconciliation.storeId);
      if (line.variance != 0 && adjustmentReason(line.reasonId) == null) {
        return false;
      }
    }
    if (reconciliation.createdByName.isEmpty) {
      reconciliation.createdByName = _auditName;
      reconciliation.createdByRole = _auditRole;
    }
    final index = stockReconciliations.indexWhere(
      (item) => item.id == reconciliation.id,
    );
    if (index < 0) {
      stockReconciliations.add(reconciliation);
    } else if (stockReconciliations[index].status == 'DRAFT') {
      stockReconciliations[index] = reconciliation;
    } else {
      return false;
    }
    notifyListeners();
    _syncInventoryRecord(
      'stock_reconciliations',
      reconciliation.id,
      reconciliation.toJson(),
      'STOCK_RECONCILIATION_DRAFT_SAVED',
      [reconciliation.storeId],
    );
    return true;
  }

  bool applyStockReconciliation(String id) {
    if (!hasPermission('STOCK_RECONCILIATION')) return false;
    final reconciliation = stockReconciliations
        .where((item) => item.id == id)
        .firstOrNull;
    if (reconciliation == null || reconciliation.status != 'DRAFT')
      return false;
    for (final line in reconciliation.lines) {
      final product = products
          .where((item) => item.id == line.productId)
          .firstOrNull;
      if (product == null ||
          line.countedQuantity < 0 ||
          (line.variance != 0 && adjustmentReason(line.reasonId) == null)) {
        return false;
      }
    }
    for (final line in reconciliation.lines) {
      final product = products
          .where((item) => item.id == line.productId)
          .firstOrNull!;
      final previous = product.stockForStore(reconciliation.storeId);
      final variance = line.countedQuantity - previous;
      if (variance == 0) continue;
      product.setStockForStore(reconciliation.storeId, line.countedQuantity);
      if (currentStore?.id == reconciliation.storeId)
        product.stock = line.countedQuantity;
      stockAdjustments.add(
        StockAdjustment(
          id: 'recon-adjust-${DateTime.now().microsecondsSinceEpoch}-${line.productId}',
          storeId: reconciliation.storeId,
          productId: line.productId,
          previousQuantity: previous,
          adjustmentQuantity: variance,
          newQuantity: line.countedQuantity,
          reasonId: line.reasonId,
          notes:
              'Applied from reconciliation ${reconciliation.id}. ${line.notes}'
                  .trim(),
          status: 'APPLIED',
          createdByName: reconciliation.createdByName,
          createdByRole: reconciliation.createdByRole,
          createdAt: reconciliation.createdAt,
          appliedAt: DateTime.now(),
        ),
      );
    }
    reconciliation.status = 'APPLIED';
    reconciliation.appliedAt = DateTime.now();
    notifyListeners();
    _syncInventoryRecord(
      'stock_reconciliations',
      reconciliation.id,
      reconciliation.toJson(),
      'STOCK_RECONCILIATION_APPLIED',
      [reconciliation.storeId],
    );
    for (final line in reconciliation.lines) {
      final product = products
          .where((item) => item.id == line.productId)
          .firstOrNull;
      if (product != null) {
        _syncProductRecordToStores(
          product,
          'STOCK_RECONCILIATION_APPLIED',
          storeIds: [reconciliation.storeId],
        );
      }
    }
    for (final adjustment in stockAdjustments.where(
      (item) =>
          item.status == 'APPLIED' &&
          item.notes.contains('reconciliation ${reconciliation.id}'),
    )) {
      _syncInventoryRecord(
        'stock_adjustments',
        adjustment.id,
        adjustment.toJson(),
        'RECONCILIATION_VARIANCE_APPLIED',
        [adjustment.storeId],
      );
    }
    return true;
  }

  bool deleteStockReconciliation(String id) {
    if (!hasPermission('STOCK_RECONCILIATION')) return false;
    final before = stockReconciliations.length;
    stockReconciliations.removeWhere(
      (item) => item.id == id && item.status == 'DRAFT',
    );
    if (before != stockReconciliations.length) notifyListeners();
    return before != stockReconciliations.length;
  }

  void updateLoyaltyRules({
    required double pesoPerPoint,
    required double pointValue,
  }) {
    if (!pesoPerPoint.isFinite ||
        !pointValue.isFinite ||
        pesoPerPoint <= 0 ||
        pointValue < 0) {
      return;
    }
    pointsPerCurrency = 1 / pesoPerPoint;
    pointsToCashConversionRate = pointValue;
    final storeId = currentStore?.id;
    if (storeId != null && storeId.isNotEmpty) {
      final data = {
        'id': 'loyalty_rules',
        'pointsPerCurrency': pointsPerCurrency,
        'pointsToCashConversionRate': pointsToCashConversionRate,
      };
      _syncPurchasing(
        'store_settings',
        'loyalty_rules',
        data,
        'LOYALTY_RULES_UPDATED',
      );
      unawaited(_persistLoyaltyRulesLocally(storeId, data));
    }
    notifyListeners();
  }

  Future<void> _persistLoyaltyRulesLocally(
    String storeId,
    Map<String, dynamic> data,
  ) async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final key = base64Url.encode(utf8.encode(storeId)).replaceAll('=', '');
      await File('${directory.path}/loyalty_rules_$key.json')
          .writeAsString(jsonEncode(data), flush: true);
    } catch (_) {}
  }

  Future<void> _loadLoyaltyRulesLocally(String storeId) async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final key = base64Url.encode(utf8.encode(storeId)).replaceAll('=', '');
      final file = File('${directory.path}/loyalty_rules_$key.json');
      if (!await file.exists() || currentStore?.id != storeId) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final earningRate = (decoded['pointsPerCurrency'] as num?)?.toDouble();
      final redemptionRate = (decoded['pointsToCashConversionRate'] as num?)
          ?.toDouble();
      if (earningRate == null ||
          !earningRate.isFinite ||
          earningRate <= 0 ||
          redemptionRate == null ||
          !redemptionRate.isFinite ||
          redemptionRate < 0 ||
          currentStore?.id != storeId) {
        return;
      }
      pointsPerCurrency = earningRate;
      pointsToCashConversionRate = redemptionRate;
      notifyListeners();
    } catch (_) {}
  }

  Future<MayaCheckoutResult> createMayaCheckout({required double amount}) =>
      MayaCheckoutService.createCheckout(
        settings: paymentGateway,
        amount: amount,
        requestReferenceNumber: 'POS-${DateTime.now().millisecondsSinceEpoch}',
        items: List<CartItem>.unmodifiable(cart),
      );

  Future<String> getMayaPaymentStatus(String paymentId) =>
      MayaCheckoutService.getPaymentStatus(
        settings: paymentGateway,
        paymentId: paymentId,
      );

  Future<Directory> _localFileDirectory(String child) async {
    late Directory base;
    try {
      base = await getApplicationDocumentsDirectory();
    } catch (_) {
      base = Directory.systemTemp;
    }
    final directory = Directory('${base.path}/RetailPOS/$child');
    await directory.create(recursive: true);
    return directory;
  }

  /// Opens Android's Storage Access Framework save dialog. The user can select
  /// Downloads, shared storage, or an inserted SD card without broad storage
  /// permissions. The internal export remains as a fallback/audit copy.
  Future<String?> saveReportToExternalStorage(File source) async {
    final extension = source.path.split('.').last.toLowerCase();
    return FilePicker.platform.saveFile(
      dialogTitle: 'Save Retail POS report',
      fileName: source.uri.pathSegments.last,
      type: FileType.custom,
      allowedExtensions: [extension],
      bytes: await source.readAsBytes(),
    );
  }

  Future<File> exportTransactionsCsv() async {
    final dir = await _localFileDirectory('exports');
    final file = File(
      '${dir.path}/retail_pos_transactions_${DateTime.now().millisecondsSinceEpoch}.csv',
    );
    final rows = <List<dynamic>>[
      ['Receipt', 'Date', 'Store', 'POS', 'Cashier', 'Amount', 'Payment'],
    ];
    rows.addAll(
      sales.map(
        (x) => [
          x.id,
          x.createdAt.toIso8601String(),
          x.storeId,
          currentPosId,
          x.cashierName,
          x.total.toStringAsFixed(2),
          x.paymentType,
        ],
      ),
    );
    await file.writeAsString(
      const ListToCsvConverter().convert(rows),
      flush: true,
    );
    return file;
  }

  Future<File> exportTransactionsPdf() async {
    final dir = await _localFileDirectory('exports');
    final file = File(
      '${dir.path}/retail_pos_transactions_${DateTime.now().millisecondsSinceEpoch}.pdf',
    );
    final document = pw.Document();
    document.addPage(
      pw.MultiPage(
        build: (_) => [
          pw.Text('Retail POS Transactions', style: pw.TextStyle(fontSize: 20)),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: const ['Receipt', 'Date', 'Store', 'Amount', 'Payment'],
            data: sales
                .map(
                  (x) => [
                    x.id,
                    x.createdAt.toIso8601String().substring(0, 16),
                    x.storeId,
                    '₱${x.total.toStringAsFixed(2)}',
                    x.paymentType,
                  ],
                )
                .toList(),
          ),
        ],
      ),
    );
    await file.writeAsBytes(await document.save(), flush: true);
    return file;
  }

  List<SaleRecord> filteredSalesReport({
    DateTime? from,
    DateTime? to,
    String? storeId,
    String? posId,
    String? cashierName,
    String? paymentType,
  }) {
    final start = from == null
        ? null
        : DateTime(from.year, from.month, from.day);
    final end = to == null
        ? null
        : DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
    return sales
        .where(
          (sale) =>
              (start == null || !sale.createdAt.isBefore(start)) &&
              (end == null || !sale.createdAt.isAfter(end)) &&
              (isAdmin ||
                  sale.storeId == currentStore?.id ||
                  stores
                          .where((store) => store.id == sale.storeId)
                          .firstOrNull
                          ?.ownerId ==
                      currentUser?.accountId) &&
              (storeId == null || sale.storeId == storeId) &&
              (posId == null || sale.posId == posId) &&
              (cashierName == null || sale.cashierName == cashierName) &&
              (paymentType == null || sale.paymentType == paymentType),
        )
        .toList();
  }

  Future<File> exportSalesReportXls({
    DateTime? from,
    DateTime? to,
    String? storeId,
    String? posId,
    String? cashierName,
    String? paymentType,
  }) async {
    final dir = await _localFileDirectory('exports');
    final file = File(
      '${dir.path}/retail_pos_sales_${DateTime.now().millisecondsSinceEpoch}.xls',
    );
    final rows = <List<String>>[
      [
        'Receipt',
        'Date',
        'Store',
        'POS',
        'Cashier',
        'Amount',
        'Tax',
        'Loyalty Redeemed',
        'Customer Credits',
        'Payment',
      ],
      ...filteredSalesReport(
        from: from,
        to: to,
        storeId: storeId,
        posId: posId,
        cashierName: cashierName,
        paymentType: paymentType,
      ).map(
        (sale) => [
          sale.id,
          sale.createdAt.toIso8601String(),
          sale.storeId,
          sale.posId,
          sale.cashierName,
          sale.total.toStringAsFixed(2),
          sale.taxTotal.toStringAsFixed(2),
          sale.loyaltyRedeemedCash.toStringAsFixed(2),
          sale.customerCreditUsed.toStringAsFixed(2),
          sale.paymentType,
        ],
      ),
    ];
    String cell(String value) => value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
    final htmlRows = rows
        .map(
          (row) =>
              '<tr>${row.map((value) => '<td>${cell(value)}</td>').join()}</tr>',
        )
        .join();
    await file.writeAsString(
      '<html><head><meta charset="utf-8"></head><body><table>$htmlRows</table></body></html>',
      flush: true,
    );
    return file;
  }

  Future<File> exportSalesReportPdf({
    DateTime? from,
    DateTime? to,
    String? storeId,
    String? posId,
    String? cashierName,
    String? paymentType,
  }) async {
    final dir = await _localFileDirectory('exports');
    final file = File(
      '${dir.path}/retail_pos_sales_${DateTime.now().millisecondsSinceEpoch}.pdf',
    );
    final report = filteredSalesReport(
      from: from,
      to: to,
      storeId: storeId,
      posId: posId,
      cashierName: cashierName,
      paymentType: paymentType,
    );
    final document = pw.Document();
    document.addPage(
      pw.MultiPage(
        build: (_) => [
          pw.Text('Retail POS Sales Report', style: pw.TextStyle(fontSize: 20)),
          pw.SizedBox(height: 8),
          pw.Text(
            'From: ${from?.toIso8601String().substring(0, 10) ?? 'All'}  To: ${to?.toIso8601String().substring(0, 10) ?? 'All'}',
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: const [
              'Receipt',
              'Date',
              'Store',
              'POS',
              'Cashier',
              'Amount',
              'Tax',
              'Loyalty Redeemed',
              'Customer Credits',
              'Payment',
            ],
            data: report
                .map(
                  (sale) => [
                    sale.id,
                    sale.createdAt.toIso8601String().substring(0, 16),
                    sale.storeId,
                    sale.posId,
                    sale.cashierName,
                    'PHP ${sale.total.toStringAsFixed(2)}',
                    'PHP ${sale.taxTotal.toStringAsFixed(2)}',
                    'PHP ${sale.loyaltyRedeemedCash.toStringAsFixed(2)}',
                    'PHP ${sale.customerCreditUsed.toStringAsFixed(2)}',
                    sale.paymentType,
                  ],
                )
                .toList(),
          ),
        ],
      ),
    );
    await file.writeAsBytes(await document.save(), flush: true);
    return file;
  }

  Future<void> setKioskMode(bool enabled) async {
    kioskMode = enabled;
    await SystemChrome.setEnabledSystemUIMode(
      enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    final storeId = currentStore?.id;
    if (storeId != null && storeId.isNotEmpty) {
      unawaited(
        FirebaseService.upsertStorePurchasingDocument(
          storeId: storeId,
          collection: 'store_settings',
          documentId: 'pos_display',
          data: {'kioskMode': enabled, 'secondaryMonitorEnabled': true},
        ),
      );
    }
    notifyListeners();
  }

  // --- Processing Sales & Loyalty ---
  Future<bool> completeSale({
    required String paymentType,
    double cashPaid = 0.0,
    double loyaltyRedeemedCash = 0.0,
    double customerCreditUsed = 0.0,
    String? giftChequeNumber,
    double giftChequeAmount = 0.0,
  }) async {
    if (_saleCompletionInProgress) return false;
    _saleCompletionInProgress = true;
    try {
      return await _completeSaleInternal(
        paymentType: paymentType,
        cashPaid: cashPaid,
        loyaltyRedeemedCash: loyaltyRedeemedCash,
        customerCreditUsed: customerCreditUsed,
        giftChequeNumber: giftChequeNumber,
        giftChequeAmount: giftChequeAmount,
      );
    } finally {
      _saleCompletionInProgress = false;
    }
  }

  Future<bool> _completeSaleInternal({
    required String paymentType,
    double cashPaid = 0.0,
    double loyaltyRedeemedCash = 0.0,
    double customerCreditUsed = 0.0,
    String? giftChequeNumber,
    double giftChequeAmount = 0.0,
  }) async {
    if (cart.isEmpty) return false;
    if (!isAdmin && currentRoleName == 'Cashier' && currentShift == null) {
      return false;
    }
    if (!cartGrandTotal.isFinite || cartGrandTotal < 0) return false;
    if (!loyaltyRedeemedCash.isFinite ||
        !customerCreditUsed.isFinite ||
        !giftChequeAmount.isFinite ||
        loyaltyRedeemedCash < 0 ||
        customerCreditUsed < 0 ||
        giftChequeAmount < 0 ||
        loyaltyRedeemedCash > cartGrandTotal + .01 ||
        customerCreditUsed >
            (cartGrandTotal - loyaltyRedeemedCash).clamp(0, double.infinity) +
                .01) {
      return false;
    }
    if (customerCreditUsed > 0 &&
        (paymentType != 'CUSTOMER_CREDIT' ||
            !adminSettings.customerCreditsFeatureEnabled)) {
      return false;
    }
    if (loyaltyRedeemedCash > 0 &&
        (!adminSettings.loyaltyCustomerFeatureEnabled ||
            pointsToCashConversionRate <= 0 ||
            selectedCustomer == null ||
            loyaltyRedeemedCash / pointsToCashConversionRate >
                selectedCustomer!.loyaltyPoints + .009))
      return false;
    if (paymentType == 'CUSTOMER_CREDIT' &&
        (!adminSettings.customerCreditsFeatureEnabled ||
            selectedCustomer == null ||
            (customerCreditUsed - (cartGrandTotal - loyaltyRedeemedCash))
                    .abs() >
                .01))
      return false;
    final payable = (cartGrandTotal - loyaltyRedeemedCash - customerCreditUsed)
        .clamp(0, 999999)
        .toDouble();
    if (customerCreditUsed > 0 &&
        (selectedCustomer == null ||
            customerCreditUsed > selectedCustomer!.customerCredit + .009)) {
      return false;
    }
    if ((paymentType == 'CASH' && !cashPaymentEnabled) ||
        (paymentType == 'GIFT_CHEQUE' && !giftChequePaymentEnabled) ||
        (paymentType == 'MAYA' && !mayaPaymentEnabled) ||
        (paymentType == 'CUSTOMER_CREDIT' && !customerCreditsPaymentEnabled)) {
      return false;
    }
    if (paymentType == 'CASH' && (!cashPaid.isFinite || cashPaid < payable)) {
      return false;
    }
    if (paymentType == 'LOYALTY' &&
        (!adminSettings.loyaltyCustomerFeatureEnabled ||
            pointsToCashConversionRate <= 0 ||
            selectedCustomer == null ||
            loyaltyRedeemedCash < cartGrandTotal ||
            loyaltyRedeemedCash / pointsToCashConversionRate >
                selectedCustomer!.loyaltyPoints + .009)) {
      return false;
    }
    GiftCheque? giftCheque;
    if (paymentType == 'GIFT_CHEQUE') {
      giftCheque = findGiftCheque(giftChequeNumber ?? '');
      if (giftCheque == null ||
          giftChequeAmount < payable - .01 ||
          giftChequeAmount > payable + .01 ||
          !giftCheque.isUsable ||
          giftChequeAmount > giftCheque.remainingBalance + .01)
        return false;
    }
    lastChangeDue = paymentType == 'CASH' ? cashPaid - payable : 0;
    final hasInsufficientStock = cart.any((item) {
      final product = products.where(
        (candidate) => candidate.id == item.product.id,
      );
      if (product.isEmpty) return true;
      final available = item.product.isWeightBased && item.weightKg != null
          ? product.first.stockWeightForStore(currentStore?.id ?? '')
          : product.first.stockForStore(currentStore?.id ?? '').toDouble();
      final required = item.product.isWeightBased && item.weightKg != null
          ? item.weightKg!
          : item.baseUnitQuantity.toDouble();
      return available < required;
    });
    if (hasInsufficientStock) return false;

    final completedAt = DateTime.now();
    final saleId =
        '${completedAt.microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32).toRadixString(16)}';
    ReceiptVoucher? receiptVoucher;
    if (routerOsSettings.enabled) {
      try {
        final voucher = await RouterOsVoucherService.createVoucher(
          settings: routerOsSettings,
          receiptNumber: saleId,
        );
        lastHotspotVoucher = voucher;
        receiptVoucher = ReceiptVoucher(
          username: voucher.username,
          password: voucher.password,
          profile: voucher.profile,
          duration: voucher.duration,
          expiresAt: voucher.expiresAt,
        );
        routerOsMessage = 'Voucher ${voucher.username} created.';
      } catch (error) {
        routerOsMessage = 'Voucher creation failed: $error';
        notifyListeners();
        return false;
      }
    }
    final receiptLines = cart
        .map((item) {
          final discount = item.product.discountId == null
              ? null
              : discounts
                    .where((d) => d.id == item.product.discountId)
                    .firstOrNull;
          final lineTotal =
              item.baseTotal * (1 - (discount?.percentage ?? 0) / 100);
          final labelName = item.product.isWeightBased && item.weightKg != null
              ? '${item.product.name} (${item.weightKg!.toStringAsFixed(3)} kg)'
              : '${item.product.name} (${item.sellingUnit})';
          return ReceiptLine(
            name: labelName,
            quantity: item.quantity,
            total: lineTotal,
          );
        })
        .toList(growable: false);
    final receipt = SaleReceipt(
      receiptNumber: saleId,
      createdAt: completedAt,
      storeName: currentStore?.name ?? 'Retail POS',
      storeAddress: currentStore?.address ?? '',
      cashierName:
          currentShift?.cashierName ?? currentUser?.displayName ?? 'Cashier',
      posName: currentShift?.posName ?? currentPosId,
      lines: receiptLines,
      subtotal: cartSubtotal,
      discount: cartTotalDiscount,
      taxTotal: cartTaxTotal,
      orderType: currentOrderType,
      loyaltyRedeemed: loyaltyRedeemedCash,
      total: cartGrandTotal,
      paymentType: paymentType,
      templateHeader: printerTemplate.header,
      templateFooter: printerTemplate.footer,
      logoData: printerTemplate.logoData,
      hotspotVoucher: receiptVoucher,
      giftChequeNumber: giftCheque?.number,
      giftChequeAmount: giftChequeAmount,
      giftChequeRemainingBalance: giftCheque == null
          ? null
          : giftCheque.remainingBalance - giftChequeAmount,
      customerCreditUsed: customerCreditUsed,
    );
    final storageEstimate = utf8.encode(
      jsonEncode({
        'receipt': receipt.receiptNumber,
        'lines': receipt.lines
            .map(
              (line) => {
                'name': line.name,
                'quantity': line.quantity,
                'total': line.total,
              },
            )
            .toList(),
        'total': receipt.total,
        'paymentType': paymentType,
      }),
    );
    storageInsufficient = !canStoreBytes(storageEstimate.length + 512);

    final loyaltyPointsEarned =
        selectedCustomer != null && paymentType != 'LOYALTY'
        ? cartGrandTotal * pointsPerCurrency
        : 0.0;
    final saleLines = cart
        .map(
          (item) => SaleLineRecord(
            productId: item.product.id,
            productName: item.product.name,
            quantity: item.quantity,
            total: item.baseTotal,
            weightKg: item.weightKg,
            unitsPerSale: item.unitsPerSale,
            sellingUnit: item.sellingUnit,
          ),
        )
        .toList(growable: false);
    final saleRecord = SaleRecord(
      id: receipt.receiptNumber,
      createdAt: completedAt,
      storeId: currentStore?.id ?? '',
      cashierName: receipt.cashierName,
      total: receipt.total,
      subtotal: cartSubtotal,
      discount: cartTotalDiscount,
      paymentType: paymentType,
      posId: currentPosId,
      lines: saleLines,
      loyaltyRedeemedCash: loyaltyRedeemedCash,
      loyaltyPointsEarned: loyaltyPointsEarned,
      customerCreditUsed: customerCreditUsed,
      taxTotal: cartTaxTotal,
      customerId: selectedCustomer?.id,
      orderType: currentOrderType,
    );
    if (!await persistSale(saleRecord)) {
      storageInsufficient = true;
      if (hasListeners) notifyListeners();
      return false;
    }
    sales.add(saleRecord);

    if (customerCreditUsed > 0) {
      selectedCustomer!.customerCredit =
          (selectedCustomer!.customerCredit - customerCreditUsed).clamp(
            0,
            double.infinity,
          );
      unawaited(
        _persistJsonLine('customer_credit_ledger.jsonl', {
          'customerId': selectedCustomer!.id,
          'receiptId': receipt.receiptNumber,
          'amount': -customerCreditUsed,
          'balance': selectedCustomer!.customerCredit,
          'createdAt': completedAt.toIso8601String(),
        }),
      );
    }
    if (giftCheque != null &&
        !redeemGiftCheque(
          number: giftCheque.number,
          amount: giftChequeAmount,
          saleId: receipt.receiptNumber,
        ))
      return false;

    // Inventory update
    for (var item in cart) {
      int idx = products.indexWhere((p) => p.id == item.product.id);
      if (idx != -1) {
        final storeId = currentStore?.id ?? '';
        if (item.product.isWeightBased && item.weightKg != null) {
          final availableWeight = products[idx].stockWeightForStore(storeId);
          products[idx].setStockWeightForStore(
            storeId,
            (availableWeight - item.weightKg!).clamp(0, double.infinity),
          );
        } else {
          products[idx].setStockForStore(
            storeId,
            products[idx].stockForStore(storeId) - item.baseUnitQuantity,
          );
          products[idx].stock = products[idx].stockForStore(storeId);
        }
        _syncProductRecordToStores(
          products[idx],
          'POS_SALE_STOCK_DEDUCTED',
          storeIds: [storeId],
        );
      }
    }

    // Shift updates
    if (currentShift != null && currentShift!.isOpen) {
      if (paymentType == 'CASH') {
        currentShift!.cashSales += (cartGrandTotal - loyaltyRedeemedCash);
      } else if (paymentType == 'MAYA') {
        currentShift!.mayaSales += (cartGrandTotal - loyaltyRedeemedCash);
      } else if (paymentType == 'CARD') {
        currentShift!.cardSales += (cartGrandTotal - loyaltyRedeemedCash);
      } else if (paymentType == 'CUSTOMER_CREDIT') {
        currentShift!.customerCreditSales += customerCreditUsed;
      } else if (paymentType != 'LOYALTY') {
        currentShift!.digitalSales += payable;
      }
      currentShift!.loyaltyRedeemedCash += loyaltyRedeemedCash;
      currentShift!.taxTotal += cartTaxTotal;
      final special = activeSpecialDiscount;
      if (special?.type == 'Senior Citizen') {
        currentShift!.seniorDiscountTotal += cartSpecialDiscount;
      } else if (special?.type == 'PWD') {
        currentShift!.pwdDiscountTotal += cartSpecialDiscount;
      }
    }

    // Earn points for customer
    if (selectedCustomer != null) {
      if (loyaltyRedeemedCash > 0) {
        selectedCustomer!.loyaltyPoints -=
            loyaltyRedeemedCash / pointsToCashConversionRate;
        unawaited(
          _persistJsonLine('customer_loyalty_ledger.jsonl', {
            'customerId': selectedCustomer!.id,
            'receiptId': receipt.receiptNumber,
            'amountCash': -loyaltyRedeemedCash,
            'balancePoints': selectedCustomer!.loyaltyPoints,
            'createdAt': completedAt.toIso8601String(),
          }),
        );
      }
      if (loyaltyPointsEarned > 0) {
        selectedCustomer!.loyaltyPoints += loyaltyPointsEarned;
        unawaited(
          _persistJsonLine('customer_loyalty_ledger.jsonl', {
            'customerId': selectedCustomer!.id,
            'receiptId': receipt.receiptNumber,
            'amountPoints': loyaltyPointsEarned,
            'balancePoints': selectedCustomer!.loyaltyPoints,
            'event': 'SALE_POINTS_EARNED',
            'createdAt': completedAt.toIso8601String(),
          }),
        );
      }
      unawaited(_queueCustomerProfilesPersistence());
      if (currentStore != null) {
        _syncPurchasing(
          'loyalty_customers',
          selectedCustomer!.id,
          selectedCustomer!.toCloudJson(),
          'LOYALTY_BALANCE_UPDATED_BY_SALE',
        );
      }
    }

    lastReceipt = receipt;
    final kioskOrder = activeKioskOrderId == null
        ? null
        : kioskOrderFor(activeKioskOrderId!);
    if (kioskOrder != null) {
      kioskOrder.status = 'COMPLETED';
      kioskOrder.completedReceiptNumber = receipt.receiptNumber;
      parkedCarts.removeWhere((item) => item.kioskOrderId == kioskOrder.id);
      _syncPurchasing(
        'kiosk_orders',
        kioskOrder.id,
        kioskOrder.toJson(),
        'KIOSK_ORDER_COMPLETED',
      );
    }
    clearCart(paymentStatus: 'Payment received • $paymentType');
    if (printer.enabled &&
        (printer.isConnected || printer.activeBuiltInPrinter != null)) {
      unawaited(printer.printSaleReceipt(receipt));
      if (cashDrawerEnabled) unawaited(printer.openCashDrawer());
    }
    return true;
  }

  SaleRecord? findSale(String receiptNumber) => sales
      .where(
        (sale) => sale.id.toLowerCase() == receiptNumber.trim().toLowerCase(),
      )
      .firstOrNull;

  SaleReceipt receiptForSale(SaleRecord sale) {
    final store = stores.where((s) => s.id == sale.storeId).firstOrNull;
    return SaleReceipt(
      receiptNumber: sale.id,
      createdAt: sale.createdAt,
      storeName: store?.name ?? sale.storeId,
      storeAddress: store?.address ?? '',
      cashierName: sale.cashierName,
      posName: sale.posId,
      lines: sale.lines
          .map(
            (line) => ReceiptLine(
              name: line.weightKg != null
                  ? '${line.productName} (${line.weightKg!.toStringAsFixed(3)} kg)'
                  : line.sellingUnit.isEmpty
                  ? line.productName
                  : '${line.productName} (${line.sellingUnit})',
              quantity: line.quantity,
              total: line.total,
            ),
          )
          .toList(),
      subtotal: sale.subtotal > 0 ? sale.subtotal : sale.total,
      discount: sale.discount,
      orderType: sale.orderType,
      taxTotal: sale.taxTotal,
      loyaltyRedeemed: 0,
      total: sale.total,
      paymentType: sale.paymentType,
      templateHeader: printerTemplate.header,
      templateFooter: printerTemplate.footer,
      logoData: printerTemplate.logoData,
    );
  }

  bool refundSale(
    String receiptNumber, {
    String note = '',
    Map<String, int>? selectedQuantities,
    RefundAuthorization? authorization,
  }) {
    if (authorization == null) return false;
    final sale = findSale(receiptNumber);
    if (sale == null || sale.lines.isEmpty) return false;
    final alreadyRefunded = <String, int>{};
    for (final record in refundRecords.where(
      (record) => record.receiptId == sale.id,
    )) {
      for (final line in record.lines) {
        alreadyRefunded[line.productId] =
            (alreadyRefunded[line.productId] ?? 0) + line.quantity;
      }
    }
    final requested =
        selectedQuantities ??
        {
          for (final line in sale.lines)
            line.productId:
                line.quantity - (alreadyRefunded[line.productId] ?? 0),
        };
    final refundLines = <SaleLineRecord>[];
    var refundTotal = 0.0;
    final saleLineValueTotal = sale.lines.fold<double>(
      0,
      (sum, item) => sum + item.total,
    );
    for (final line in sale.lines) {
      final remaining = line.quantity - (alreadyRefunded[line.productId] ?? 0);
      final quantity = requested[line.productId] ?? 0;
      if (quantity < 0 || quantity > remaining) return false;
      if (quantity == 0) continue;
      final product = products.where((p) => p.id == line.productId).firstOrNull;
      if (product == null) continue;
      final amount = line.total * quantity / line.quantity;
      refundLines.add(
        SaleLineRecord(
          productId: line.productId,
          productName: line.productName,
          quantity: quantity,
          total: amount,
          unitsPerSale: line.unitsPerSale,
          sellingUnit: line.sellingUnit,
          weightKg: line.weightKg == null
              ? null
              : line.weightKg! * quantity / line.quantity,
        ),
      );
      refundTotal += saleLineValueTotal <= 0
          ? 0
          : amount * sale.total / saleLineValueTotal;
    }
    if (refundLines.isEmpty) return false;
    final priorCreditRestored = refundRecords
        .where((r) => r.receiptId == sale.id)
        .fold<double>(0, (sum, r) => sum + r.customerCreditRestored);
    final priorLoyaltyRestored = refundRecords
        .where((r) => r.receiptId == sale.id)
        .fold<double>(0, (sum, r) => sum + r.loyaltyRestoredCash);
    final saleLineGross = sale.lines.fold<double>(
      0,
      (sum, line) => sum + line.total,
    );
    final creditRestored = saleLineGross <= 0 || sale.total <= 0
        ? 0.0
        : (refundTotal * sale.customerCreditUsed / sale.total)
              .clamp(
                0,
                (sale.customerCreditUsed - priorCreditRestored).clamp(
                  0,
                  double.infinity,
                ),
              )
              .toDouble();
    final loyaltyRestoredCash = saleLineGross <= 0 || sale.total <= 0
        ? 0.0
        : (refundTotal * sale.loyaltyRedeemedCash / sale.total)
              .clamp(
                0,
                (sale.loyaltyRedeemedCash - priorLoyaltyRestored).clamp(
                  0,
                  double.infinity,
                ),
              )
              .toDouble();
    final priorLoyaltyPointsReversed = refundRecords
        .where((record) => record.receiptId == sale.id)
        .fold<double>(0, (sum, record) => sum + record.loyaltyPointsReversed);
    final loyaltyPointsReversed = sale.total <= 0
        ? 0.0
        : (refundTotal * sale.loyaltyPointsEarned / sale.total)
              .clamp(
                0,
                (sale.loyaltyPointsEarned - priorLoyaltyPointsReversed).clamp(
                  0,
                  double.infinity,
                ),
              )
              .toDouble();
    final cashRefundAmount = sale.paymentType == 'CASH'
        ? (refundTotal - creditRestored - loyaltyRestoredCash)
              .clamp(0, double.infinity)
              .toDouble()
        : 0.0;
    // Restore stock and original stored-value balances after all quantities validate.
    for (final line in refundLines) {
      final product = products.firstWhere((p) => p.id == line.productId);
      if (line.weightKg != null && product.isWeightBased) {
        product.setStockWeightForStore(
          sale.storeId,
          product.stockWeightForStore(sale.storeId) + line.weightKg!,
        );
      } else {
        product.setStockForStore(
          sale.storeId,
          product.stockForStore(sale.storeId) +
              line.quantity * line.unitsPerSale,
        );
        product.stock = product.stockForStore(sale.storeId);
      }
      _syncProductRecordToStores(
        product,
        'POS_REFUND_STOCK_RESTORED',
        storeIds: [sale.storeId],
      );
    }
    final customer = sale.customerId == null
        ? null
        : customers.where((c) => c.id == sale.customerId).firstOrNull;
    if (customer != null) {
      if (creditRestored > 0) customer.customerCredit += creditRestored;
      if (loyaltyRestoredCash > 0 && pointsToCashConversionRate > 0)
        customer.loyaltyPoints +=
            loyaltyRestoredCash / pointsToCashConversionRate;
      if (loyaltyPointsReversed > 0) {
        customer.loyaltyPoints =
            (customer.loyaltyPoints - loyaltyPointsReversed)
                .clamp(0, double.infinity)
                .toDouble();
      }
      unawaited(_queueCustomerProfilesPersistence());
      _syncPurchasing(
        'loyalty_customers',
        customer.id,
        customer.toCloudJson(),
        'LOYALTY_BALANCE_UPDATED_BY_REFUND',
        storeIdOverride: sale.storeId,
      );
      if (creditRestored > 0)
        unawaited(
          _persistJsonLine('customer_credit_ledger.jsonl', {
            'customerId': customer.id,
            'receiptId': sale.id,
            'amount': creditRestored,
            'balance': customer.customerCredit,
            'event': 'REFUND_CREDIT_RESTORE',
            'createdAt': DateTime.now().toIso8601String(),
          }),
        );
      if (loyaltyRestoredCash > 0)
        unawaited(
          _persistJsonLine('customer_loyalty_ledger.jsonl', {
            'customerId': customer.id,
            'receiptId': sale.id,
            'amountCash': loyaltyRestoredCash,
            'balancePoints': customer.loyaltyPoints,
            'event': 'REFUND_LOYALTY_RESTORE',
            'createdAt': DateTime.now().toIso8601String(),
          }),
        );
      if (loyaltyPointsReversed > 0)
        unawaited(
          _persistJsonLine('customer_loyalty_ledger.jsonl', {
            'customerId': customer.id,
            'receiptId': sale.id,
            'amountPoints': -loyaltyPointsReversed,
            'balancePoints': customer.loyaltyPoints,
            'event': 'REFUND_EARNED_POINTS_REVERSED',
            'createdAt': DateTime.now().toIso8601String(),
          }),
        );
    }
    final fullyRefunded = sale.lines.every(
      (line) =>
          (alreadyRefunded[line.productId] ?? 0) +
              (requested[line.productId] ?? 0) >=
          line.quantity,
    );
    if (fullyRefunded) refundedReceiptIds.add(sale.id);
    final record = RefundRecord(
      receiptId: sale.id,
      refundedAt: DateTime.now(),
      cashierName: currentUser?.displayName ?? 'Cashier',
      total: refundTotal,
      note: note.trim().isEmpty ? 'Customer refund' : note.trim(),
      lines: refundLines,
      loyaltyRestoredCash: loyaltyRestoredCash,
      loyaltyPointsReversed: loyaltyPointsReversed,
      customerCreditRestored: creditRestored,
      cashRefundAmount: cashRefundAmount,
      refundedBy: authorization.approverName,
      authorizationMethod: authorization.method,
    );
    refundRecords.add(record);
    if (currentShift != null && currentShift!.isOpen) {
      currentShift!.refundTotal += refundTotal;
      currentShift!.cashRefundTotal += cashRefundAmount;
    }
    unawaited(_persistJsonLine('refunds.jsonl', record.toJson()));
    _syncPurchasing(
      'refunds',
      'refund-${sale.id}-${record.refundedAt.microsecondsSinceEpoch}',
      record.toJson(),
      'POS_REFUND_COMPLETED',
      storeIdOverride: sale.storeId,
    );
    if (printer.enabled &&
        (printer.isConnected || printer.activeBuiltInPrinter != null)) {
      final store = stores.where((item) => item.id == sale.storeId).firstOrNull;
      final refundReceipt = SaleReceipt(
        receiptNumber:
            'REF-${sale.id}-${record.refundedAt.millisecondsSinceEpoch}',
        createdAt: record.refundedAt,
        storeName: store?.name ?? sale.storeId,
        storeAddress: store?.address ?? '',
        cashierName: record.refundedBy,
        posName: sale.posId,
        lines: refundLines
            .map(
              (line) => ReceiptLine(
                name: line.weightKg == null
                    ? line.productName
                    : '${line.productName} (${line.weightKg!.toStringAsFixed(3)} kg)',
                quantity: line.quantity,
                total: line.total,
              ),
            )
            .toList(growable: false),
        subtotal: refundTotal,
        discount: 0,
        loyaltyRedeemed: loyaltyRestoredCash,
        total: refundTotal,
        paymentType: 'REFUND • ${sale.paymentType}',
        orderType: sale.orderType,
        templateHeader: 'REFUND RECEIPT',
        templateFooter:
            '${printerTemplate.footer} • Approved by ${record.refundedBy}',
        logoData: printerTemplate.logoData,
      );
      unawaited(printer.printSaleReceipt(refundReceipt));
    }
    notifyListeners();
    return true;
  }

  void saveStorageSettings({
    required String provider,
    required bool enabled,
    String endpoint = '',
    String bucket = '',
    String accessKey = '',
    String secretKey = '',
    double? subscriptionPricePerMb,
  }) {
    storageSettings.provider = provider;
    storageSettings.enabled = enabled;
    storageSettings.endpoint = endpoint.trim();
    storageSettings.bucket = bucket.trim();
    storageSettings.accessKey = accessKey.trim();
    storageSettings.secretKey = secretKey.trim();
    if (subscriptionPricePerMb != null && subscriptionPricePerMb >= 0) {
      storageSettings.subscriptionPricePerMb = subscriptionPricePerMb;
    }
    notifyListeners();
  }

  Future<bool> _persistJsonLine(
    String filename,
    Map<String, dynamic> value,
  ) async {
    final encoded = jsonEncode({
      'file': filename,
      'bucket': storageSettings.bucket,
      'record': value,
    });
    final bytes = utf8.encode(encoded).length;
    final previous = _localJournalWrites[filename] ?? Future<void>.value();
    final turn = Completer<void>();
    _localJournalWrites[filename] = turn.future;
    try {
      await previous.catchError((_) {});
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/$filename');
      await file.writeAsString(
        '$encoded\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      return false;
    } finally {
      turn.complete();
    }
    _recordStorageBytes(bytes);
    if (storageSettings.enabled &&
        storageSettings.provider != 'LOCAL' &&
        storageSettings.endpoint.isNotEmpty) {
      unawaited(_postJsonLineToRemote(encoded));
    }
    if (hasListeners) notifyListeners();
    return true;
  }

  Future<void> _postJsonLineToRemote(String encoded) async {
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final request = await client.postUrl(Uri.parse(storageSettings.endpoint));
      request.headers.contentType = ContentType.json;
      request.headers.add('x-storage-bucket', storageSettings.bucket);
      request.add(utf8.encode(encoded));
      await request.close().timeout(const Duration(seconds: 8));
      storageSettings.lastSync = DateTime.now();
    } catch (_) {
      // Remote object storage is best-effort; the local journal remains authoritative.
    } finally {
      client?.close(force: true);
    }
  }

  String _saleCloudAckKey(String storeId, String saleId) => '$storeId|$saleId';

  Future<void> _loadLocalSales() async {
    if (_localSalesLoaded || _localSalesLoading) return;
    _localSalesLoading = true;
    var storageReady = false;
    try {
      final dir = await getApplicationDocumentsDirectory();
      storageReady = true;
      final ackFile = File('${dir.path}/firestore_sales_ack.jsonl');
      if (await ackFile.exists()) {
        for (final line in await ackFile.readAsLines()) {
          try {
            final envelope = jsonDecode(line);
            final record = envelope is Map ? envelope['record'] : null;
            if (record is Map) {
              final store = record['storeId']?.toString() ?? '';
              final id = record['saleId']?.toString() ?? '';
              if (store.isNotEmpty && id.isNotEmpty) {
                _cloudAcknowledgedSaleKeys.add(_saleCloudAckKey(store, id));
              }
            }
          } catch (_) {}
        }
      }
      final file = File('${dir.path}/transactions.jsonl');
      if (await file.exists()) {
        for (final line in await file.readAsLines()) {
          if (line.trim().isEmpty) continue;
          try {
            final envelope = jsonDecode(line);
            final raw = envelope is Map ? envelope['record'] : null;
            if (raw is! Map) continue;
            final sale = SaleRecord.fromJson(Map<String, dynamic>.from(raw));
            if (sale.id.isNotEmpty && !sales.any((x) => x.id == sale.id))
              sales.add(sale);
          } catch (_) {}
        }
      }
    } catch (_) {
      // A damaged journal line is skipped; valid lines remain available.
    } finally {
      _localSalesLoaded = storageReady;
      _localSalesLoading = false;
    }
    if (!_localSalesLoaded) return;
    _replayUnacknowledgedLocalSales();
    if (hasListeners) notifyListeners();
  }

  void _replayUnacknowledgedLocalSales() {
    final user = currentUser;
    final store = currentStore;
    if (!_localSalesLoaded || user == null || store == null) return;
    for (final sale in sales.where((item) => item.storeId == store.id)) {
      final ackKey = _saleCloudAckKey(sale.storeId, sale.id);
      final outboxKey = '${sale.storeId}|sales|${sale.id}';
      if (_cloudAcknowledgedSaleKeys.contains(ackKey) ||
          _firestoreWriteOutbox.any((entry) => entry['key'] == outboxKey)) {
        continue;
      }
      unawaited(
        _enqueueFirestoreWrite(
          storeId: sale.storeId,
          collection: 'sales',
          documentId: sale.id,
          data: sale.toJson(),
          eventType: 'LOCAL_SALE_RECOVERY',
        ),
      );
    }
  }

  Future<bool> _markSaleCloudAcknowledged(String storeId, String saleId) async {
    final key = _saleCloudAckKey(storeId, saleId);
    if (_cloudAcknowledgedSaleKeys.contains(key)) return true;
    final stored = await _persistJsonLine('firestore_sales_ack.jsonl', {
      'storeId': storeId,
      'saleId': saleId,
      'acknowledgedAt': DateTime.now().toIso8601String(),
    });
    if (stored) _cloudAcknowledgedSaleKeys.add(key);
    return stored;
  }

  Future<bool> persistSale(SaleRecord sale) async {
    final stored = await _persistJsonLine('transactions.jsonl', sale.toJson());
    if (stored) {
      storageSettings.localTransactionCount++;
      _syncPurchasing(
        'sales',
        sale.id,
        sale.toJson(),
        'POS_SALE_COMPLETED',
        storeIdOverride: sale.storeId,
      );
    }
    if (hasListeners) notifyListeners();
    return stored;
  }

  void saveSpecialDiscount(SpecialDiscount discount) {
    final i = specialDiscounts.indexWhere((item) => item.id == discount.id);
    if (i == -1) {
      specialDiscounts.add(discount);
    } else {
      specialDiscounts[i] = discount;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cartSnapshotRestoreTimer?.cancel();
    unawaited(_saveCartSessionSnapshot());
    posLockTimer?.cancel();
    _outboxRetryTimer?.cancel();
    _notificationSubscription?.cancel();
    _giftChequeSyncSubscription?.cancel();
    _customerDisplaySettingsSyncSubscription?.cancel();
    _scaleClient?.dispose();
    bluetoothScale.dispose();
    customerDisplay.dispose();
    nativeCustomerDisplay.dispose();
    printer.dispose();
    super.dispose();
  }
}

// -----------------------------------------------------------------------------
// MAIN ENTRY APP
// -----------------------------------------------------------------------------
class LoyverseApp extends StatelessWidget {
  const LoyverseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppBuildConfig.appTitle,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00A859)),
        useMaterial3: true,
      ),
      home: const RootNavigationContainer(),
    );
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  PosAccountRole _role = AppBuildConfig.isAdminApp
      ? PosAccountRole.admin
      : PosAccountRole.storeOwner;
  String _loginRoleName = AppBuildConfig.isAdminApp ? 'Admin' : 'Store Owner';
  bool _hidePassword = true;
  bool _useNfcLogin = false;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _fillDemo(PosAccountRole role) {
    setState(() {
      _role = role;
      _loginRoleName = role == PosAccountRole.admin ? 'Admin' : 'Store Owner';
      _error = null;
      _emailController.text = role == PosAccountRole.admin
          ? PosDemoAccounts.adminEmail
          : PosDemoAccounts.ownerEmail;
      _passwordController.text = role == PosAccountRole.admin
          ? PosDemoAccounts.adminPassword
          : PosDemoAccounts.ownerPassword;
    });
  }

  void _showRegistrationDialog(BuildContext context) {
    final store = TextEditingController();
    final email = TextEditingController();
    final password = TextEditingController();
    final address = TextEditingController();
    final phone = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Register store owner account'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: store,
                decoration: const InputDecoration(labelText: 'Store name'),
              ),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email address'),
              ),
              TextField(
                controller: password,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Password (6+ characters)',
                ),
              ),
              TextField(
                controller: address,
                decoration: const InputDecoration(
                  labelText: 'Store address (optional)',
                ),
              ),
              TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Phone number (optional)',
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Registration is saved to the Admin Store Location Manager. If enabled, the admin receives a registration notification.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final ok = context.read<AppState>().registerStoreOwner(
                storeName: store.text,
                email: email.text,
                password: password.text,
                address: address.text,
                phone: phone.text,
              );
              if (ok) {
                Navigator.pop(context);
                setState(() {
                  _role = PosAccountRole.storeOwner;
                  _emailController.text = email.text.trim();
                  _passwordController.text = password.text;
                  _error = null;
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Store registered and sent for Admin activation. Default cashier: ${email.text.trim().split('@').first}.cashier / Cashier123!',
                    ),
                  ),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Use a unique email, store name, and password with at least 6 characters.',
                    ),
                  ),
                );
              }
            },
            child: const Text('Register & save'),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    if (!_useNfcLogin && !(_formKey.currentState?.validate() ?? false)) return;
    final state = context.read<AppState>();
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    var signedIn = false;
    if (_useNfcLogin && _role == PosAccountRole.storeOwner) {
      final card = await OwnerNfcReader.readCardNumber();
      signedIn = card != null && state.signInOwnerWithCard(cardNumber: card);
    } else if (AppBuildConfig.firebaseEnabled) {
      final credential = await FirebaseService.signIn(email, password);
      if (credential?.user != null) {
        final ownerProfile = _role == PosAccountRole.storeOwner
            ? await FirebaseService.findOwnerByEmail(
                credential!.user!.email ?? email,
              )
            : null;
        signedIn = state.signInWithFirebaseIdentity(
          email: credential!.user!.email ?? email,
          role: _role,
          requestedRoleName: _loginRoleName,
          remoteOwnerData: ownerProfile,
        );
      }
    } else if (!_useNfcLogin) {
      signedIn = state.signIn(
        email: email,
        password: password,
        role: _role,
        requestedRoleName: _loginRoleName,
      );
    }
    if (!mounted) return;
    setState(() {
      _error = signedIn
          ? null
          : AppBuildConfig.firebaseEnabled
          ? 'Live sign-in failed. Check Firebase configuration and credentials.'
          : 'Email, password, or account type is incorrect.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F4),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Card(
                elevation: 3,
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const CircleAvatar(
                          radius: 30,
                          backgroundColor: Color(0xFFE3F5EC),
                          child: Icon(
                            Icons.point_of_sale,
                            size: 32,
                            color: Color(0xFF008A4B),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Retail POS',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Sign in to manage your store',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: Colors.black54),
                        ),
                        const SizedBox(height: 24),
                        if (!AppBuildConfig.isAdminApp)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: SegmentedButton<PosAccountRole>(
                              segments: const [
                                ButtonSegment(
                                  value: PosAccountRole.storeOwner,
                                  label: Text('Store Owner'),
                                ),
                                ButtonSegment(
                                  value: PosAccountRole.admin,
                                  label: Text('Admin'),
                                ),
                              ],
                              selected: {_role},
                              onSelectionChanged: (selection) {
                                setState(() {
                                  _role = selection.first;
                                  _loginRoleName = _role == PosAccountRole.admin
                                      ? 'Administrator'
                                      : 'Store Owner';
                                  _error = null;
                                });
                              },
                            ),
                          ),
                        if (kDebugMode) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                key: const Key('demo-owner'),
                                onPressed: () =>
                                    _fillDemo(PosAccountRole.storeOwner),
                                icon: const Icon(Icons.storefront),
                                label: const Text('Use owner demo'),
                              ),
                              OutlinedButton.icon(
                                key: const Key('demo-admin'),
                                onPressed: () =>
                                    _fillDemo(PosAccountRole.admin),
                                icon: const Icon(Icons.admin_panel_settings),
                                label: const Text('Use admin demo'),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 18),
                        TextFormField(
                          key: const Key('login-email'),
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          autofillHints: const [AutofillHints.username],
                          decoration: const InputDecoration(
                            labelText: 'Email',
                            prefixIcon: Icon(Icons.email_outlined),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final email = value?.trim() ?? '';
                            if (email.isEmpty) {
                              return 'Enter your username or email';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          key: const Key('login-password'),
                          controller: _passwordController,
                          obscureText: _hidePassword,
                          textInputAction: TextInputAction.done,
                          autofillHints: const [AutofillHints.password],
                          onFieldSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _hidePassword
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () => setState(
                                () => _hidePassword = !_hidePassword,
                              ),
                              icon: Icon(
                                _hidePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          validator: (value) => _useNfcLogin
                              ? null
                              : (value ?? '').isEmpty
                              ? 'Enter your password'
                              : null,
                        ),
                        if (_role == PosAccountRole.storeOwner)
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Use RFID/NFC card instead of password',
                            ),
                            subtitle: const Text(
                              'Tap a registered owner card to sign in.',
                            ),
                            value: _useNfcLogin,
                            onChanged: (value) => setState(() {
                              _useNfcLogin = value;
                              _error = null;
                            }),
                          ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            key: const Key('login-error'),
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          key: const Key('login-submit'),
                          onPressed: _submit,
                          icon: const Icon(Icons.login),
                          label: const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: Text('Sign in'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          key: const Key('register-store'),
                          onPressed: () => _showRegistrationDialog(context),
                          icon: const Icon(Icons.add_business),
                          label: const Text('Register a new store'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CustomerDisplayScreen extends StatefulWidget {
  const CustomerDisplayScreen({super.key});

  @override
  State<CustomerDisplayScreen> createState() => _CustomerDisplayScreenState();
}

class _CustomerDisplayScreenState extends State<CustomerDisplayScreen> {
  final _ads = const [
    'Thank you for shopping with us',
    'Join our loyalty program today',
    'Ask our cashier about today\'s specials',
  ];
  Timer? _adTimer;
  int _adIndex = 0;

  @override
  void initState() {
    super.initState();
    _adTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() => _adIndex = (_adIndex + 1) % _ads.length);
    });
  }

  @override
  void dispose() {
    _adTimer?.cancel();
    super.dispose();
  }

  Future<void> _sendCurrentSale(AppState state) async {
    try {
      await state.customerDisplay.sendPayload({
        'type': 'CUSTOMER_DISPLAY_UPDATE',
        'storeId': state.currentStore?.id ?? '',
        'posId': state.currentPosId,
        'cashierId': state.currentUser?.accountId ?? '',
        'cashierName': state.currentUser?.displayName ?? '',
        'ad': _ads[_adIndex],
        'adImageData': state.customerDisplayAdImageData,
        'adImagesData': List<String>.from(state.customerDisplayAdImagesData),
        'items': state.cart
            .map(
              (item) => {
                'name': item.product.name,
                'quantity': item.quantity,
                'total': item.baseTotal,
              },
            )
            .toList(),
        'total': state.cartGrandTotal,
        'paymentStatus': state.cart.isEmpty
            ? state.customerDisplayPaymentStatus
            : 'Review your items',
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sale sent to customer display.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Display update failed: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final display = state.customerDisplay;
    final native = state.nativeCustomerDisplay;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Customer Secondary Display'),
        actions: [
          IconButton(
            tooltip: 'Discover Bluetooth displays',
            onPressed: display.scanning
                ? null
                : () async {
                    await display.discover();
                    if (mounted) setState(() {});
                  },
            icon: const Icon(Icons.bluetooth_searching),
          ),
          if (display.isConnected)
            IconButton(
              tooltip: 'Disconnect display',
              onPressed: () async {
                await display.disconnect();
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.link_off),
            ),
        ],
      ),
      body: Column(
        children: [
          AnimatedBuilder(
            animation: native,
            builder: (context, _) => Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              color: native.isActive
                  ? Colors.green.shade50
                  : Colors.blueGrey.shade50,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    native.isActive ? Icons.tv : Icons.tv_off,
                    color: native.isActive ? Colors.green : Colors.blueGrey,
                  ),
                  Text(
                    native.message ?? 'Same-app Android Presentation display',
                  ),
                  OutlinedButton.icon(
                    onPressed: native.busy ? null : native.discover,
                    icon: const Icon(Icons.search),
                    label: const Text('Detect native display'),
                  ),
                  ...native.displays.map(
                    (item) => FilledButton.icon(
                      onPressed: native.busy
                          ? null
                          : () async {
                              await native.activate(item);
                              await state.pushNativeDisplayUpdate();
                            },
                      icon: const Icon(Icons.present_to_all),
                      label: Text('Activate ${item['name'] ?? item['id']}'),
                    ),
                  ),
                  if (native.isActive)
                    TextButton.icon(
                      onPressed: native.busy ? null : native.hide,
                      icon: const Icon(Icons.stop_screen_share),
                      label: const Text('Disconnect native display'),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    width: double.infinity,
                    color: const Color(0xFF0F766E),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(24),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 400),
                      child: Text(
                        _ads[_adIndex],
                        key: ValueKey(_adIndex),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Container(
                    width: double.infinity,
                    color: Colors.white,
                    padding: const EdgeInsets.all(16),
                    child: state.cart.isEmpty
                        ? const Center(
                            child: Text(
                              'Welcome. Your items will appear here.',
                              style: TextStyle(
                                fontSize: 22,
                                color: Colors.black54,
                              ),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'Your transaction',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Expanded(
                                child: ListView(
                                  children: state.cart
                                      .map(
                                        (item) => ListTile(
                                          dense: true,
                                          title: Text(item.product.name),
                                          subtitle: Text(
                                            '${item.quantity} × ₱${item.product.price.toStringAsFixed(2)}',
                                          ),
                                          trailing: Text(
                                            '₱${item.baseTotal.toStringAsFixed(2)}',
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Text(
                                  'TOTAL ₱${state.cartGrandTotal.toStringAsFixed(2)}',
                                  style: const TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Colors.black12,
            child: Row(
              children: [
                Icon(
                  display.isConnected
                      ? Icons.bluetooth_connected
                      : Icons.bluetooth_disabled,
                  color: display.isConnected ? Colors.green : Colors.orange,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    display.message ??
                        (display.isConnected
                            ? 'Customer display connected'
                            : 'Discover and connect a separate customer display app over Bluetooth SPP.'),
                  ),
                ),
                FilledButton.icon(
                  onPressed: display.isConnected
                      ? () => _sendCurrentSale(state)
                      : null,
                  icon: const Icon(Icons.sync),
                  label: const Text('Send sale'),
                ),
              ],
            ),
          ),
          if (display.devices.isNotEmpty)
            SizedBox(
              height: 64,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: display.devices
                    .map(
                      (device) => Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 8,
                        ),
                        child: OutlinedButton.icon(
                          onPressed:
                              display.connectedDevice?.address == device.address
                              ? null
                              : () async {
                                  await display.connect(device);
                                  if (mounted) setState(() {});
                                },
                          icon: const Icon(Icons.tv),
                          label: Text(
                            device.displayName.isEmpty
                                ? device.address
                                : device.displayName,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }
}

class CustomerDisplayReceiverApp extends StatefulWidget {
  const CustomerDisplayReceiverApp({super.key});
  @override
  State<CustomerDisplayReceiverApp> createState() =>
      _CustomerDisplayReceiverAppState();
}

class _CustomerDisplayReceiverAppState
    extends State<CustomerDisplayReceiverApp> {
  final _receiver = CustomerDisplayReceiverService();
  Map<String, dynamic> _payload = const <String, dynamic>{};
  String _status = 'Starting Bluetooth receiver…';
  Timer? _slideTimer;
  int _slideIndex = 0;

  @override
  void initState() {
    super.initState();
    _receiver.onPayload = (payload) {
      if (mounted)
        setState(() {
          _payload = payload;
          _slideIndex = 0;
        });
    };
    _slideTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final slides = _payload['adImagesData'] as List? ?? const [];
      if (mounted && slides.length > 1) {
        setState(() => _slideIndex = (_slideIndex + 1) % slides.length);
      }
    });
    _start();
  }

  Future<void> _start() async {
    try {
      await _receiver.start();
      if (mounted)
        setState(
          () => _status = 'Waiting for the Owner app over Bluetooth SPP',
        );
    } catch (error) {
      if (mounted) setState(() => _status = 'Bluetooth receiver error: $error');
    }
  }

  @override
  void dispose() {
    _slideTimer?.cancel();
    _receiver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items =
        (_payload['items'] as List?)?.whereType<Map>().toList() ??
        const <Map>[];
    final total = (_payload['total'] as num?)?.toDouble() ?? 0;
    final adImages = (_payload['adImagesData'] as List? ?? const [])
        .map((value) => value.toString())
        .where((value) => value.isNotEmpty)
        .toList();
    final legacyImage = _payload['adImageData']?.toString() ?? '';
    final adImage = adImages.isNotEmpty
        ? adImages[_slideIndex % adImages.length]
        : legacyImage;
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            Expanded(
              flex: 1,
              child: Container(
                color: const Color(0xFF0F766E),
                alignment: Alignment.center,
                padding: const EdgeInsets.all(24),
                child: adImage.isNotEmpty
                    ? Image.memory(
                        base64Decode(adImage),
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) =>
                            const Text('Ad image unavailable'),
                      )
                    : Text(
                        (_payload['ad']?.toString().trim().isNotEmpty ?? false)
                            ? _payload['ad'].toString()
                            : 'Thank you for shopping with us',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 30,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
            ),
            Expanded(
              flex: 1,
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Your transaction',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: items.isEmpty
                          ? const Center(
                              child: Text(
                                'Welcome. Your items will appear here.',
                                style: TextStyle(
                                  fontSize: 20,
                                  color: Colors.black54,
                                ),
                              ),
                            )
                          : ListView(
                              children: items
                                  .map(
                                    (item) => ListTile(
                                      dense: true,
                                      title: Text(
                                        item['name']?.toString() ?? 'Item',
                                      ),
                                      subtitle: Text(
                                        '${item['quantity'] ?? 1} ×',
                                      ),
                                      trailing: Text(
                                        '₱${((item['total'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)}',
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ),
                    ),
                    Text(
                      'TOTAL ₱${total.toStringAsFixed(2)}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _payload['paymentStatus']?.toString() ?? _status,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.black54),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CustomerDisplayReceiverService {
  static const _channel = MethodChannel('retail_pos/customer_display_receiver');
  static const _events = EventChannel(
    'retail_pos/customer_display_receiver/events',
  );
  StreamSubscription<dynamic>? _subscription;
  void Function(Map<String, dynamic>)? onPayload;

  Future<void> start() async {
    _subscription = _events.receiveBroadcastStream().listen((event) {
      if (event is Map) {
        final payload = Map<String, dynamic>.from(event);
        if (payload['type'] == 'CUSTOMER_DISPLAY_UPDATE' ||
            payload['items'] != null)
          onPayload?.call(payload);
      }
    });
    await _channel.invokeMethod<bool>('startServer');
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _channel.invokeMethod<bool>('stopServer');
    } catch (_) {}
  }
}

class RootNavigationContainer extends StatefulWidget {
  const RootNavigationContainer({super.key});

  @override
  State<RootNavigationContainer> createState() =>
      _RootNavigationContainerState();
}

class _RootNavigationContainerState extends State<RootNavigationContainer> {
  bool isDrawerExpanded = true;
  bool isDrawerVisible = true;
  int currentScreenIndex = AppBuildConfig.isAdminApp ? 13 : 0;

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);
    if (state.currentUser == null) return const LoginScreen();
    if (state.posLocked && !state.isAdmin) return const PosLockScreen();
    final compactNavigation = MediaQuery.sizeOf(context).width < 1000;

    Widget activePage;
    final firstAccessibleScreen = AppState.screenPermissions.keys
        .where(state.canAccessScreen)
        .firstOrNull;
    final requestedScreen = state.canAccessScreen(currentScreenIndex)
        ? currentScreenIndex
        : (!state.isAdmin && state.canAccessScreen(30)
              ? 30
              : (state.canAccessScreen(state.isAdmin ? 13 : 0)
                    ? (state.isAdmin ? 13 : 0)
                    : (firstAccessibleScreen ?? 0)));
    switch (requestedScreen) {
      case 0:
        activePage =
            !state.isAdmin &&
                (state.currentShift == null || !state.currentShift!.isOpen)
            ? const ShiftControlScreen()
            : const POSTerminalScreen();
        break;
      case 1:
        activePage = const StoresManagerScreen();
        break;
      case 2:
        activePage = const RolesManagerScreen();
        break;
      case 3:
        activePage = const ItemsManagerScreen();
        break;
      case 4:
        activePage = const CategoriesManagerScreen();
        break;
      case 5:
        activePage = const DiscountsManagerScreen();
        break;
      case 6:
        activePage = const LoyaltyPointsScreen();
        break;
      case 7:
        activePage = const ShiftControlScreen();
        break;
      case 8:
        activePage = const BluetoothPrinterConfigScreen();
        break;
      case 9:
        activePage = const EmployeesManagerScreen();
        break;
      case 10:
        activePage = const SalesAnalyticsScreen();
        break;
      case 11:
        activePage = state.isAdmin
            ? const AdminPaymentsScreen()
            : const SalesAnalyticsScreen();
        break;
      case 12:
        activePage = state.isAdmin
            ? const AdminPosUpgradeScreen()
            : const StoreSettingsScreen();
        break;
      case 13:
        activePage = state.isAdmin
            ? const AdminOwnerAccountsScreen()
            : const OwnerPosManagerScreen();
        break;
      case 14:
        activePage = state.isAdmin
            ? const AdminSettingsScreen()
            : const ReceiptHistoryScreen();
        break;
      case 15:
        activePage = state.isAdmin
            ? const AdminSettingsScreen()
            : const RefundsScreen();
        break;
      case 16:
        activePage = state.isAdmin
            ? const AdminSettingsScreen()
            : const PosTerminalsScreen();
        break;
      case 17:
        activePage = const SpecialDiscountsScreen();
        break;
      case 18:
        activePage = const StorageManagerScreen();
        break;
      case 19:
        activePage = const InventoryScreen();
        break;
      case 20:
        activePage = const StockAdjustmentsScreen();
        break;
      case 21:
        activePage = const StockReconciliationScreen();
        break;
      case 22:
        activePage = const StockAdjustmentReasonsScreen();
        break;
      case 23:
        activePage = const KioskOrderScreen();
        break;
      case 24:
        activePage = const BarcodeQrLabelsScreen();
        break;
      case 25:
        activePage = const Esp32ScaleScreen();
        break;
      case 26:
        activePage = const CustomerDisplayScreen();
        break;
      case 27:
        activePage = const PurchasingScreen();
        break;
      case 28:
        activePage = const GiftChequeScreen();
        break;
      case 29:
        activePage = const WarehouseManagementScreen();
        break;
      case 30:
        activePage = const AccountingScreen();
        break;
      case 31:
        activePage = const HrPayrollScreen();
        break;
      default:
        activePage = const POSTerminalScreen();
    }

    return Scaffold(
      body: Row(
        children: [
          // COLLAPSIBLE LEFT DRAWER MENU
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: isDrawerVisible
                ? (compactNavigation ? 64 : (isDrawerExpanded ? 240 : 70))
                : 0,
            color: const Color(0xFF1E293B),
            child: Column(
              children: [
                const SizedBox(height: 40),
                Row(
                  mainAxisAlignment: compactNavigation
                      ? MainAxisAlignment.center
                      : (isDrawerExpanded
                            ? MainAxisAlignment.spaceBetween
                            : MainAxisAlignment.center),
                  children: [
                    if (!compactNavigation && isDrawerExpanded)
                      const Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(left: 16),
                          child: Text(
                            "Retail POS",
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                            ),
                          ),
                        ),
                      ),
                    if (compactNavigation)
                      const Icon(Icons.point_of_sale, color: Colors.white)
                    else
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Hide navigation',
                            icon: const Icon(
                              Icons.visibility_off,
                              color: Colors.white,
                            ),
                            onPressed: () =>
                                setState(() => isDrawerVisible = false),
                          ),
                          IconButton(
                            icon: Icon(
                              isDrawerExpanded
                                  ? Icons.chevron_left
                                  : Icons.chevron_right,
                              color: Colors.white,
                            ),
                            onPressed: () => setState(
                              () => isDrawerExpanded = !isDrawerExpanded,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const Divider(color: Colors.white24),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      if (state.canAccessScreen(0))
                        _drawerItem(0, Icons.point_of_sale, "POS Register"),
                      if (state.canAccessScreen(1))
                        _drawerItem(1, Icons.store, "Stores Manager"),
                      if (state.canAccessScreen(2))
                        _drawerItem(
                          2,
                          Icons.admin_panel_settings,
                          "Role Permissions",
                        ),
                      if (state.canAccessScreen(3))
                        _drawerItem(3, Icons.inventory_2, "Products"),
                      if (state.canAccessScreen(6))
                        _drawerItem(6, Icons.card_membership, "Loyalty Points"),
                      if (state.canAccessScreen(7))
                        _drawerItem(
                          7,
                          Icons.access_time_filled,
                          "Shift Control",
                        ),
                      if (state.canAccessScreen(8))
                        _drawerItem(8, Icons.print, "Bluetooth Printer"),
                      if (state.canAccessScreen(9))
                        _drawerItem(9, Icons.badge, "Employees / Cashiers"),
                      if (state.canAccessScreen(10))
                        _drawerItem(10, Icons.insights, "Sales Analytics"),
                      if (state.canAccessScreen(11))
                        _drawerItem(11, Icons.payments, "Payment Approval"),
                      if (state.canAccessScreen(12))
                        _drawerItem(
                          12,
                          state.isAdmin ? Icons.upgrade : Icons.settings,
                          state.isAdmin
                              ? "Upgrade POS Pricing"
                              : "Store Settings",
                        ),
                      if (state.isAdmin && state.canAccessScreen(13))
                        _drawerItem(
                          13,
                          Icons.manage_accounts,
                          "Owners, Users & Locations",
                        ),
                      if (state.canAccessScreen(14))
                        _drawerItem(
                          14,
                          Icons.receipt_long,
                          state.isAdmin ? "Admin Settings" : "Receipts",
                        ),
                      if (state.isAdmin && state.canAccessScreen(15))
                        _drawerItem(15, Icons.currency_exchange, "Refunds"),
                      if (state.canAccessScreen(16))
                        _drawerItem(16, Icons.point_of_sale, "POS Terminals"),
                      if (state.canAccessScreen(17))
                        _drawerItem(
                          17,
                          Icons.verified_user,
                          "Senior/PWD Discounts",
                        ),
                      if (state.isAdmin && state.canAccessScreen(18))
                        _drawerItem(18, Icons.cloud_sync, "Storage & Sync"),
                      if (state.canAccessScreen(19))
                        _drawerItem(19, Icons.inventory, "Inventory"),
                      if (state.canAccessScreen(23))
                        _drawerItem(23, Icons.storefront, "Ecommerce Kiosk"),
                      if (state.canAccessScreen(24))
                        _drawerItem(
                          24,
                          Icons.local_offer,
                          "Barcode & QR Labels",
                        ),
                      if (state.canAccessScreen(25))
                        _drawerItem(25, Icons.scale, "ESP32 Weighing Scale"),
                      if (state.canAccessScreen(26))
                        _drawerItem(26, Icons.tv, "Customer Display"),
                      if (state.canAccessScreen(27))
                        _drawerItem(
                          27,
                          Icons.assignment,
                          "Purchasing & Supplier Invoices",
                        ),
                      if (state.canAccessScreen(28))
                        _drawerItem(28, Icons.card_giftcard, "Gift Cheques"),
                      if (state.canAccessScreen(29))
                        _drawerItem(29, Icons.warehouse_outlined, "Warehouses"),
                      if (!state.isAdmin && state.canAccessScreen(30))
                        _drawerItem(
                          30,
                          Icons.account_balance,
                          "Accounting Journal",
                        ),
                      if (state.canAccessScreen(31))
                        _drawerItem(31, Icons.fingerprint, "HR & Payroll"),
                    ],
                  ),
                ),
                _drawerItem(
                  -1,
                  Icons.logout,
                  "Sign out",
                  onTap: () {
                    setState(() => currentScreenIndex = 0);
                    state.signOut();
                  },
                ),
                if (!compactNavigation &&
                    isDrawerExpanded &&
                    state.currentStore != null)
                  Container(
                    padding: const EdgeInsets.all(12),
                    color: Colors.black26,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Active Store:",
                          style: TextStyle(color: Colors.white54, fontSize: 10),
                        ),
                        Text(
                          state.currentStore!.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // ACTIVE SCREEN CONTENT
          Expanded(
            child: Stack(
              children: [
                activePage,
                if (!isDrawerVisible)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: FloatingActionButton.small(
                      tooltip: 'Show navigation',
                      onPressed: () => setState(() => isDrawerVisible = true),
                      child: const Icon(Icons.menu),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: null,
    );
  }

  Widget _drawerItem(
    int index,
    IconData icon,
    String title, {
    VoidCallback? onTap,
  }) {
    final selected = currentScreenIndex == index;
    return LayoutBuilder(
      builder: (context, constraints) {
        final showLabel = isDrawerExpanded && constraints.maxWidth > 180;
        return Material(
          color: Colors.transparent,
          child: showLabel
              ? Tooltip(
                  message: title,
                  child: ListTile(
                    leading: Icon(
                      icon,
                      color: selected
                          ? const Color(0xFF00A859)
                          : Colors.white70,
                    ),
                    title: Text(
                      title,
                      style: TextStyle(
                        color: selected
                            ? const Color(0xFF00A859)
                            : Colors.white70,
                        fontWeight: selected
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                    selected: selected,
                    onTap:
                        onTap ??
                        () => setState(() => currentScreenIndex = index),
                  ),
                )
              : Tooltip(
                  message: title,
                  child: InkWell(
                    onTap:
                        onTap ??
                        () => setState(() => currentScreenIndex = index),
                    child: SizedBox(
                      width: constraints.maxWidth,
                      height: 56,
                      child: ColoredBox(
                        color: selected ? Colors.white10 : Colors.transparent,
                        child: Center(
                          child: Icon(
                            icon,
                            color: selected
                                ? const Color(0xFF00A859)
                                : Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// 1. POS TERMINAL SCREEN WITH MAYA & PARKED CARTS
// -----------------------------------------------------------------------------
class POSTerminalScreen extends StatefulWidget {
  const POSTerminalScreen({super.key});

  @override
  State<POSTerminalScreen> createState() => _POSTerminalScreenState();
}

class _POSTerminalScreenState extends State<POSTerminalScreen> {
  String selectedCatId = 'ALL';
  String productQuery = '';
  final productSearchController = TextEditingController();

  @override
  void dispose() {
    productSearchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);
    state.recordPosActivity();

    List<Product> filteredProducts =
        (selectedCatId == 'ALL'
                ? state.products
                : state.products
                      .where((p) => p.categoryId == selectedCatId)
                      .toList())
            .where(state.productHasPosStock)
            .toList();
    if (productQuery.trim().isNotEmpty) {
      final q = productQuery.trim().toLowerCase();
      filteredProducts = filteredProducts
          .where(
            (p) =>
                p.name.toLowerCase().contains(q) ||
                p.barcode.toLowerCase() == q,
          )
          .toList();
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          MediaQuery.sizeOf(context).width < 600
              ? "POS Register"
              : "Register - ${state.currentStore?.name ?? ''}",
        ),
        actions: [
          IconButton(
            icon: Stack(
              children: [
                const Icon(Icons.pause_circle_filled, size: 28),
                if (state.parkedCarts.isNotEmpty)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: CircleAvatar(
                      radius: 8,
                      backgroundColor: Colors.red,
                      child: Text(
                        '${state.parkedCarts.length}',
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            onPressed: () => _showParkedCartsModal(context, state),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () => state.clearCart(),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final compactLayout = constraints.maxWidth < 600;
          return Flex(
            direction: compactLayout ? Axis.vertical : Axis.horizontal,
            children: [
              // LEFT: PRODUCT GRID
              Expanded(
                flex: 3,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                      child: TextField(
                        controller: productSearchController,
                        onChanged: (value) =>
                            setState(() => productQuery = value),
                        decoration: InputDecoration(
                          labelText: 'Search products or enter barcode',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: IconButton(
                            tooltip: 'Add barcode item',
                            icon: const Icon(Icons.qr_code_scanner),
                            onPressed: () => _scanBarcode(context, state),
                          ),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                    // CATEGORY SYNCHED FILTER TABS
                    SizedBox(
                      height: 50,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        children: [
                          FilterChip(
                            label: const Text("All Items"),
                            selected: selectedCatId == 'ALL',
                            onSelected: (_) =>
                                setState(() => selectedCatId = 'ALL'),
                          ),
                          const SizedBox(width: 8),
                          ...state.categories.map(
                            (c) => Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                label: Text(c.name),
                                selected: selectedCatId == c.id,
                                onSelected: (_) =>
                                    setState(() => selectedCatId = c.id),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: GridView.builder(
                        padding: const EdgeInsets.all(12),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: MediaQuery.sizeOf(context).width < 600
                              ? 2
                              : 3,
                          childAspectRatio: compactLayout ? 0.78 : 1.1,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                        ),
                        itemCount: filteredProducts.length,
                        itemBuilder: (context, idx) {
                          final p = filteredProducts[idx];
                          final storeId = state.currentStore?.id ?? '';
                          final branchStock = p.isWeightBased
                              ? p.stockWeightForStore(storeId)
                              : p.stockForStore(storeId).toDouble();
                          final stockLabel = p.isWeightBased
                              ? '${branchStock.toStringAsFixed(3)} kg'
                              : '${branchStock.toInt()} ${p.retailUnit}';
                          Discount? d = state.discounts.firstWhere(
                            (element) => element.id == p.discountId,
                            orElse: () =>
                                Discount(id: '', name: '', percentage: 0),
                          );

                          return Card(
                            elevation: 2,
                            child: InkWell(
                              onTap: () {
                                if (!state.addToCart(p)) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        "No additional stock available",
                                      ),
                                    ),
                                  );
                                }
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(8.0),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    _ProductImage(
                                      imageUrl: p.imageUrl,
                                      fallback: p.name.isEmpty
                                          ? '?'
                                          : p.name[0],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      p.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '₱${(p.isWeightBased ? p.pricePerKg : p.price).toStringAsFixed(2)} / ${p.saleUnitLabel}',
                                    ),
                                    if (d.percentage > 0)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.red.shade100,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          "-${d.percentage.toInt()}% OFF",
                                          style: const TextStyle(
                                            color: Colors.red,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Stock: $stockLabel',
                                      style: TextStyle(
                                        color: branchStock < 10
                                            ? Colors.red
                                            : Colors.grey,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              // RIGHT: CHECKOUT & TICKET PANEL
              Expanded(
                flex: compactLayout ? 4 : 2,
                child: Container(
                  color: Colors.grey.shade100,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      // Customer Selection for Loyalty
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButton<Customer>(
                              isExpanded: true,
                              hint: const Text("Select Customer (Loyalty)"),
                              value: state.selectedCustomer,
                              items: state.customers.map((c) {
                                return DropdownMenuItem(
                                  value: c,
                                  child: Text(
                                    "${c.name} (${c.loyaltyPoints.toStringAsFixed(1)} pts)",
                                  ),
                                );
                              }).toList(),
                              onChanged: (c) =>
                                  setState(() => state.selectedCustomer = c),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.person_add),
                            onPressed: () =>
                                _showAddCustomerDialog(context, state),
                          ),
                        ],
                      ),
                      TextField(
                        decoration: InputDecoration(
                          labelText: 'Loyalty code / QR value',
                          prefixIcon: const Icon(Icons.qr_code_scanner),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: 'Scan customer QR code',
                            icon: const Icon(Icons.camera_alt),
                            onPressed: () => _scanLoyaltyQr(context, state),
                          ),
                        ),
                        onSubmitted: (value) {
                          final customer = state.findCustomerByQrOrCode(value);
                          if (customer != null) {
                            setState(() => state.selectedCustomer = customer);
                          } else {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Loyalty customer not found'),
                              ),
                            );
                          }
                        },
                      ),
                      const Divider(),
                      // Cart List
                      Expanded(
                        child: ListView.builder(
                          itemCount: state.cart.length,
                          itemBuilder: (context, idx) {
                            final item = state.cart[idx];
                            Discount? d = state.discounts.firstWhere(
                              (element) =>
                                  element.id == item.product.discountId,
                              orElse: () =>
                                  Discount(id: '', name: '', percentage: 0),
                            );
                            return ListTile(
                              title: Text(item.product.name),
                              subtitle: Text(
                                "₱${item.product.price} x ${item.quantity} ${d.percentage > 0 ? '(-${d.percentage}%)' : ''}",
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(
                                      Icons.remove_circle_outline,
                                    ),
                                    onPressed: () =>
                                        state.removeFromCart(item.product),
                                  ),
                                  Text('${item.quantity}'),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline),
                                    onPressed: () =>
                                        state.addToCart(item.product),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      const Divider(),
                      // Totals
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text("Subtotal:"),
                          Text("₱${state.cartSubtotal.toStringAsFixed(2)}"),
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text("Discounts:"),
                          Text(
                            "-₱${state.cartTotalDiscount.toStringAsFixed(2)}",
                            style: const TextStyle(color: Colors.red),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (state.activeSpecialDiscount != null)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '${state.activeSpecialDiscount!.type} discount (${state.activeSpecialDiscount!.percentage.toStringAsFixed(0)}%):',
                            ),
                            Text(
                              '-₱${state.cartSpecialDiscount.toStringAsFixed(2)}',
                              style: const TextStyle(color: Colors.red),
                            ),
                          ],
                        ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Tax after discounts:'),
                          Text(
                            '₱${state.cartTaxTotal.toStringAsFixed(2)}',
                            style: const TextStyle(color: Colors.orange),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              "Grand Total:",
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              "₱${state.cartGrandTotal.toStringAsFixed(2)}",
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                color: Color(0xFF00A859),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: state.cart.isEmpty
                                  ? null
                                  : () => _showParkCartDialog(context, state),
                              child: const Text("Park Ticket"),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF00A859),
                                foregroundColor: Colors.white,
                              ),
                              onPressed: state.cart.isEmpty
                                  ? null
                                  : () => _showPaymentModal(context, state),
                              child: const Text("CHARGE"),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showParkCartDialog(BuildContext context, AppState state) {
    TextEditingController ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text("Park Cart Ticket"),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: "Customer or Table Name",
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              if (ctrl.text.isNotEmpty) {
                state.parkCurrentCart(ctrl.text);
                Navigator.pop(context);
              }
            },
            child: const Text("Save & Park"),
          ),
        ],
      ),
    );
  }

  void _showParkedCartsModal(BuildContext context, AppState state) {
    showModalBottomSheet(
      context: context,
      builder: (_) => Container(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Parked Tickets",
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: state.parkedCarts.length,
                itemBuilder: (context, idx) {
                  final pc = state.parkedCarts[idx];
                  final total = pc.items.fold<double>(
                    0.0,
                    (sum, i) => sum + i.baseTotal,
                  );
                  return ListTile(
                    title: Text(pc.customerName),
                    subtitle: Text("${pc.items.length} items"),
                    trailing: Text("₱${total.toStringAsFixed(2)}"),
                    onTap: () {
                      state.restoreParkedCart(pc);
                      Navigator.pop(context);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _scanBarcode(BuildContext context, AppState state) async {
    String? handled;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Scan product barcode'),
        content: SizedBox(
          width: 360,
          height: 280,
          child: MobileScanner(
            onDetect: (capture) {
              final code = capture.barcodes.firstOrNull?.rawValue;
              if (code == null || code == handled) return;
              handled = code;
              final normalizedCode = code.trim().toUpperCase();
              final match = state.products
                  .where(
                    (p) =>
                        p.barcode.trim().toUpperCase() == normalizedCode ||
                        p.sku.trim().toUpperCase() == normalizedCode,
                  )
                  .firstOrNull;
              Navigator.pop(context);
              if (match != null) {
                state.addToCart(match);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('${match.name} added to cart')),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Barcode $code not found')),
                );
              }
            },
          ),
        ),
      ),
    );
  }

  Future<void> _scanLoyaltyQr(BuildContext context, AppState state) async {
    String? handled;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Scan customer loyalty QR'),
        content: SizedBox(
          width: 360,
          height: 280,
          child: MobileScanner(
            onDetect: (capture) {
              final code = capture.barcodes.firstOrNull?.rawValue;
              if (code == null || code == handled) return;
              handled = code;
              final customer = state.findCustomerByQrOrCode(code);
              Navigator.pop(context);
              if (customer != null) {
                state.selectedCustomer = customer;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('${customer.name} loyalty profile selected'),
                  ),
                );
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Customer QR code not found')),
                );
              }
            },
          ),
        ),
      ),
    );
  }

  void _showAddCustomerDialog(BuildContext context, AppState state) {
    TextEditingController nameCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text("Add New Customer"),
        content: TextField(
          controller: nameCtrl,
          decoration: const InputDecoration(labelText: "Full Name"),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              if (nameCtrl.text.isNotEmpty) {
                Customer newC = Customer(
                  id: DateTime.now().millisecondsSinceEpoch.toString(),
                  name: nameCtrl.text,
                );
                state.saveCustomer(newC);
                state.selectedCustomer = newC;
                Navigator.pop(context);
              }
            },
            child: const Text("Save"),
          ),
        ],
      ),
    );
  }

  void _showPaymentModal(BuildContext context, AppState state) {
    double redeemedCash = 0.0;
    double pointsToRedeem = 0.0;
    final cashController = TextEditingController();
    final giftChequeController = TextEditingController();
    Customer? cust = state.selectedCustomer;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          double remainingTotal = (state.cartGrandTotal - redeemedCash)
              .clamp(0, 999999)
              .toDouble();

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).viewInsets.bottom,
              top: 16,
              left: 16,
              right: 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "Select Payment Method",
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          labelText: 'Enter loyalty code / NFC card number',
                        ),
                        onSubmitted: (code) {
                          final customer =
                              state.findCustomerByCode(code) ??
                              state.customers
                                  .where(
                                    (c) =>
                                        c.rfidCardNumber.toUpperCase() ==
                                        code.trim().toUpperCase(),
                                  )
                                  .firstOrNull;
                          if (customer != null)
                            setModalState(() {
                              cust = customer;
                              state.selectedCustomer = customer;
                            });
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: 'Tap NFC loyalty card',
                      icon: const Icon(Icons.nfc),
                      onPressed: () async {
                        final card = await OwnerNfcReader.readCardNumber();
                        final customer = card == null
                            ? null
                            : state.customers
                                  .where(
                                    (c) =>
                                        c.rfidCardNumber.toUpperCase() ==
                                        card.toUpperCase(),
                                  )
                                  .firstOrNull;
                        if (customer != null)
                          setModalState(() {
                            cust = customer;
                            state.selectedCustomer = customer;
                          });
                      },
                    ),
                  ],
                ),
                if (cust != null)
                  ListTile(
                    dense: true,
                    title: Text(cust!.name),
                    subtitle: Text(
                      '${cust!.loyaltyPoints.toStringAsFixed(1)} points • Credits ₱${cust!.customerCredit.toStringAsFixed(2)}',
                    ),
                  ),
                // Loyalty Points Redemption Box
                if (cust != null && cust!.loyaltyPoints > 0)
                  Card(
                    color: Colors.amber.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            "Loyalty Balance: ${cust!.loyaltyPoints.toStringAsFixed(1)} pts (₱${(cust!.loyaltyPoints * state.pointsToCashConversionRate).toStringAsFixed(2)})",
                          ),
                          Row(
                            children: [
                              const Text("Redeem for Cash: "),
                              Expanded(
                                child: Slider(
                                  value: pointsToRedeem,
                                  min: 0,
                                  max: cust!.loyaltyPoints
                                      .clamp(
                                        0,
                                        state.cartGrandTotal /
                                            state.pointsToCashConversionRate,
                                      )
                                      .toDouble(),
                                  onChanged: (val) {
                                    setModalState(() {
                                      pointsToRedeem = val;
                                      redeemedCash =
                                          val *
                                          state.pointsToCashConversionRate;
                                    });
                                  },
                                ),
                              ),
                              Text("₱${redeemedCash.toStringAsFixed(2)}"),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  "Amount Due: ₱${remainingTotal.toStringAsFixed(2)}",
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                TextField(
                  controller: cashController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Cash tendered (required for cash)',
                    prefixText: '₱ ',
                  ),
                  onChanged: (_) => setModalState(() {}),
                ),
                if ((double.tryParse(cashController.text) ?? 0) >=
                    remainingTotal)
                  Text(
                    'Change due: ₱${((double.tryParse(cashController.text) ?? 0) - remainingTotal).toStringAsFixed(2)}',
                    style: const TextStyle(
                      color: Colors.green,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                const SizedBox(height: 16),
                ListTile(
                  leading: const Icon(
                    Icons.money,
                    color: Colors.green,
                    size: 32,
                  ),
                  title: const Text("Pay Cash"),
                  subtitle: const Text("Immediate Cash Sale Completion"),
                  onTap: state.cashPaymentEnabled
                      ? () async {
                          final completed = await state.completeSale(
                            paymentType: 'CASH',
                            cashPaid: double.tryParse(cashController.text) ?? 0,
                            loyaltyRedeemedCash: redeemedCash,
                          );
                          Navigator.pop(context);
                          if (completed && state.lastReceipt != null) {
                            _showReceipt(context, state);
                          }
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                completed
                                    ? "Cash Sale Completed!"
                                    : state.storageInsufficient
                                    ? "Transaction storage is unavailable; contact the administrator."
                                    : "Sale not completed: check stock and try again.",
                              ),
                            ),
                          );
                        }
                      : null,
                ),
                ListTile(
                  leading: const Icon(
                    Icons.account_balance_wallet,
                    color: Colors.indigo,
                    size: 32,
                  ),
                  title: Text('Pay by ${state.paymentGateway.selectedGateway}'),
                  subtitle: Text(
                    state.paymentGateway.configured
                        ? '${state.paymentGateway.environment} gateway authorization'
                        : 'Configure API and secret keys in Store Settings first',
                  ),
                  onTap:
                      (state.mayaPaymentEnabled &&
                              state.paymentGateway.selectedGateway == 'MAYA') ||
                          state.paymentGateway.selectedGateway != 'MAYA'
                      ? () async {
                          if (!state.mayaPaymentEnabled &&
                              state.paymentGateway.selectedGateway == 'MAYA')
                            return;
                          if (!state.paymentGateway.configured) {
                            Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Configure the selected payment gateway before accepting digital payments.',
                                ),
                              ),
                            );
                            return;
                          }
                          if (state.paymentGateway.selectedGateway == 'MAYA') {
                            _startMayaCheckout(
                              context,
                              state,
                              remainingTotal,
                              redeemedCash,
                              cust,
                            );
                            return;
                          }
                          final completed = await state.completeSale(
                            paymentType: state.paymentGateway.selectedGateway,
                            loyaltyRedeemedCash: redeemedCash,
                          );
                          Navigator.pop(context);
                          if (completed && state.lastReceipt != null) {
                            _showReceipt(context, state);
                          }
                          if (!completed && state.storageInsufficient) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Transaction storage is unavailable; contact the administrator.',
                                ),
                              ),
                            );
                          }
                        }
                      : null,
                ),
                if (cust != null &&
                    cust!.loyaltyPoints * state.pointsToCashConversionRate >=
                        state.cartGrandTotal)
                  ListTile(
                    leading: const Icon(
                      Icons.card_membership,
                      color: Colors.amber,
                      size: 32,
                    ),
                    title: const Text('Redeem loyalty points'),
                    subtitle: Text(
                      'Pay the full ₱${state.cartGrandTotal.toStringAsFixed(2)} using points',
                    ),
                    onTap: () async {
                      final completed = await state.completeSale(
                        paymentType: 'LOYALTY',
                        loyaltyRedeemedCash: state.cartGrandTotal,
                      );
                      Navigator.pop(context);
                      if (completed && state.lastReceipt != null) {
                        _showReceipt(context, state);
                      }
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            completed
                                ? 'Loyalty points payment completed.'
                                : state.storageInsufficient
                                ? 'Transaction storage is unavailable; contact the administrator.'
                                : 'Insufficient loyalty points or sale unavailable.',
                          ),
                        ),
                      );
                    },
                  ),
                if (cust != null &&
                    cust!.customerCredit + .009 >= remainingTotal)
                  ListTile(
                    leading: const Icon(
                      Icons.account_balance_wallet,
                      color: Colors.teal,
                      size: 32,
                    ),
                    title: const Text('Pay with customer credits'),
                    subtitle: Text(
                      'Use ₱${remainingTotal.toStringAsFixed(2)} of ₱${cust!.customerCredit.toStringAsFixed(2)} balance',
                    ),
                    onTap: state.customerCreditsPaymentEnabled
                        ? () async {
                            final completed = await state.completeSale(
                              paymentType: 'CUSTOMER_CREDIT',
                              customerCreditUsed: remainingTotal,
                              loyaltyRedeemedCash: redeemedCash,
                            );
                            Navigator.pop(context);
                            if (completed && state.lastReceipt != null)
                              _showReceipt(context, state);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  completed
                                      ? 'Customer-credit payment completed.'
                                      : 'Insufficient customer credits or sale unavailable.',
                                ),
                              ),
                            );
                          }
                        : null,
                  ),
                ListTile(
                  leading: const Icon(
                    Icons.card_giftcard,
                    color: Colors.purple,
                    size: 32,
                  ),
                  title: const Text('Pay with gift cheque'),
                  subtitle: const Text(
                    'Redeem the full amount due from an active gift cheque',
                  ),
                  onTap: state.giftChequePaymentEnabled
                      ? () async {
                          final entered = await showDialog<String>(
                            context: context,
                            builder: (_) => AlertDialog(
                              title: const Text('Gift cheque number'),
                              content: TextField(
                                controller: giftChequeController,
                                autofocus: true,
                                decoration: const InputDecoration(
                                  labelText: 'Scan or enter cheque number',
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(context),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(
                                    context,
                                    giftChequeController.text.trim(),
                                  ),
                                  child: const Text('Continue'),
                                ),
                              ],
                            ),
                          );
                          if (entered == null) return;
                          final cheque = state.findGiftCheque(entered);
                          if (cheque == null ||
                              !cheque.isUsable ||
                              cheque.remainingBalance + .01 < remainingTotal) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Gift cheque is invalid, expired, void, or has insufficient balance.',
                                ),
                              ),
                            );
                            return;
                          }
                          final completed = await state.completeSale(
                            paymentType: 'GIFT_CHEQUE',
                            giftChequeNumber: cheque.number,
                            giftChequeAmount: remainingTotal,
                            loyaltyRedeemedCash: redeemedCash,
                          );
                          Navigator.pop(context);
                          if (completed && state.lastReceipt != null)
                            _showReceipt(context, state);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                completed
                                    ? 'Gift cheque payment completed.'
                                    : 'Gift cheque payment failed.',
                              ),
                            ),
                          );
                        }
                      : null,
                ),
                ListTile(
                  leading: const Icon(
                    Icons.qr_code,
                    color: Colors.blue,
                    size: 32,
                  ),
                  title: const Text('Pay with Maya Checkout'),
                  subtitle: const Text(
                    'Open Maya-hosted checkout, then confirm the payment status',
                  ),
                  onTap: () => _startMayaCheckout(
                    context,
                    state,
                    remainingTotal,
                    redeemedCash,
                    cust,
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _startMayaCheckout(
    BuildContext context,
    AppState state,
    double amount,
    double redeemedCash,
    Customer? customer,
  ) async {
    Navigator.of(context).pop();
    var loadingOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Creating Maya Checkout...')),
          ],
        ),
      ),
    );
    try {
      final checkout = await state.createMayaCheckout(amount: amount);
      if (context.mounted) {
        Navigator.of(context).pop();
        loadingOpen = false;
      }
      final opened = await launchUrl(
        Uri.parse(checkout.redirectUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) {
        throw const FormatException('Unable to open the Maya Checkout page.');
      }
      if (!context.mounted) return;
      var checking = false;
      var status =
          'Checkout opened. Complete payment in Maya, then check status.';
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Maya payment pending'),
            content: Text(status),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: checking
                    ? null
                    : () async {
                        setDialogState(() => checking = true);
                        try {
                          final current = await state.getMayaPaymentStatus(
                            checkout.checkoutId,
                          );
                          final normalized = current.toUpperCase();
                          if (normalized == 'COMPLETED' ||
                              normalized == 'SUCCESS' ||
                              normalized == 'PAID' ||
                              normalized == 'PAYMENT_SUCCESS') {
                            final completed = await state.completeSale(
                              paymentType: 'MAYA',
                              loyaltyRedeemedCash: redeemedCash,
                            );
                            if (completed) {
                              if (!dialogContext.mounted) return;
                              Navigator.pop(dialogContext);
                              if (context.mounted &&
                                  state.lastReceipt != null) {
                                _showReceipt(context, state);
                              }
                            } else {
                              setDialogState(() {
                                checking = false;
                                status = state.storageInsufficient
                                    ? 'Payment succeeded, but local storage is insufficient. Contact the administrator before recording the sale.'
                                    : 'Payment succeeded, but the sale could not be recorded.';
                              });
                            }
                          } else {
                            setDialogState(() {
                              checking = false;
                              status =
                                  'Maya status: $current. Complete the payment and check again.';
                            });
                          }
                        } catch (error) {
                          setDialogState(() {
                            checking = false;
                            status = 'Status check failed: $error';
                          });
                        }
                      },
                icon: checking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: const Text('Check payment'),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (context.mounted) {
        if (loadingOpen) Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Maya Checkout failed: $error')));
      }
    }
  }

  void _showReceipt(BuildContext context, AppState state) {
    final receipt = state.lastReceipt;
    if (receipt == null) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Sale completed'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Time: ${receipt.createdAt.toLocal()}'),
              Text('Transaction: ${receipt.receiptNumber}'),
              Text('Store: ${receipt.storeName}'),
              Text('POS: ${receipt.posName}'),
              Text('Cashier: ${receipt.cashierName}'),
              Text('Payment: ${receipt.paymentType}'),
              if (receipt.customerCreditUsed > 0)
                Text(
                  'Customer credits: ₱${receipt.customerCreditUsed.toStringAsFixed(2)}',
                ),
              if (receipt.loyaltyRedeemed > 0)
                Text(
                  'Loyalty redeemed: ₱${receipt.loyaltyRedeemed.toStringAsFixed(2)}',
                ),
              Text('Change due: ₱${state.lastChangeDue.toStringAsFixed(2)}'),
              const Divider(),
              ...receipt.lines.map(
                (line) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(child: Text('${line.quantity} × ${line.name}')),
                      Text('₱${line.total.toStringAsFixed(2)}'),
                    ],
                  ),
                ),
              ),
              const Divider(),
              Text(
                'Total: ₱${receipt.total.toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              state.clearCart();
              state.lastReceipt = null;
              state.lastChangeDue = 0;
              Navigator.pop(context);
            },
            child: const Text('New sale'),
          ),
          ElevatedButton(
            onPressed:
                state.printer.enabled &&
                    (state.printer.isConnected ||
                        state.printer.activeBuiltInPrinter != null)
                ? () async {
                    if (state.printer.isConnected) {
                      await state.printer.printSaleReceipt(receipt);
                    } else {
                      await state.printer.printSaleReceipt(receipt);
                    }
                    if (context.mounted) {
                      Navigator.pop(context);
                    }
                  }
                : null,
            child: const Text('Print receipt'),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 2. STORES MANAGER PAGE
// -----------------------------------------------------------------------------
class StoresManagerScreen extends StatelessWidget {
  const StoresManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);
    final visibleStores = state.isAdmin ? state.stores : state.ownerStores;

    return Scaffold(
      appBar: AppBar(title: const Text("Store Locations Manager")),
      body: visibleStores.isEmpty
          ? const Center(child: Text('No store is assigned to this account.'))
          : ListView.builder(
              itemCount: visibleStores.length,
              itemBuilder: (context, idx) {
                final s = visibleStores[idx];
                return ListTile(
                  title: Text(
                    s.name,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text("${s.address} | ${s.country} | ${s.phone}"),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Edit store',
                        icon: const Icon(Icons.edit),
                        onPressed: () =>
                            _showStoreDialog(context, state, store: s),
                      ),
                      if (state.isAdmin)
                        IconButton(
                          tooltip: 'Delete store',
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () => state.deleteStore(s.id),
                        ),
                    ],
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton(
        tooltip: state.isAdmin ? 'Add branch' : 'Create branch',
        onPressed: () => _showStoreDialog(context, state),
        child: const Icon(Icons.add_business),
      ),
    );
  }

  void _showStoreDialog(BuildContext context, AppState state, {Store? store}) {
    TextEditingController nameCtrl = TextEditingController(
      text: store?.name ?? '',
    );
    TextEditingController addrCtrl = TextEditingController(
      text: store?.address ?? '',
    );
    TextEditingController phoneCtrl = TextEditingController(
      text: store?.phone ?? '',
    );
    TextEditingController countryCtrl = TextEditingController(
      text: store?.country ?? 'Philippines',
    );
    TextEditingController proofImageCtrl = TextEditingController(
      text: store?.proofImagePath ?? '',
    );
    TextEditingController referenceCtrl = TextEditingController(
      text: store?.paymentReference ?? '',
    );
    TextEditingController bankCtrl = TextEditingController(
      text: store?.paymentBankName ?? '',
    );
    TextEditingController posCtrl = TextEditingController(text: '1');

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(store == null ? "Add New Store" : "Edit Store"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: "Store Name"),
            ),
            TextField(
              controller: addrCtrl,
              decoration: const InputDecoration(labelText: "Address"),
            ),
            TextField(
              controller: phoneCtrl,
              decoration: const InputDecoration(labelText: "Phone"),
            ),
            TextField(
              controller: countryCtrl,
              decoration: const InputDecoration(labelText: "Country"),
            ),
            if (store == null && !state.isAdmin)
              TextField(
                controller: posCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Number of POS terminals to enable immediately',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              if (store == null && state.isAdmin) {
                state.addStore(
                  Store(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: nameCtrl.text,
                    address: addrCtrl.text,
                    phone: phoneCtrl.text,
                  ),
                );
              } else if (store == null) {
                final posCount = int.tryParse(posCtrl.text.trim()) ?? 1;
                final created = state.createStoreForOwner(
                  name: nameCtrl.text,
                  address: addrCtrl.text,
                  phone: phoneCtrl.text,
                  country: countryCtrl.text,
                  terminalCount: posCount,
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      created
                          ? 'Store branch and POS terminals created and synchronized.'
                          : 'Store branch could not be created. Check the required fields.',
                    ),
                  ),
                );
              } else {
                state.editStore(
                  store.id,
                  nameCtrl.text,
                  addrCtrl.text,
                  phoneCtrl.text,
                  country: countryCtrl.text,
                );
              }
              Navigator.pop(context);
            },
            child: const Text("Save"),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 3. ROLES & PERMISSIONS MANAGER PAGE
// -----------------------------------------------------------------------------
class RolesManagerScreen extends StatelessWidget {
  const RolesManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);
    return Scaffold(
      appBar: AppBar(title: const Text("Access Roles & Permissions")),
      body: ListView.builder(
        itemCount: (state.isAdmin ? state.adminRoles : state.roles).length,
        itemBuilder: (context, idx) {
          final r = (state.isAdmin ? state.adminRoles : state.roles)[idx];
          return ListTile(
            title: Text(
              r.name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text("Permissions: ${r.permissions.join(', ')}"),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit),
                  onPressed: () => _showRoleDialog(context, state, role: r),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red),
                  onPressed: () => state.deleteRole(r.id),
                ),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showRoleDialog(context, state),
        child: const Icon(Icons.add),
      ),
    );
  }

  void _showRoleDialog(BuildContext context, AppState state, {Role? role}) {
    TextEditingController nameCtrl = TextEditingController(
      text: role?.name ?? '',
    );
    final availablePerms = Role.allPermissionKeys;
    final roleNames = state.isAdmin
        ? ['Administrator', 'Admin Auditor']
        : ['Superadmin', 'Admin', 'Store Owner', 'Supervisor', 'Cashier'];
    List<String> selectedPerms = List.from(role?.permissions ?? []);

    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setDlgState) => AlertDialog(
          title: Text(role == null ? "Add Role" : "Edit Role"),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: "Role Name"),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: roleNames.contains(nameCtrl.text)
                      ? nameCtrl.text
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Role template (optional)',
                  ),
                  items: roleNames
                      .map(
                        (name) =>
                            DropdownMenuItem(value: name, child: Text(name)),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    setDlgState(() {
                      nameCtrl.text = value;
                      if (state.isAdmin && value == 'Administrator') {
                        selectedPerms = [
                          'ADMIN_USERS',
                          'ADMIN_ROLES',
                          'ADMIN_NOTIFICATIONS',
                          'PAYMENT_APPROVAL',
                          'UPGRADE_POS_PRICING',
                          'STORE_OWNERS',
                          'ADMIN_SETTINGS',
                          'SALES_ANALYTICS',
                          'EMPLOYEE_CASHIERS',
                        ];
                      } else if (!state.isAdmin &&
                          (value == 'Superadmin' ||
                              value == 'Admin' ||
                              value == 'Store Owner')) {
                        selectedPerms = List.from(Role.allPermissionKeys);
                      } else if (value == 'Cashier') {
                        selectedPerms = [
                          'POS_REGISTER',
                          'SHIFT_REGISTER',
                          'LOYALTY_CUSTOMERS',
                          'RECEIPTS',
                        ];
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                ...availablePerms.map(
                  (perm) => CheckboxListTile(
                    title: Text(perm),
                    value: selectedPerms.contains(perm),
                    onChanged: (val) {
                      setDlgState(() {
                        if (val == true) {
                          selectedPerms.add(perm);
                        } else {
                          selectedPerms.remove(perm);
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              onPressed: () {
                if (role == null) {
                  state.addRole(
                    Role(
                      id: DateTime.now().millisecondsSinceEpoch.toString(),
                      name: nameCtrl.text,
                      permissions: selectedPerms,
                    ),
                  );
                } else {
                  state.editRole(role.id, nameCtrl.text, selectedPerms);
                }
                Navigator.pop(context);
              },
              child: const Text("Save"),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 4. PRODUCTS MANAGER
// -----------------------------------------------------------------------------
class ProductsManagerScreen extends StatelessWidget {
  const ProductsManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);

    return Scaffold(
      appBar: AppBar(title: const Text("Products Catalog")),
      body: ListView.builder(
        itemCount: state.products.length,
        itemBuilder: (context, idx) {
          final p = state.products[idx];
          Category? c = state.categories.firstWhere(
            (cat) => cat.id == p.categoryId,
            orElse: () => Category(id: '', name: 'Unassigned'),
          );
          Discount? d = state.discounts.firstWhere(
            (disc) => disc.id == p.discountId,
            orElse: () => Discount(id: '', name: 'None', percentage: 0),
          );

          final storeId = state.currentStore?.id ?? '';
          final stockLabel = p.isWeightBased
              ? '${p.stockWeightForStore(storeId).toStringAsFixed(3)} kg'
              : '${p.stockForStore(storeId)} ${p.retailUnit}';

          return ListTile(
            leading: _ProductImage(imageUrl: p.imageUrl, fallback: p.name[0]),
            title: Text(
              p.name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              "₱${p.price} / ${p.saleUnitLabel} | Cat: ${c.name} | Discount: ${d.name} | ${state.currentStore?.name ?? 'Current branch'} stock: $stockLabel | SKU: ${p.sku.isEmpty ? '—' : p.sku} | ${p.itemType}",
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state.hasPermission('PRODUCTS_EDIT')) ...[
                  IconButton(
                    icon: const Icon(Icons.edit),
                    onPressed: () =>
                        _showProductDialog(context, state, product: p),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () => state.deleteProduct(p.id),
                  ),
                ],
              ],
            ),
          );
        },
      ),
      floatingActionButton: state.hasPermission('PRODUCTS_EDIT')
          ? FloatingActionButton(
              onPressed: () => _showProductDialog(context, state),
              child: const Icon(Icons.add),
            )
          : null,
    );
  }

  void _showProductDialog(
    BuildContext context,
    AppState state, {
    Product? product,
  }) {
    final availableStores = state.ownerStores;
    String selectedStoreId =
        availableStores
            .where((store) => store.id == state.currentStore?.id)
            .firstOrNull
            ?.id ??
        availableStores.firstOrNull?.id ??
        state.currentStore?.id ??
        '';
    bool allStores = product == null || product.catalogStoreIds.isEmpty;
    TextEditingController nameCtrl = TextEditingController(
      text: product?.name ?? '',
    );
    TextEditingController priceCtrl = TextEditingController(
      text: product?.price.toString() ?? '',
    );
    final wholesaleCtrl = TextEditingController(
      text: (product?.wholesalePrice ?? product?.price ?? 0).toString(),
    );
    final retailCtrl = TextEditingController(
      text: (product?.retailPrice ?? product?.price ?? 0).toString(),
    );
    final retailUnitCtrl = TextEditingController(
      text: product?.retailUnit ?? 'pc',
    );
    final wholesaleUnitCtrl = TextEditingController(
      text: product?.wholesaleUnit ?? 'pack',
    );
    final wholesaleUnitQuantityCtrl = TextEditingController(
      text: (product?.wholesaleUnitQuantity ?? 1).toString(),
    );
    TextEditingController stockCtrl = TextEditingController(
      text: product == null || selectedStoreId.isEmpty
          ? ''
          : product.stockForStore(selectedStoreId).toString(),
    );
    final stockWeightCtrl = TextEditingController(
      text:
          (product == null || selectedStoreId.isEmpty
                  ? 0
                  : product.stockWeightForStore(selectedStoreId))
              .toString(),
    );
    final pricePerKgCtrl = TextEditingController(
      text: (product?.pricePerKg ?? product?.price ?? 0).toString(),
    );
    final minWeightCtrl = TextEditingController(
      text: (product?.minWeightKg ?? 0.001).toString(),
    );
    final maxWeightCtrl = TextEditingController(
      text: (product?.maxWeightKg ?? 20).toString(),
    );
    final incrementWeightCtrl = TextEditingController(
      text: (product?.weightIncrementKg ?? 0.001).toString(),
    );
    TextEditingController barcodeCtrl = TextEditingController(
      text: product?.barcode ?? '',
    );
    final sizeCtrl = TextEditingController(text: product?.size ?? '');
    TextEditingController skuCtrl = TextEditingController(
      text: product?.sku ?? '',
    );
    TextEditingController variationCtrl = TextEditingController(
      text: product?.variation ?? '',
    );
    TextEditingController warrantyCtrl = TextEditingController(
      text: product?.warranty ?? '',
    );
    TextEditingController serialCtrl = TextEditingController(
      text: product?.serialNumber ?? '',
    );
    TextEditingController imageCtrl = TextEditingController(
      text: product?.imageUrl ?? '',
    );
    String selectedCat =
        product?.categoryId ??
        (state.categories.isNotEmpty ? state.categories.first.id : '');
    String? selectedDisc = product?.discountId;
    String? selectedTax = product?.taxId ?? state.taxes.firstOrNull?.id;
    String itemType = product?.itemType ?? 'PHYSICAL';
    String priceType = product?.priceType ?? 'RETAIL';
    bool isWeightBased = product?.isWeightBased ?? false;

    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setDlgState) => AlertDialog(
          title: Text(product == null ? "Add Product" : "Edit Product"),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Add product to all stores'),
                  subtitle: const Text(
                    'Product details are shared; stock remains separate per store.',
                  ),
                  value: allStores,
                  onChanged: (value) => setDlgState(() {
                    allStores = value ?? true;
                  }),
                ),
                DropdownButtonFormField<String>(
                  initialValue: selectedStoreId.isEmpty
                      ? null
                      : selectedStoreId,
                  decoration: const InputDecoration(
                    labelText: 'Store location / branch for this stock',
                    helperText: 'Choose the branch whose opening stock is entered here; stock is kept separate by branch.',
                  ),
                  items: availableStores
                      .map(
                        (store) => DropdownMenuItem(
                          value: store.id,
                          child: Text(
                            store.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: availableStores.isEmpty
                      ? null
                      : (id) => setDlgState(() {
                          if (id == null) return;
                          selectedStoreId = id;
                          stockCtrl.text = product == null
                              ? ''
                              : product.stockForStore(id).toString();
                          stockWeightCtrl.text = product == null
                              ? '0'
                              : product.stockWeightForStore(id).toString();
                        }),
                ),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: "Product Name"),
                ),
                TextField(
                  controller: priceCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Active ${priceType.toLowerCase()} price (₱)',
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: priceType,
                  decoration: const InputDecoration(
                    labelText: 'Price type used at POS',
                    helperText: 'One active selling mode per product. Create a separate product record for separate piece and pack prices.',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'RETAIL',
                      child: Text('Retail price'),
                    ),
                    DropdownMenuItem(
                      value: 'WHOLESALE',
                      child: Text('Wholesale price'),
                    ),
                  ],
                  onChanged: (value) => setDlgState(() {
                    priceType = value ?? priceType;
                    priceCtrl.text = priceType == 'WHOLESALE'
                        ? wholesaleCtrl.text
                        : retailCtrl.text;
                  }),
                ),
                TextField(
                  controller: retailCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Retail price (₱)',
                  ),
                  onChanged: (value) {
                    if (priceType == 'RETAIL') priceCtrl.text = value;
                  },
                ),
                TextField(
                  controller: wholesaleCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Wholesale price (₱)',
                  ),
                  onChanged: (value) {
                    if (priceType == 'WHOLESALE') priceCtrl.text = value;
                  },
                ),
                if (!isWeightBased) ...[
                  TextField(
                    controller: retailUnitCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Retail unit (base stock unit)',
                      hintText: 'pc',
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: wholesaleUnitCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Wholesale unit',
                            hintText: 'pack or bundle',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: wholesaleUnitQuantityCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Base units per pack',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Stock is counted in retail base units; wholesale sales deduct the pack quantity.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                if (!isWeightBased)
                  TextField(
                    controller: stockCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Stock quantity in base retail units',
                    ),
                  ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Weight-based product'),
                  subtitle: const Text(
                    'Use ESP32 scale, decimal kg stock, and price per kg.',
                  ),
                  value: isWeightBased,
                  onChanged: (value) =>
                      setDlgState(() => isWeightBased = value),
                ),
                if (isWeightBased) ...[
                  TextField(
                    controller: pricePerKgCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Price per kg (₱)',
                    ),
                  ),
                  TextField(
                    controller: stockWeightCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Weight stock (kg)',
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: minWeightCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Min kg',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: maxWeightCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Max kg',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: incrementWeightCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Step kg',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                TextField(
                  controller: barcodeCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: "Barcode (optional)",
                    prefixIcon: Icon(Icons.qr_code_2),
                  ),
                ),
                TextField(
                  controller: skuCtrl,
                  decoration: InputDecoration(
                    labelText: 'SKU (generated if blank)',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.autorenew),
                      onPressed: () => setDlgState(() {
                        skuCtrl.text =
                            'SKU-${DateTime.now().millisecondsSinceEpoch}';
                      }),
                    ),
                  ),
                ),
                TextField(
                  controller: variationCtrl,
                  decoration: const InputDecoration(labelText: 'Variation'),
                ),
                TextField(
                  controller: sizeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Size / pack size',
                    hintText: 'Example: Small, 500g, 12 pcs',
                  ),
                ),
                TextField(
                  controller: warrantyCtrl,
                  decoration: const InputDecoration(labelText: 'Warranty'),
                ),
                DropdownButtonFormField<String>(
                  initialValue: itemType,
                  decoration: const InputDecoration(labelText: 'Item type'),
                  items: const [
                    DropdownMenuItem(
                      value: 'PHYSICAL',
                      child: Text('Physical product'),
                    ),
                    DropdownMenuItem(
                      value: 'DIGITAL',
                      child: Text('Digital product'),
                    ),
                  ],
                  onChanged: (value) =>
                      setDlgState(() => itemType = value ?? itemType),
                ),
                if (itemType == 'DIGITAL')
                  TextField(
                    controller: serialCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Digital serial number',
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: imageCtrl,
                        decoration: const InputDecoration(
                          labelText: "Image URL or uploaded file path",
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Upload product image',
                      icon: const Icon(Icons.upload_file),
                      onPressed: () async {
                        final picked = await ImagePicker().pickImage(
                          source: ImageSource.gallery,
                          maxWidth: 720,
                          maxHeight: 720,
                          imageQuality: 65,
                        );
                        if (picked != null) {
                          final bytes = await picked.readAsBytes();
                          if (bytes.length > 480 * 1024) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Image is too large to sync safely. Choose a smaller image.',
                                ),
                              ),
                            );
                          } else {
                            imageCtrl.text =
                                'data:image/jpeg;base64,${base64Encode(bytes)}';
                            setDlgState(() {});
                          }
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: selectedCat.isNotEmpty ? selectedCat : null,
                  decoration: const InputDecoration(labelText: "Category"),
                  items: state.categories
                      .map(
                        (c) =>
                            DropdownMenuItem(value: c.id, child: Text(c.name)),
                      )
                      .toList(),
                  onChanged: (val) => setDlgState(() => selectedCat = val!),
                ),
                DropdownButtonFormField<String?>(
                  initialValue: selectedDisc,
                  decoration: const InputDecoration(labelText: "Discount"),
                  items: [
                    const DropdownMenuItem(value: null, child: Text("None")),
                    ...state.discounts.map(
                      (d) => DropdownMenuItem(
                        value: d.id,
                        child: Text("${d.name} (${d.percentage}%)"),
                      ),
                    ),
                  ],
                  onChanged: (val) => setDlgState(() => selectedDisc = val),
                ),
                DropdownButtonFormField<String?>(
                  initialValue: selectedTax,
                  decoration: const InputDecoration(labelText: 'Tax'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('No tax')),
                    ...state.taxes.map(
                      (tax) => DropdownMenuItem(
                        value: tax.id,
                        child: Text('${tax.name} • ${tax.rate}% • ${tax.type}'),
                      ),
                    ),
                  ],
                  onChanged: (value) => setDlgState(() => selectedTax = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              onPressed: () {
                final price = double.tryParse(priceCtrl.text.trim());
                final retailPrice = double.tryParse(retailCtrl.text.trim());
                final wholesalePrice = double.tryParse(
                  wholesaleCtrl.text.trim(),
                );
                final stock = int.tryParse(stockCtrl.text.trim());
                final wholesaleUnitQuantity = int.tryParse(
                  wholesaleUnitQuantityCtrl.text.trim(),
                );
                final pricePerKg = double.tryParse(pricePerKgCtrl.text.trim());
                final stockWeightKg = double.tryParse(
                  stockWeightCtrl.text.trim(),
                );
                final minWeightKg = double.tryParse(minWeightCtrl.text.trim());
                final maxWeightKg = double.tryParse(maxWeightCtrl.text.trim());
                final weightIncrementKg = double.tryParse(
                  incrementWeightCtrl.text.trim(),
                );
                if (nameCtrl.text.trim().isEmpty ||
                    price == null ||
                    price < 0 ||
                    retailPrice == null ||
                    retailPrice < 0 ||
                    wholesalePrice == null ||
                    wholesalePrice < 0 ||
                    (!isWeightBased && (stock == null || stock < 0)) ||
                    (!isWeightBased && retailUnitCtrl.text.trim().isEmpty) ||
                    (!isWeightBased && wholesaleUnitCtrl.text.trim().isEmpty) ||
                    (!isWeightBased &&
                        (wholesaleUnitQuantity == null ||
                            wholesaleUnitQuantity < 1 ||
                            wholesaleUnitQuantity > 10000)) ||
                    (!allStores && selectedStoreId.isEmpty) ||
                    (isWeightBased &&
                        (pricePerKg == null ||
                            pricePerKg < 0 ||
                            stockWeightKg == null ||
                            stockWeightKg < 0 ||
                            minWeightKg == null ||
                            maxWeightKg == null ||
                            weightIncrementKg == null ||
                            minWeightKg <= 0 ||
                            maxWeightKg <= minWeightKg ||
                            maxWeightKg > 20 ||
                            weightIncrementKg <= 0))) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        "Enter a product name, non-negative price, and whole-number stock.",
                      ),
                    ),
                  );
                  return;
                }
                Product p = Product(
                  id:
                      product?.id ??
                      DateTime.now().millisecondsSinceEpoch.toString(),
                  name: nameCtrl.text.trim(),
                  price: price,
                  retailPrice: retailPrice,
                  wholesalePrice: wholesalePrice,
                  priceType: priceType,
                  stock: isWeightBased ? stockWeightKg!.round() : stock!,
                  retailUnit: isWeightBased ? 'kg' : retailUnitCtrl.text.trim(),
                  wholesaleUnit: isWeightBased
                      ? 'kg'
                      : wholesaleUnitCtrl.text.trim(),
                  wholesaleUnitQuantity: isWeightBased
                      ? 1
                      : wholesaleUnitQuantity!,
                  categoryId: selectedCat,
                  discountId: selectedDisc,
                  taxId: selectedTax,
                  imageUrl: imageCtrl.text.trim(),
                  barcode: barcodeCtrl.text.trim(),
                  sku: skuCtrl.text.trim().isEmpty
                      ? 'SKU-${DateTime.now().millisecondsSinceEpoch}'
                      : skuCtrl.text.trim(),
                  variation: variationCtrl.text.trim(),
                  size: sizeCtrl.text.trim(),
                  warranty: warrantyCtrl.text.trim(),
                  itemType: itemType,
                  serialNumber: itemType == 'DIGITAL'
                      ? serialCtrl.text.trim()
                      : '',
                  isWeightBased: isWeightBased,
                  weightUnit: 'kg',
                  pricePerKg: isWeightBased ? pricePerKg : price,
                  stockWeightKg: isWeightBased ? stockWeightKg! : 0,
                  minWeightKg: isWeightBased ? minWeightKg! : 0.001,
                  maxWeightKg: isWeightBased ? maxWeightKg! : 20,
                  weightIncrementKg: isWeightBased ? weightIncrementKg! : 0.001,
                  stockByStore: {
                    ...?product?.stockByStore,
                    selectedStoreId: isWeightBased
                        ? stockWeightKg!.round()
                        : stock!,
                  },
                  stockWeightByStore: {
                    ...?product?.stockWeightByStore,
                    selectedStoreId: isWeightBased ? stockWeightKg! : 0,
                  },
                  catalogStoreIds: allStores
                      ? <String>{}
                      : <String>{selectedStoreId},
                );
                if (product == null) {
                  state.addProduct(p);
                } else {
                  state.editProduct(p);
                }
                Navigator.pop(context);
              },
              child: const Text("Save"),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 5. CATEGORIES MANAGER
// -----------------------------------------------------------------------------
class CategoriesManagerScreen extends StatelessWidget {
  const CategoriesManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);

    return Scaffold(
      appBar: AppBar(title: const Text("Categories Manager")),
      body: ListView.builder(
        itemCount: state.categories.length,
        itemBuilder: (context, idx) {
          final c = state.categories[idx];
          return ListTile(
            title: Text(c.name),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit),
                  onPressed: () =>
                      _showCategoryDialog(context, state, category: c),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red),
                  onPressed: () => state.deleteCategory(c.id),
                ),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showCategoryDialog(context, state),
        child: const Icon(Icons.add),
      ),
    );
  }

  void _showCategoryDialog(
    BuildContext context,
    AppState state, {
    Category? category,
  }) {
    TextEditingController nameCtrl = TextEditingController(
      text: category?.name ?? '',
    );
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(category == null ? "Add Category" : "Edit Category"),
        content: TextField(
          controller: nameCtrl,
          decoration: const InputDecoration(labelText: "Category Name"),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              if (category == null) {
                state.addCategory(
                  Category(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: nameCtrl.text,
                  ),
                );
              } else {
                state.editCategory(category.id, nameCtrl.text);
              }
              Navigator.pop(context);
            },
            child: const Text("Save"),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 6. DISCOUNTS MANAGER
// -----------------------------------------------------------------------------
class DiscountsManagerScreen extends StatelessWidget {
  const DiscountsManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);

    return Scaffold(
      appBar: AppBar(title: const Text("Discounts Manager")),
      body: ListView.builder(
        itemCount: state.discounts.length,
        itemBuilder: (context, idx) {
          final d = state.discounts[idx];
          return ListTile(
            title: Text(d.name),
            subtitle: Text("${d.percentage}% Off"),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit),
                  onPressed: () =>
                      _showDiscountDialog(context, state, discount: d),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red),
                  onPressed: () => state.deleteDiscount(d.id),
                ),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showDiscountDialog(context, state),
        child: const Icon(Icons.add),
      ),
    );
  }

  void _showDiscountDialog(
    BuildContext context,
    AppState state, {
    Discount? discount,
  }) {
    TextEditingController nameCtrl = TextEditingController(
      text: discount?.name ?? '',
    );
    TextEditingController pctCtrl = TextEditingController(
      text: discount?.percentage.toString() ?? '',
    );

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(discount == null ? "Add Discount" : "Edit Discount"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: "Discount Name"),
            ),
            TextField(
              controller: pctCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: "Percentage (%)"),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              final percentage = double.tryParse(pctCtrl.text.trim());
              if (nameCtrl.text.trim().isEmpty ||
                  percentage == null ||
                  percentage < 0 ||
                  percentage > 100) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      "Enter a discount name and a percentage from 0 to 100.",
                    ),
                  ),
                );
                return;
              }
              if (discount == null) {
                state.addDiscount(
                  Discount(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: nameCtrl.text.trim(),
                    percentage: percentage,
                  ),
                );
              } else {
                state.editDiscount(
                  discount.id,
                  nameCtrl.text.trim(),
                  percentage,
                );
              }
              Navigator.pop(context);
            },
            child: const Text("Save"),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 7. LOYALTY POINTS & REDEMPTION CONFIG
// -----------------------------------------------------------------------------
class LoyaltyPointsScreen extends StatelessWidget {
  const LoyaltyPointsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Loyalty Customers & Categories')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              title: const Text('Program rules'),
              subtitle: Text(
                '${state.pointsPerCurrency} points / ₱1 • ₱${state.pointsToCashConversionRate.toStringAsFixed(2)} per point',
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Customers',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              OutlinedButton.icon(
                onPressed: () => _customerDialog(context, state),
                icon: const Icon(Icons.person_add),
                label: const Text('Add'),
              ),
            ],
          ),
          ...state.customers.map(
            (c) => Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    QrImageView(data: c.qrPayload, size: 56),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            c.address,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            'Code: ${c.loyaltyCode}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (c.email.isNotEmpty)
                            Text(
                              'Email: ${c.email}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (c.rfidCardNumber.isNotEmpty)
                            Text(
                              'RFID/NFC: ${c.rfidCardNumber}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (c.loyaltyCode.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: SizedBox(
                                height: 34,
                                width: 220,
                                child: CustomPaint(
                                  painter: LoyaltyBarcodePainter(c.loyaltyCode),
                                ),
                              ),
                            ),
                          if (c.oscaNumber.isNotEmpty)
                            Text(
                              'OSCA: ${c.oscaNumber}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          Text(
                            '${c.loyaltyPoints.toStringAsFixed(1)} pts • Credits ₱${c.customerCredit.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                    Wrap(
                      direction: Axis.vertical,
                      spacing: 0,
                      children: [
                        IconButton(
                          tooltip: 'Edit customer',
                          onPressed: () =>
                              _customerDialog(context, state, customer: c),
                          icon: const Icon(Icons.edit),
                        ),
                        IconButton(
                          tooltip: 'Download QR',
                          onPressed: () => _downloadQr(context, c),
                          icon: const Icon(Icons.download),
                        ),
                        IconButton(
                          tooltip: 'Download barcode',
                          onPressed: () => _downloadBarcode(context, c),
                          icon: const Icon(Icons.barcode_reader),
                        ),
                        if (c.rfidCardNumber.isNotEmpty)
                          IconButton(
                            tooltip: 'Download RFID QR',
                            onPressed: () => _downloadRfidQr(context, c),
                            icon: const Icon(Icons.qr_code_2),
                          ),
                        if (c.rfidCardNumber.isNotEmpty)
                          IconButton(
                            tooltip: 'Download RFID Code 128',
                            onPressed: () => _downloadRfidBarcode(context, c),
                            icon: const Icon(Icons.qr_code_scanner),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Loyalty categories',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              OutlinedButton.icon(
                onPressed: () => _categoryDialog(context, state),
                icon: const Icon(Icons.add),
                label: const Text('Add tier'),
              ),
            ],
          ),
          ...state.loyaltyCategories.map(
            (c) => ListTile(
              leading: const Icon(Icons.workspace_premium),
              title: Text(c.name),
              subtitle: Text(
                '${c.minimumPoints.toStringAsFixed(0)}–${c.maximumPoints.toStringAsFixed(0)} points • max redeem ₱${c.maxRedeemableCash.toStringAsFixed(2)}',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.edit),
                onPressed: () => _categoryDialog(context, state, category: c),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Future<void> _downloadQr(
    BuildContext context,
    Customer customer,
  ) async {
    final painter = QrPainter(
      data: customer.qrPayload,
      version: QrVersions.auto,
      gapless: true,
    );
    final imageData = await painter.toImageData(
      1024,
      format: ui.ImageByteFormat.png,
    );
    if (imageData == null) return;
    final safeCode = customer.loyaltyCode.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
    final destination = await FilePicker.platform.saveFile(
      dialogTitle: 'Save loyalty QR code',
      fileName: 'loyalty_qr_$safeCode.png',
      type: FileType.custom,
      allowedExtensions: const ['png'],
      bytes: imageData.buffer.asUint8List(),
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'QR download cancelled.'
                : 'QR code saved to $destination',
          ),
        ),
      );
    }
  }

  static Future<void> _downloadBarcode(
    BuildContext context,
    Customer customer,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const size = Size(1200, 220);
    LoyaltyBarcodePainter(customer.loyaltyCode).paint(canvas, size);
    final image = await recorder.endRecording().toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return;
    final safeCode = customer.loyaltyCode.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
    final destination = await FilePicker.platform.saveFile(
      dialogTitle: 'Save loyalty barcode',
      fileName: 'loyalty_barcode_$safeCode.png',
      type: FileType.custom,
      allowedExtensions: const ['png'],
      bytes: data.buffer.asUint8List(),
    );
    image.dispose();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'Barcode download cancelled.'
                : 'Barcode saved to $destination',
          ),
        ),
      );
    }
  }

  static Future<void> _downloadRfidQr(
    BuildContext context,
    Customer customer,
  ) async {
    final payload = 'RETAILPOS|RFID|${customer.rfidCardNumber}|${customer.id}';
    final painter = QrPainter(
      data: payload,
      version: QrVersions.auto,
      gapless: true,
    );
    final imageData = await painter.toImageData(
      1024,
      format: ui.ImageByteFormat.png,
    );
    if (imageData == null) return;
    final safeCode = customer.rfidCardNumber.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
    final destination = await FilePicker.platform.saveFile(
      dialogTitle: 'Save RFID QR code',
      fileName: 'loyalty_rfid_qr_$safeCode.png',
      type: FileType.custom,
      allowedExtensions: const ['png'],
      bytes: imageData.buffer.asUint8List(),
    );
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'RFID QR download cancelled.'
                : 'RFID QR saved to $destination',
          ),
        ),
      );
  }

  static Future<void> _downloadRfidBarcode(
    BuildContext context,
    Customer customer,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const size = Size(1200, 220);
    LoyaltyBarcodePainter(customer.rfidCardNumber).paint(canvas, size);
    final image = await recorder.endRecording().toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return;
    final safeCode = customer.rfidCardNumber.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]'),
      '_',
    );
    final destination = await FilePicker.platform.saveFile(
      dialogTitle: 'Save RFID Code 128 barcode',
      fileName: 'loyalty_rfid_code128_$safeCode.png',
      type: FileType.custom,
      allowedExtensions: const ['png'],
      bytes: data.buffer.asUint8List(),
    );
    image.dispose();
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'RFID barcode download cancelled.'
                : 'RFID Code 128 saved to $destination',
          ),
        ),
      );
  }

  static void _customerDialog(
    BuildContext context,
    AppState state, {
    Customer? customer,
  }) {
    final name = TextEditingController(text: customer?.name ?? ''),
        address = TextEditingController(text: customer?.address ?? ''),
        code = TextEditingController(
          text:
              customer?.loyaltyCode ??
              'LP-${DateTime.now().millisecondsSinceEpoch}',
        ),
        points = TextEditingController(
          text: customer?.loyaltyPoints.toString() ?? '0',
        ),
        credit = TextEditingController(
          text: customer?.customerCredit.toStringAsFixed(2) ?? '0.00',
        ),
        osca = TextEditingController(text: customer?.oscaNumber ?? ''),
        rfidCard = TextEditingController(text: customer?.rfidCardNumber ?? ''),
        email = TextEditingController(text: customer?.email ?? ''),
        password = TextEditingController(text: customer?.password ?? '');
    String? specialDiscountId = customer?.specialDiscountId;
    String? loyaltyCategoryId = customer?.loyaltyCategoryId;
    var seniorCitizen = customer?.seniorCitizen ?? false;
    var pwd = customer?.pwd ?? false;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(
          customer == null ? 'Add loyalty customer' : 'Edit loyalty customer',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Full name'),
              ),
              TextField(
                controller: address,
                decoration: const InputDecoration(labelText: 'Address'),
              ),
              TextField(
                controller: code,
                decoration: const InputDecoration(labelText: 'Loyalty code'),
              ),
              TextField(
                controller: points,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Points balance'),
              ),
              TextField(
                controller: credit,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Customer credits (₱)',
                ),
              ),
              TextField(
                controller: osca,
                decoration: const InputDecoration(
                  labelText: 'Senior/PWD OSCA number',
                ),
              ),
              TextField(
                controller: rfidCard,
                decoration: InputDecoration(
                  labelText: 'RFID/NFC loyalty card number (optional)',
                  suffixIcon: IconButton(
                    tooltip: 'Read NFC loyalty card',
                    icon: const Icon(Icons.nfc),
                    onPressed: () async {
                      final card = await OwnerNfcReader.readCardNumber();
                      if (card != null && card.isNotEmpty) rfidCard.text = card;
                    },
                  ),
                ),
              ),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email (optional)',
                ),
              ),
              TextField(
                controller: password,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Password / PIN (optional)',
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Senior citizen'),
                value: seniorCitizen,
                onChanged: (value) => seniorCitizen = value ?? false,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('PWD'),
                value: pwd,
                onChanged: (value) => pwd = value ?? false,
              ),
              DropdownButtonFormField<String?>(
                initialValue: loyaltyCategoryId,
                decoration: const InputDecoration(
                  labelText: 'Loyalty category / tier',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Automatic / no category selected'),
                  ),
                  ...state.loyaltyCategories.map(
                    (tier) => DropdownMenuItem<String?>(
                      value: tier.id,
                      child: Text(tier.name),
                    ),
                  ),
                ],
                onChanged: (value) => loyaltyCategoryId = value,
              ),
              DropdownButtonFormField<String?>(
                initialValue: specialDiscountId,
                decoration: const InputDecoration(
                  labelText: 'Senior/PWD discount eligibility',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('No special discount'),
                  ),
                  ...state.specialDiscounts
                      .where((item) => item.active)
                      .map(
                        (item) => DropdownMenuItem<String?>(
                          value: item.id,
                          child: Text(
                            '${item.type} - ${item.percentage.toStringAsFixed(0)}%',
                          ),
                        ),
                      ),
                ],
                onChanged: (value) => specialDiscountId = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              if (name.text.trim().isEmpty) return;
              state.saveCustomer(
                Customer(
                  id:
                      customer?.id ??
                      DateTime.now().microsecondsSinceEpoch.toString(),
                  name: name.text.trim(),
                  address: address.text.trim(),
                  loyaltyCode: code.text.trim(),
                  loyaltyPoints: double.tryParse(points.text) ?? 0,
                  customerCredit: (double.tryParse(credit.text) ?? 0)
                      .clamp(0, double.infinity)
                      .toDouble(),
                  loyaltyCategoryId: loyaltyCategoryId,
                  specialDiscountId: specialDiscountId,
                  oscaNumber: osca.text.trim(),
                  rfidCardNumber: rfidCard.text.trim().toUpperCase(),
                  email: email.text.trim().toLowerCase(),
                  password: password.text,
                  seniorCitizen: seniorCitizen,
                  pwd: pwd,
                ),
              );
              Navigator.pop(context);
            },
            child: const Text('Save & generate QR'),
          ),
        ],
      ),
    );
  }

  static void _categoryDialog(
    BuildContext context,
    AppState state, {
    LoyaltyCategory? category,
  }) {
    final name = TextEditingController(text: category?.name ?? '');
    final min = TextEditingController(
      text: category?.minimumPoints.toString() ?? '0',
    );
    final max = TextEditingController(
      text: category?.maximumPoints.toString() ?? '9999',
    );
    final redeem = TextEditingController(
      text: category?.maxRedeemableCash.toString() ?? '0',
    );
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(
          category == null ? 'Add loyalty tier' : 'Edit loyalty tier',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Category name'),
            ),
            TextField(
              controller: min,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Minimum points'),
            ),
            TextField(
              controller: max,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Maximum points'),
            ),
            TextField(
              controller: redeem,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Maximum cash to redeem',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final tier = LoyaltyCategory(
                id:
                    category?.id ??
                    DateTime.now().microsecondsSinceEpoch.toString(),
                name: name.text.trim(),
                minimumPoints: double.tryParse(min.text) ?? 0,
                maximumPoints: double.tryParse(max.text) ?? 0,
                maxRedeemableCash: double.tryParse(redeem.text) ?? 0,
              );
              if (category == null) {
                state.addLoyaltyCategory(tier);
              } else {
                state.updateLoyaltyCategory(tier);
              }
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

Widget _buildProductImage(
  String source, {
  required BoxFit fit,
  required Widget fallback,
}) {
  final value = source.trim();
  if (value.isEmpty) return fallback;
  if (value.startsWith('data:image/')) {
    try {
      final encoded = value.substring(value.indexOf(',') + 1);
      return Image.memory(
        base64Decode(encoded),
        fit: fit,
        errorBuilder: (_, __, ___) => fallback,
      );
    } catch (_) {
      return fallback;
    }
  }
  if (value.startsWith('http://') || value.startsWith('https://')) {
    return Image.network(
      value,
      fit: fit,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
  final path = value.startsWith('file://')
      ? Uri.parse(value).toFilePath()
      : value;
  return Image.file(
    File(path),
    fit: fit,
    errorBuilder: (_, __, ___) => fallback,
  );
}

class _ProductImage extends StatelessWidget {
  const _ProductImage({required this.imageUrl, required this.fallback});
  final String imageUrl;
  final String fallback;
  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: SizedBox(
        width: 40,
        height: 40,
        child: _buildProductImage(
          imageUrl,
          fit: BoxFit.cover,
          fallback: Center(child: Text(fallback)),
        ),
      ),
    );
  }
}

class EmployeesManagerScreen extends StatelessWidget {
  const EmployeesManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final visible = state.isAdmin
        ? state.employees
        : state.employees
              .where(
                (e) => state.ownerStores.any((s) => s.id == e.assignedStoreId),
              )
              .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Employees & Role Credentials'),
        actions: [
          IconButton(
            onPressed: () => _showDialog(context, state),
            icon: const Icon(Icons.person_add),
          ),
        ],
      ),
      body: visible.isEmpty
          ? const Center(
              child: Text('No employees yet. Add an employee to sync access.'),
            )
          : ListView.builder(
              itemCount: visible.length,
              itemBuilder: (_, i) {
                final e = visible[i];
                final store = state.stores
                    .where((s) => s.id == e.assignedStoreId)
                    .firstOrNull;
                final pos = state.terminals
                    .where((p) => p.id == e.assignedPosId)
                    .firstOrNull;
                return Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      child: Text(
                        e.fullName.isEmpty ? '?' : e.fullName[0].toUpperCase(),
                      ),
                    ),
                    title: Text(e.fullName),
                    subtitle: Text(
                      '${e.phone.isEmpty ? 'No phone' : e.phone} • ${e.role} • Username: ${e.username.isEmpty ? 'Not set' : e.username}\n'
                      '${e.email.isEmpty ? 'No email' : e.email} • NFC: ${e.rfidCardNumber.isEmpty ? 'Not assigned' : e.rfidCardNumber}\n'
                      'Store: ${store?.name ?? e.assignedStoreId} • POS: ${pos?.name ?? 'Unassigned'}',
                    ),
                    isThreeLine: true,
                    trailing: IconButton(
                      icon: const Icon(Icons.edit),
                      onPressed: () => _showDialog(context, state, employee: e),
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showDialog(context, state),
        icon: const Icon(Icons.person_add),
        label: const Text('Add employee'),
      ),
    );
  }

  static void _showDialog(
    BuildContext context,
    AppState state, {
    Employee? employee,
  }) {
    final name = TextEditingController(text: employee?.fullName ?? '');
    final username = TextEditingController(text: employee?.username ?? '');
    final password = TextEditingController(text: employee?.password ?? '');
    final email = TextEditingController(text: employee?.email ?? '');
    final rfidCard = TextEditingController(
      text: employee?.rfidCardNumber ?? '',
    );
    final phone = TextEditingController(text: employee?.phone ?? '');
    final address = TextEditingController(text: employee?.address ?? '');
    final branches = state.ownerStores;
    String selectedStoreId =
        employee?.assignedStoreId ??
        state.currentStore?.id ??
        branches.firstOrNull?.id ??
        '';
    String? selectedPosId = employee?.assignedPosId;
    String role = employee?.role ?? 'Cashier';
    final roles = state.roles.map((r) => r.name).toSet().toList();
    if (!roles.contains(role)) roles.add(role);
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setDialogState) {
          final terminals = state
              .terminalsForStore(selectedStoreId)
              .where(
                (p) => p.employeeId == null || p.employeeId == employee?.id,
              )
              .toList();
          if (selectedPosId != null &&
              !terminals.any((p) => p.id == selectedPosId)) {
            selectedPosId = null;
          }
          return AlertDialog(
            title: Text(employee == null ? 'Add employee' : 'Update employee'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(labelText: 'Full name'),
                  ),
                  TextField(
                    controller: username,
                    decoration: const InputDecoration(labelText: 'Username'),
                  ),
                  TextField(
                    controller: password,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password (6+ characters)',
                    ),
                  ),
                  TextField(
                    controller: email,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email (optional)',
                    ),
                  ),
                  TextField(
                    controller: rfidCard,
                    decoration: InputDecoration(
                      labelText: 'RFID/NFC card number (optional)',
                      suffixIcon: IconButton(
                        tooltip: 'Read NFC card',
                        icon: const Icon(Icons.nfc),
                        onPressed: () async {
                          final card = await OwnerNfcReader.readCardNumber();
                          if (card != null && card.isNotEmpty) {
                            rfidCard.text = card;
                            setDialogState(() {});
                          }
                        },
                      ),
                    ),
                  ),
                  TextField(
                    controller: phone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Phone number',
                    ),
                  ),
                  TextField(
                    controller: address,
                    decoration: const InputDecoration(labelText: 'Address'),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: role,
                    decoration: const InputDecoration(
                      labelText: 'Role / permissions profile',
                    ),
                    items: roles
                        .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => role = v);
                    },
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: selectedStoreId.isEmpty
                        ? null
                        : selectedStoreId,
                    decoration: const InputDecoration(
                      labelText: 'Store location',
                    ),
                    items: branches
                        .map(
                          (s) => DropdownMenuItem(
                            value: s.id,
                            child: Text(s.name),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setDialogState(() {
                          selectedStoreId = v;
                          selectedPosId = null;
                        });
                      }
                    },
                  ),
                  DropdownButtonFormField<String?>(
                    initialValue: selectedPosId,
                    decoration: const InputDecoration(
                      labelText: 'POS terminal',
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Unassigned'),
                      ),
                      ...terminals.map(
                        (p) => DropdownMenuItem<String?>(
                          value: p.id,
                          child: Text(p.name),
                        ),
                      ),
                    ],
                    onChanged: (v) => setDialogState(() => selectedPosId = v),
                  ),
                  const Text(
                    'Occupied terminals are hidden. To assign one, first unassign its current cashier.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                  const Text(
                    'Permissions come from the selected role. POS PINs are no longer used; employees sign in with username and password.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () {
                  if (name.text.trim().isEmpty ||
                      username.text.trim().isEmpty ||
                      password.text.length < 6 ||
                      selectedStoreId.isEmpty) {
                    return;
                  }
                  if (selectedPosId != null &&
                      !state.canAssignPos(selectedPosId!, employee?.id)) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Duplicate POS terminal: not allowed. Choose an available terminal or leave it unassigned.',
                        ),
                      ),
                    );
                    return;
                  }
                  final item = Employee(
                    id:
                        employee?.id ??
                        DateTime.now().microsecondsSinceEpoch.toString(),
                    fullName: name.text.trim(),
                    username: username.text.trim(),
                    password: password.text,
                    phone: phone.text.trim(),
                    address: address.text.trim(),
                    assignedStoreId: selectedStoreId,
                    assignedPosId: selectedPosId,
                    role: role,
                    rfidCardNumber: rfidCard.text.trim().toUpperCase(),
                    email: email.text.trim().toLowerCase(),
                  );
                  if (employee == null) {
                    state.addEmployee(item);
                  } else {
                    state.updateEmployee(item);
                  }
                  if (selectedPosId != null) {
                    final terminal = state.terminals
                        .where((p) => p.id == selectedPosId)
                        .firstOrNull;
                    if (terminal != null) {
                      state.assignEmployeeToPos(
                        selectedStoreId,
                        terminal.name,
                        item.id,
                      );
                    }
                  } else {
                    state.unassignEmployeeFromPos(item.id);
                  }
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Employee credentials and store/POS assignment saved',
                      ),
                    ),
                  );
                },
                child: const Text('Save & sync'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class SalesAnalyticsScreen extends StatefulWidget {
  const SalesAnalyticsScreen({super.key});
  @override
  State<SalesAnalyticsScreen> createState() => _SalesAnalyticsScreenState();
}

class _SalesAnalyticsScreenState extends State<SalesAnalyticsScreen> {
  DateTime? dateFrom;
  DateTime? dateTo;
  String? selectedStoreId;
  String? selectedPosId;
  String? selectedCashier;
  String? selectedPaymentType;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final filteredSales = state.sales.where((sale) {
      final day = DateTime(
        sale.createdAt.year,
        sale.createdAt.month,
        sale.createdAt.day,
      );
      final from = dateFrom == null
          ? null
          : DateTime(dateFrom!.year, dateFrom!.month, dateFrom!.day);
      final to = dateTo == null
          ? null
          : DateTime(dateTo!.year, dateTo!.month, dateTo!.day);
      final ownerStore = state.stores
          .where((store) => store.id == sale.storeId)
          .firstOrNull;
      final storeVisible =
          state.isAdmin ||
          sale.storeId == state.currentStore?.id ||
          ownerStore?.ownerId == state.currentUser?.accountId;
      return storeVisible &&
          (from == null || !day.isBefore(from)) &&
          (to == null || !day.isAfter(to)) &&
          (selectedStoreId == null || sale.storeId == selectedStoreId) &&
          (selectedPosId == null || sale.posId == selectedPosId) &&
          (selectedCashier == null || sale.cashierName == selectedCashier) &&
          (selectedPaymentType == null ||
              sale.paymentType == selectedPaymentType);
    }).toList();
    final availableStores = state.stores
        .where(
          (store) =>
              state.isAdmin ||
              store.ownerId == state.currentUser?.accountId ||
              store.id == state.currentStore?.id,
        )
        .toList();
    final scopedSales = state.sales
        .where(
          (sale) =>
              state.isAdmin ||
              availableStores.any((store) => store.id == sale.storeId),
        )
        .toList();
    final availablePos = scopedSales.map((sale) => sale.posId).toSet().toList()
      ..sort();
    final availableCashiers =
        scopedSales
            .map((sale) => sale.cashierName)
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final availablePayments =
        scopedSales
            .map((sale) => sale.paymentType)
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final byPayment = <String, double>{};
    final byStorePosCashier = <String, double>{};
    final byStore = <String, double>{};
    final byPos = <String, double>{};
    final byCashier = <String, double>{};
    final byProduct = <String, double>{};
    final filteredReceiptIds = filteredSales.map((sale) => sale.id).toSet();
    final filteredRefunds = state.refundRecords
        .where((refund) => filteredReceiptIds.contains(refund.receiptId))
        .toList();
    final refundedTotal = filteredRefunds.fold<double>(
      0,
      (sum, refund) => sum + refund.total,
    );
    final now = DateTime.now();
    final periodTotals = <String, double>{
      'Today': filteredSales
          .where(
            (s) =>
                s.createdAt.year == now.year &&
                s.createdAt.month == now.month &&
                s.createdAt.day == now.day,
          )
          .fold(0, (sum, s) => sum + s.total),
      'This week': filteredSales
          .where(
            (s) =>
                now.difference(s.createdAt).inDays < 7 &&
                !s.createdAt.isAfter(now),
          )
          .fold(0, (sum, s) => sum + s.total),
      'This month': filteredSales
          .where(
            (s) =>
                s.createdAt.year == now.year && s.createdAt.month == now.month,
          )
          .fold(0, (sum, s) => sum + s.total),
      'This year': filteredSales
          .where((s) => s.createdAt.year == now.year)
          .fold(0, (sum, s) => sum + s.total),
    };
    for (final s in filteredSales) {
      final methodAmount = s.paymentType == 'CUSTOMER_CREDIT'
          ? s.customerCreditUsed
          : (s.paymentType == 'LOYALTY'
                ? s.loyaltyRedeemedCash
                : (s.total - s.loyaltyRedeemedCash - s.customerCreditUsed)
                      .clamp(0, double.infinity)
                      .toDouble());
      byPayment[s.paymentType] = (byPayment[s.paymentType] ?? 0) + methodAmount;
      final storeName =
          state.stores
              .where((store) => store.id == s.storeId)
              .firstOrNull
              ?.name ??
          s.storeId;
      final key = '$storeName • ${s.posId} • ${s.cashierName}';
      byStorePosCashier[key] = (byStorePosCashier[key] ?? 0) + s.total;
      byStore[storeName] = (byStore[storeName] ?? 0) + s.total;
      byPos[s.posId] = (byPos[s.posId] ?? 0) + s.total;
      byCashier[s.cashierName] = (byCashier[s.cashierName] ?? 0) + s.total;
      for (final line in s.lines) {
        byProduct[line.productName] =
            (byProduct[line.productName] ?? 0) + line.total;
      }
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Sales Analytics')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _analyticsDropdown<String?>(
                    label: 'Store / branch',
                    value: selectedStoreId,
                    items: [null, ...availableStores.map((store) => store.id)],
                    itemLabel: (id) => id == null
                        ? 'All stores'
                        : (availableStores
                                  .where((store) => store.id == id)
                                  .firstOrNull
                                  ?.name ??
                              id),
                    onChanged: (value) =>
                        setState(() => selectedStoreId = value),
                  ),
                  _analyticsDropdown<String?>(
                    label: 'POS terminal',
                    value: selectedPosId,
                    items: [null, ...availablePos],
                    itemLabel: (id) => id ?? 'All POS terminals',
                    onChanged: (value) => setState(() => selectedPosId = value),
                  ),
                  _analyticsDropdown<String?>(
                    label: 'Cashier',
                    value: selectedCashier,
                    items: [null, ...availableCashiers],
                    itemLabel: (name) => name ?? 'All cashiers',
                    onChanged: (value) =>
                        setState(() => selectedCashier = value),
                  ),
                  _analyticsDropdown<String?>(
                    label: 'Payment method',
                    value: selectedPaymentType,
                    items: [null, ...availablePayments],
                    itemLabel: (method) => method ?? 'All payment methods',
                    onChanged: (value) =>
                        setState(() => selectedPaymentType = value),
                  ),
                  const Text('Filter date:'),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.date_range),
                    label: Text(
                      dateFrom == null
                          ? 'From'
                          : '${dateFrom!.year}-${dateFrom!.month.toString().padLeft(2, '0')}-${dateFrom!.day.toString().padLeft(2, '0')}',
                    ),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                        initialDate: dateFrom ?? DateTime.now(),
                      );
                      if (picked != null) setState(() => dateFrom = picked);
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.event),
                    label: Text(
                      dateTo == null
                          ? 'To'
                          : '${dateTo!.year}-${dateTo!.month.toString().padLeft(2, '0')}-${dateTo!.day.toString().padLeft(2, '0')}',
                    ),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                        initialDate: dateTo ?? DateTime.now(),
                      );
                      if (picked != null) setState(() => dateTo = picked);
                    },
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      dateFrom = null;
                      dateTo = null;
                      selectedStoreId = null;
                      selectedPosId = null;
                      selectedCashier = null;
                      selectedPaymentType = null;
                    }),
                    child: const Text('Clear'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.table_view),
                label: const Text('Download XLS'),
                onPressed: filteredSales.isEmpty
                    ? null
                    : () async {
                        final file = await state.exportSalesReportXls(
                          from: dateFrom,
                          to: dateTo,
                          storeId: selectedStoreId,
                          posId: selectedPosId,
                          cashierName: selectedCashier,
                          paymentType: selectedPaymentType,
                        );
                        final destination = await state
                            .saveReportToExternalStorage(file);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                destination == null
                                    ? 'XLS export cancelled. Internal copy: ${file.path}'
                                    : 'XLS report saved to $destination',
                              ),
                            ),
                          );
                        }
                      },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('Download PDF'),
                onPressed: filteredSales.isEmpty
                    ? null
                    : () async {
                        final file = await state.exportSalesReportPdf(
                          from: dateFrom,
                          to: dateTo,
                          storeId: selectedStoreId,
                          posId: selectedPosId,
                          cashierName: selectedCashier,
                          paymentType: selectedPaymentType,
                        );
                        final destination = await state
                            .saveReportToExternalStorage(file);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                destination == null
                                    ? 'PDF export cancelled. Internal copy: ${file.path}'
                                    : 'PDF report saved to $destination',
                              ),
                            ),
                          );
                        }
                      },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _metric('Today', state.salesToday)),
              Expanded(child: _metric('Month', state.salesThisMonth)),
              Expanded(
                child: _metric('Transactions', filteredSales.length.toDouble()),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _metric(
                  'Loyalty redeemed',
                  filteredSales.fold<double>(
                    0,
                    (sum, sale) => sum + sale.loyaltyRedeemedCash,
                  ),
                ),
              ),
              Expanded(
                child: _metric(
                  'Tax collected',
                  filteredSales.fold<double>(
                    0,
                    (sum, sale) => sum + sale.taxTotal,
                  ),
                ),
              ),
              Expanded(
                child: _metric(
                  'Customer credits used',
                  filteredSales.fold<double>(
                    0,
                    (sum, sale) => sum + sale.customerCreditUsed,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _metric('Refunded', refundedTotal)),
              Expanded(
                child: _metric('Refunds', filteredRefunds.length.toDouble()),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Sales trend',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...periodTotals.entries.map(
            (entry) => _periodBar(
              entry.key,
              entry.value,
              periodTotals.values.fold<double>(
                0,
                (max, value) => value > max ? value : max,
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Sales by payment method',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...byPayment.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.bar_chart),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Sales by store branch',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          if (byStore.isEmpty)
            const ListTile(title: Text('No branch sales in this date range.')),
          ...byStore.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.store),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Sales by store • POS terminal • cashier',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          if (byStorePosCashier.isEmpty)
            const ListTile(title: Text('No store/POS/cashier sales yet.')),
          ...byStorePosCashier.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.storefront),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Sales by POS terminal',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...byPos.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.point_of_sale),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Sales by cashier',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...byCashier.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.person),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Product sales',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          if (byProduct.isEmpty)
            const ListTile(title: Text('No product sales in this date range.')),
          ...byProduct.entries.map(
            (e) => Card(
              child: ListTile(
                leading: const Icon(Icons.inventory_2),
                title: Text(e.key),
                trailing: Text('₱${e.value.toStringAsFixed(2)}'),
              ),
            ),
          ),
          const Divider(),
          const Text(
            'Recent transactions',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...filteredSales.reversed
              .take(20)
              .map(
                (s) => ListTile(
                  title: Text(
                    '₱${s.total.toStringAsFixed(2)} • ${s.paymentType}',
                  ),
                  subtitle: Text(
                    '${s.cashierName} • ${s.createdAt} • branch ${s.storeId}',
                  ),
                ),
              ),
          if (state.refundRecords.isNotEmpty) ...[
            const Divider(),
            const Text(
              'Recent refunds',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            ...state.refundRecords.reversed
                .take(20)
                .map(
                  (refund) => ListTile(
                    leading: const Icon(Icons.assignment_return),
                    title: Text(
                      '₱${refund.total.toStringAsFixed(2)} • ${refund.receiptId}',
                    ),
                    subtitle: Text(
                      '${refund.cashierName} • ${refund.refundedAt} • ${refund.note}',
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }

  static Widget _analyticsDropdown<T>({
    required String label,
    required T value,
    required List<T> items,
    required String Function(T) itemLabel,
    required ValueChanged<T?> onChanged,
  }) => SizedBox(
    width: 190,
    child: DropdownButtonFormField<T>(
      value: items.contains(value) ? value : items.first,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: items
          .map(
            (item) => DropdownMenuItem<T>(
              value: item,
              child: Text(itemLabel(item), overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: onChanged,
    ),
  );
  static Widget _metric(String label, double value) => Card(
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        children: [
          Text(label, style: const TextStyle(color: Colors.black54)),
          Text(
            label == 'Transactions'
                ? value.toInt().toString()
                : '₱${value.toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ],
      ),
    ),
  );

  static Widget _periodBar(String label, double value, double maxValue) {
    const colors = {
      'Today': Colors.green,
      'This week': Colors.blue,
      'This month': Colors.orange,
      'This year': Colors.purple,
    };
    final fraction = maxValue <= 0
        ? 0.0
        : (value / maxValue).clamp(0, 1).toDouble();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 82, child: Text(label)),
          Expanded(
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 12,
              color: colors[label],
              backgroundColor: Colors.black12,
            ),
          ),
          const SizedBox(width: 8),
          Text('₱${value.toStringAsFixed(2)}'),
        ],
      ),
    );
  }
}

class AdminPaymentsScreen extends StatelessWidget {
  const AdminPaymentsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Payment Approvals')),
      body: state.paymentRequests.isEmpty
          ? const Center(
              child: Text('No branch or POS addon payment requests.'),
            )
          : ListView.builder(
              itemCount: state.paymentRequests.length,
              itemBuilder: (_, i) {
                final p = state.paymentRequests[i];
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          title: Text(p.description),
                          subtitle: Text(
                            '₱${p.amount.toStringAsFixed(2)} • ${p.status} • ${p.storeId}\n'
                            '${p.requestType == 'STORAGE_SUBSCRIPTION' ? '${p.requestedStorageMb.toStringAsFixed(2)} MB storage' : '${p.requestedPosCount} total POS • ${p.requestedPosName.isEmpty ? 'POS terminal' : p.requestedPosName}'} • ${p.paymentMethod}'
                            '${p.paymentReference.isEmpty ? '' : ' • Ref: ${p.paymentReference}'}',
                          ),
                          trailing: p.status == 'PENDING'
                              ? Wrap(
                                  children: [
                                    IconButton(
                                      icon: const Icon(
                                        Icons.check,
                                        color: Colors.green,
                                      ),
                                      onPressed: () =>
                                          state.approvePayment(p.id, true),
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.close,
                                        color: Colors.red,
                                      ),
                                      onPressed: () =>
                                          state.approvePayment(p.id, false),
                                    ),
                                  ],
                                )
                              : Chip(label: Text(p.status)),
                        ),
                        if (p.paymentBankName.isNotEmpty || p.paymentAt != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              '${p.paymentBankName.isEmpty ? '' : 'Bank/Wallet: ${p.paymentBankName} • '}${p.paymentAt == null ? '' : 'Submitted: ${p.paymentAt}'}',
                            ),
                          ),
                        if (p.proofImagePath.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.file(
                                File(p.proofImagePath),
                                height: 160,
                                width: double.infinity,
                                fit: BoxFit.contain,
                                errorBuilder: (_, error, stack) => const Text(
                                  'Payment proof image is unavailable on this device.',
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// -----------------------------------------------------------------------------
// 8. SHIFT CONTROL & CASH PAY-IN / PAY-OUT
// -----------------------------------------------------------------------------
class ShiftControlScreen extends StatelessWidget {
  const ShiftControlScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = Provider.of<AppState>(context);
    Shift? shift = state.currentShift;

    return Scaffold(
      appBar: AppBar(title: const Text("Shift Register Control")),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: shift == null || !shift.isOpen
            ? _buildOpenShiftView(context, state)
            : _buildActiveShiftView(context, state, shift),
      ),
    );
  }

  Widget _buildOpenShiftView(BuildContext context, AppState state) {
    TextEditingController cashierCtrl = TextEditingController();
    TextEditingController floatCtrl = TextEditingController(text: "1000.00");
    Store selectedStore = state.currentStore ?? state.ownerStores.first;
    String selectedPos =
        state.terminalsForStore(selectedStore.id).firstOrNull?.name ?? 'POS-1';
    Employee? selectedEmployee;

    return StatefulBuilder(
      builder: (context, setShiftState) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "Start Shift",
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<Store>(
            initialValue: selectedStore,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Store location',
              border: OutlineInputBorder(),
            ),
            items: state.ownerStores
                .map(
                  (store) =>
                      DropdownMenuItem(value: store, child: Text(store.name)),
                )
                .toList(),
            onChanged: (store) {
              if (store != null) {
                setShiftState(() {
                  selectedStore = store;
                  selectedPos =
                      state.terminalsForStore(store.id).firstOrNull?.name ??
                      'POS-1';
                });
                state.selectStore(store.id);
              }
            },
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: selectedPos,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'POS name',
              border: OutlineInputBorder(),
            ),
            items: state
                .terminalsForStore(selectedStore.id)
                .map(
                  (p) => DropdownMenuItem(value: p.name, child: Text(p.name)),
                )
                .toList(),
            onChanged: (pos) {
              if (pos != null) setShiftState(() => selectedPos = pos);
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<Employee>(
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Register employee',
              border: OutlineInputBorder(),
            ),
            items: state.employees
                .where((e) => e.assignedStoreId == selectedStore.id)
                .map((e) => DropdownMenuItem(value: e, child: Text(e.fullName)))
                .toList(),
            onChanged: (employee) {
              setShiftState(() {
                selectedEmployee = employee;
                cashierCtrl.text = employee?.fullName ?? '';
              });
            },
          ),
          const SizedBox(height: 8),
          TextField(
            controller: cashierCtrl,
            decoration: const InputDecoration(
              labelText: "Cashier Name (or enter manually)",
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: floatCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: "Starting Cash Float (₱)",
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00A859),
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              final startingCash = double.tryParse(floatCtrl.text.trim());
              if (selectedEmployee != null &&
                  selectedPos.trim().isNotEmpty &&
                  startingCash != null &&
                  startingCash >= 0) {
                state.selectStore(selectedStore.id);
                state.selectPos(selectedPos);
                final opened = state.startShift(
                  cashierCtrl.text.trim(),
                  startingCash,
                  employeeId: selectedEmployee!.id,
                  posName: selectedPos,
                  storeName: selectedStore.name,
                );
                if (!opened) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'This POS register already has an active shift. Close it before opening another shift on the same register.',
                      ),
                    ),
                  );
                }
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      "Select a store, POS terminal, employee, and valid non-negative starting cash amount.",
                    ),
                  ),
                );
              }
            },
            child: const Text("OPEN SHIFT REGISTER"),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveShiftView(
    BuildContext context,
    AppState state,
    Shift shift,
  ) {
    double expectedCash =
        shift.startingCash +
        shift.cashSales +
        shift.payIn -
        shift.payOut -
        shift.cashRefundTotal;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Active Shift: ${shift.storeName} • ${shift.posName} • Cashier ${shift.cashierName}",
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        Text("Started: ${shift.startTime.toString().substring(0, 16)}"),
        const Divider(),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Starting Cash Float:"),
            Text("₱${shift.startingCash.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Cash Sales:"),
            Text("₱${shift.cashSales.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Maya Sales:"),
            Text("₱${shift.mayaSales.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Digital gateway sales:"),
            Text("₱${shift.digitalSales.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Tax collected:"),
            Text("₱${shift.taxTotal.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Loyalty redeemed:"),
            Text("₱${shift.loyaltyRedeemedCash.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Customer credits used:"),
            Text("₱${shift.customerCreditSales.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Senior Citizen discount:"),
            Text("₱${shift.seniorDiscountTotal.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("PWD discount:"),
            Text("₱${shift.pwdDiscountTotal.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Refund total:"),
            Text("₱${shift.refundTotal.toStringAsFixed(2)}"),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Pay-In Total:"),
            Text(
              "+₱${shift.payIn.toStringAsFixed(2)}",
              style: const TextStyle(color: Colors.green),
            ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Pay-Out Total:"),
            Text(
              "-₱${shift.payOut.toStringAsFixed(2)}",
              style: const TextStyle(color: Colors.red),
            ),
          ],
        ),
        const Divider(),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              "Expected Cash in Drawer:",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            Text(
              "₱${expectedCash.toStringAsFixed(2)}",
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Color(0xFF00A859),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            ElevatedButton(
              onPressed: () =>
                  _showPayInPayOutDialog(context, state, isPayIn: true),
              child: const Text("PAY-IN"),
            ),
            const SizedBox(width: 12),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
              ),
              onPressed: () =>
                  _showPayInPayOutDialog(context, state, isPayIn: false),
              child: const Text("PAY-OUT"),
            ),
            const Spacer(),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () => _showCloseShiftDialog(context, state),
              child: const Text("CLOSE SHIFT"),
            ),
          ],
        ),
      ],
    );
  }

  void _showCloseShiftDialog(BuildContext context, AppState state) {
    final shift = state.currentShift;
    if (shift == null) return;
    const denominations = <double>[0.25, 1, 5, 10, 20, 50, 100, 200, 500, 1000];
    final quantities = <double, TextEditingController>{
      for (final denomination in denominations)
        denomination: TextEditingController(text: '0'),
    };
    final expected =
        shift.startingCash +
        shift.cashSales +
        shift.payIn -
        shift.payOut -
        shift.cashRefundTotal;
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final actual = quantities.entries.fold<double>(
            0,
            (sum, entry) =>
                sum + entry.key * (int.tryParse(entry.value.text) ?? 0),
          );
          final variance = actual - expected;
          return AlertDialog(
            title: const Text('Close shift and count drawer'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Enter quantity for each denomination.'),
                    ...denominations.map(
                      (denomination) => TextField(
                        controller: quantities[denomination],
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText:
                              '₱${denomination.toStringAsFixed(denomination < 1 ? 2 : 0)} quantity',
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ),
                    const Divider(),
                    ListTile(
                      title: const Text('Expected cash'),
                      trailing: Text('₱${expected.toStringAsFixed(2)}'),
                    ),
                    ListTile(
                      title: const Text('Actual drawer cash'),
                      trailing: Text('₱${actual.toStringAsFixed(2)}'),
                    ),
                    ListTile(
                      title: const Text('Variance'),
                      trailing: Text(
                        '₱${variance.toStringAsFixed(2)}',
                        style: TextStyle(
                          color: variance.abs() < 0.01
                              ? Colors.green
                              : Colors.red,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () {
                  state.closeShift(
                    cashBreakdown: {
                      for (final entry in quantities.entries)
                        entry.key: int.tryParse(entry.value.text) ?? 0,
                    },
                  );
                  Navigator.pop(dialogContext);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        variance.abs() < 0.01
                            ? 'Shift closed. Drawer matches expected cash.'
                            : 'Shift closed with variance of ₱${variance.toStringAsFixed(2)}.',
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.print),
                label: const Text('Close & print report'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showPayInPayOutDialog(
    BuildContext context,
    AppState state, {
    required bool isPayIn,
  }) {
    TextEditingController amtCtrl = TextEditingController();
    TextEditingController noteCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(isPayIn ? "Cash Pay-In" : "Cash Pay-Out"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: "Amount (₱)"),
            ),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(labelText: "Notes"),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              final val = double.tryParse(amtCtrl.text.trim());
              if (val != null && val >= 0) {
                if (isPayIn) {
                  state.recordPayIn(val, note: noteCtrl.text);
                } else {
                  state.recordPayOut(val, note: noteCtrl.text);
                }
                Navigator.pop(context);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("Enter a valid non-negative amount."),
                  ),
                );
              }
            },
            child: const Text("Confirm"),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 9. BLUETOOTH PRINTER SETUP AND ESC/POS RECEIPTS
// -----------------------------------------------------------------------------
class BluetoothPrinterConfigScreen extends StatelessWidget {
  const BluetoothPrinterConfigScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final printer = context.read<AppState>().printer;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bluetooth Printer'),
        actions: [
          IconButton(
            tooltip: 'Load paired devices',
            onPressed: printer.isBusy ? null : printer.loadPairedDevices,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: printer,
        builder: (context, _) {
          final connectedDevice = printer.connectedDevice;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: ListTile(
                  leading: Icon(
                    printer.isConnected ? Icons.print : Icons.print_disabled,
                    color: printer.isConnected ? Colors.green : Colors.grey,
                    size: 30,
                  ),
                  title: Text(
                    printer.isConnected
                        ? 'Connected: ${connectedDevice?.displayName ?? 'Printer'}'
                        : 'No printer connected',
                  ),
                  subtitle: Text(
                    printer.isConnected ? connectedDevice?.address ?? '' : 'Bluetooth Classic thermal printers (SPP/RFCOMM) are supported.',
                  ),
                  trailing: printer.isConnected
                      ? IconButton(
                          tooltip: 'Disconnect printer',
                          onPressed: printer.isBusy ? null : printer.disconnect,
                          icon: const Icon(Icons.link_off),
                        )
                      : null,
                ),
              ),
              SwitchListTile.adaptive(
                title: const Text(
                  'Automatically print successful transactions',
                ),
                subtitle: Text(
                  printer.enabled
                      ? 'Enabled: receipts and close-shift reports print when a printer is connected.'
                      : 'Disabled: transactions remain saved without automatic printing.',
                ),
                value: printer.enabled,
                onChanged: printer.setEnabled,
              ),
              SwitchListTile.adaptive(
                title: const Text('SUNMI V3 Standard built-in printer'),
                subtitle: const Text(
                  'Use the SUNMI V3 internal NFC POS printer through the native printer bridge.',
                ),
                value: printer.sunmiV3Enabled,
                onChanged: printer.setSunmiV3Enabled,
              ),
              SwitchListTile.adaptive(
                title: const Text('Soonpos Android handheld 58mm printer'),
                subtitle: const Text(
                  'Use the Soonpos internal 58mm printer through the native printer bridge.',
                ),
                value: printer.soonposEnabled,
                onChanged: printer.setSoonposEnabled,
              ),
              if (printer.activeBuiltInPrinter != null)
                Card(
                  color: Colors.blueGrey.shade50,
                  child: ListTile(
                    leading: const Icon(Icons.print),
                    title: Text(
                      'Built-in target: ${printer.activeBuiltInPrinter}',
                    ),
                    subtitle: const Text(
                      'Successful transactions try the selected built-in printer first, then Bluetooth fallback.',
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                key: const Key('printer-paper-width'),
                initialValue: printer.paperWidthMm,
                decoration: const InputDecoration(
                  labelText: 'Receipt paper width',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 58, child: Text('58 mm')),
                  DropdownMenuItem(value: 80, child: Text('80 mm')),
                ],
                onChanged: printer.setPaperWidth,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const Key('scan-printers'),
                onPressed: printer.isBusy ? null : printer.scanNearby,
                icon: printer.isScanning
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bluetooth_searching),
                label: Text(
                  printer.isScanning
                      ? 'Scanning nearby...'
                      : 'Scan nearby printers',
                ),
              ),
              if (printer.isScanning) ...[
                const SizedBox(height: 8),
                const LinearProgressIndicator(),
                const SizedBox(height: 4),
                const Text(
                  'Keep the printer powered on and nearby. Scan runs for about 10 seconds.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
              if (printer.message != null) ...[
                const SizedBox(height: 12),
                Card(
                  color:
                      printer.message!.toLowerCase().contains('failed') ||
                          printer.message!.toLowerCase().contains('denied')
                      ? Colors.orange.shade50
                      : Colors.blueGrey.shade50,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(printer.message!),
                  ),
                ),
              ],
              if (printer.needsAppSettings) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: printer.openAppSettings,
                  icon: const Icon(Icons.settings),
                  label: const Text('Open app permission settings'),
                ),
              ],
              if (printer.needsLocationSettings) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: printer.openLocationSettings,
                  icon: const Icon(Icons.location_on_outlined),
                  label: const Text('Open Location settings'),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Available devices',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              if (printer.devices.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 22),
                  child: Text(
                    'No devices listed yet. Tap Scan nearby printers. A Bluetooth Classic printer must be powered on and in range.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ...printer.devices.map(
                (device) =>
                    _PrinterDeviceCard(device: device, printer: printer),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('print-test-receipt'),
                onPressed: printer.isConnected && !printer.isBusy
                    ? printer.printTestReceipt
                    : null,
                icon: const Icon(Icons.receipt_long),
                label: const Text('Print test receipt'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Pairing may show an Android system prompt. Use the PIN printed on the device or in its manual. BLE-only printers are not supported by this Bluetooth Classic screen.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PrinterDeviceCard extends StatelessWidget {
  const _PrinterDeviceCard({required this.device, required this.printer});

  final BtcDevice device;
  final PrinterService printer;

  @override
  Widget build(BuildContext context) {
    final connected =
        printer.isConnected &&
        printer.connectedDevice?.address == device.address;
    final paired = device.bondState == BtcBondState.bonded;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            ListTile(
              leading: Icon(
                connected ? Icons.print : Icons.bluetooth,
                color: connected ? Colors.green : null,
              ),
              title: Text(device.displayName),
              subtitle: Text(
                '${device.address}\n${device.type.name.toUpperCase()}'
                '${device.rssi == null ? '' : ' • ${device.rssi} dBm'}',
              ),
              isThreeLine: true,
            ),
            Padding(
              padding: const EdgeInsets.only(left: 12, right: 12, bottom: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (connected)
                    OutlinedButton.icon(
                      onPressed: printer.isBusy ? null : printer.disconnect,
                      icon: const Icon(Icons.link_off),
                      label: const Text('Disconnect'),
                    )
                  else if (paired)
                    FilledButton.icon(
                      onPressed: printer.isBusy
                          ? null
                          : () => printer.connect(device),
                      icon: const Icon(Icons.link),
                      label: const Text('Connect'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: printer.isBusy
                          ? null
                          : () => printer.pair(device),
                      icon: const Icon(Icons.bluetooth_connected),
                      label: const Text('Pair'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class KioskOrderScreen extends StatefulWidget {
  const KioskOrderScreen({super.key});

  @override
  State<KioskOrderScreen> createState() => _KioskOrderScreenState();
}

class _KioskOrderScreenState extends State<KioskOrderScreen> {
  final customerController = TextEditingController();
  String paymentType = 'PAY_TO_CASHIER';
  String orderType = 'TAKE_OUT';
  String selectedStoreId = '';
  String selectedPosId = '';

  @override
  void dispose() {
    customerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final registeredStores = state.ownerStores;
    if (!registeredStores.any((store) => store.id == selectedStoreId)) {
      selectedStoreId =
          registeredStores
              .where((store) => store.id == state.currentStore?.id)
              .firstOrNull
              ?.id ??
          registeredStores.firstOrNull?.id ??
          '';
    }
    final registeredPos = state.terminalsForStore(selectedStoreId);
    if (!registeredPos.any((pos) => pos.id == selectedPosId)) {
      selectedPosId =
          registeredPos
              .where((pos) => pos.name == state.currentPosId)
              .firstOrNull
              ?.id ??
          registeredPos.firstOrNull?.id ??
          '';
    }
    final products = state.products.where((product) {
      if (product.isWeightBased) return false;
      if (!product.isCatalogAvailableForStore(selectedStoreId)) return false;
      return product.isWeightBased
          ? product.stockWeightForStore(selectedStoreId) > 0
          : product.stockForStore(selectedStoreId) > 0;
    }).toList();
    final methods = <String>[
      if (state.paymentGateway.payToCashierEnabled) 'PAY_TO_CASHIER',
      if (state.paymentGateway.codEnabled) 'COD',
    ];
    if (!methods.contains(paymentType) && methods.isNotEmpty) {
      paymentType = methods.first;
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ecommerce Kiosk'),
        actions: [
          Badge(
            label: Text('${state.parkedCarts.length}'),
            isLabelVisible: state.parkedCarts.isNotEmpty,
            child: const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Icon(Icons.receipt_long),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final selectors = _buildStoreAndPosSelectors(
              registeredStores,
              registeredPos,
              constraints.maxWidth,
              state,
            );
            final catalog = _buildProductCatalog(products, state);
            final order = _buildOrderPanel(state, registeredPos, methods);
            if (constraints.maxWidth >= 760) {
              final orderWidth = (constraints.maxWidth * 0.36)
                  .clamp(320.0, 420.0)
                  .toDouble();
              return Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        selectors,
                        Expanded(child: catalog),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  SizedBox(width: orderWidth, child: order),
                ],
              );
            }
            final orderHeight = (constraints.maxHeight * 0.44)
                .clamp(245.0, 390.0)
                .toDouble();
            return Column(
              children: [
                selectors,
                Expanded(child: catalog),
                SizedBox(height: orderHeight, child: order),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStoreAndPosSelectors(
    List<Store> stores,
    List<PosTerminal> terminals,
    double width,
    AppState state,
  ) {
    final storeField = DropdownButtonFormField<String>(
      initialValue: selectedStoreId.isEmpty ? null : selectedStoreId,
      decoration: const InputDecoration(labelText: 'Store location / branch'),
      items: stores
          .map(
            (store) => DropdownMenuItem(
              value: store.id,
              child: Text(store.name, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: (id) {
        if (id == null) return;
        state.clearCart();
        state.selectStore(id);
        setState(() {
          selectedStoreId = id;
          selectedPosId = state.terminalsForStore(id).firstOrNull?.id ?? '';
        });
      },
    );
    final posField = DropdownButtonFormField<String>(
      initialValue: selectedPosId.isEmpty ? null : selectedPosId,
      decoration: const InputDecoration(labelText: 'Registered POS terminal'),
      items: terminals
          .map(
            (pos) => DropdownMenuItem(
              value: pos.id,
              child: Text(pos.name, overflow: TextOverflow.ellipsis),
            ),
          )
          .toList(),
      onChanged: terminals.isEmpty
          ? null
          : (id) {
              if (id == null) return;
              state.clearCart();
              final pos = terminals.firstWhere((terminal) => terminal.id == id);
              state.selectPos(pos.name);
              setState(() => selectedPosId = id);
            },
    );
    final fields = width < 470
        ? Column(children: [storeField, posField])
        : Row(
            children: [
              Expanded(child: storeField),
              const SizedBox(width: 12),
              Expanded(child: posField),
            ],
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: fields,
    );
  }

  Widget _buildProductCatalog(List<Product> products, AppState state) {
    if (products.isEmpty) {
      return const Center(
        child: Text('No available products for this branch.'),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        childAspectRatio: 0.78,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: products.length,
      itemBuilder: (context, index) {
        final product = products[index];
        return Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => state.addToCart(product),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 5,
                    child: SizedBox.expand(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _buildProductImage(
                          product.imageUrl,
                          fit: BoxFit.cover,
                          fallback: const Icon(Icons.inventory_2_outlined),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    product.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '₱${product.price.toStringAsFixed(2)} / ${product.saleUnitLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const Icon(Icons.add_circle_outline, size: 20),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildOrderPanel(
    AppState state,
    List<PosTerminal> registeredPos,
    List<String> methods,
  ) {
    final canPlaceOrder =
        state.cart.isNotEmpty &&
        methods.isNotEmpty &&
        selectedStoreId.isNotEmpty &&
        selectedPosId.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Current order',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                '₱${state.cartGrandTotal.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                if (state.cart.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Tap a product to add it.'),
                  )
                else
                  ...state.cart.map(
                    (item) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${item.product.name} (${item.sellingUnit})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${item.quantity} × ₱${item.sellingPrice.toStringAsFixed(2)} / ${item.sellingUnit}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove one',
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: () => state.removeFromCart(item.product),
                      ),
                    ),
                  ),
                TextField(
                  controller: customerController,
                  decoration: const InputDecoration(
                    labelText: 'Customer name (optional)',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Kiosk orders are sent to the POS counter. Maya/digital kiosk checkout is not enabled; the customer must pay at the counter.',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Dine in'),
                      selected: orderType == 'DINE_IN',
                      onSelected: (_) => setState(() => orderType = 'DINE_IN'),
                    ),
                    ChoiceChip(
                      label: const Text('Take out'),
                      selected: orderType == 'TAKE_OUT',
                      onSelected: (_) => setState(() => orderType = 'TAKE_OUT'),
                    ),
                  ],
                ),
                DropdownButtonFormField<String>(
                  initialValue: methods.contains(paymentType)
                      ? paymentType
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Payment method',
                    isDense: true,
                  ),
                  items: methods
                      .map(
                        (method) => DropdownMenuItem(
                          value: method,
                          child: Text(
                            method == 'PAY_TO_CASHIER'
                                ? 'Pay to cashier'
                                : 'COD',
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: methods.isEmpty
                      ? null
                      : (value) =>
                            setState(() => paymentType = value ?? paymentType),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              icon: const Icon(Icons.receipt_long),
              label: const Text(
                'Place order and park ticket',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: !canPlaceOrder
                  ? null
                  : () {
                      final pos = registeredPos
                          .where((terminal) => terminal.id == selectedPosId)
                          .firstOrNull;
                      final ok =
                          pos != null &&
                          state.createKioskOrder(
                            customerName: customerController.text,
                            paymentType: paymentType,
                            orderType: orderType,
                            storeId: selectedStoreId,
                            posId: pos.id,
                          );
                      if (ok) {
                        customerController.clear();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Order sent to the selected POS counter. Payment must be completed there.',
                            ),
                          ),
                        );
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Order could not be placed. Check branch, terminal, and cart.',
                            ),
                          ),
                        );
                      }
                    },
            ),
          ),
        ],
      ),
    );
  }
}

class Esp32ScaleScreen extends StatefulWidget {
  const Esp32ScaleScreen({super.key});

  @override
  State<Esp32ScaleScreen> createState() => _Esp32ScaleScreenState();
}

class _Esp32ScaleScreenState extends State<Esp32ScaleScreen> {
  Product? selectedProduct;
  String? targetParkedCartId;
  Timer? pollTimer;
  final calibrationController = TextEditingController(text: '1000');

  @override
  void dispose() {
    pollTimer?.cancel();
    calibrationController.dispose();
    super.dispose();
  }

  void _startPolling(AppState state) {
    pollTimer?.cancel();
    pollTimer = Timer.periodic(
      const Duration(milliseconds: 700),
      (_) => state.readScale(),
    );
    state.readScale();
  }

  Future<void> _calibrate(AppState state) async {
    final grams = double.tryParse(calibrationController.text.trim());
    if (grams == null || grams <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter a positive calibration weight in grams.'),
        ),
      );
      return;
    }
    try {
      await state.calibrateScale(grams);
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Calibration failed: $error')));
    }
  }

  Future<void> _addWeightToCart(AppState state) async {
    final product = selectedProduct;
    final reading = state.latestScaleReading;
    if (product == null || reading == null || !reading.stable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Select a weight-based product and wait for a stable reading.',
          ),
        ),
      );
      return;
    }
    if (!state.addWeightedToCart(
      product,
      reading.weightKg,
      parkedCartId: targetParkedCartId,
    )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Weight is outside the product limits, increment, or available stock.',
          ),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${product.name} ${reading.weightKg.toStringAsFixed(3)} kg added to ${targetParkedCartId == null ? 'active POS cart' : 'parked ticket ${state.parkedCarts.where((x) => x.id == targetParkedCartId).firstOrNull?.customerName ?? ''}'}.',
        ),
      ),
    );
  }

  Future<void> _printWeightLabel(AppState state) async {
    final product = selectedProduct;
    final reading = state.latestScaleReading;
    if (product == null || reading == null || !reading.stable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Select a product and wait for a stable reading before printing.',
          ),
        ),
      );
      return;
    }
    if (!state.printer.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connect a compatible label printer first.'),
        ),
      );
      return;
    }
    final code = product.barcode.isEmpty ? product.sku : product.barcode;
    final ok = await state.printer.printProductLabels(
      items: [
        LabelPrintItem(
          name: product.name,
          sku: product.sku,
          barcode: code,
          price: product.pricePerKg,
          weightKg: reading.weightKg,
          qrData:
              'product=${product.id};weightKg=${reading.weightKg.toStringAsFixed(3)};pricePerKg=${product.pricePerKg.toStringAsFixed(2)}',
          quantity: 1,
          storeName: state.currentStore?.name ?? 'Retail POS',
          storeAddress: state.currentStore?.address ?? '',
        ),
      ],
      settings: state.labelPrintSettings,
    );
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Weighted label printed.'
                : (state.printer.message ?? 'Label printing failed.'),
          ),
        ),
      );
  }

  Widget _weightLabelPreview(
    AppState state,
    ScaleReading? reading,
    Product product,
  ) {
    final weight = reading?.weightKg ?? 0;
    final code = product.barcode.trim().isEmpty ? product.sku : product.barcode;
    final settings = state.labelPrintSettings;
    return Card(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Weighed label live preview',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Container(
              width: 260,
              height: 155,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.black54),
              ),
              child: Stack(
                children: [
                  if (settings.printStoreName)
                    Positioned(
                      left: 0,
                      top: 0,
                      right: 65,
                      child: Text(
                        state.currentStore?.name ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  if (settings.printStoreAddress)
                    Positioned(
                      left: 0,
                      top: 11,
                      right: 65,
                      child: Text(
                        state.currentStore?.address ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 8),
                      ),
                    ),
                  if (settings.printName)
                    Positioned(
                      left: 0,
                      top: 25,
                      right: 65,
                      child: Text(
                        product.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    top: 45,
                    child: Text(
                      'Weight ${weight.toStringAsFixed(3)} kg',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    top: 61,
                    child: Text(
                      '₱${product.pricePerKg.toStringAsFixed(2)} / kg',
                      style: const TextStyle(fontSize: 10),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    top: 77,
                    child: Text(
                      'TOTAL ₱${(product.pricePerKg * weight).toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (settings.printBarcode && code.isNotEmpty)
                    Positioned(
                      left: 0,
                      bottom: 0,
                      child: SizedBox(
                        width: 150,
                        height: 48,
                        child: CustomPaint(
                          painter: LoyaltyBarcodePainter(code),
                        ),
                      ),
                    ),
                  if (settings.printBarcode && code.isNotEmpty)
                    Positioned(
                      left: 0,
                      bottom: 0,
                      child: Text(code, style: const TextStyle(fontSize: 7)),
                    ),
                  if (settings.printQr)
                    Positioned(
                      right: 0,
                      top: 20,
                      child: QrImageView(
                        data:
                            'product=${product.id};weightKg=${weight.toStringAsFixed(3)};pricePerKg=${product.pricePerKg.toStringAsFixed(2)}',
                        size: 58,
                      ),
                    ),
                ],
              ),
            ),
            Text(
              'The Add to POS button targets ${targetParkedCartId == null ? 'the active cart' : 'the selected parked ticket'}.',
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final reading = state.latestScaleReading;
    final weightedProducts = state.products
        .where((p) => p.isWeightBased && state.productHasPosStock(p))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('ESP32 20 kg Weighing Scale')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Scale connection',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: state.scaleConnectionMode,
                    decoration: const InputDecoration(
                      labelText: 'Connection mode',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'WIFI',
                        child: Text('Wi-Fi HTTP'),
                      ),
                      DropdownMenuItem(
                        value: 'BLUETOOTH',
                        child: Text('Bluetooth Classic SPP'),
                      ),
                    ],
                    onChanged: (value) => setState(
                      () => state.setScaleConnectionMode(value ?? 'WIFI'),
                    ),
                  ),
                  if (state.scaleConnectionMode == 'WIFI')
                    TextFormField(
                      initialValue: state.scaleBaseUrl,
                      decoration: const InputDecoration(
                        labelText: 'ESP32 Wi-Fi URL',
                        hintText: 'http://192.168.4.1',
                      ),
                      onChanged: state.setScaleBaseUrl,
                    ),
                  if (state.scaleConnectionMode == 'BLUETOOTH') ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: state.bluetoothScale.scanning
                              ? null
                              : () async {
                                  await state.bluetoothScale.discover();
                                  if (mounted) setState(() {});
                                },
                          icon: const Icon(Icons.bluetooth_searching),
                          label: Text(
                            state.bluetoothScale.scanning
                                ? 'Discovering…'
                                : 'Discover Bluetooth',
                          ),
                        ),
                        if (state.bluetoothScale.isConnected)
                          OutlinedButton.icon(
                            onPressed: () async {
                              await state.bluetoothScale.disconnect();
                              if (mounted) setState(() {});
                            },
                            icon: const Icon(Icons.link_off),
                            label: const Text('Disconnect'),
                          ),
                      ],
                    ),
                    ...state.bluetoothScale.devices.map(
                      (device) => ListTile(
                        dense: true,
                        leading: Icon(
                          state.bluetoothScale.connectedDevice?.address ==
                                  device.address
                              ? Icons.bluetooth_connected
                              : Icons.bluetooth,
                        ),
                        title: Text(
                          device.displayName.isEmpty
                              ? 'Unnamed scale'
                              : device.displayName,
                        ),
                        subtitle: Text(
                          '${device.address}${device.rssi == null ? '' : ' • ${device.rssi} dBm'}',
                        ),
                        trailing: FilledButton(
                          onPressed:
                              state.bluetoothScale.connectedDevice?.address ==
                                  device.address
                              ? null
                              : () async {
                                  await state.bluetoothScale.connect(device);
                                  if (mounted) setState(() {});
                                },
                          child: const Text('Connect'),
                        ),
                      ),
                    ),
                  ],
                  if (state.bluetoothScale.message != null &&
                      state.scaleConnectionMode == 'BLUETOOTH')
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        state.bluetoothScale.message!,
                        style: const TextStyle(color: Colors.black54),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed:
                              state.scaleBusy ||
                                  (state.scaleConnectionMode == 'BLUETOOTH' &&
                                      !state.bluetoothScale.isConnected)
                              ? null
                              : () => _startPolling(state),
                          icon: Icon(
                            state.scaleConnectionMode == 'WIFI'
                                ? Icons.wifi
                                : Icons.bluetooth,
                          ),
                          label: const Text('Connect / read'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => state.tareScale(),
                          icon: const Icon(Icons.exposure_zero),
                          label: const Text('Tare'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => state.zeroScale(),
                          icon: const Icon(Icons.restart_alt),
                          label: const Text('Zero'),
                        ),
                      ),
                    ],
                  ),
                  if (state.scaleMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        state.scaleMessage!,
                        style: const TextStyle(color: Colors.black54),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Registered POS / branch assignment',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Text(
                    'Select which registered POS terminals may use this scale.',
                  ),
                  ...state.terminals.map((terminal) {
                    final store = state.stores
                        .where((s) => s.id == terminal.storeId)
                        .firstOrNull;
                    return CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(terminal.name),
                      subtitle: Text(store?.name ?? terminal.storeId),
                      value: state.scaleAssignedTerminalIds.contains(
                        terminal.id,
                      ),
                      onChanged: (value) => setState(() {
                        if (value == true)
                          state.scaleAssignedTerminalIds.add(terminal.id);
                        else
                          state.scaleAssignedTerminalIds.remove(terminal.id);
                      }),
                    );
                  }),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(
                    reading == null
                        ? '—'
                        : '${reading.weightKg.toStringAsFixed(3)} kg',
                    style: const TextStyle(
                      fontSize: 42,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    reading == null
                        ? 'No reading'
                        : (reading.stable ? 'STABLE' : 'MOVING'),
                    style: TextStyle(
                      color: reading?.stable == true
                          ? Colors.green
                          : Colors.orange,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (reading != null)
                    Text(
                      'Device: ${reading.deviceId}  •  ${reading.batteryPercent == null ? 'Battery n/a' : '${reading.batteryPercent}% battery'}',
                    ),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Calibration',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  TextField(
                    controller: calibrationController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Known calibration weight (grams)',
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _calibrate(state),
                    icon: const Icon(Icons.tune),
                    label: const Text('Calibrate scale'),
                  ),
                  const Text(
                    'Remove all weight before zeroing. Calibration requires a known test weight and should be restricted to authorized staff.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Weighed product action',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  DropdownButtonFormField<Product>(
                    initialValue: selectedProduct,
                    decoration: const InputDecoration(
                      labelText: 'Weight-based product',
                    ),
                    items: weightedProducts
                        .map(
                          (p) => DropdownMenuItem(
                            value: p,
                            child: Text(
                              '${p.name} • ₱${p.pricePerKg.toStringAsFixed(2)}/kg',
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (p) => setState(() => selectedProduct = p),
                  ),
                  if (selectedProduct != null)
                    Text(
                      'Allowed: ${selectedProduct!.minWeightKg.toStringAsFixed(3)}–${selectedProduct!.maxWeightKg.toStringAsFixed(3)} kg • Stock: ${selectedProduct!.stockWeightForStore(state.currentStore?.id ?? '').toStringAsFixed(3)} kg',
                    ),
                  DropdownButtonFormField<String?>(
                    value: targetParkedCartId,
                    decoration: const InputDecoration(
                      labelText: 'Add weighed item to',
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Active POS cart'),
                      ),
                      ...state.parkedCarts.map(
                        (pc) => DropdownMenuItem<String?>(
                          value: pc.id,
                          child: Text('Parked: ${pc.customerName}'),
                        ),
                      ),
                    ],
                    onChanged: (value) =>
                        setState(() => targetParkedCartId = value),
                  ),
                  if (selectedProduct != null)
                    _weightLabelPreview(state, reading, selectedProduct!),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => _addWeightToCart(state),
                          icon: const Icon(Icons.add_shopping_cart),
                          label: const Text('Add to POS'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _printWeightLabel(state),
                          icon: const Icon(Icons.print),
                          label: const Text('Print label'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class BarcodeQrLabelsScreen extends StatefulWidget {
  const BarcodeQrLabelsScreen({super.key});

  @override
  State<BarcodeQrLabelsScreen> createState() => _BarcodeQrLabelsScreenState();
}

class _BarcodeQrLabelsScreenState extends State<BarcodeQrLabelsScreen> {
  final searchController = TextEditingController();
  final selected = <String>{};
  final quantities = <String, int>{};
  String query = '';

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  List<Product> _visibleProducts(AppState state) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return state.products;
    return state.products.where((product) {
      return product.name.toLowerCase().contains(q) ||
          product.sku.toLowerCase().contains(q) ||
          product.barcode.toLowerCase().contains(q);
    }).toList();
  }

  int _quantity(Product product) => quantities[product.id] ?? 1;

  void _toggle(Product product, bool value) {
    setState(() {
      if (value) {
        selected.add(product.id);
        quantities.putIfAbsent(product.id, () => 1);
      } else {
        selected.remove(product.id);
      }
    });
  }

  void _generateMissingCodes(AppState state) {
    var changed = 0;
    for (final product in state.products.where(
      (p) => selected.contains(p.id),
    )) {
      if (product.sku.trim().isEmpty) {
        product.sku =
            'SKU-${product.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase()}';
        changed++;
      }
      if (product.barcode.trim().isEmpty) {
        product.barcode =
            'AUTO-${product.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase()}';
        changed++;
      }
    }
    if (changed > 0) state.refreshCatalog();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          changed == 0
              ? 'All selected products already have SKU and barcode values.'
              : 'Generated $changed missing product code value(s).',
        ),
      ),
    );
  }

  List<LabelPrintItem> _items(AppState state) {
    return state.products.where((p) => selected.contains(p.id)).map((p) {
      final code = p.barcode.trim().isEmpty ? p.sku.trim() : p.barcode.trim();
      return LabelPrintItem(
        name: p.name,
        sku: p.sku,
        barcode: code,
        price: p.price,
        qrData:
            'product=${p.id};sku=${p.sku};barcode=$code;price=${p.price.toStringAsFixed(2)}',
        quantity: _quantity(p),
        storeName: state.currentStore?.name ?? '',
        storeAddress: state.currentStore?.address ?? '',
      );
    }).toList();
  }

  Future<void> _print(AppState state) async {
    final items = _items(state);
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select products before printing.')),
      );
      return;
    }
    if (!state.printer.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Connect a Bluetooth label printer first. Built-in receipt printers do not support TSPL/ZPL label commands.',
          ),
        ),
      );
      return;
    }
    final ok = await state.printer.printProductLabels(
      items: items,
      settings: state.labelPrintSettings,
    );
    if (mounted && !ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(state.printer.message ?? 'Label printing failed.'),
        ),
      );
    }
  }

  Future<void> _testPrint(AppState state) async {
    if (!state.printer.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connect a label printer before testing.'),
        ),
      );
      return;
    }
    final ok = await state.printer.printProductLabels(
      items: [
        LabelPrintItem(
          name: 'LABEL TEST',
          sku: 'TEST-001',
          barcode: 'TEST-001',
          price: 1,
          qrData: 'LABEL-TEST',
          quantity: 1,
          storeName: state.currentStore?.name ?? '',
          storeAddress: state.currentStore?.address ?? '',
        ),
      ],
      settings: state.labelPrintSettings,
    );
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Label test sent.'
                : (state.printer.message ?? 'Label test failed.'),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final products = _visibleProducts(state);
    final preview = state.products
        .where((p) => selected.contains(p.id))
        .firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Barcode & QR Labels'),
        actions: [
          IconButton(
            icon: const Icon(Icons.select_all),
            tooltip: 'Select all visible',
            onPressed: products.isEmpty
                ? null
                : () => setState(() {
                    for (final p in products) {
                      selected.add(p.id);
                      quantities.putIfAbsent(p.id, () => 1);
                    }
                  }),
          ),
          IconButton(
            icon: const Icon(Icons.clear_all),
            tooltip: 'Clear selection',
            onPressed: selected.isEmpty ? null : () => setState(selected.clear),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 1050;
          final list = _productList(state, products);
          final settingsCard = _settingsCard(state);
          final previewCard = _previewCard(state, preview);
          return wide
              ? Row(
                  children: [
                    Expanded(flex: 5, child: list),
                    SizedBox(
                      width: 390,
                      child: ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          settingsCard,
                          const SizedBox(height: 12),
                          previewCard,
                        ],
                      ),
                    ),
                  ],
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    settingsCard,
                    const SizedBox(height: 12),
                    previewCard,
                    const SizedBox(height: 12),
                    SizedBox(height: 520, child: list),
                  ],
                );
        },
      ),
    );
  }

  Widget _productList(AppState state, List<Product> products) {
    return Card(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: searchController,
              onChanged: (value) => setState(() => query = value),
              decoration: const InputDecoration(
                labelText: 'Search product, SKU or barcode',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(
                  '${selected.length} selected',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: selected.isEmpty
                      ? null
                      : () => _generateMissingCodes(state),
                  icon: const Icon(Icons.auto_fix_high),
                  label: const Text('Generate missing codes'),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: products.isEmpty
                ? const Center(child: Text('No products match the search.'))
                : ListView.builder(
                    itemCount: products.length,
                    itemBuilder: (context, index) {
                      final product = products[index];
                      final code = product.barcode.trim().isEmpty
                          ? product.sku
                          : product.barcode;
                      return CheckboxListTile(
                        value: selected.contains(product.id),
                        onChanged: (value) => _toggle(product, value ?? false),
                        title: Text(product.name),
                        subtitle: Text(
                          'SKU: ${product.sku.isEmpty ? '—' : product.sku} | Barcode: ${code.isEmpty ? 'missing' : code} | ₱${product.price.toStringAsFixed(2)}',
                        ),
                        secondary: selected.contains(product.id)
                            ? SizedBox(
                                width: 110,
                                child: Row(
                                  children: [
                                    IconButton(
                                      icon: const Icon(
                                        Icons.remove_circle_outline,
                                      ),
                                      onPressed: _quantity(product) <= 1
                                          ? null
                                          : () => setState(
                                              () => quantities[product.id] =
                                                  _quantity(product) - 1,
                                            ),
                                    ),
                                    Text('${_quantity(product)}'),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.add_circle_outline,
                                      ),
                                      onPressed: () => setState(
                                        () => quantities[product.id] =
                                            _quantity(product) + 1,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _settingsCard(AppState state) {
    final settings = state.labelPrintSettings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Label template and printer protocol',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<LabelPrinterLanguage>(
              initialValue: settings.language,
              decoration: const InputDecoration(labelText: 'Printer language'),
              items: const [
                DropdownMenuItem(
                  value: LabelPrinterLanguage.tspl,
                  child: Text('TSPL — Xprinter / TSC / Gprinter'),
                ),
                DropdownMenuItem(
                  value: LabelPrinterLanguage.zpl,
                  child: Text('ZPL — Zebra printers'),
                ),
                DropdownMenuItem(
                  value: LabelPrinterLanguage.escPos,
                  child: Text('ESC/POS — compatible thermal printers'),
                ),
              ],
              onChanged: (value) => setState(
                () => settings.language = value ?? settings.language,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    initialValue: settings.widthMm.toString(),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Width mm'),
                    onChanged: (v) => settings.widthMm =
                        double.tryParse(v) ?? settings.widthMm,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    initialValue: settings.heightMm.toString(),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Height mm'),
                    onChanged: (v) => settings.heightMm =
                        double.tryParse(v) ?? settings.heightMm,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    initialValue: settings.gapMm.toString(),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Gap mm'),
                    onChanged: (v) =>
                        settings.gapMm = double.tryParse(v) ?? settings.gapMm,
                  ),
                ),
              ],
            ),
            DropdownButtonFormField<String>(
              initialValue: settings.barcodeType,
              decoration: const InputDecoration(labelText: 'Barcode type'),
              items: const [
                DropdownMenuItem(
                  value: 'CODE128',
                  child: Text('Code 128 (recommended)'),
                ),
                DropdownMenuItem(value: 'CODE39', child: Text('Code 39')),
                DropdownMenuItem(
                  value: 'EAN13',
                  child: Text('EAN-13 (printer validation)'),
                ),
                DropdownMenuItem(
                  value: 'UPCA',
                  child: Text('UPC-A (printer validation)'),
                ),
              ],
              onChanged: (value) => setState(
                () => settings.barcodeType = value ?? settings.barcodeType,
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    initialValue: settings.copies,
                    decoration: const InputDecoration(
                      labelText: 'Copies per selected quantity',
                    ),
                    items: [1, 2, 3, 4, 5, 10]
                        .map(
                          (v) => DropdownMenuItem(value: v, child: Text('$v')),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => settings.copies = v ?? 1),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButtonFormField<int>(
                    initialValue: settings.density,
                    decoration: const InputDecoration(labelText: 'Density'),
                    items: [4, 6, 8, 10, 12, 14]
                        .map(
                          (v) => DropdownMenuItem(value: v, child: Text('$v')),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => settings.density = v ?? 8),
                  ),
                ),
              ],
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Store name'),
              value: settings.printStoreName,
              onChanged: (v) => setState(() => settings.printStoreName = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Store address'),
              value: settings.printStoreAddress,
              onChanged: (v) => setState(() => settings.printStoreAddress = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Product name'),
              value: settings.printName,
              onChanged: (v) => setState(() => settings.printName = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('SKU'),
              value: settings.printSku,
              onChanged: (v) => setState(() => settings.printSku = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Price'),
              value: settings.printPrice,
              onChanged: (v) => setState(() => settings.printPrice = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Barcode'),
              value: settings.printBarcode,
              onChanged: (v) => setState(() => settings.printBarcode = v),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('QR code'),
              value: settings.printQr,
              onChanged: (v) => setState(() => settings.printQr = v),
            ),
            const Divider(),
            Text(
              state.printer.isConnected
                  ? 'Connected: ${state.printer.connectedDevice?.displayName ?? 'Bluetooth printer'}'
                  : 'No Bluetooth label printer connected',
              style: TextStyle(
                color: state.printer.isConnected ? Colors.green : Colors.orange,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _testPrint(state),
                    icon: const Icon(Icons.print_outlined),
                    label: const Text('Test label'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: selected.isEmpty ? null : () => _print(state),
                    icon: const Icon(Icons.print),
                    label: const Text('Print labels'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewCard(AppState state, Product? product) {
    final settings = state.labelPrintSettings;
    if (product == null)
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(20),
          child: Text('Select a product to preview its label.'),
        ),
      );
    final code = product.barcode.trim().isEmpty ? product.sku : product.barcode;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Live preview',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Center(
              child: Container(
                width: 250,
                height: 150,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.black54),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Stack(
                  children: [
                    if (settings.printStoreName &&
                        state.currentStore?.name.isNotEmpty == true)
                      Positioned(
                        left: 0,
                        top: 0,
                        right: 70,
                        child: Text(
                          state.currentStore!.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    if (settings.printStoreAddress &&
                        state.currentStore?.address.isNotEmpty == true)
                      Positioned(
                        left: 0,
                        top: 12,
                        right: 70,
                        child: Text(
                          state.currentStore!.address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 8),
                        ),
                      ),
                    if (settings.printName)
                      Positioned(
                        left: 0,
                        top: 24,
                        right: 70,
                        child: Text(
                          product.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    if (settings.printSku)
                      Positioned(
                        left: 0,
                        top: 48,
                        child: Text(
                          'SKU: ${product.sku.isEmpty ? '—' : product.sku}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    if (settings.printPrice)
                      Positioned(
                        left: 0,
                        top: 67,
                        child: Text(
                          'PHP ${product.price.toStringAsFixed(2)}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    if (settings.printBarcode && code.isNotEmpty)
                      Positioned(
                        left: 0,
                        bottom: 0,
                        child: SizedBox(
                          width: 160,
                          height: 55,
                          child: CustomPaint(
                            painter: LoyaltyBarcodePainter(code),
                          ),
                        ),
                      ),
                    if (settings.printQr)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: QrImageView(
                          data:
                              'product=${product.id};sku=${product.sku};barcode=$code',
                          size: 62,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Preview uses native ${settings.language.name.toUpperCase()} commands when sent to the connected printer.',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      ),
    );
  }
}

class StoreSettingsScreen extends StatefulWidget {
  const StoreSettingsScreen({super.key});
  @override
  State<StoreSettingsScreen> createState() => _StoreSettingsScreenState();
}

class _StoreSettingsScreenState extends State<StoreSettingsScreen> {
  List<String>? _pendingCustomerDisplaySlides;
  final pesoCtrl = TextEditingController(text: '1000');
  final valueCtrl = TextEditingController(text: '1');
  final mayaCtrl = TextEditingController();
  final mayaApiCtrl = TextEditingController();
  final mayaSecretCtrl = TextEditingController();
  final mayaSuccessCtrl = TextEditingController();
  final mayaFailureCtrl = TextEditingController();
  final mayaCancelCtrl = TextEditingController();
  final gcashCtrl = TextEditingController();
  final gcashApiCtrl = TextEditingController();
  final gcashSecretCtrl = TextEditingController();
  final templateNameCtrl = TextEditingController();
  final templateHeaderCtrl = TextEditingController();
  final templateFooterCtrl = TextEditingController();
  final templateLogoCtrl = TextEditingController();
  final routerAddressCtrl = TextEditingController();
  final routerUserCtrl = TextEditingController();
  final routerPasswordCtrl = TextEditingController();
  final routerPortCtrl = TextEditingController(text: '443');
  final routerProfileCtrl = TextEditingController(text: 'default');
  final routerDurationCtrl = TextEditingController(text: '1h');
  final routerPrefixCtrl = TextEditingController(text: 'POS');

  Future<void> _pickCustomerDisplayAd(AppState state) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg'],
      allowMultiple: true,
      withData: true,
    );
    if (result == null) return;
    final slides = List<String>.from(
      _pendingCustomerDisplaySlides ??
          (state.customerDisplayAdImagesData.isNotEmpty
              ? state.customerDisplayAdImagesData
              : state.customerDisplayAdImageData.isNotEmpty
              ? <String>[state.customerDisplayAdImageData]
              : <String>[]),
    );
    for (final file in result.files) {
      final bytes = file.bytes;
      if (bytes != null && bytes.isNotEmpty) slides.add(base64Encode(bytes));
    }
    if (slides.length > 12 ||
        utf8.encode(jsonEncode(slides)).length > 700 * 1024) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Keep up to 12 images and under 700 KB encoded total; resize/compress images before adding.',
            ),
          ),
        );
      }
      return;
    }
    setState(() => _pendingCustomerDisplaySlides = slides);
  }

  @override
  void dispose() {
    pesoCtrl.dispose();
    valueCtrl.dispose();
    mayaCtrl.dispose();
    mayaApiCtrl.dispose();
    mayaSecretCtrl.dispose();
    mayaSuccessCtrl.dispose();
    mayaFailureCtrl.dispose();
    mayaCancelCtrl.dispose();
    gcashCtrl.dispose();
    gcashApiCtrl.dispose();
    gcashSecretCtrl.dispose();
    templateNameCtrl.dispose();
    templateHeaderCtrl.dispose();
    templateFooterCtrl.dispose();
    templateLogoCtrl.dispose();
    routerAddressCtrl.dispose();
    routerUserCtrl.dispose();
    routerPasswordCtrl.dispose();
    routerPortCtrl.dispose();
    routerProfileCtrl.dispose();
    routerDurationCtrl.dispose();
    routerPrefixCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    _pendingCustomerDisplaySlides ??=
        state.customerDisplayAdImagesData.isNotEmpty
        ? List<String>.from(state.customerDisplayAdImagesData)
        : (state.customerDisplayAdImageData.isEmpty
              ? <String>[]
              : <String>[state.customerDisplayAdImageData]);
    if (templateNameCtrl.text.isEmpty) {
      templateNameCtrl.text = state.printerTemplate.name;
      templateHeaderCtrl.text = state.printerTemplate.header;
      templateFooterCtrl.text = state.printerTemplate.footer;
      templateLogoCtrl.text = state.printerTemplate.logoData;
    }
    if (routerAddressCtrl.text.isEmpty) {
      routerAddressCtrl.text = state.routerOsSettings.address;
      routerUserCtrl.text = state.routerOsSettings.username;
      routerPasswordCtrl.text = state.routerOsSettings.password;
      routerPortCtrl.text = state.routerOsSettings.port.toString();
      routerProfileCtrl.text = state.routerOsSettings.hotspotProfile;
      routerDurationCtrl.text = state.routerOsSettings.voucherDuration;
      routerPrefixCtrl.text = state.routerOsSettings.voucherPrefix;
    }
    if (mayaCtrl.text.isEmpty && gcashCtrl.text.isEmpty) {
      mayaCtrl.text = state.paymentGateway.mayaMerchantId;
      mayaApiCtrl.text = state.paymentGateway.mayaApiKey;
      mayaSecretCtrl.text = state.paymentGateway.mayaSecretKey;
      mayaSuccessCtrl.text = state.paymentGateway.mayaSuccessUrl;
      mayaFailureCtrl.text = state.paymentGateway.mayaFailureUrl;
      mayaCancelCtrl.text = state.paymentGateway.mayaCancelUrl;
      gcashCtrl.text = state.paymentGateway.gcashMerchantId;
      gcashApiCtrl.text = state.paymentGateway.gcashApiKey;
      gcashSecretCtrl.text = state.paymentGateway.gcashSecretKey;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Store Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: SwitchListTile(
              title: const Text('POS kiosk display'),
              subtitle: const Text(
                'Immersive full-screen mode for the POS owner',
              ),
              value: state.kioskMode,
              onChanged: state.setKioskMode,
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.desktop_windows),
                  title: Text('Customer secondary monitor'),
                  subtitle: Text(
                    'Configure one independent customer display for each cashier/POS register.',
                  ),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Enable Bluetooth customer-display sync'),
                  value: state.secondaryMonitorBluetoothEnabled,
                  onChanged: (value) => setState(
                    () => state.secondaryMonitorBluetoothEnabled = value,
                  ),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Enable USB / HDMI native display'),
                  value: state.secondaryMonitorUsbHdmiEnabled,
                  onChanged: (value) => setState(
                    () => state.secondaryMonitorUsbHdmiEnabled = value,
                  ),
                ),
                ListTile(
                  title: const Text('Orientation'),
                  trailing: DropdownButton<String>(
                    value: state.secondaryMonitorOrientation,
                    items: const [
                      DropdownMenuItem(
                        value: 'LANDSCAPE',
                        child: Text('Horizontal / landscape'),
                      ),
                    ],
                    onChanged: (value) => setState(
                      () => state.secondaryMonitorOrientation =
                          value ?? 'LANDSCAPE',
                    ),
                  ),
                ),
                ListTile(
                  title: const Text('Transaction panel size'),
                  subtitle: const Text(
                    '50% of the horizontal customer-display layout',
                  ),
                  trailing: Text(
                    '${(state.secondaryMonitorScale * 100).round()}%',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Customer display advertising slide',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Text(
                    'Upload up to 12 PNG/JPEG slides. Saved slides sync to this branch and the secondary display, rotating every five seconds. Keep encoded total below 700 KB.',
                  ),
                  const SizedBox(height: 8),
                  ..._pendingCustomerDisplaySlides!.asMap().entries.map(
                    (entry) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 120,
                            height: 72,
                            child: Image.memory(
                              base64Decode(entry.value),
                              fit: BoxFit.contain,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text('Slide ${entry.key + 1}')),
                          IconButton(
                            tooltip: 'Remove slide',
                            onPressed: () => setState(
                              () => _pendingCustomerDisplaySlides!.removeAt(
                                entry.key,
                              ),
                            ),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _pickCustomerDisplayAd(state),
                        icon: const Icon(Icons.upload_file),
                        label: const Text('Add images'),
                      ),
                      FilledButton.icon(
                        onPressed: () {
                          final saved = state.saveCustomerDisplayAds(
                            _pendingCustomerDisplaySlides!,
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                saved
                                    ? 'Advertising slides saved and synchronized.'
                                    : 'Could not save slides. Check permission and the 700 KB limit.',
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.save),
                        label: const Text('Save & sync'),
                      ),
                      TextButton(
                        onPressed: () => setState(
                          () => _pendingCustomerDisplaySlides = <String>[],
                        ),
                        child: const Text('Clear all'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _loyaltyCard(context, state),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.payments_outlined),
                  title: Text('POS payment methods'),
                  subtitle: Text(
                    'Choose the payment methods available at checkout.',
                  ),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Cash'),
                  value: state.cashPaymentEnabled,
                  onChanged: (v) => state.savePaymentMethod('cash', v),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Maya'),
                  value: state.mayaPaymentEnabled,
                  onChanged: (v) => state.savePaymentMethod('maya', v),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Gift cheque'),
                  value: state.giftChequePaymentEnabled,
                  onChanged: (v) => state.savePaymentMethod('giftCheque', v),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Customer credits'),
                  value: state.customerCreditsPaymentEnabled,
                  onChanged: (v) =>
                      state.savePaymentMethod('customerCredits', v),
                ),
              ],
            ),
          ),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.shopping_bag_outlined),
                  title: Text('Ecommerce kiosk payments'),
                  subtitle: Text(
                    'Choose which payment methods kiosk customers can use.',
                  ),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Pay to cashier'),
                  value: state.paymentGateway.payToCashierEnabled,
                  onChanged: (value) => setState(
                    () => state.paymentGateway.payToCashierEnabled = value,
                  ),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Cash on delivery (COD)'),
                  value: state.paymentGateway.codEnabled,
                  onChanged: (value) =>
                      setState(() => state.paymentGateway.codEnabled = value),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Digital payment gateway'),
                  value: state.paymentGateway.digitalPaymentsEnabled,
                  onChanged: (value) => setState(
                    () => state.paymentGateway.digitalPaymentsEnabled = value,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _gatewayCard(context, state),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Scanner and cash drawer',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: state.barcodeScannerType,
                    decoration: const InputDecoration(
                      labelText: 'Barcode / QR scanner',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'BUILT_IN_CAMERA',
                        child: Text('Built-in camera scanner'),
                      ),
                      DropdownMenuItem(
                        value: 'WIRED_USB',
                        child: Text('Wired USB / POS scanner'),
                      ),
                      DropdownMenuItem(
                        value: 'BLUETOOTH',
                        child: Text('Bluetooth scanner'),
                      ),
                      DropdownMenuItem(
                        value: 'SOONPOS_HANDHELD',
                        child: Text(
                          'Soonpos Handheld PDA built-in 58mm printer/scanner',
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => state.barcodeScannerType = value);
                      }
                    },
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: state.cashDrawerType,
                    decoration: const InputDecoration(labelText: 'Cash drawer'),
                    items: const [
                      DropdownMenuItem(
                        value: 'BLUETOOTH_ESC_POS',
                        child: Text('Bluetooth ESC/POS drawer'),
                      ),
                      DropdownMenuItem(
                        value: 'WIRED_ESC_POS',
                        child: Text('Wired ESC/POS drawer'),
                      ),
                      DropdownMenuItem(
                        value: 'NONE',
                        child: Text('No cash drawer'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() {
                          state.cashDrawerType = value;
                          state.cashDrawerEnabled = value != 'NONE';
                        });
                      }
                    },
                  ),
                  SwitchListTile.adaptive(
                    title: const Text('Open drawer after successful payment'),
                    value: state.cashDrawerEnabled,
                    onChanged: (value) =>
                        setState(() => state.cashDrawerEnabled = value),
                  ),
                  const Text(
                    'Wired USB scanner and drawer support depends on the Android device and USB/ESC-POS adapter. Bluetooth devices use the paired printer connection.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _posAccessCard(state),
          const SizedBox(height: 12),
          _printerTemplateCard(context, state),
          const SizedBox(height: 12),
          _routerOsCard(context, state),
          const SizedBox(height: 12),
          const Card(
            child: ListTile(
              leading: Icon(Icons.print),
              title: Text('Printer, loyalty customers, and categories'),
              subtitle: Text(
                'Use the dedicated navigation pages to manage and sync these modules.',
              ),
            ),
          ),
          const SizedBox(height: 12),
          _exportCard(context, state),
        ],
      ),
    );
  }

  Widget _posAccessCard(AppState state) {
    final store = state.currentStore;
    final terminals = store == null
        ? const <PosTerminal>[]
        : state.terminalsForStore(store.id);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'POS terminal lock access',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            Text(
              store == null ? 'No branch selected' : 'Branch: ${store.name}',
            ),
            ...terminals.map((terminal) {
              final cashier = state.employees
                  .where((employee) => employee.id == terminal.employeeId)
                  .firstOrNull;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.point_of_sale),
                title: Text(terminal.name),
                subtitle: Text(
                  cashier == null
                      ? 'Cashier: Unassigned'
                      : 'Cashier: ${cashier.fullName} • password/PIN: ${cashier.password.isEmpty ? 'Not set' : 'Configured'}',
                ),
              );
            }),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Lock current POS terminal'),
              subtitle: const Text(
                'Unlock with assigned password/PIN or NFC/RFID card.',
              ),
              value: state.posLocked,
              onChanged: (locked) {
                if (locked) state.lockPos();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _routerOsCard(BuildContext context, AppState state) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'MikroTik RouterOS HotSpot vouchers',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'Creates a one-use HotSpot user for every completed transaction and prints the credentials at the bottom of the receipt.',
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable voucher generation on every receipt'),
            value: state.routerOsSettings.enabled,
            onChanged: (value) =>
                setState(() => state.routerOsSettings.enabled = value),
          ),
          DropdownButtonFormField<String>(
            initialValue: state.routerOsSettings.versionMode,
            decoration: const InputDecoration(
              labelText: 'RouterOS connection mode',
            ),
            items: const [
              DropdownMenuItem(
                value: 'AUTO',
                child: Text('Auto: REST for v7 / API-SSL for v6'),
              ),
              DropdownMenuItem(
                value: 'REST',
                child: Text('RouterOS 7 HTTPS REST'),
              ),
              DropdownMenuItem(
                value: 'API_SSL',
                child: Text('RouterOS 6 API-SSL'),
              ),
            ],
            onChanged: (value) => setState(
              () => state.routerOsSettings.versionMode = value ?? 'AUTO',
            ),
          ),
          TextField(
            controller: routerAddressCtrl,
            decoration: const InputDecoration(
              labelText: 'Router IP or HTTPS URL',
            ),
          ),
          TextField(
            controller: routerPortCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Port: REST 443 / API-SSL 8729',
            ),
          ),
          TextField(
            controller: routerUserCtrl,
            decoration: const InputDecoration(
              labelText: 'Restricted RouterOS API username',
            ),
          ),
          TextField(
            controller: routerPasswordCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'RouterOS API password',
            ),
          ),
          TextField(
            controller: routerProfileCtrl,
            decoration: const InputDecoration(labelText: 'HotSpot profile'),
            textInputAction: TextInputAction.next,
          ),
          TextField(
            controller: routerDurationCtrl,
            decoration: const InputDecoration(
              labelText: 'Voucher duration',
              hintText: '1h, 30m, 1d',
            ),
          ),
          TextField(
            controller: routerPrefixCtrl,
            decoration: const InputDecoration(
              labelText: 'Voucher username prefix',
            ),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow self-signed RouterOS certificate'),
            value: state.routerOsSettings.allowSelfSignedCertificate,
            onChanged: (value) => setState(
              () => state.routerOsSettings.allowSelfSignedCertificate = value,
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              ElevatedButton(
                onPressed: () async {
                  state.routerOsSettings
                    ..address = routerAddressCtrl.text.trim()
                    ..port = int.tryParse(routerPortCtrl.text.trim()) ?? 443
                    ..username = routerUserCtrl.text.trim()
                    ..password = routerPasswordCtrl.text
                    ..hotspotProfile = routerProfileCtrl.text.trim().isEmpty
                        ? 'default'
                        : routerProfileCtrl.text.trim()
                    ..voucherDuration = routerDurationCtrl.text.trim().isEmpty
                        ? '1h'
                        : routerDurationCtrl.text.trim()
                    ..voucherPrefix = routerPrefixCtrl.text.trim().isEmpty
                        ? 'POS'
                        : routerPrefixCtrl.text.trim();
                  await state.testRouterOsConnection();
                },
                child: const Text('Test and create test voucher'),
              ),
              if (state.routerOsMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(state.routerOsMessage!),
                ),
            ],
          ),
          const Text(
            'RouterOS 7 requires HTTPS REST. RouterOS 6 uses secure API-SSL because RouterOS 6 does not provide the RouterOS 7 REST endpoint.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          const SizedBox(height: 12),
          ExpansionTile(
            leading: const Icon(Icons.web),
            title: const Text('Password-only HotSpot portal template'),
            subtitle: const Text(
              'Copy this HTML to the RouterOS HotSpot login.html template.',
            ),
            children: [
              SelectableText(
                r'''<!doctype html><html><body><form method="post" action="$(link-login-only)"><input type="hidden" name="dst" value="$(link-orig)"><input type="hidden" name="popup" value="true"><label>Voucher password</label><input name="password" type="password" autocomplete="off" required><button type="submit">Login</button></form><p><a href="$(link-logout)">Logout</a></p></body></html>''',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _loyaltyCard(BuildContext context, AppState state) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Loyalty rules',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'Default: every ₱1000 purchase earns 1 point; 1 point = ₱1.',
          ),
          TextField(
            controller: pesoCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Pesos per point'),
          ),
          TextField(
            controller: valueCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Peso value per point',
            ),
          ),
          ElevatedButton(
            onPressed: () {
              state.updateLoyaltyRules(
                pesoPerPoint: double.tryParse(pesoCtrl.text) ?? 1000,
                pointValue: double.tryParse(valueCtrl.text) ?? 1,
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Loyalty rules saved and synced to POS'),
                ),
              );
            },
            child: const Text('Save loyalty rules'),
          ),
        ],
      ),
    ),
  );

  Widget _gatewayCard(BuildContext context, AppState state) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Payment gateways',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          DropdownButtonFormField<String>(
            initialValue: state.paymentGateway.selectedGateway == 'GCASH'
                ? 'GCASH'
                : 'MAYA',
            items: const [
              DropdownMenuItem(value: 'MAYA', child: Text('Maya')),
              DropdownMenuItem(value: 'GCASH', child: Text('GCash')),
            ],
            onChanged: (v) {
              if (v != null) {
                setState(() => state.paymentGateway.selectedGateway = v);
              }
            },
          ),
          DropdownButtonFormField<String>(
            initialValue: state.paymentGateway.environment,
            decoration: const InputDecoration(labelText: 'Gateway environment'),
            items: const [
              DropdownMenuItem(
                value: 'SANDBOX',
                child: Text('Sandbox / test mode'),
              ),
              DropdownMenuItem(
                value: 'LIVE',
                child: Text('Live / production mode'),
              ),
            ],
            onChanged: (v) {
              if (v != null) {
                setState(() => state.paymentGateway.environment = v);
              }
            },
          ),
          TextField(
            controller: mayaCtrl,
            decoration: const InputDecoration(labelText: 'Maya merchant ID'),
          ),
          TextField(
            controller: mayaApiCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Maya Public API key (pk-...)',
            ),
          ),
          TextField(
            controller: mayaSecretCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Maya secret key'),
          ),
          const Text(
            'Maya Checkout uses the Public API key for Create Checkout and status lookup. Keep the Secret key server-side for protected operations.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          TextField(
            controller: mayaSuccessCtrl,
            decoration: const InputDecoration(
              labelText: 'Maya success redirect URL (optional)',
            ),
          ),
          TextField(
            controller: mayaFailureCtrl,
            decoration: const InputDecoration(
              labelText: 'Maya failure redirect URL (optional)',
            ),
          ),
          TextField(
            controller: mayaCancelCtrl,
            decoration: const InputDecoration(
              labelText: 'Maya cancel redirect URL (optional)',
            ),
          ),
          TextField(
            controller: gcashCtrl,
            decoration: const InputDecoration(labelText: 'GCash merchant ID'),
          ),
          TextField(
            controller: gcashApiCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'GCash API key'),
          ),
          TextField(
            controller: gcashSecretCtrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'GCash secret key'),
          ),
          ElevatedButton(
            onPressed: () {
              state.paymentGateway.mayaMerchantId = mayaCtrl.text.trim();
              state.paymentGateway.mayaApiKey = mayaApiCtrl.text.trim();
              state.paymentGateway.mayaSecretKey = mayaSecretCtrl.text.trim();
              state.paymentGateway.mayaSuccessUrl = mayaSuccessCtrl.text.trim();
              state.paymentGateway.mayaFailureUrl = mayaFailureCtrl.text.trim();
              state.paymentGateway.mayaCancelUrl = mayaCancelCtrl.text.trim();
              state.paymentGateway.gcashMerchantId = gcashCtrl.text.trim();
              state.paymentGateway.gcashApiKey = gcashApiCtrl.text.trim();
              state.paymentGateway.gcashSecretKey = gcashSecretCtrl.text.trim();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Gateway ${state.paymentGateway.selectedGateway} saved; POS will use it for new transactions.',
                  ),
                ),
              );
            },
            child: const Text('Save gateway integration'),
          ),
        ],
      ),
    ),
  );

  Widget _printerTemplateCard(BuildContext context, AppState state) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Printer receipt template',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'This template is saved in owner settings and synchronized to POS terminals.',
          ),
          TextField(
            controller: templateNameCtrl,
            decoration: const InputDecoration(labelText: 'Template name'),
          ),
          TextField(
            controller: templateHeaderCtrl,
            decoration: const InputDecoration(labelText: 'Receipt header'),
          ),
          TextField(
            controller: templateFooterCtrl,
            decoration: const InputDecoration(labelText: 'Receipt footer'),
          ),
          TextField(
            controller: templateLogoCtrl,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Receipt logo (base64/data URL, optional)',
              helperText: 'Use a small PNG/JPEG data URL so it can sync to POS terminals.',
            ),
          ),
          ElevatedButton(
            onPressed: () {
              state.savePrinterTemplate(
                name: templateNameCtrl.text.trim(),
                header: templateHeaderCtrl.text.trim(),
                footer: templateFooterCtrl.text.trim(),
                logoData: templateLogoCtrl.text.trim(),
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Printer template saved and synced to POS terminals',
                  ),
                ),
              );
            },
            child: const Text('Save printer template'),
          ),
        ],
      ),
    ),
  );

  Widget _exportCard(BuildContext context, AppState state) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Transaction exports',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text('Files are saved to the app documents folder.'),
          Wrap(
            spacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: () async {
                  final f = await state.exportTransactionsCsv();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('CSV saved: ${f.path}')),
                    );
                  }
                },
                icon: const Icon(Icons.table_chart),
                label: const Text('Download spreadsheet'),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  final f = await state.exportTransactionsPdf();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('PDF saved: ${f.path}')),
                    );
                  }
                },
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('Download PDF'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class AdminOwnerAccountsScreen extends StatelessWidget {
  const AdminOwnerAccountsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Owners, Users & Store Locations')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Store owners and user credentials',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...state.ownerAccounts.map((owner) {
            final branches = state.stores
                .where((s) => s.ownerId == owner.id)
                .length;
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.account_circle),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${owner.fullName} (@${owner.username})',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${owner.email} • ${owner.address}\nRole: ${owner.accessRole} • $branches branch(es) • Storage: ${owner.storageUsedMb.toStringAsFixed(2)} / ${owner.storageQuotaMb.toStringAsFixed(2)} MB • ${owner.active ? 'Active' : 'Disabled'}',
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        children: [
                          if (!owner.active)
                            IconButton(
                              tooltip: 'Activate store owner',
                              icon: const Icon(
                                Icons.verified,
                                color: Colors.green,
                              ),
                              onPressed: () => state.activateOwner(owner.id),
                            ),
                          IconButton(
                            icon: const Icon(Icons.edit),
                            onPressed: () =>
                                _showOwnerDialog(context, state, owner: owner),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red),
                            onPressed: () => state.deleteOwner(owner.id),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
          const Divider(height: 32),
          const Text(
            'Admin credentials',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...state.adminAccounts.map(
            (admin) => ListTile(
              leading: const Icon(Icons.admin_panel_settings),
              title: Text('${admin.fullName} (@${admin.username})'),
              subtitle: Text(
                '${admin.email} • Role: ${admin.roleName} • ${admin.active ? 'Active' : 'Disabled'}',
              ),
            ),
          ),
          const Divider(height: 32),
          const Text(
            'Registered store locations',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...state.stores.map(
            (store) => Card(
              child: ListTile(
                leading: const Icon(Icons.store),
                title: Text(store.name),
                subtitle: Text(
                  '${store.address}, ${store.country} • ${store.phone}\nOwner ID: ${store.ownerId} • Active POS: ${state.posCounts[store.id] ?? 1}',
                ),
                isThreeLine: true,
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showOwnerDialog(context, state),
        child: const Icon(Icons.person_add),
      ),
    );
  }

  static void _showOwnerDialog(
    BuildContext context,
    AppState state, {
    StoreOwnerAccount? owner,
  }) {
    final name = TextEditingController(text: owner?.fullName ?? ''),
        address = TextEditingController(text: owner?.address ?? ''),
        storeName = TextEditingController(
          text:
              state.stores
                  .where((s) => s.ownerId == owner?.id)
                  .firstOrNull
                  ?.name ??
              '',
        ),
        storePhone = TextEditingController(
          text:
              state.stores
                  .where((s) => s.ownerId == owner?.id)
                  .firstOrNull
                  ?.phone ??
              '',
        ),
        email = TextEditingController(text: owner?.email ?? ''),
        username = TextEditingController(text: owner?.username ?? ''),
        password = TextEditingController(text: owner?.password ?? ''),
        rfidCard = TextEditingController(text: owner?.rfidCardNumber ?? ''),
        storageMb = TextEditingController(
          text: (owner?.storageQuotaMb ?? 50).toStringAsFixed(2),
        );
    String accessRole = owner?.accessRole ?? 'Store Owner';
    final assignableRoles = [
      'Superadmin',
      'Admin',
      'Store Owner',
      'Supervisor',
      'Cashier',
    ];
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(
          owner == null ? 'Create store owner' : 'Update store owner',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Full name'),
              ),
              TextField(
                controller: address,
                decoration: const InputDecoration(labelText: 'Address'),
              ),
              TextField(
                controller: storeName,
                decoration: const InputDecoration(
                  labelText: 'Store/location name',
                ),
              ),
              TextField(
                controller: storePhone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Store phone'),
              ),
              TextField(
                controller: email,
                decoration: const InputDecoration(labelText: 'Email address'),
              ),
              TextField(
                controller: username,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              TextField(
                controller: password,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              TextField(
                controller: rfidCard,
                decoration: InputDecoration(
                  labelText: 'RFID/NFC card number (required)',
                  suffixIcon: IconButton(
                    tooltip: 'Read NFC card',
                    icon: const Icon(Icons.nfc),
                    onPressed: () async {
                      final card = await OwnerNfcReader.readCardNumber();
                      if (card != null && card.isNotEmpty) rfidCard.text = card;
                    },
                  ),
                ),
              ),
              DropdownButtonFormField<String>(
                initialValue: accessRole,
                decoration: const InputDecoration(labelText: 'Access role'),
                items: assignableRoles
                    .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                    .toList(),
                onChanged: (value) {
                  if (value != null) accessRole = value;
                },
              ),
              TextField(
                controller: storageMb,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Assigned storage quota (MB)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              if (name.text.trim().isEmpty ||
                  email.text.trim().isEmpty ||
                  username.text.trim().isEmpty ||
                  password.text.isEmpty ||
                  rfidCard.text.trim().isEmpty) {
                return;
              }
              final account = StoreOwnerAccount(
                id:
                    owner?.id ??
                    'owner-${DateTime.now().microsecondsSinceEpoch}',
                fullName: name.text.trim(),
                address: address.text.trim(),
                email: email.text.trim(),
                username: username.text.trim(),
                password: password.text,
                rfidCardNumber: rfidCard.text.trim().toUpperCase(),
                accessRole: accessRole,
                storageQuotaMb: double.tryParse(storageMb.text) ?? 0,
                storageUsedMb: owner?.storageUsedMb ?? 0,
              );
              final saved = state.saveOwnerAndStore(
                account: account,
                storeName: storeName.text.trim(),
                storePhone: storePhone.text.trim(),
              );
              if (!saved) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Save failed. Check the store name and duplicate owner credentials.',
                    ),
                  ),
                );
                return;
              }
              Navigator.pop(context);
            },
            child: const Text('Save owner'),
          ),
        ],
      ),
    );
  }
}

class AdminPosUpgradeScreen extends StatefulWidget {
  const AdminPosUpgradeScreen({super.key});
  @override
  State<AdminPosUpgradeScreen> createState() => _AdminPosUpgradeScreenState();
}

class _AdminPosUpgradeScreenState extends State<AdminPosUpgradeScreen> {
  final price = TextEditingController();
  final storagePrice = TextEditingController();
  final storePrice = TextEditingController();
  @override
  void dispose() {
    price.dispose();
    storagePrice.dispose();
    storePrice.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (price.text.isEmpty) price.text = state.posAddonPrice.toStringAsFixed(2);
    if (storagePrice.text.isEmpty) {
      storagePrice.text = state.storageSettings.subscriptionPricePerMb
          .toStringAsFixed(2);
    }
    if (storePrice.text.isEmpty) {
      storePrice.text = state.storeAddonPrice.toStringAsFixed(2);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Upgrade POS Pricing')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Dynamic add-on POS price',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  TextField(
                    controller: price,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Price per additional POS (₱)',
                    ),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      final value = double.tryParse(price.text);
                      if (value != null && value >= 0) {
                        state.setPosAddonPrice(value);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'POS upgrade price updated for store owners',
                            ),
                          ),
                        );
                      }
                    },
                    child: const Text('Save price'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Additional store upgrade pricing',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Text(
                    'The base branch price is combined with additional POS add-on pricing.',
                  ),
                  TextField(
                    controller: storePrice,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Price per additional store (₱)',
                    ),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      final value = double.tryParse(storePrice.text);
                      if (value != null && value >= 0) {
                        state.setStoreAddonPrice(value);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Store upgrade price saved'),
                          ),
                        );
                      }
                    },
                    child: const Text('Save store price'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Storage subscription pricing',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Text(
                    'Owners pay this dynamic price for each additional megabyte of transaction storage.',
                  ),
                  TextField(
                    controller: storagePrice,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Price per additional MB (₱)',
                    ),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      final value = double.tryParse(storagePrice.text);
                      if (value != null && value >= 0) {
                        state.saveStorageSettings(
                          provider: state.storageSettings.provider,
                          enabled: state.storageSettings.enabled,
                          endpoint: state.storageSettings.endpoint,
                          bucket: state.storageSettings.bucket,
                          accessKey: state.storageSettings.accessKey,
                          secretKey: state.storageSettings.secretKey,
                          subscriptionPricePerMb: value,
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Storage subscription price saved'),
                          ),
                        );
                      }
                    },
                    child: const Text('Save storage price'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Current POS capacity by branch',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          ...state.stores.map(
            (store) => ListTile(
              leading: const Icon(Icons.point_of_sale),
              title: Text(store.name),
              subtitle: Text(
                '${state.posCounts[store.id] ?? 1} POS active • ${store.ownerId}',
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Payment approval is handled in Admin Payments. Approving a POS upgrade immediately activates the requested POS count for the owner branch.',
            style: TextStyle(color: Colors.black54),
          ),
        ],
      ),
    );
  }
}

class AdminSettingsScreen extends StatefulWidget {
  const AdminSettingsScreen({super.key});
  @override
  State<AdminSettingsScreen> createState() => _AdminSettingsScreenState();
}

class _AdminSettingsScreenState extends State<AdminSettingsScreen> {
  final appName = TextEditingController(),
      address = TextEditingController(),
      email = TextEditingController(),
      smtpHost = TextEditingController(),
      smtpPort = TextEditingController(text: '587'),
      smtpUsername = TextEditingController(),
      smtpPassword = TextEditingController();
  bool notifyNewRegistrations = true;
  bool notificationRequired = false;
  bool smtpEnabled = false;
  bool firebaseEnabled = false;
  bool inventoryEnabled = true;
  bool warehousesEnabled = true;
  bool accountingJournalEnabled = true;
  bool loyaltyCustomersEnabled = true;
  bool loyaltyCustomerFeatureEnabled = true;
  bool seniorPwdFeatureEnabled = true;
  bool customerCreditsFeatureEnabled = true;
  bool ecommerceKioskEnabled = true;
  bool barcodeQrLabelsEnabled = true;
  bool weighingScaleEnabled = true;
  bool customerDisplayEnabled = true;
  bool purchasingEnabled = true;
  bool giftChequesEnabled = true;
  bool hrPayrollEnabled = true;
  Map<String, String> moduleAssignments = {};
  @override
  void dispose() {
    appName.dispose();
    address.dispose();
    email.dispose();
    smtpHost.dispose();
    smtpPort.dispose();
    smtpUsername.dispose();
    smtpPassword.dispose();
    super.dispose();
  }

  Widget _moduleAssignmentCard(
    AppState state, {
    required String keyName,
    required String title,
    required String subtitle,
    required bool enabled,
    required ValueChanged<bool?> onChanged,
  }) {
    final assignment = moduleAssignments[keyName] ?? 'ALL_STORES';
    final allStores = assignment == 'ALL_STORES' || assignment == 'ALL';
    final selectedStores = assignment
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
    return Card(
      child: Column(
        children: [
          SwitchListTile(
            title: Text(title),
            subtitle: Text(subtitle),
            value: enabled,
            onChanged: onChanged,
          ),
          CheckboxListTile(
            title: const Text('All stores'),
            value: allStores,
            onChanged: (checked) => setState(
              () => moduleAssignments[keyName] = checked == true
                  ? 'ALL_STORES'
                  : (state.stores.isEmpty
                        ? 'ALL_STORES'
                        : state.stores.first.id),
            ),
          ),
          if (!allStores)
            ...state.stores.map(
              (store) => CheckboxListTile(
                dense: true,
                contentPadding: const EdgeInsets.only(left: 32, right: 16),
                title: Text(store.name),
                value: selectedStores.contains(store.id),
                onChanged: (checked) {
                  final next = {...selectedStores};
                  if (checked == true)
                    next.add(store.id);
                  else
                    next.remove(store.id);
                  setState(
                    () => moduleAssignments[keyName] = next.isEmpty
                        ? 'ALL_STORES'
                        : next.join(','),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (appName.text.isEmpty) {
      appName.text = state.adminSettings.appName;
      address.text = state.adminSettings.address;
      email.text = state.adminSettings.emailAddress;
      smtpHost.text = state.adminSettings.smtpHost;
      smtpPort.text = state.adminSettings.smtpPort.toString();
      smtpUsername.text = state.adminSettings.smtpUsername;
      smtpPassword.text = state.adminSettings.smtpPassword;
      notifyNewRegistrations = state.adminSettings.notifyNewRegistrations;
      notificationRequired =
          state.adminSettings.registrationNotificationRequired;
      smtpEnabled = state.adminSettings.smtpEnabled;
      firebaseEnabled = state.adminSettings.firebaseEnabled;
      inventoryEnabled = state.adminSettings.inventoryEnabled;
      warehousesEnabled = state.adminSettings.warehousesEnabled;
      accountingJournalEnabled = state.adminSettings.accountingJournalEnabled;
      loyaltyCustomersEnabled = state.adminSettings.loyaltyCustomersEnabled;
      loyaltyCustomerFeatureEnabled =
          state.adminSettings.loyaltyCustomerFeatureEnabled;
      seniorPwdFeatureEnabled = state.adminSettings.seniorPwdFeatureEnabled;
      customerCreditsFeatureEnabled =
          state.adminSettings.customerCreditsFeatureEnabled;
      ecommerceKioskEnabled = state.adminSettings.ecommerceKioskEnabled;
      barcodeQrLabelsEnabled = state.adminSettings.barcodeQrLabelsEnabled;
      weighingScaleEnabled = state.adminSettings.weighingScaleEnabled;
      customerDisplayEnabled = state.adminSettings.customerDisplayEnabled;
      purchasingEnabled = state.adminSettings.purchasingEnabled;
      giftChequesEnabled = state.adminSettings.giftChequesEnabled;
      hrPayrollEnabled = state.adminSettings.hrPayrollEnabled;
      moduleAssignments = Map<String, String>.from(
        state.adminSettings.moduleAssignments,
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Admin App Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: appName,
            decoration: const InputDecoration(labelText: 'App name'),
          ),
          TextField(
            controller: address,
            decoration: const InputDecoration(labelText: 'Business address'),
          ),
          TextField(
            controller: email,
            decoration: const InputDecoration(labelText: 'Admin email address'),
          ),
          DropdownButtonFormField<String>(
            initialValue: state.adminSettings.currency,
            items: const [
              DropdownMenuItem(value: 'PHP', child: Text('PHP ₱')),
              DropdownMenuItem(value: 'USD', child: Text('USD \$')),
              DropdownMenuItem(value: 'SGD', child: Text('SGD \$')),
            ],
            onChanged: (v) {
              if (v != null) setState(() => state.adminSettings.currency = v);
            },
            decoration: const InputDecoration(labelText: 'Currency'),
          ),
          DropdownButtonFormField<String>(
            initialValue: state.adminSettings.language,
            items: const [
              DropdownMenuItem(value: 'English', child: Text('English')),
              DropdownMenuItem(value: 'Filipino', child: Text('Filipino')),
              DropdownMenuItem(value: '中文', child: Text('中文')),
            ],
            onChanged: (v) {
              if (v != null) setState(() => state.adminSettings.language = v);
            },
            decoration: const InputDecoration(labelText: 'Language'),
          ),
          const SizedBox(height: 20),
          const Text(
            'SMTP registration notifications',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'Configure the admin mail server used for new store registration notifications. This local build records notifications in the admin app; connect your mail service before production use.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          TextField(
            controller: smtpHost,
            decoration: const InputDecoration(labelText: 'SMTP host'),
          ),
          TextField(
            controller: smtpPort,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'SMTP port'),
          ),
          TextField(
            controller: smtpUsername,
            decoration: const InputDecoration(labelText: 'SMTP username'),
          ),
          TextField(
            controller: smtpPassword,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'SMTP password'),
          ),
          CheckboxListTile(
            title: const Text('Enable SMTP registration notifications'),
            subtitle: const Text(
              'When enabled, registration notification dispatch is queued using the configured SMTP settings.',
            ),
            value: smtpEnabled,
            onChanged: (v) => setState(() => smtpEnabled = v ?? false),
          ),
          CheckboxListTile(
            title: const Text('Enable Firebase authentication & sync'),
            subtitle: const Text(
              'Unchecked by default. Admin and Superadmin use their registered local credentials. When checked, sign-in uses Firebase Auth only in a Firebase-configured build (FIREBASE_ENABLED=true); otherwise local sign-in remains active. Role and credential checks are still required.',
            ),
            value: firebaseEnabled,
            onChanged: (value) {
              final enabled = value ?? false;
              setState(() => firebaseEnabled = enabled);
              FirebaseService.setNotificationsEnabled(enabled);
            },
          ),
          const SizedBox(height: 20),
          const Text(
            'Owner app modules',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'These switches control which modules are displayed and usable after an Owner or Cashier signs in on a synchronized store account.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'inventory',
            title: 'Inventory',
            subtitle:
                'Stock transfers, adjustments, reconciliation, and reasons.',
            enabled: inventoryEnabled,
            onChanged: (v) => setState(() => inventoryEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'ecommerceKiosk',
            title: 'Ecommerce Kiosk',
            subtitle: 'Online kiosk ordering and parked kiosk tickets.',
            enabled: ecommerceKioskEnabled,
            onChanged: (v) =>
                setState(() => ecommerceKioskEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'barcodeQrLabels',
            title: 'Barcode and QR Labels',
            subtitle: 'Product label generation and label printing.',
            enabled: barcodeQrLabelsEnabled,
            onChanged: (v) =>
                setState(() => barcodeQrLabelsEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'weighingScale',
            title: 'ESP32 Weighing Scale',
            subtitle: '20 kg scale manager and weighted POS products.',
            enabled: weighingScaleEnabled,
            onChanged: (v) => setState(() => weighingScaleEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'customerDisplay',
            title: 'Customer Display',
            subtitle: 'Cashier POS customer-display synchronization.',
            enabled: customerDisplayEnabled,
            onChanged: (v) =>
                setState(() => customerDisplayEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'purchasing',
            title: 'Supplier Purchasing & Invoices',
            subtitle:
                'Purchase orders, receiving, supplier invoices, and payments.',
            enabled: purchasingEnabled,
            onChanged: (v) => setState(() => purchasingEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'giftCheques',
            title: 'Gift Cheques',
            subtitle:
                'Issue, activate, redeem, and report gift-cheque balances.',
            enabled: giftChequesEnabled,
            onChanged: (v) => setState(() => giftChequesEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'warehouses',
            title: 'Warehouses',
            subtitle: 'Warehouse stock and transfers.',
            enabled: warehousesEnabled,
            onChanged: (v) => setState(() => warehousesEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'accountingJournal',
            title: 'Accounting Journal',
            subtitle: 'Accounting journal module.',
            enabled: accountingJournalEnabled,
            onChanged: (v) =>
                setState(() => accountingJournalEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'hrPayroll',
            title: 'HR, Attendance & Payroll',
            subtitle: 'ZKTeco iClock attendance, employee biometric links, and Philippine payroll.',
            enabled: hrPayrollEnabled,
            onChanged: (v) => setState(() => hrPayrollEnabled = v ?? false),
          ),
          _moduleAssignmentCard(
            state,
            keyName: 'loyaltyCustomers',
            title: 'Loyalty Customers & Category',
            subtitle: 'Customer loyalty and category management.',
            enabled: loyaltyCustomersEnabled,
            onChanged: (v) =>
                setState(() => loyaltyCustomersEnabled = v ?? false),
          ),
          const Divider(),
          const Text(
            'Owner POS features',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          CheckboxListTile(
            title: const Text('Loyalty customer'),
            value: loyaltyCustomerFeatureEnabled,
            onChanged: (v) =>
                setState(() => loyaltyCustomerFeatureEnabled = v ?? false),
          ),
          CheckboxListTile(
            title: const Text('Senior citizen & PWD'),
            value: seniorPwdFeatureEnabled,
            onChanged: (v) =>
                setState(() => seniorPwdFeatureEnabled = v ?? false),
          ),
          CheckboxListTile(
            title: const Text('Customer credits'),
            value: customerCreditsFeatureEnabled,
            onChanged: (v) =>
                setState(() => customerCreditsFeatureEnabled = v ?? false),
          ),
          CheckboxListTile(
            title: const Text('Notify admin for every store registration'),
            value: notifyNewRegistrations,
            onChanged: (v) =>
                setState(() => notifyNewRegistrations = v ?? false),
          ),
          CheckboxListTile(
            title: const Text('Make registration notification required'),
            subtitle: const Text(
              'If unchecked, registration is not blocked when SMTP is not configured.',
            ),
            value: notificationRequired,
            onChanged: (v) => setState(() => notificationRequired = v ?? false),
          ),
          if (state.adminNotifications.isNotEmpty) ...[
            const Text(
              'Registration notifications',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            ...state.adminNotifications.map(
              (n) => ListTile(
                leading: const Icon(Icons.mark_email_unread),
                title: Text(n),
              ),
            ),
          ],
          if (state.realtimeNotifications.isNotEmpty) ...[
            const Text(
              'Realtime Firebase notifications',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            ...state.realtimeNotifications
                .take(20)
                .map(
                  (n) => ListTile(
                    leading: const Icon(Icons.notifications_active),
                    title: Text(n),
                  ),
                ),
          ],
          const SizedBox(height: 12),
          ElevatedButton(
            onPressed: () {
              state.saveAdminSettings(
                appName: appName.text.trim(),
                address: address.text.trim(),
                email: email.text.trim(),
                smtpHost: smtpHost.text.trim(),
                smtpPort: int.tryParse(smtpPort.text.trim()) ?? 587,
                smtpUsername: smtpUsername.text.trim(),
                smtpPassword: smtpPassword.text,
                notifyNewRegistrations: notifyNewRegistrations,
                registrationNotificationRequired: notificationRequired,
                smtpEnabled: smtpEnabled,
                firebaseEnabled: firebaseEnabled,
                inventoryEnabled: inventoryEnabled,
                warehousesEnabled: warehousesEnabled,
                accountingJournalEnabled: accountingJournalEnabled,
                loyaltyCustomersEnabled: loyaltyCustomersEnabled,
                loyaltyCustomerFeatureEnabled: loyaltyCustomerFeatureEnabled,
                seniorPwdFeatureEnabled: seniorPwdFeatureEnabled,
                customerCreditsFeatureEnabled: customerCreditsFeatureEnabled,
                hrPayrollEnabled: hrPayrollEnabled,
                ecommerceKioskEnabled: ecommerceKioskEnabled,
                barcodeQrLabelsEnabled: barcodeQrLabelsEnabled,
                weighingScaleEnabled: weighingScaleEnabled,
                customerDisplayEnabled: customerDisplayEnabled,
                purchasingEnabled: purchasingEnabled,
                giftChequesEnabled: giftChequesEnabled,
                moduleAssignments: moduleAssignments,
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Admin settings saved and synced'),
                ),
              );
            },
            child: const Text('Save admin settings'),
          ),
        ],
      ),
    );
  }
}

class OwnerPosManagerScreen extends StatefulWidget {
  const OwnerPosManagerScreen({super.key});
  @override
  State<OwnerPosManagerScreen> createState() => _OwnerPosManagerScreenState();
}

class _OwnerPosManagerScreenState extends State<OwnerPosManagerScreen> {
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final branches = state.ownerStores;
    final branch =
        state.currentStore != null &&
            branches.any((s) => s.id == state.currentStore!.id)
        ? state.currentStore!
        : (branches.isEmpty ? null : branches.first);
    if (branch == null) {
      return const Scaffold(
        body: Center(child: Text('No branch assigned to this owner.')),
      );
    }
    final terminals = state.terminalsForStore(branch.id);
    final pos =
        terminals.where((p) => p.name == state.currentPosId).firstOrNull ??
        terminals.firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('Branch POS & Cashier Assignment')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<Store>(
            initialValue: branch,
            decoration: const InputDecoration(labelText: 'Branch location'),
            items: branches
                .map((s) => DropdownMenuItem(value: s, child: Text(s.name)))
                .toList(),
            onChanged: (s) {
              if (s != null) setState(() => state.selectStore(s.id));
            },
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              title: Text(
                'Active POS: ${terminals.length} / ${state.posCounts[branch.id] ?? 1}',
              ),
              subtitle: Text(
                'Free POS included: 1 • Add-on price: ₱${state.posAddonPrice.toStringAsFixed(2)}',
              ),
            ),
          ),
          DropdownButtonFormField<String>(
            initialValue: pos?.name,
            decoration: const InputDecoration(labelText: 'POS terminal'),
            items: terminals
                .map(
                  (p) => DropdownMenuItem(value: p.name, child: Text(p.name)),
                )
                .toList(),
            onChanged: (v) {
              if (v != null) setState(() => state.selectPos(v));
            },
          ),
          if (pos != null)
            DropdownButtonFormField<String?>(
              initialValue: pos.employeeId,
              decoration: const InputDecoration(labelText: 'Assigned cashier'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Unassigned'),
                ),
                ...state.employees
                    .where((e) => e.assignedStoreId == branch.id)
                    .map(
                      (e) => DropdownMenuItem<String?>(
                        value: e.id,
                        child: Text(e.fullName),
                      ),
                    ),
              ],
              onChanged: (id) =>
                  state.assignEmployeeToPos(branch.id, pos.name, id),
            ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _requestUpgrade(context, state, branch),
            icon: const Icon(Icons.upgrade),
            label: const Text('Request additional POS'),
          ),
          const Text(
            'Additional POS terminals are enabled immediately and synchronized to this branch.',
            style: TextStyle(color: Colors.black54),
          ),
        ],
      ),
    );
  }

  void _requestUpgrade(BuildContext context, AppState state, Store branch) {
    final count = TextEditingController(
      text: '${(state.posCounts[branch.id] ?? 1) + 1}',
    );
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Upgrade POS count'),
        content: TextField(
          controller: count,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText:
                'Total POS to activate (₱${state.posAddonPrice.toStringAsFixed(2)} each add-on)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final n = int.tryParse(count.text) ?? 1;
              final existing = state.terminalsForStore(branch.id).length;
              for (var i = existing + 1; i <= n; i++) {
                state.addPosTerminal(
                  storeId: branch.id,
                  name: i == existing + 1 ? 'POS-$i' : 'POS-$i',
                );
              }
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('POS terminals enabled and synchronized.'),
                ),
              );
            },
            child: const Text('Submit upgrade'),
          ),
        ],
      ),
    );
  }
}

Future<RefundAuthorization?> requestRefundAuthorization(
  BuildContext context,
  AppState state,
) async {
  final pin = TextEditingController();
  String? error;
  try {
    return await showDialog<RefundAuthorization>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Refund approval required'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'A supervisor, manager, or store owner must approve this refund.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pin,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Supervisor / manager / owner PIN or password',
                  border: OutlineInputBorder(),
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final card = await OwnerNfcReader.readCardNumber();
                if (!context.mounted) return;
                final approval = card == null
                    ? null
                    : state.authorizeRefund(cardNumber: card);
                if (approval == null) {
                  setDialogState(
                    () => error = 'Card is not assigned to an authorized approver in this branch.',
                  );
                } else {
                  Navigator.of(dialogContext).pop(approval);
                }
              },
              icon: const Icon(Icons.nfc),
              label: const Text('Tap NFC/RFID card'),
            ),
            FilledButton(
              onPressed: () {
                final approval = state.authorizeRefund(pin: pin.text);
                if (approval == null) {
                  setDialogState(
                    () => error = 'Invalid approver PIN/password or insufficient refund role.',
                  );
                } else {
                  Navigator.of(dialogContext).pop(approval);
                }
              },
              child: const Text('Approve refund'),
            ),
          ],
        ),
      ),
    );
  } finally {
    pin.dispose();
  }
}

class RefundsScreen extends StatefulWidget {
  const RefundsScreen({super.key});
  @override
  State<RefundsScreen> createState() => _RefundsScreenState();
}

class _RefundsScreenState extends State<RefundsScreen> {
  final search = TextEditingController();
  final note = TextEditingController();
  SaleRecord? result;
  final Map<String, int> selectedRefundQuantities = {};
  @override
  void dispose() {
    search.dispose();
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Refund Transactions')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: search,
            decoration: const InputDecoration(
              labelText: 'Search receipt / transaction number',
              prefixIcon: Icon(Icons.search),
            ),
            onSubmitted: (_) =>
                setState(() => result = state.findSale(search.text)),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: note,
            decoration: const InputDecoration(
              labelText: 'Refund note (optional)',
            ),
          ),
          const SizedBox(height: 8),
          ElevatedButton(
            onPressed: () =>
                setState(() => result = state.findSale(search.text)),
            child: const Text('Fetch transaction'),
          ),
          if (result != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Receipt ${result!.id}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      '₱${result!.total.toStringAsFixed(2)} • ${result!.paymentType}',
                    ),
                    const SizedBox(height: 8),
                    ...result!.lines.map((line) {
                      final returned = state.refundRecords
                          .where((r) => r.receiptId == result!.id)
                          .expand((r) => r.lines)
                          .where((l) => l.productId == line.productId)
                          .fold<int>(0, (sum, l) => sum + l.quantity);
                      final available = (line.quantity - returned).clamp(
                        0,
                        line.quantity,
                      );
                      final key = line.productId;
                      final selected =
                          selectedRefundQuantities[key] == available &&
                          available > 0;
                      return CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: selected,
                        title: Text(line.productName),
                        subtitle: Text(
                          'Sold ${line.quantity} • Already refunded $returned • Available $available • ₱${line.total.toStringAsFixed(2)}',
                        ),
                        onChanged: available == 0
                            ? null
                            : (checked) => setState(() {
                                if (checked == true)
                                  selectedRefundQuantities[key] = available;
                                else
                                  selectedRefundQuantities.remove(key);
                              }),
                      );
                    }),
                    if (state.refundedReceiptIds.contains(result!.id))
                      const Chip(label: Text('FULLY REFUNDED')),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed:
                          state.refundedReceiptIds.contains(result!.id) ||
                              selectedRefundQuantities.isEmpty
                          ? null
                          : () async {
                              final authorization =
                                  await requestRefundAuthorization(
                                    context,
                                    state,
                                  );
                              if (!context.mounted || authorization == null)
                                return;
                              final ok = state.refundSale(
                                result!.id,
                                note: note.text,
                                selectedQuantities: Map<String, int>.from(
                                  selectedRefundQuantities,
                                ),
                                authorization: authorization,
                              );
                              if (ok) selectedRefundQuantities.clear();
                              setState(() {});
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'Selected items refunded; inventory and refund history updated.'
                                        : 'Refund unavailable, selection invalid, or items already refunded.',
                                  ),
                                ),
                              );
                            },
                      icon: const Icon(Icons.assignment_return),
                      label: const Text('Refund selected items'),
                    ),
                  ],
                ),
              ),
            ),
          if (result == null)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Text(
                'Enter a receipt number from transaction history to fetch a refundable sale.',
                style: TextStyle(color: Colors.black54),
              ),
            ),
        ],
      ),
    );
  }
}

class PosLockScreen extends StatefulWidget {
  const PosLockScreen({super.key});
  @override
  State<PosLockScreen> createState() => _PosLockScreenState();
}

class _PosLockScreenState extends State<PosLockScreen> {
  final credential = TextEditingController();
  String? error;
  @override
  void dispose() {
    credential.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: Center(
        child: Card(
          margin: const EdgeInsets.all(24),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock, size: 56, color: Colors.orange),
                  const SizedBox(height: 12),
                  const Text(
                    'POS terminal locked',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'This terminal was locked after 10 minutes of inactivity. Enter the registered employee password to continue.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: credential,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Employee password',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () {
                      if (state.unlockPos(credential.text)) {
                        setState(() => error = null);
                      } else {
                        setState(() => error = 'Invalid PIN for this branch.');
                      }
                    },
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Unlock POS'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final card = await OwnerNfcReader.readCardNumber();
                      if (!mounted) return;
                      if (card != null && state.unlockPosWithCard(card)) {
                        setState(() => error = null);
                      } else {
                        setState(
                          () => error = 'Card not assigned to an employee in this branch.',
                        );
                      }
                    },
                    icon: const Icon(Icons.nfc),
                    label: const Text('Tap employee NFC/RFID card'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PosTerminalsScreen extends StatelessWidget {
  const PosTerminalsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final branches = state.ownerStores;
    return Scaffold(
      appBar: AppBar(title: const Text('POS Terminals')),
      body: branches.isEmpty
          ? const Center(child: Text('Register a store location first.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: branches.map((store) {
                final terminalWidgets = state.terminalsForStore(store.id).map((
                  terminal,
                ) {
                  final cashier = state.employees
                      .where((e) => e.id == terminal.employeeId)
                      .firstOrNull
                      ?.fullName;
                  return ListTile(
                    leading: const Icon(Icons.point_of_sale),
                    title: Text(terminal.name),
                    subtitle: Text(
                      cashier == null
                          ? 'No cashier assigned'
                          : 'Cashier: $cashier',
                    ),
                  );
                }).toList();
                return Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListTile(
                        title: Text(store.name),
                        subtitle: Text(
                          '${store.address}, ${store.country} • ${store.phone}',
                        ),
                        leading: const Icon(Icons.store),
                      ),
                      ...terminalWidgets,
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: OutlinedButton.icon(
                          onPressed: () => _addTerminal(context, state, store),
                          icon: const Icon(Icons.add),
                          label: const Text('Add POS terminal'),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
      floatingActionButton: branches.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _addTerminal(context, state, branches.first),
              icon: const Icon(Icons.add_business),
              label: const Text('Add POS'),
            ),
    );
  }

  static void _addTerminal(
    BuildContext context,
    AppState state,
    Store initial,
  ) {
    final name = TextEditingController(
      text: 'POS-${state.terminalsForStore(initial.id).length + 1}',
    );
    final count = TextEditingController(
      text: '${(state.posCounts[initial.id] ?? 1) + 1}',
    );
    final reference = TextEditingController();
    final proofImage = TextEditingController();
    final paymentBank = TextEditingController();
    Store selected = initial;
    String paymentMethod = 'MANUAL';
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setDialogState) {
          final requestedCount = int.tryParse(count.text) ?? 0;
          final extra = (requestedCount - (state.posCounts[selected.id] ?? 1))
              .clamp(0, 999999);
          final total = extra * state.posAddonPrice;
          return AlertDialog(
            title: const Text('Register additional POS terminal'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(labelText: 'POS name'),
                  ),
                  DropdownButtonFormField<Store>(
                    initialValue: selected,
                    decoration: const InputDecoration(
                      labelText: 'Registered store location',
                    ),
                    items: state.ownerStores
                        .map(
                          (s) =>
                              DropdownMenuItem(value: s, child: Text(s.name)),
                        )
                        .toList(),
                    onChanged: (s) {
                      if (s != null) {
                        setDialogState(() {
                          selected = s;
                          count.text = '${(state.posCounts[s.id] ?? 1) + 1}';
                        });
                      }
                    },
                  ),
                  TextField(
                    controller: count,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Total POS terminals to activate',
                    ),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Additional POS: $extra × ₱${state.posAddonPrice.toStringAsFixed(2)} = ₱${total.toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: paymentMethod,
                    decoration: const InputDecoration(
                      labelText: 'Payment method',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'MAYA',
                        child: Text('Maya digital payment'),
                      ),
                      DropdownMenuItem(
                        value: 'GCASH',
                        child: Text('GCash digital payment'),
                      ),
                      DropdownMenuItem(
                        value: 'MANUAL',
                        child: Text('Manual payment'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => paymentMethod = v);
                    },
                  ),
                  TextField(
                    controller: reference,
                    decoration: const InputDecoration(
                      labelText: 'Payment reference number',
                    ),
                  ),
                  TextField(
                    controller: paymentBank,
                    decoration: const InputDecoration(
                      labelText: 'Bank / wallet name',
                    ),
                  ),
                  TextField(
                    controller: proofImage,
                    readOnly: true,
                    decoration: InputDecoration(
                      labelText: 'Payment proof image (PNG/JPG)',
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.upload_file),
                        onPressed: () async {
                          final picked = await ImagePicker().pickImage(
                            source: ImageSource.gallery,
                          );
                          if (picked != null) {
                            setDialogState(() => proofImage.text = picked.path);
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'New POS terminals are enabled immediately and synchronized to this branch.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: extra <= 0 || name.text.trim().isEmpty
                    ? null
                    : () {
                        final existing = state
                            .terminalsForStore(selected.id)
                            .length;
                        for (var i = existing + 1; i <= requestedCount; i++) {
                          state.addPosTerminal(
                            storeId: selected.id,
                            name: i == existing + 1 ? name.text : 'POS-$i',
                          );
                        }
                        Navigator.pop(context);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '$requestedCount POS terminal(s) are active and synchronized.',
                            ),
                          ),
                        );
                      },
                child: const Text('Enable POS terminals'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class ReceiptHistoryScreen extends StatefulWidget {
  const ReceiptHistoryScreen({super.key});
  @override
  State<ReceiptHistoryScreen> createState() => _ReceiptHistoryScreenState();
}

class _ReceiptHistoryScreenState extends State<ReceiptHistoryScreen> {
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final query = search.text.trim().toLowerCase();
    final records = state.sales
        .where(
          (sale) =>
              state.ownerStores.any((store) => store.id == sale.storeId) &&
              (query.isEmpty || sale.id.toLowerCase().contains(query)),
        )
        .where((s) => state.ownerStores.any((store) => store.id == s.storeId))
        .toList()
        .reversed
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Receipts')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: search,
                    decoration: const InputDecoration(
                      labelText: 'Search transaction receipt number',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => setState(() {}),
                  child: const Text('Retrieve'),
                ),
              ],
            ),
          ),
          Expanded(
            child: records.isEmpty
                ? Center(
                    child: Text(
                      query.isEmpty
                          ? 'Completed receipts will appear here.'
                          : 'No receipt found for "$query".',
                    ),
                  )
                : ListView.builder(
                    itemCount: records.length,
                    itemBuilder: (_, i) {
                      final receipt = records[i];
                      final store = state.stores
                          .where((store) => store.id == receipt.storeId)
                          .firstOrNull;
                      return Card(
                        child: ExpansionTile(
                          title: Text('Receipt ${receipt.id}'),
                          subtitle: Text(
                            '${receipt.createdAt.toLocal()} • ${store?.name ?? receipt.storeId} • ${receipt.posId} • ${receipt.cashierName} • ${receipt.paymentType} • ₱${receipt.total.toStringAsFixed(2)}',
                          ),
                          children: [
                            OverflowBar(
                              children: [
                                TextButton.icon(
                                  onPressed: () =>
                                      _showFullReceipt(context, state, receipt),
                                  icon: const Icon(Icons.receipt_long),
                                  label: const Text('View full receipt'),
                                ),
                                TextButton.icon(
                                  onPressed: () async {
                                    final ok = await state.printer
                                        .printSaleReceipt(
                                          state.receiptForSale(receipt),
                                        );
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            ok
                                                ? 'Receipt reprinted.'
                                                : 'Printer is not configured.',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                                  icon: const Icon(Icons.print),
                                  label: const Text('Reprint'),
                                ),
                              ],
                            ),
                            ...receipt.lines.map(
                              (line) => ListTile(
                                title: Text(line.productName),
                                subtitle: Text(
                                  '${line.quantity} × ₱${(line.total / line.quantity).toStringAsFixed(2)}',
                                ),
                                trailing: Text(
                                  '₱${line.total.toStringAsFixed(2)}',
                                ),
                              ),
                            ),
                            if (state.refundedReceiptIds.contains(receipt.id))
                              const ListTile(
                                leading: Icon(
                                  Icons.assignment_return,
                                  color: Colors.orange,
                                ),
                                title: Text('REFUNDED'),
                              )
                            else
                              ListTile(
                                leading: const Icon(Icons.assignment_return),
                                title: const Text('Refund this transaction'),
                                onTap: () async {
                                  final authorization =
                                      await requestRefundAuthorization(
                                        context,
                                        state,
                                      );
                                  if (!context.mounted || authorization == null)
                                    return;
                                  final ok = state.refundSale(
                                    receipt.id,
                                    note: 'Refund from receipt history',
                                    authorization: authorization,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        ok
                                            ? 'Refund processed and stock restored.'
                                            : 'Refund unavailable.',
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  static void _showFullReceipt(
    BuildContext context,
    AppState state,
    SaleRecord receipt,
  ) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Receipt ${receipt.id}'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Date: ${receipt.createdAt.toLocal()}'),
              Text(
                'Store: ${state.stores.where((s) => s.id == receipt.storeId).firstOrNull?.name ?? receipt.storeId}',
              ),
              Text('POS: ${receipt.posId}'),
              Text('Cashier: ${receipt.cashierName}'),
              Text('Payment: ${receipt.paymentType}'),
              if (receipt.customerCreditUsed > 0)
                Text(
                  'Customer credits: ₱${receipt.customerCreditUsed.toStringAsFixed(2)}',
                ),
              if (receipt.loyaltyRedeemedCash > 0)
                Text(
                  'Loyalty redeemed: ₱${receipt.loyaltyRedeemedCash.toStringAsFixed(2)}',
                ),
              const Divider(),
              ...receipt.lines.map(
                (line) => Text(
                  '${line.quantity} × ${line.productName} — ₱${line.total.toStringAsFixed(2)}',
                ),
              ),
              const Divider(),
              Text(
                'Total: ₱${receipt.total.toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

class SpecialDiscountsScreen extends StatelessWidget {
  const SpecialDiscountsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Senior Citizen & PWD Discounts')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: ListTile(
              leading: Icon(Icons.verified_user),
              title: Text('Registered special discounts'),
              subtitle: Text(
                'Attach an active Senior Citizen or PWD discount to a loyalty customer. The discount applies after product discounts and before payment.',
              ),
            ),
          ),
          ...state.specialDiscounts.map(
            (discount) => Card(
              child: ListTile(
                leading: Icon(
                  discount.type == 'PWD' ? Icons.accessible : Icons.elderly,
                ),
                title: Text(discount.fullName),
                subtitle: Text(
                  '${discount.type} • ${discount.percentage.toStringAsFixed(2)}% • ${discount.address.isEmpty ? 'No address' : discount.address}',
                ),
                trailing: Switch(
                  value: discount.active,
                  onChanged: (value) {
                    discount.active = value;
                    state.saveSpecialDiscount(discount);
                  },
                ),
                onTap: () => _showDialog(context, state, discount: discount),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showDialog(context, state),
        icon: const Icon(Icons.add),
        label: const Text('Add special discount'),
      ),
    );
  }

  static void _showDialog(
    BuildContext context,
    AppState state, {
    SpecialDiscount? discount,
  }) {
    final name = TextEditingController(text: discount?.fullName ?? '');
    final address = TextEditingController(text: discount?.address ?? '');
    final dob = TextEditingController(
      text: discount?.dateOfBirth?.toIso8601String().split('T').first ?? '',
    );
    final percentage = TextEditingController(
      text: discount?.percentage.toString() ?? '20',
    );
    String type = discount?.type ?? 'Senior Citizen';
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(
            discount == null
                ? 'Register Senior/PWD discount'
                : 'Edit special discount',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Complete name'),
                ),
                TextField(
                  controller: address,
                  decoration: const InputDecoration(labelText: 'Address'),
                ),
                TextField(
                  controller: dob,
                  decoration: const InputDecoration(
                    labelText: 'Date of birth (YYYY-MM-DD)',
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: type,
                  decoration: const InputDecoration(labelText: 'Discount type'),
                  items: const ['Senior Citizen', 'PWD']
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: (value) => setState(() => type = value ?? type),
                ),
                TextField(
                  controller: percentage,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Discount percentage',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final pct = double.tryParse(percentage.text.trim());
                final parsedDob = DateTime.tryParse(dob.text.trim());
                if (name.text.trim().isEmpty ||
                    pct == null ||
                    pct < 0 ||
                    pct > 100) {
                  return;
                }
                state.saveSpecialDiscount(
                  SpecialDiscount(
                    id:
                        discount?.id ??
                        'special-${DateTime.now().microsecondsSinceEpoch}',
                    fullName: name.text.trim(),
                    address: address.text.trim(),
                    dateOfBirth: parsedDob,
                    type: type,
                    percentage: pct,
                    active: discount?.active ?? true,
                  ),
                );
                Navigator.pop(context);
              },
              child: const Text('Save & sync'),
            ),
          ],
        ),
      ),
    );
  }
}

class StorageManagerScreen extends StatefulWidget {
  const StorageManagerScreen({super.key});
  @override
  State<StorageManagerScreen> createState() => _StorageManagerScreenState();
}

class _StorageManagerScreenState extends State<StorageManagerScreen> {
  final endpoint = TextEditingController();
  final bucket = TextEditingController();
  final accessKey = TextEditingController();
  final secretKey = TextEditingController();
  final purchaseMb = TextEditingController();
  final paymentReference = TextEditingController();
  final paymentProof = TextEditingController();
  final paymentBank = TextEditingController();
  String provider = 'LOCAL';
  bool enabled = true;
  String paymentMethod = 'MANUAL';

  @override
  void dispose() {
    endpoint.dispose();
    bucket.dispose();
    accessKey.dispose();
    secretKey.dispose();
    purchaseMb.dispose();
    paymentReference.dispose();
    paymentProof.dispose();
    paymentBank.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.isAdmin) return _buildOwnerStorage(context, state);
    if (endpoint.text.isEmpty && state.storageSettings.endpoint.isNotEmpty) {
      endpoint.text = state.storageSettings.endpoint;
      bucket.text = state.storageSettings.bucket;
      accessKey.text = state.storageSettings.accessKey;
      secretKey.text = state.storageSettings.secretKey;
      provider = state.storageSettings.provider;
      enabled = state.storageSettings.enabled;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Storage & Transaction Sync')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: Icon(enabled ? Icons.cloud_done : Icons.cloud_off),
              title: Text(
                enabled
                    ? 'Transaction storage enabled'
                    : 'Transaction storage disabled',
              ),
              subtitle: Text(
                '${state.storageSettings.localTransactionCount} transaction(s) saved locally${state.storageSettings.lastSync == null ? '' : '\nLast sync: ${state.storageSettings.lastSync}'}',
              ),
            ),
          ),
          SwitchListTile.adaptive(
            title: const Text('Save every transaction and refund'),
            value: enabled,
            onChanged: (value) => setState(() => enabled = value),
          ),
          DropdownButtonFormField<String>(
            initialValue: provider,
            decoration: const InputDecoration(
              labelText: 'Storage provider',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(
                value: 'LOCAL',
                child: Text('Local app storage (JSONL)'),
              ),
              DropdownMenuItem(
                value: 'AWS_S3',
                child: Text('AWS S3 / compatible endpoint'),
              ),
              DropdownMenuItem(
                value: 'REMOTE_API',
                child: Text('Remote storage API'),
              ),
            ],
            onChanged: (value) => setState(() => provider = value ?? provider),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: endpoint,
            decoration: const InputDecoration(
              labelText: 'Remote upload endpoint (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: bucket,
            decoration: const InputDecoration(
              labelText: 'Bucket / collection name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: accessKey,
            decoration: const InputDecoration(
              labelText: 'Access key (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: secretKey,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Secret key (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () {
              state.saveStorageSettings(
                provider: provider,
                enabled: enabled,
                endpoint: endpoint.text,
                bucket: bucket.text,
                accessKey: accessKey.text,
                secretKey: secretKey.text,
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Storage settings saved. New transactions will sync automatically.',
                  ),
                ),
              );
            },
            icon: const Icon(Icons.save),
            label: const Text('Save storage settings'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final file = await state.exportTransactionsCsv();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('CSV export saved: ${file.path}')),
                );
              }
            },
            icon: const Icon(Icons.table_chart),
            label: const Text('Export transactions CSV'),
          ),
        ],
      ),
    );
  }

  Widget _buildOwnerStorage(BuildContext context, AppState state) {
    final account = state.currentOwnerAccount;
    final requestedMb = double.tryParse(purchaseMb.text) ?? 0;
    final total = requestedMb * state.storageSettings.subscriptionPricePerMb;
    final remaining = state.storageRemainingMb;
    return Scaffold(
      appBar: AppBar(title: const Text('Storage Subscription')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.storage),
              title: Text(
                'Storage used: ${account?.storageUsedMb.toStringAsFixed(4) ?? '0.0000'} MB',
              ),
              subtitle: Text(
                'Quota: ${account?.storageQuotaMb.toStringAsFixed(2) ?? '0.00'} MB • Remaining: ${remaining.isInfinite ? 'Unlimited' : remaining.toStringAsFixed(4)} MB',
              ),
            ),
          ),
          if (remaining < 0.001)
            const Card(
              color: Color(0xFFFFF3CD),
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Storage is insufficient for new transaction records. Purchase additional MB storage below; existing sales can still be viewed in the app.',
                ),
              ),
            ),
          TextField(
            controller: purchaseMb,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Additional storage to purchase (MB)',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Text(
            'Price: ${requestedMb.toStringAsFixed(2)} MB × ₱${state.storageSettings.subscriptionPricePerMb.toStringAsFixed(2)} = ₱${total.toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          DropdownButtonFormField<String>(
            initialValue: paymentMethod,
            decoration: const InputDecoration(labelText: 'Payment method'),
            items: const [
              DropdownMenuItem(
                value: 'MAYA',
                child: Text('Maya digital payment'),
              ),
              DropdownMenuItem(
                value: 'GCASH',
                child: Text('GCash digital payment'),
              ),
              DropdownMenuItem(value: 'MANUAL', child: Text('Manual payment')),
            ],
            onChanged: (value) {
              if (value != null) setState(() => paymentMethod = value);
            },
          ),
          TextField(
            controller: paymentReference,
            decoration: const InputDecoration(
              labelText: 'Payment reference number',
            ),
          ),
          TextField(
            controller: paymentBank,
            decoration: const InputDecoration(labelText: 'Bank / wallet name'),
          ),
          TextField(
            controller: paymentProof,
            readOnly: true,
            decoration: InputDecoration(
              labelText: 'Payment proof image (PNG/JPG)',
              suffixIcon: IconButton(
                icon: const Icon(Icons.upload_file),
                onPressed: () async {
                  final picked = await ImagePicker().pickImage(
                    source: ImageSource.gallery,
                  );
                  if (picked != null) {
                    setState(() => paymentProof.text = picked.path);
                  }
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: requestedMb <= 0
                ? null
                : () {
                    state.createStorageSubscriptionRequest(
                      megabytes: requestedMb,
                      paymentMethod: paymentMethod,
                      paymentReference: paymentReference.text,
                      proofImagePath: paymentProof.text,
                      paymentBankName: paymentBank.text,
                    );
                    purchaseMb.clear();
                    paymentReference.clear();
                    paymentProof.clear();
                    paymentBank.clear();
                    setState(() {});
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Storage payment request for ₱${total.toStringAsFixed(2)} sent to Admin for approval.',
                        ),
                      ),
                    );
                  },
            icon: const Icon(Icons.payment),
            label: const Text('Request storage approval'),
          ),
          const SizedBox(height: 8),
          const Text(
            'After Admin approval, the MB quota is added automatically. If the quota becomes insufficient again, return here to submit another storage payment request.',
            style: TextStyle(color: Colors.black54),
          ),
        ],
      ),
    );
  }
}

class LoyaltyBarcodePainter extends CustomPainter {
  final String value;
  LoyaltyBarcodePainter(this.value);

  @override
  void paint(Canvas canvas, Size size) {
    if (value.trim().isEmpty || size.width <= 0 || size.height <= 0) return;
    final paint = Paint()..color = Colors.black;
    final operations = barcode.Barcode.code128().make(
      value,
      width: size.width,
      height: size.height,
      drawText: false,
    );
    for (final operation in operations) {
      if (operation is barcode.BarcodeBar && operation.black) {
        canvas.drawRect(
          Rect.fromLTWH(
            operation.left,
            operation.top,
            operation.width,
            operation.height,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant LoyaltyBarcodePainter oldDelegate) =>
      oldDelegate.value != value;
}

// -----------------------------------------------------------------------------
// GROUPED ITEMS, TAXES, AND STOCK TRANSFERS
// -----------------------------------------------------------------------------
class ItemsManagerScreen extends StatelessWidget {
  const ItemsManagerScreen({super.key});
  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 4,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Items'),
        bottom: const TabBar(
          tabs: [
            Tab(text: 'Products'),
            Tab(text: 'Categories'),
            Tab(text: 'Discounts'),
            Tab(text: 'Taxes'),
          ],
        ),
      ),
      body: const TabBarView(
        children: [
          ProductsManagerScreen(),
          CategoriesManagerScreen(),
          DiscountsManagerScreen(),
          TaxesManagerScreen(),
        ],
      ),
    ),
  );
}

class TaxesManagerScreen extends StatelessWidget {
  const TaxesManagerScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Dynamic tax rules',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Text(
            'Create a tax name, rate, type, and whether the rate is included in the displayed item price.',
          ),
          ...state.taxes.map(
            (tax) => Card(
              child: ListTile(
                title: Text(tax.name),
                subtitle: Text(
                  '${tax.rate.toStringAsFixed(2)}% • ${tax.type} • ${tax.includedInPrice ? 'Included in price' : 'Added at checkout'}',
                ),
                trailing: Wrap(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.edit),
                      onPressed: () => _dialog(context, state, tax: tax),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete),
                      onPressed: () => state.deleteTax(tax.id),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          ElevatedButton.icon(
            onPressed: () => _dialog(context, state),
            icon: const Icon(Icons.add),
            label: const Text('Add tax'),
          ),
        ],
      ),
    );
  }

  static void _dialog(BuildContext context, AppState state, {Tax? tax}) {
    final name = TextEditingController(text: tax?.name ?? '');
    final rate = TextEditingController(text: tax?.rate.toString() ?? '');
    String type = tax?.type ?? 'VAT';
    bool included = tax?.includedInPrice ?? false;
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(tax == null ? 'Add tax' : 'Edit tax'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Tax name'),
                ),
                TextField(
                  controller: rate,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Tax rate (%)'),
                ),
                DropdownButtonFormField<String>(
                  initialValue: type,
                  decoration: const InputDecoration(labelText: 'Tax type'),
                  items: const [
                    DropdownMenuItem(value: 'VAT', child: Text('VAT')),
                    DropdownMenuItem(
                      value: 'Sales Tax',
                      child: Text('Sales Tax'),
                    ),
                    DropdownMenuItem(
                      value: 'Service Charge',
                      child: Text('Service Charge'),
                    ),
                    DropdownMenuItem(value: 'Other', child: Text('Other')),
                  ],
                  onChanged: (v) => setState(() => type = v ?? type),
                ),
                SwitchListTile(
                  title: const Text('Include in item price'),
                  value: included,
                  onChanged: (v) => setState(() => included = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                final value = double.tryParse(rate.text.trim());
                if (name.text.trim().isEmpty || value == null || value < 0) {
                  return;
                }
                final item = Tax(
                  id: tax?.id ?? 'tax-${DateTime.now().microsecondsSinceEpoch}',
                  name: name.text.trim(),
                  rate: value,
                  type: type,
                  includedInPrice: included,
                );
                tax == null ? state.addTax(item) : state.updateTax(item);
                Navigator.pop(context);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}

class InventoryScreen extends StatelessWidget {
  const InventoryScreen({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 5,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Inventory'),
        bottom: const TabBar(
          isScrollable: true,
          tabs: [
            Tab(text: 'Transfers', icon: Icon(Icons.swap_horiz)),
            Tab(text: 'Adjustments', icon: Icon(Icons.tune)),
            Tab(text: 'Reconciliation', icon: Icon(Icons.fact_check)),
            Tab(text: 'Reasons', icon: Icon(Icons.rule)),
            Tab(
              text: 'Alerts & reports',
              icon: Icon(Icons.notifications_active),
            ),
          ],
        ),
      ),
      body: const TabBarView(
        children: [
          StockTransfersScreen(),
          StockAdjustmentsScreen(),
          StockReconciliationScreen(),
          StockAdjustmentReasonsScreen(),
          InventoryMovementReportsScreen(),
        ],
      ),
    ),
  );
}

class InventoryMovementReportsScreen extends StatelessWidget {
  const InventoryMovementReportsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final storeId = state.currentStore?.id ?? '';
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month);
    final monthlySales = state.sales.where(
      (sale) =>
          sale.storeId == storeId &&
          !sale.createdAt.isBefore(monthStart) &&
          sale.createdAt.isBefore(DateTime(now.year, now.month + 1)),
    );
    final unitsSold = <String, double>{};
    final revenue = <String, double>{};
    for (final sale in monthlySales) {
      for (final line in sale.lines) {
        final quantity = line.weightKg != null
            ? line.weightKg!
            : (line.quantity * line.unitsPerSale).toDouble();
        unitsSold[line.productId] = (unitsSold[line.productId] ?? 0) + quantity;
        revenue[line.productId] = (revenue[line.productId] ?? 0) + line.total;
      }
    }
    final products = state.products
        .where(
          (p) =>
              p.catalogStoreIds.isEmpty || p.catalogStoreIds.contains(storeId),
        )
        .toList();
    final low =
        products
            .where(
              (p) => p.isWeightBased
                  ? p.stockWeightForStore(storeId) <= 2.0
                  : p.stockForStore(storeId) <= 5,
            )
            .toList()
          ..sort(
            (a, b) => a.isWeightBased
                ? a
                      .stockWeightForStore(storeId)
                      .compareTo(b.stockWeightForStore(storeId))
                : a.stockForStore(storeId).compareTo(b.stockForStore(storeId)),
          );
    final best = products.where((p) => (unitsSold[p.id] ?? 0) > 0).toList()
      ..sort((a, b) => (unitsSold[b.id] ?? 0).compareTo(unitsSold[a.id] ?? 0));
    final lowMoving = best.where((p) => (unitsSold[p.id] ?? 0) <= 2).toList();
    final noOrders = products
        .where((p) => (unitsSold[p.id] ?? 0) == 0)
        .toList();
    Widget productTile(Product p, String metric, IconData icon) => Card(
      child: ListTile(
        leading: Icon(icon),
        title: Text(p.name),
        subtitle: Text(
          'Stock: ${p.isWeightBased ? '${p.stockWeightForStore(storeId).toStringAsFixed(3)} kg' : '${p.stockForStore(storeId)} pcs'} • Sold this month: ${p.isWeightBased ? '${(unitsSold[p.id] ?? 0).toStringAsFixed(3)} kg' : (unitsSold[p.id] ?? 0).toStringAsFixed(0)}',
        ),
        trailing: Text(metric),
      ),
    );
    Widget section(
      String title,
      List<Product> list,
      IconData icon,
      String Function(Product) metric,
    ) => ExpansionTile(
      title: Text('$title (${list.length})'),
      children: list.isEmpty
          ? [const ListTile(title: Text('No products in this group.'))]
          : list.take(100).map((p) => productTile(p, metric(p), icon)).toList(),
    );
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(
              '${state.currentStore?.name ?? 'No branch selected'} • ${now.year}-${now.month.toString().padLeft(2, '0')}',
            ),
            subtitle: const Text(
              'Movement is based on completed POS sales this calendar month. Gross value is before discounts and tax. Low stock: 5 pcs or less, or 2.000 kg or less. Low-moving: 2 pcs or 2 kg or less sold.',
            ),
          ),
        ),
        section(
          'Low stock alerts',
          low,
          Icons.warning_amber,
          (p) => p.isWeightBased
              ? '${p.stockWeightForStore(storeId).toStringAsFixed(3)} kg'
              : '${p.stockForStore(storeId)} pcs',
        ),
        section(
          'Best sellers',
          best,
          Icons.trending_up,
          (p) =>
              '${(unitsSold[p.id] ?? 0).toStringAsFixed(p.isWeightBased ? 3 : 0)} ${p.isWeightBased ? 'kg' : 'pcs'} • gross ₱${(revenue[p.id] ?? 0).toStringAsFixed(2)}',
        ),
        section(
          'Low-moving products',
          lowMoving,
          Icons.trending_down,
          (p) =>
              '${(unitsSold[p.id] ?? 0).toStringAsFixed(p.isWeightBased ? 3 : 0)} ${p.isWeightBased ? 'kg' : 'pcs'}',
        ),
        section(
          'No orders this month',
          noOrders,
          Icons.remove_shopping_cart,
          (_) => '0 orders',
        ),
      ],
    );
  }
}

class StockTransfersScreen extends StatelessWidget {
  const StockTransfersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Stock Transfers'),
        actions: [
          IconButton(
            tooltip: 'Export CSV / XLS',
            icon: const Icon(Icons.download),
            onPressed: () async {
              final file = await _export(context, state, xls: false);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Exported ${file.path}')),
                );
              }
            },
          ),
          IconButton(
            tooltip: 'Export PDF',
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final file = await _exportPdf(state);
              if (context.mounted)
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Exported ${file.path}')),
                );
            },
          ),
        ],
      ),
      body: state.stockTransfers.isEmpty
          ? const Center(
              child: Text(
                'No stock transfers. Create a draft transfer to begin.',
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: state.stockTransfers.length,
              itemBuilder: (_, i) {
                final transfer = state.stockTransfers[i];
                final from =
                    state.stores
                        .where((s) => s.id == transfer.fromStoreId)
                        .firstOrNull
                        ?.name ??
                    transfer.fromStoreId;
                final to =
                    state.stores
                        .where((s) => s.id == transfer.toStoreId)
                        .firstOrNull
                        ?.name ??
                    transfer.toStoreId;
                final audit = transfer.lastActionAt == null
                    ? 'Created by ${transfer.createdByName} (${transfer.createdByRole})'
                    : '${transfer.lastAction} by ${transfer.lastActionByName} (${transfer.lastActionByRole}) at ${transfer.lastActionAt!.toLocal().toString().substring(0, 16)}';
                return Card(
                  child: ListTile(
                    title: Text('$from → $to'),
                    subtitle: Text(
                      '${transfer.direction} • ${transfer.status} • ${transfer.quantities.length} item(s)${transfer.fromWarehouseId.isEmpty ? '' : ' • Warehouse ${transfer.fromWarehouseId}'}\nCost ₱${transfer.totalCost.toStringAsFixed(2)} • Retail ₱${transfer.totalRetailValue.toStringAsFixed(2)} • Wholesale ₱${transfer.totalWholesaleValue.toStringAsFixed(2)}\n$audit',
                    ),
                    isThreeLine: true,
                    trailing: Wrap(
                      children: [
                        if (transfer.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Edit draft',
                            icon: const Icon(Icons.edit),
                            onPressed: () => _openTransferForm(
                              context,
                              state,
                              transfer: transfer,
                            ),
                          ),
                        if (transfer.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Send in transit',
                            icon: const Icon(Icons.local_shipping),
                            onPressed: () {
                              final ok = state.markTransferInTransit(
                                transfer.id,
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'Transfer is now in transit; sender stock was deducted.'
                                        : 'Cannot send: check sender stock, permissions, or transfer status.',
                                  ),
                                ),
                              );
                            },
                          ),
                        if (transfer.status == 'IN_TRANSIT')
                          IconButton(
                            tooltip: 'Edit quantities and receive',
                            icon: const Icon(Icons.inventory),
                            onPressed: () => _openTransferForm(
                              context,
                              state,
                              transfer: transfer,
                            ),
                          ),
                        IconButton(
                          tooltip: 'Print transfer',
                          icon: const Icon(Icons.print),
                          onPressed: () async {
                            await state.printer.printStockTransfer(
                              fromStore: from,
                              toStore: to,
                              status: transfer.status,
                              quantities: transfer.quantities.map(
                                (id, quantity) => MapEntry(
                                  state.products
                                          .where((p) => p.id == id)
                                          .firstOrNull
                                          ?.name ??
                                      id,
                                  quantity,
                                ),
                              ),
                            );
                          },
                        ),
                        IconButton(
                          tooltip:
                              'Export this transfer as Excel-compatible CSV',
                          icon: const Icon(Icons.table_chart),
                          onPressed: () =>
                              _exportOne(context, state, transfer, pdf: false),
                        ),
                        IconButton(
                          tooltip: 'Export this transfer as PDF',
                          icon: const Icon(Icons.picture_as_pdf),
                          onPressed: () =>
                              _exportOne(context, state, transfer, pdf: true),
                        ),
                        if (transfer.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Delete draft',
                            icon: const Icon(Icons.delete),
                            onPressed: () =>
                                state.deleteStockTransfer(transfer.id),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openTransferForm(context, state),
        icon: const Icon(Icons.add),
        label: const Text('Create transfer'),
      ),
    );
  }

  static void _openTransferForm(
    BuildContext context,
    AppState state, {
    StockTransfer? transfer,
  }) {
    if (state.stores.length < 2) return;
    final editing = transfer != null;
    final receiving = transfer?.status == 'IN_TRANSIT';
    String from = transfer?.fromStoreId ?? state.stores.first.id;
    String to = transfer?.toStoreId ?? state.stores[1].id;
    String direction = transfer?.direction ?? 'TRANSFER';
    final quantities = <String, int>{...?transfer?.quantities};
    String productQuery = '';
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(
            receiving
                ? 'Edit quantities and receive delivery'
                : editing
                ? 'Edit stock transfer draft'
                : 'Create stock transfer',
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: from,
                    decoration: const InputDecoration(
                      labelText: 'Transfer from store',
                    ),
                    items: state.stores
                        .map(
                          (s) => DropdownMenuItem(
                            value: s.id,
                            child: Text(s.name),
                          ),
                        )
                        .toList(),
                    onChanged: editing
                        ? null
                        : (v) => setState(() => from = v ?? from),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: to,
                    decoration: const InputDecoration(
                      labelText: 'Destination store',
                    ),
                    items: state.stores
                        .map(
                          (s) => DropdownMenuItem(
                            value: s.id,
                            child: Text(s.name),
                          ),
                        )
                        .toList(),
                    onChanged: editing
                        ? null
                        : (v) => setState(() => to = v ?? to),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: direction,
                    decoration: const InputDecoration(labelText: 'Action'),
                    items: const [
                      DropdownMenuItem(
                        value: 'TRANSFER',
                        child: Text('Transfer'),
                      ),
                      DropdownMenuItem(
                        value: 'RECEIVE',
                        child: Text('Receive'),
                      ),
                    ],
                    onChanged: editing
                        ? null
                        : (v) => setState(() => direction = v ?? direction),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: const InputDecoration(
                      labelText:
                          'Search product by name, SKU, barcode, or category',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) => setState(() => productQuery = value),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    receiving
                        ? 'Review or correct delivered quantities. Save will mark the transfer RECEIVED and add stock to the destination store.'
                        : 'Enter quantities. Sending in transit checks and deducts stock from the sender store.',
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                  ...state.products
                      .where((product) {
                        final query = productQuery.trim().toLowerCase();
                        if (query.isEmpty) return true;
                        return product.name.toLowerCase().contains(query) ||
                            product.sku.toLowerCase().contains(query) ||
                            product.barcode.toLowerCase().contains(query) ||
                            product.categoryId.toLowerCase().contains(query);
                      })
                      .map(
                        (product) => TextField(
                          key: ValueKey(product.id),
                          controller: TextEditingController(
                            text: quantities[product.id]?.toString() ?? '',
                          ),
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: product.name,
                            helperText:
                                'SKU ${product.sku.isEmpty ? '—' : product.sku} • Barcode ${product.barcode.isEmpty ? '—' : product.barcode} • ${product.categoryId} • Retail ₱${product.retailPrice.toStringAsFixed(2)} • Wholesale ₱${product.wholesalePrice.toStringAsFixed(2)} • Stock ${product.stockForStore(from)}',
                          ),
                          onChanged: (value) {
                            final quantity = int.tryParse(value) ?? 0;
                            if (quantity > 0) {
                              quantities[product.id] = quantity;
                            } else {
                              quantities.remove(product.id);
                            }
                          },
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (quantities.isEmpty) return;
                bool ok;
                if (receiving) {
                  ok = state.receiveStockTransfer(transfer!.id, quantities);
                } else {
                  final updated = StockTransfer(
                    id:
                        transfer?.id ??
                        'transfer-${DateTime.now().microsecondsSinceEpoch}',
                    fromStoreId: from,
                    toStoreId: to,
                    direction: direction,
                    quantities: Map<String, int>.from(quantities),
                    status: transfer?.status ?? 'DRAFT',
                    createdAt: transfer?.createdAt,
                    createdByName: transfer?.createdByName ?? '',
                    createdByRole: transfer?.createdByRole ?? '',
                  );
                  ok = state.saveStockTransfer(updated);
                }
                if (!ok) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Save failed. Check permissions, status, and quantities.',
                      ),
                    ),
                  );
                  return;
                }
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      receiving
                          ? 'Delivery received and destination stock updated.'
                          : 'Transfer saved as draft.',
                    ),
                  ),
                );
              },
              child: Text(receiving ? 'Save & receive' : 'Save draft'),
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> _exportOne(
    BuildContext context,
    AppState state,
    StockTransfer transfer, {
    required bool pdf,
  }) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final safeId = transfer.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final file = File(
      '${Directory.systemTemp.path}/transfer_${safeId}_$stamp.${pdf ? 'pdf' : 'csv'}',
    );
    String storeName(String id) =>
        state.stores.where((s) => s.id == id).firstOrNull?.name ?? id;
    final lines = transfer.quantities.entries.map((entry) {
      final product = state.products
          .where((p) => p.id == entry.key)
          .firstOrNull;
      return [
        product?.name ?? entry.key,
        product?.sku ?? '',
        product?.barcode ?? '',
        product?.categoryId ?? '',
        entry.value,
        transfer.receivedQuantities[entry.key] ?? '',
        product?.retailPrice ?? 0,
        product?.wholesalePrice ?? 0,
      ];
    }).toList();
    if (pdf) {
      final document = pw.Document();
      document.addPage(
        pw.MultiPage(
          build: (_) => [
            pw.Header(
              level: 0,
              child: pw.Text('Inventory transfer ${transfer.id}'),
            ),
            pw.Text(
              '${storeName(transfer.fromStoreId)} → ${storeName(transfer.toStoreId)}',
            ),
            pw.Text(
              'Direction: ${transfer.direction} • Status: ${transfer.status}',
            ),
            pw.Text(
              'Created by: ${transfer.createdByName} (${transfer.createdByRole}) • ${transfer.createdAt.toLocal()}',
            ),
            pw.Text(
              'Last action: ${transfer.lastAction} by ${transfer.lastActionByName} (${transfer.lastActionByRole}) • ${transfer.lastActionAt?.toLocal() ?? '—'}',
            ),
            pw.TableHelper.fromTextArray(
              headers: const [
                'Product',
                'SKU',
                'Barcode',
                'Category',
                'Sent',
                'Received',
                'Retail',
                'Wholesale',
              ],
              data: lines,
            ),
          ],
        ),
      );
      await file.writeAsBytes(await document.save(), flush: true);
    } else {
      final csvRows = <List<dynamic>>[
        [
          'Transfer ID',
          'From',
          'To',
          'Direction',
          'Status',
          'Created by',
          'Created role',
          'Created at',
          'Last action',
          'Last action by',
          'Last action role',
          'Last action at',
          'Product',
          'SKU',
          'Barcode',
          'Category',
          'Sent qty',
          'Received qty',
          'Retail price',
          'Wholesale price',
        ],
        ...transfer.quantities.entries.map((entry) {
          final product = state.products
              .where((p) => p.id == entry.key)
              .firstOrNull;
          return [
            transfer.id,
            storeName(transfer.fromStoreId),
            storeName(transfer.toStoreId),
            transfer.direction,
            transfer.status,
            transfer.createdByName,
            transfer.createdByRole,
            transfer.createdAt.toIso8601String(),
            transfer.lastAction,
            transfer.lastActionByName,
            transfer.lastActionByRole,
            transfer.lastActionAt?.toIso8601String() ?? '',
            product?.name ?? entry.key,
            product?.sku ?? '',
            product?.barcode ?? '',
            product?.categoryId ?? '',
            entry.value,
            transfer.receivedQuantities[entry.key] ?? '',
            product?.retailPrice ?? 0,
            product?.wholesalePrice ?? 0,
          ];
        }),
      ];
      await file.writeAsString(
        const ListToCsvConverter().convert(csvRows),
        flush: true,
      );
    }
    if (!context.mounted) return;
    final savedPath = await state.saveReportToExternalStorage(file);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            savedPath == null
                ? 'Export cancelled; no file was saved.'
                : 'Transfer exported to $savedPath',
          ),
        ),
      );
    }
  }

  static Future<File> _export(
    BuildContext context,
    AppState state, {
    required bool xls,
  }) async {
    final dir = await state._localFileDirectory('exports');
    final file = File(
      '${dir.path}/stock_transfers_${DateTime.now().millisecondsSinceEpoch}.${xls ? 'xls' : 'csv'}',
    );
    final lines = [
      'ID\tFrom\tTo\tDirection\tStatus\tDispatched quantities\tReceived quantities\tLast action\tActor\tRole\tTime',
      ...state.stockTransfers.map((t) {
        final details = t.quantities.entries
            .map((entry) {
              final product = state.products
                  .where((p) => p.id == entry.key)
                  .firstOrNull;
              return '${product?.name ?? entry.key} [SKU:${product?.sku ?? ''}; barcode:${product?.barcode ?? ''}; category:${product?.categoryId ?? ''}; retail:${product?.retailPrice ?? 0}; wholesale:${product?.wholesalePrice ?? 0}] sent:${entry.value} received:${t.receivedQuantities[entry.key] ?? ''}';
            })
            .join(' | ');
        return '${t.id}\t${t.fromStoreId}\t${t.toStoreId}\t${t.direction}\t${t.status}\t$details\t${t.lastAction}\t${t.lastActionByName}\t${t.lastActionByRole}\t${t.lastActionAt?.toIso8601String() ?? ''}';
      }),
    ];
    await file.writeAsString(lines.join('\n'), flush: true);
    return file;
  }

  static Future<File> _exportPdf(AppState state) async {
    final dir = await state._localFileDirectory('exports');
    final file = File(
      '${dir.path}/stock_transfers_${DateTime.now().millisecondsSinceEpoch}.pdf',
    );
    final document = pw.Document();
    document.addPage(
      pw.MultiPage(
        build: (_) => [
          pw.Text(
            'Stock Transfers',
            style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 12),
          ...state.stockTransfers.map(
            (transfer) => pw.Text(
              '${transfer.fromStoreId} -> ${transfer.toStoreId} | ${transfer.status} | Sent: ${transfer.quantities} | Received: ${transfer.receivedQuantities}',
            ),
          ),
        ],
      ),
    );
    await file.writeAsBytes(await document.save(), flush: true);
    return file;
  }
}

List<Store> _inventoryStores(AppState state) =>
    state.isAdmin ? state.stores : state.ownerStores;

String _inventoryStoreName(AppState state, String id) =>
    state.stores.where((store) => store.id == id).firstOrNull?.name ?? id;

class StockAdjustmentReasonsScreen extends StatelessWidget {
  const StockAdjustmentReasonsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Stock Adjustment Reasons')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: ListTile(
              leading: Icon(Icons.rule),
              title: Text('Controlled adjustment reasons'),
              subtitle: Text(
                'Reasons explain every stock change that is not a sale, return, purchase, or transfer. Reasons already used by inventory history cannot be deleted.',
              ),
            ),
          ),
          ...state.stockAdjustmentReasons.map(
            (reason) => Card(
              child: ListTile(
                title: Text(reason.name),
                subtitle: Text(reason.active ? 'Active' : 'Inactive'),
                trailing: Wrap(
                  children: [
                    Switch(
                      value: reason.active,
                      onChanged: (value) {
                        state.saveAdjustmentReason(
                          StockAdjustmentReason(
                            id: reason.id,
                            name: reason.name,
                            active: value,
                          ),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: 'Edit reason',
                      icon: const Icon(Icons.edit),
                      onPressed: () => _dialog(context, state, reason: reason),
                    ),
                    IconButton(
                      tooltip: 'Delete reason',
                      icon: const Icon(Icons.delete),
                      onPressed: () {
                        if (!state.deleteAdjustmentReason(reason.id)) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'This reason is in use and cannot be deleted.',
                              ),
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _dialog(context, state),
        icon: const Icon(Icons.add),
        label: const Text('Add reason'),
      ),
    );
  }

  static void _dialog(
    BuildContext context,
    AppState state, {
    StockAdjustmentReason? reason,
  }) {
    final name = TextEditingController(text: reason?.name ?? '');
    bool active = reason?.active ?? true;
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(
            reason == null ? 'Add adjustment reason' : 'Edit adjustment reason',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Reason name'),
              ),
              SwitchListTile(
                title: const Text('Active'),
                value: active,
                onChanged: (value) => setState(() => active = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isEmpty) return;
                final saved = state.saveAdjustmentReason(
                  StockAdjustmentReason(
                    id:
                        reason?.id ??
                        'reason-${DateTime.now().microsecondsSinceEpoch}',
                    name: name.text.trim(),
                    active: active,
                  ),
                );
                if (saved) Navigator.pop(context);
              },
              child: const Text('Save & sync'),
            ),
          ],
        ),
      ),
    );
  }
}

class StockAdjustmentsScreen extends StatelessWidget {
  const StockAdjustmentsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Stock Adjustments'),
        actions: [
          IconButton(
            tooltip: 'Export adjustments',
            icon: const Icon(Icons.download),
            onPressed: () async {
              final dir = await state._localFileDirectory('exports');
              final file = File(
                '${dir.path}/stock_adjustments_${DateTime.now().millisecondsSinceEpoch}.csv',
              );
              final rows = [
                'ID\tStore\tProduct\tPrevious\tAdjustment\tNew\tReason\tStatus\tCreated by\tRole\tCreated at\tApplied at',
                ...state.stockAdjustments.map((item) {
                  final product = state.products
                      .where((p) => p.id == item.productId)
                      .firstOrNull;
                  final reason = state.stockAdjustmentReasons
                      .where((r) => r.id == item.reasonId)
                      .firstOrNull;
                  return '${item.id}\t${_inventoryStoreName(state, item.storeId)}\t${product?.name ?? item.productId}\t${item.previousQuantity}\t${item.adjustmentQuantity}\t${item.newQuantity}\t${reason?.name ?? item.reasonId}\t${item.status}\t${item.createdByName}\t${item.createdByRole}\t${item.createdAt.toIso8601String()}\t${item.appliedAt?.toIso8601String() ?? ''}';
                }),
              ];
              await file.writeAsString(rows.join('\n'), flush: true);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Exported ${file.path}')),
                );
              }
            },
          ),
        ],
      ),
      body: state.stockAdjustments.isEmpty
          ? const Center(child: Text('No stock adjustments yet.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: state.stockAdjustments.length,
              itemBuilder: (_, index) {
                final adjustment = state.stockAdjustments[index];
                final product = state.products
                    .where((p) => p.id == adjustment.productId)
                    .firstOrNull;
                final reason = state.stockAdjustmentReasons
                    .where((r) => r.id == adjustment.reasonId)
                    .firstOrNull;
                return Card(
                  child: ListTile(
                    title: Text(
                      '${product?.name ?? adjustment.productId} • ${adjustment.adjustmentQuantity > 0 ? '+' : ''}${adjustment.adjustmentQuantity}',
                    ),
                    subtitle: Text(
                      '${adjustment.createdByName} (${adjustment.createdByRole}) • ${adjustment.createdAt.toLocal().toString().substring(0, 16)}\n${_inventoryStoreName(state, adjustment.storeId)} • ${reason?.name ?? adjustment.reasonId}\n${adjustment.previousQuantity} → ${adjustment.newQuantity} • ${adjustment.status}',
                    ),
                    isThreeLine: true,
                    trailing: Wrap(
                      children: [
                        if (adjustment.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Edit draft',
                            icon: const Icon(Icons.edit),
                            onPressed: () =>
                                _dialog(context, state, adjustment: adjustment),
                          ),
                        if (adjustment.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Apply adjustment',
                            icon: const Icon(Icons.check_circle),
                            onPressed: () {
                              final ok = state.applyStockAdjustment(
                                adjustment.id,
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok ? 'Adjustment applied to store stock.' : 'Adjustment could not be applied. Check stock, reason, and permissions.',
                                  ),
                                ),
                              );
                            },
                          ),
                        if (adjustment.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Delete draft',
                            icon: const Icon(Icons.delete),
                            onPressed: () =>
                                state.deleteStockAdjustment(adjustment.id),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _dialog(context, state),
        icon: const Icon(Icons.add),
        label: const Text('Create adjustment'),
      ),
    );
  }

  static void _dialog(
    BuildContext context,
    AppState state, {
    StockAdjustment? adjustment,
  }) {
    final stores = _inventoryStores(state);
    if (stores.isEmpty || state.products.isEmpty) return;
    String storeId =
        adjustment?.storeId ?? state.currentStore?.id ?? stores.first.id;
    String productId = adjustment?.productId ?? state.products.first.id;
    String productQuery = '';
    String reasonId =
        adjustment?.reasonId ??
        state.stockAdjustmentReasons.where((r) => r.active).firstOrNull?.id ??
        '';
    final quantity = TextEditingController(
      text: adjustment?.adjustmentQuantity.toString() ?? '',
    );
    final notes = TextEditingController(text: adjustment?.notes ?? '');
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) {
          final selectedProduct = state.products
              .where((p) => p.id == productId)
              .firstOrNull;
          final current = selectedProduct?.stockForStore(storeId) ?? 0;
          return AlertDialog(
            title: Text(
              adjustment == null
                  ? 'Create stock adjustment'
                  : 'Edit stock adjustment draft',
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Created by ${adjustment?.createdByName.isNotEmpty == true ? adjustment!.createdByName : 'current user'} (${adjustment?.createdByRole.isNotEmpty == true ? adjustment!.createdByRole : state.currentRoleName}) • ${(adjustment?.createdAt ?? DateTime.now()).toLocal().toString().substring(0, 16)}',
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: storeId,
                      decoration: const InputDecoration(
                        labelText: 'Store location',
                      ),
                      items: stores
                          .map(
                            (store) => DropdownMenuItem(
                              value: store.id,
                              child: Text(store.name),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setState(() => storeId = value ?? storeId),
                    ),
                    TextField(
                      decoration: const InputDecoration(
                        labelText:
                            'Search or scan product name, SKU, or barcode',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (value) => setState(() {
                        productQuery = value.trim();
                        final key = productQuery.toLowerCase();
                        final exact = state.products.where(
                          (product) =>
                              product.barcode.toLowerCase() == key ||
                              product.sku.toLowerCase() == key,
                        );
                        if (key.isNotEmpty && exact.length == 1) {
                          productId = exact.first.id;
                        }
                      }),
                    ),
                    ...state.products
                        .where((product) {
                          final query = productQuery.toLowerCase();
                          return query.isEmpty ||
                              product.name.toLowerCase().contains(query) ||
                              product.sku.toLowerCase().contains(query) ||
                              product.barcode.toLowerCase().contains(query) ||
                              product.categoryId.toLowerCase().contains(query);
                        })
                        .take(8)
                        .map(
                          (product) => ListTile(
                            dense: true,
                            selected: product.id == productId,
                            title: Text(product.name),
                            subtitle: Text(
                              'SKU: ${product.sku.isEmpty ? '—' : product.sku} • Barcode: ${product.barcode.isEmpty ? '—' : product.barcode} • Category: ${product.categoryId} • Stock: ${product.stockForStore(storeId)}',
                            ),
                            onTap: () => setState(() {
                              productId = product.id;
                              productQuery = product.barcode;
                            }),
                          ),
                        ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text('Current quantity: $current'),
                      ),
                    ),
                    TextField(
                      controller: quantity,
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                      ),
                      decoration: const InputDecoration(
                        labelText:
                            'Adjustment quantity (+ increase / - decrease)',
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: reasonId.isEmpty ? null : reasonId,
                      decoration: const InputDecoration(
                        labelText: 'Adjustment reason',
                      ),
                      items: state.stockAdjustmentReasons
                          .where((reason) => reason.active)
                          .map(
                            (reason) => DropdownMenuItem(
                              value: reason.id,
                              child: Text(reason.name),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setState(() => reasonId = value ?? reasonId),
                    ),
                    TextField(
                      controller: notes,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Notes (optional)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final delta = int.tryParse(quantity.text.trim());
                  if (delta == null || delta == 0 || reasonId.isEmpty) return;
                  final saved = state.saveStockAdjustment(
                    StockAdjustment(
                      id:
                          adjustment?.id ??
                          'adjust-${DateTime.now().microsecondsSinceEpoch}',
                      storeId: storeId,
                      productId: productId,
                      previousQuantity:
                          selectedProduct?.stockForStore(storeId) ?? 0,
                      adjustmentQuantity: delta,
                      newQuantity:
                          (selectedProduct?.stockForStore(storeId) ?? 0) +
                          delta,
                      reasonId: reasonId,
                      notes: notes.text.trim(),
                      createdByName: adjustment?.createdByName ?? '',
                      createdByRole: adjustment?.createdByRole ?? '',
                      createdAt: adjustment?.createdAt,
                    ),
                  );
                  if (saved) Navigator.pop(context);
                },
                child: const Text('Save draft'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class StockReconciliationScreen extends StatelessWidget {
  const StockReconciliationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Stock Reconciliation')),
      body: state.stockReconciliations.isEmpty
          ? const Center(child: Text('No reconciliation sessions yet.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: state.stockReconciliations.length,
              itemBuilder: (_, index) {
                final reconciliation = state.stockReconciliations[index];
                final variance = reconciliation.lines.fold<int>(
                  0,
                  (sum, line) => sum + line.variance,
                );
                return Card(
                  child: ListTile(
                    title: Text(
                      _inventoryStoreName(state, reconciliation.storeId),
                    ),
                    subtitle: Text(
                      '${reconciliation.createdByName} (${reconciliation.createdByRole}) • ${reconciliation.createdAt.toLocal().toString().substring(0, 16)}\n${reconciliation.status} • ${reconciliation.lines.length} counted item(s) • Net variance: ${variance > 0 ? '+' : ''}$variance\n${_inventoryStoreName(state, reconciliation.storeId)}',
                    ),
                    isThreeLine: true,
                    trailing: Wrap(
                      children: [
                        if (reconciliation.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Edit count',
                            icon: const Icon(Icons.edit),
                            onPressed: () => _dialog(
                              context,
                              state,
                              reconciliation: reconciliation,
                            ),
                          ),
                        if (reconciliation.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Apply reconciliation',
                            icon: const Icon(Icons.fact_check),
                            onPressed: () {
                              final ok = state.applyStockReconciliation(
                                reconciliation.id,
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'Reconciliation applied and variances recorded as adjustments.'
                                        : 'Reconciliation could not be applied. Check reasons and quantities.',
                                  ),
                                ),
                              );
                            },
                          ),
                        if (reconciliation.status == 'DRAFT')
                          IconButton(
                            tooltip: 'Delete draft',
                            icon: const Icon(Icons.delete),
                            onPressed: () => state.deleteStockReconciliation(
                              reconciliation.id,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _dialog(context, state),
        icon: const Icon(Icons.add),
        label: const Text('Start count'),
      ),
    );
  }

  static void _dialog(
    BuildContext context,
    AppState state, {
    StockReconciliation? reconciliation,
  }) {
    final stores = _inventoryStores(state);
    if (stores.isEmpty || state.products.isEmpty) return;
    String storeId =
        reconciliation?.storeId ?? state.currentStore?.id ?? stores.first.id;
    final counts = <String, int>{
      for (final product in state.products)
        product.id:
            reconciliation?.lines
                .where((line) => line.productId == product.id)
                .firstOrNull
                ?.countedQuantity ??
            product.stockForStore(storeId),
    };
    String productQuery = '';
    final reasons = <String, String>{
      for (final product in state.products)
        product.id:
            reconciliation?.lines
                .where((line) => line.productId == product.id)
                .firstOrNull
                ?.reasonId ??
            state.stockAdjustmentReasons
                .where((reason) => reason.active)
                .firstOrNull
                ?.id ??
            '',
    };
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(
            reconciliation == null
                ? 'Start stock reconciliation'
                : 'Edit reconciliation count',
          ),
          content: SizedBox(
            width: 600,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Created by ${reconciliation?.createdByName.isNotEmpty == true ? reconciliation!.createdByName : 'current user'} (${reconciliation?.createdByRole.isNotEmpty == true ? reconciliation!.createdByRole : state.currentRoleName}) • ${(reconciliation?.createdAt ?? DateTime.now()).toLocal().toString().substring(0, 16)}',
                    ),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: storeId,
                    decoration: const InputDecoration(
                      labelText: 'Store location',
                    ),
                    items: stores
                        .map(
                          (store) => DropdownMenuItem(
                            value: store.id,
                            child: Text(store.name),
                          ),
                        )
                        .toList(),
                    onChanged: reconciliation != null
                        ? null
                        : (value) => setState(() => storeId = value ?? storeId),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Enter the physical count. A variance requires an adjustment reason before approval.',
                    ),
                  ),
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'Search or scan product name, SKU, barcode, or category',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) =>
                        setState(() => productQuery = value.trim()),
                  ),
                  ...state.products
                      .where((product) {
                        final query = productQuery.toLowerCase();
                        return query.isEmpty ||
                            product.name.toLowerCase().contains(query) ||
                            product.sku.toLowerCase().contains(query) ||
                            product.barcode.toLowerCase().contains(query) ||
                            product.categoryId.toLowerCase().contains(query);
                      })
                      .map(
                        (product) => Column(
                          children: [
                            TextField(
                              controller: TextEditingController(
                                text: counts[product.id].toString(),
                              ),
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText:
                                    '${product.name} • system: ${product.stockForStore(storeId)}',
                              ),
                              onChanged: (value) =>
                                  counts[product.id] = int.tryParse(value) ?? 0,
                            ),
                            DropdownButtonFormField<String>(
                              initialValue: (reasons[product.id] ?? '').isEmpty
                                  ? null
                                  : reasons[product.id],
                              decoration: const InputDecoration(
                                labelText: 'Reason if variance exists',
                              ),
                              items: state.stockAdjustmentReasons
                                  .where((reason) => reason.active)
                                  .map(
                                    (reason) => DropdownMenuItem(
                                      value: reason.id,
                                      child: Text(reason.name),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (value) => reasons[product.id] =
                                  value ?? reasons[product.id] ?? '',
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final lines = state.products
                    .map(
                      (product) => StockReconciliationLine(
                        productId: product.id,
                        systemQuantity: product.stockForStore(storeId),
                        countedQuantity: counts[product.id] ?? 0,
                        reasonId: reasons[product.id] ?? '',
                      ),
                    )
                    .toList();
                final saved = state.saveStockReconciliation(
                  StockReconciliation(
                    id:
                        reconciliation?.id ??
                        'recon-${DateTime.now().microsecondsSinceEpoch}',
                    storeId: storeId,
                    lines: lines,
                    createdByName: reconciliation?.createdByName ?? '',
                    createdByRole: reconciliation?.createdByRole ?? '',
                    createdAt: reconciliation?.createdAt,
                  ),
                );
                if (saved) Navigator.pop(context);
              },
              child: const Text('Save draft'),
            ),
          ],
        ),
      ),
    );
  }
}
