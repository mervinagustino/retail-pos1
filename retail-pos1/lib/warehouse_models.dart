class Warehouse {
  Warehouse({
    required this.id,
    required this.storeId,
    required this.name,
    this.location = '',
    this.facilityType = 'WAREHOUSE',
    this.isUniversal = false,
    this.active = true,
    Map<String, int>? quantities,
  }) : quantities = Map<String, int>.from(quantities ?? const {});

  final String id;
  final String storeId;
  String name;
  String location;

  /// Distinguishes inventory facilities from customer-facing branch stores.
  String facilityType;

  /// Universal facilities are shared with every registered branch.
  bool isUniversal;
  bool active;
  final Map<String, int> quantities;

  int quantityFor(String productId) => quantities[productId] ?? 0;

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'name': name,
    'location': location,
    'facilityType': facilityType,
    'isUniversal': isUniversal,
    'active': active,
    'quantities': quantities,
  };

  factory Warehouse.fromJson(Map<String, dynamic> json) => Warehouse(
    id: (json['id'] ?? '').toString(),
    storeId: (json['storeId'] ?? '').toString(),
    name: (json['name'] ?? '').toString(),
    location: (json['location'] ?? '').toString(),
    facilityType: (json['facilityType'] ?? 'WAREHOUSE').toString(),
    isUniversal: json['isUniversal'] as bool? ?? false,
    active: json['active'] as bool? ?? true,
    quantities: (json['quantities'] as Map?)?.map(
      (key, value) => MapEntry(key.toString(), (value as num).toInt()),
    ),
  );
}

class WarehouseMovement {
  const WarehouseMovement({
    required this.id,
    required this.storeId,
    required this.warehouseId,
    required this.type,
    required this.productId,
    required this.quantity,
    required this.createdAt,
    required this.actor,
    this.destinationStoreId = '',
    this.note = '',
    this.reference = '',
  });

  final String id;
  final String storeId;
  final String warehouseId;
  final String type;
  final String productId;
  final int quantity;
  final DateTime createdAt;
  final String actor;
  final String destinationStoreId;
  final String note;
  final String reference;

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'warehouseId': warehouseId,
    'type': type,
    'productId': productId,
    'quantity': quantity,
    'createdAt': createdAt.toIso8601String(),
    'actor': actor,
    'destinationStoreId': destinationStoreId,
    'note': note,
    'reference': reference,
  };

  factory WarehouseMovement.fromJson(Map<String, dynamic> json) =>
      WarehouseMovement(
        id: (json['id'] ?? '').toString(),
        storeId: (json['storeId'] ?? '').toString(),
        warehouseId: (json['warehouseId'] ?? '').toString(),
        type: (json['type'] ?? '').toString(),
        productId: (json['productId'] ?? '').toString(),
        quantity: (json['quantity'] as num?)?.toInt() ?? 0,
        createdAt:
            DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
            DateTime.now(),
        actor: (json['actor'] ?? '').toString(),
        destinationStoreId: (json['destinationStoreId'] ?? '').toString(),
        note: (json['note'] ?? '').toString(),
        reference: (json['reference'] ?? '').toString(),
      );
}
