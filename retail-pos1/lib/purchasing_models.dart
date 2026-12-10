class Supplier {
  final String id;
  String name;
  String contactPerson;
  String phone;
  String email;
  String address;
  String taxId;
  String paymentTerms;
  bool active;

  Supplier({
    required this.id,
    required this.name,
    this.contactPerson = '',
    this.phone = '',
    this.email = '',
    this.address = '',
    this.taxId = '',
    this.paymentTerms = 'Due on receipt',
    this.active = true,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'contactPerson': contactPerson,
    'phone': phone,
    'email': email,
    'address': address,
    'taxId': taxId,
    'paymentTerms': paymentTerms,
    'active': active,
  };
  factory Supplier.fromJson(Map<String, dynamic> json) => Supplier(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    contactPerson: '${json['contactPerson'] ?? ''}',
    phone: '${json['phone'] ?? ''}',
    email: '${json['email'] ?? ''}',
    address: '${json['address'] ?? ''}',
    taxId: '${json['taxId'] ?? ''}',
    paymentTerms: '${json['paymentTerms'] ?? 'Due on receipt'}',
    active: json['active'] != false,
  );
}

class PurchaseOrderLine {
  final String productId;
  String productName;
  String sku;
  int orderedQuantity;
  int receivedQuantity;
  double unitCost;
  double taxRate;
  double discountPercent;
  DateTime? manufacturingDate;
  String notes;

  PurchaseOrderLine({
    required this.productId,
    required this.productName,
    this.sku = '',
    required this.orderedQuantity,
    this.receivedQuantity = 0,
    required this.unitCost,
    this.taxRate = 0,
    this.discountPercent = 0,
    this.manufacturingDate,
    this.notes = '',
  });
  int get remainingQuantity => orderedQuantity - receivedQuantity;
  double get subtotal => orderedQuantity * unitCost;
  double get discount => subtotal * discountPercent / 100;
  double get netSubtotal => subtotal - discount;
  double get tax => netSubtotal * taxRate / 100;
  Map<String, dynamic> toJson() => {
    'productId': productId,
    'productName': productName,
    'sku': sku,
    'orderedQuantity': orderedQuantity,
    'receivedQuantity': receivedQuantity,
    'unitCost': unitCost,
    'taxRate': taxRate,
    'discountPercent': discountPercent,
    'manufacturingDate': manufacturingDate?.toIso8601String(),
    'notes': notes,
  };
  factory PurchaseOrderLine.fromJson(Map<String, dynamic> json) =>
      PurchaseOrderLine(
        productId: '${json['productId'] ?? ''}',
        productName: '${json['productName'] ?? ''}',
        sku: '${json['sku'] ?? ''}',
        orderedQuantity: (json['orderedQuantity'] as num?)?.toInt() ?? 0,
        receivedQuantity: (json['receivedQuantity'] as num?)?.toInt() ?? 0,
        unitCost: (json['unitCost'] as num?)?.toDouble() ?? 0,
        taxRate: (json['taxRate'] as num?)?.toDouble() ?? 0,
        discountPercent: (json['discountPercent'] as num?)?.toDouble() ?? 0,
        manufacturingDate: json['manufacturingDate'] == null
            ? null
            : DateTime.tryParse('${json['manufacturingDate']}'),
        notes: '${json['notes'] ?? ''}',
      );
}

class PurchaseOrder {
  final String id;
  final String storeId;
  final String supplierId;
  String supplierName;
  String poNumber;
  DateTime orderDate;
  DateTime? expectedDate;
  String status;
  String notes;
  String paymentTerms;
  List<PurchaseOrderLine> lines;
  String createdBy;
  DateTime createdAt;
  DateTime? approvedAt;
  DateTime? receivedAt;
  String receivingWarehouseId;
  String currency;
  double discount;
  String receiptNumber;
  String receivedBy;
  String supplierValidatedBy;
  DateTime? supplierValidatedAt;

  PurchaseOrder({
    required this.id,
    required this.storeId,
    required this.supplierId,
    required this.supplierName,
    required this.poNumber,
    required this.orderDate,
    this.expectedDate,
    this.status = 'DRAFT',
    this.notes = '',
    this.paymentTerms = 'Due on receipt',
    required this.lines,
    this.createdBy = '',
    DateTime? createdAt,
    this.approvedAt,
    this.receivedAt,
    this.receivingWarehouseId = '',
    this.currency = 'PHP',
    this.discount = 0,
    this.receiptNumber = '',
    this.receivedBy = '',
    this.supplierValidatedBy = '',
    this.supplierValidatedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  double get subtotal => lines.fold(0, (sum, line) => sum + line.subtotal);
  double get lineDiscountTotal =>
      lines.fold(0, (sum, line) => sum + line.discount);
  double get discountTotal => lineDiscountTotal + discount;
  double get taxTotal => lines.fold(0, (sum, line) => sum + line.tax);
  double get total => subtotal - discountTotal + taxTotal;
  bool get fullyReceived =>
      lines.isNotEmpty &&
      lines.every((line) => line.receivedQuantity >= line.orderedQuantity);

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'supplierId': supplierId,
    'supplierName': supplierName,
    'poNumber': poNumber,
    'orderDate': orderDate.toIso8601String(),
    'expectedDate': expectedDate?.toIso8601String(),
    'status': status,
    'notes': notes,
    'paymentTerms': paymentTerms,
    'lines': lines.map((line) => line.toJson()).toList(),
    'createdBy': createdBy,
    'createdAt': createdAt.toIso8601String(),
    'approvedAt': approvedAt?.toIso8601String(),
    'receivedAt': receivedAt?.toIso8601String(),
    'receivingWarehouseId': receivingWarehouseId,
    'currency': currency,
    'discount': discount,
    'receiptNumber': receiptNumber,
    'receivedBy': receivedBy,
    'supplierValidatedBy': supplierValidatedBy,
    'supplierValidatedAt': supplierValidatedAt?.toIso8601String(),
    'subtotal': subtotal,
    'lineDiscountTotal': lineDiscountTotal,
    'discountTotal': discountTotal,
    'taxTotal': taxTotal,
    'total': total,
  };

  factory PurchaseOrder.fromJson(Map<String, dynamic> json) => PurchaseOrder(
    id: '${json['id'] ?? ''}',
    storeId: '${json['storeId'] ?? ''}',
    supplierId: '${json['supplierId'] ?? ''}',
    supplierName: '${json['supplierName'] ?? ''}',
    poNumber: '${json['poNumber'] ?? ''}',
    orderDate:
        DateTime.tryParse('${json['orderDate'] ?? ''}') ?? DateTime.now(),
    expectedDate: json['expectedDate'] == null
        ? null
        : DateTime.tryParse('${json['expectedDate']}'),
    status: '${json['status'] ?? 'DRAFT'}',
    notes: '${json['notes'] ?? ''}',
    paymentTerms: '${json['paymentTerms'] ?? 'Due on receipt'}',
    lines: (json['lines'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (line) => PurchaseOrderLine.fromJson(Map<String, dynamic>.from(line)),
        )
        .toList(),
    createdBy: '${json['createdBy'] ?? ''}',
    createdAt:
        DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
    approvedAt: json['approvedAt'] == null
        ? null
        : DateTime.tryParse('${json['approvedAt']}'),
    receivedAt: json['receivedAt'] == null
        ? null
        : DateTime.tryParse('${json['receivedAt']}'),
    receivingWarehouseId: '${json['receivingWarehouseId'] ?? ''}',
    currency: '${json['currency'] ?? 'PHP'}',
    discount: (json['discount'] as num?)?.toDouble() ?? 0,
    receiptNumber: '${json['receiptNumber'] ?? ''}',
    receivedBy: '${json['receivedBy'] ?? ''}',
    supplierValidatedBy: '${json['supplierValidatedBy'] ?? ''}',
    supplierValidatedAt: json['supplierValidatedAt'] == null
        ? null
        : DateTime.tryParse('${json['supplierValidatedAt']}'),
  );
}

class SupplierInvoice {
  final String id;
  final String storeId;
  final String supplierId;
  String supplierName;
  String invoiceNumber;
  String purchaseOrderId;
  DateTime invoiceDate;
  DateTime? dueDate;
  double subtotal;
  double tax;
  double shipping;
  double discount;
  double amountPaid;
  String status;
  String notes;
  DateTime createdAt;
  SupplierInvoice({
    required this.id,
    required this.storeId,
    required this.supplierId,
    required this.supplierName,
    required this.invoiceNumber,
    required this.purchaseOrderId,
    required this.invoiceDate,
    this.dueDate,
    required this.subtotal,
    this.tax = 0,
    this.shipping = 0,
    this.discount = 0,
    this.amountPaid = 0,
    this.status = 'UNPAID',
    this.notes = '',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
  double get total => subtotal + tax + shipping - discount;
  double get balance =>
      (total - amountPaid).clamp(0, double.infinity).toDouble();
  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'supplierId': supplierId,
    'supplierName': supplierName,
    'invoiceNumber': invoiceNumber,
    'purchaseOrderId': purchaseOrderId,
    'invoiceDate': invoiceDate.toIso8601String(),
    'dueDate': dueDate?.toIso8601String(),
    'subtotal': subtotal,
    'tax': tax,
    'shipping': shipping,
    'discount': discount,
    'amountPaid': amountPaid,
    'status': status,
    'notes': notes,
    'createdAt': createdAt.toIso8601String(),
    'total': total,
    'balance': balance,
  };
  factory SupplierInvoice.fromJson(Map<String, dynamic> json) =>
      SupplierInvoice(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        supplierId: '${json['supplierId'] ?? ''}',
        supplierName: '${json['supplierName'] ?? ''}',
        invoiceNumber: '${json['invoiceNumber'] ?? ''}',
        purchaseOrderId: '${json['purchaseOrderId'] ?? ''}',
        invoiceDate:
            DateTime.tryParse('${json['invoiceDate'] ?? ''}') ?? DateTime.now(),
        dueDate: json['dueDate'] == null
            ? null
            : DateTime.tryParse('${json['dueDate']}'),
        subtotal: (json['subtotal'] as num?)?.toDouble() ?? 0,
        tax: (json['tax'] as num?)?.toDouble() ?? 0,
        shipping: (json['shipping'] as num?)?.toDouble() ?? 0,
        discount: (json['discount'] as num?)?.toDouble() ?? 0,
        amountPaid: (json['amountPaid'] as num?)?.toDouble() ?? 0,
        status: '${json['status'] ?? 'UNPAID'}',
        notes: '${json['notes'] ?? ''}',
        createdAt:
            DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
      );
}
