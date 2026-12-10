class GiftCheque {
  GiftCheque({
    required this.id,
    required this.number,
    required this.originalValue,
    required this.remainingBalance,
    required this.issuedAt,
    required this.expiresAt,
    required this.issuedBy,
    required this.storeId,
    this.customerName = '',
    this.status = 'ACTIVE',
    this.barcode = '',
  });

  final String id;
  String number;
  final double originalValue;
  double remainingBalance;
  final DateTime issuedAt;
  DateTime expiresAt;
  final String issuedBy;
  final String storeId;
  String customerName;
  String status;
  String barcode;

  bool get isUsable =>
      status == 'ACTIVE' &&
      remainingBalance > 0 &&
      DateTime.now().isBefore(expiresAt);

  Map<String, dynamic> toJson() => {
    'id': id,
    'number': number,
    'originalValue': originalValue,
    'remainingBalance': remainingBalance,
    'issuedAt': issuedAt.toIso8601String(),
    'expiresAt': expiresAt.toIso8601String(),
    'issuedBy': issuedBy,
    'storeId': storeId,
    'customerName': customerName,
    'status': status,
    'barcode': barcode,
  };

  factory GiftCheque.fromJson(Map<String, dynamic> json) => GiftCheque(
    id: (json['id'] ?? '').toString(),
    number: (json['number'] ?? '').toString(),
    originalValue: (json['originalValue'] as num?)?.toDouble() ?? 0,
    remainingBalance: (json['remainingBalance'] as num?)?.toDouble() ?? 0,
    issuedAt:
        DateTime.tryParse((json['issuedAt'] ?? '').toString()) ??
        DateTime.now(),
    expiresAt:
        DateTime.tryParse((json['expiresAt'] ?? '').toString()) ??
        DateTime.now(),
    issuedBy: (json['issuedBy'] ?? '').toString(),
    storeId: (json['storeId'] ?? '').toString(),
    customerName: (json['customerName'] ?? '').toString(),
    status: (json['status'] ?? 'ACTIVE').toString(),
    barcode: (json['barcode'] ?? '').toString(),
  );
}

class GiftChequeRedemption {
  const GiftChequeRedemption({
    required this.id,
    required this.chequeId,
    required this.chequeNumber,
    required this.saleId,
    required this.amount,
    required this.storeId,
    required this.cashierName,
    required this.createdAt,
  });
  final String id, chequeId, chequeNumber, saleId, storeId, cashierName;
  final double amount;
  final DateTime createdAt;
  Map<String, dynamic> toJson() => {
    'id': id,
    'chequeId': chequeId,
    'chequeNumber': chequeNumber,
    'saleId': saleId,
    'amount': amount,
    'storeId': storeId,
    'cashierName': cashierName,
    'createdAt': createdAt.toIso8601String(),
  };
  factory GiftChequeRedemption.fromJson(Map<String, dynamic> json) =>
      GiftChequeRedemption(
        id: (json['id'] ?? '').toString(),
        chequeId: (json['chequeId'] ?? '').toString(),
        chequeNumber: (json['chequeNumber'] ?? '').toString(),
        saleId: (json['saleId'] ?? '').toString(),
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        storeId: (json['storeId'] ?? '').toString(),
        cashierName: (json['cashierName'] ?? '').toString(),
        createdAt:
            DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
            DateTime.now(),
      );
}
