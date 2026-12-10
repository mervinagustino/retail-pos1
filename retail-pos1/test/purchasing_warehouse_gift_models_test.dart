import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/gift_cheque_models.dart';
import 'package:retail_pos_app/purchasing_models.dart';
import 'package:retail_pos_app/warehouse_models.dart';

void main() {
  group('Warehouse facility model', () {
    test('round-trips office type separately from store branch', () {
      final office = Warehouse(
        id: 'office-1',
        storeId: 'store-owner-scope',
        name: 'Central stockroom',
        location: 'Main office',
        facilityType: 'OFFICE',
      );
      final restored = Warehouse.fromJson(office.toJson());
      expect(restored.facilityType, 'OFFICE');
      expect(restored.isUniversal, isFalse);
      expect(restored.storeId, 'store-owner-scope');
      expect(restored.location, 'Main office');
    });

    test('universal office scope round-trips', () {
      final office = Warehouse(
        id: 'office-global',
        storeId: '*',
        name: 'Universal stockroom',
        facilityType: 'OFFICE',
        isUniversal: true,
      );
      final restored = Warehouse.fromJson(office.toJson());
      expect(restored.isUniversal, isTrue);
      expect(restored.storeId, '*');
    });

    test('legacy warehouse JSON defaults to warehouse type', () {
      final restored = Warehouse.fromJson({
        'id': 'legacy-wh',
        'storeId': 'store-1',
        'name': 'Legacy',
      });
      expect(restored.facilityType, 'WAREHOUSE');
    });
  });
  group('Purchase order model', () {
    test(
      'calculates multi-line discounts and round-trips receipt metadata',
      () {
        final order = PurchaseOrder(
          id: 'po-1',
          storeId: 'store-1',
          supplierId: 'supplier-1',
          supplierName: 'Supplier',
          poNumber: 'PO-1',
          orderDate: DateTime(2026, 1, 1),
          expectedDate: DateTime(2026, 1, 10),
          receivingWarehouseId: 'warehouse-1',
          currency: 'PHP',
          discount: 5,
          receiptNumber: 'GRN-1',
          receivedBy: 'Receiver',
          lines: [
            PurchaseOrderLine(
              productId: 'p1',
              productName: 'Item 1',
              orderedQuantity: 2,
              unitCost: 100,
              discountPercent: 10,
              taxRate: 12,
            ),
            PurchaseOrderLine(
              productId: 'p2',
              productName: 'Item 2',
              orderedQuantity: 1,
              unitCost: 50,
            ),
          ],
        );

        expect(order.subtotal, 250);
        expect(order.lineDiscountTotal, 20);
        expect(order.taxTotal, 21.6);
        expect(order.total, closeTo(246.6, 0.0001));

        final restored = PurchaseOrder.fromJson(order.toJson());
        expect(restored.receivingWarehouseId, 'warehouse-1');
        expect(restored.receiptNumber, 'GRN-1');
        expect(restored.receivedBy, 'Receiver');
        expect(restored.lines.first.discountPercent, 10);
      },
    );

    test('reads old PO JSON without optional warehouse and audit fields', () {
      final order = PurchaseOrder.fromJson({
        'id': 'old',
        'storeId': 'store',
        'supplierId': 'supplier',
        'supplierName': 'Supplier',
        'poNumber': 'PO-OLD',
        'orderDate': '2025-01-01T00:00:00.000',
        'lines': [
          {
            'productId': 'p',
            'productName': 'Product',
            'orderedQuantity': 1,
            'unitCost': 10,
          },
        ],
      });
      expect(order.receivingWarehouseId, isEmpty);
      expect(order.currency, 'PHP');
      expect(order.total, 10);
    });
  });

  test(
    'gift cheque issue values survive JSON round-trip and stay editable',
    () {
      final cheque = GiftCheque(
        id: 'g1',
        number: 'GC-1',
        originalValue: 100,
        remainingBalance: 75,
        issuedAt: DateTime(2026, 1, 1),
        expiresAt: DateTime(2027, 1, 1),
        issuedBy: 'Owner',
        storeId: 'store-1',
        customerName: 'Customer',
        barcode: 'GC1',
      );
      cheque.customerName = 'Updated customer';
      final restored = GiftCheque.fromJson(cheque.toJson());
      expect(restored.customerName, 'Updated customer');
      expect(restored.remainingBalance, 75);
      expect(restored.barcode, 'GC1');
    },
  );

  test('warehouse movement receipt reference is backward compatible', () {
    final movement = WarehouseMovement(
      id: 'move-1',
      storeId: 'store-1',
      warehouseId: 'warehouse-1',
      type: 'PURCHASE_ORDER_RECEIPT',
      productId: 'p1',
      quantity: 4,
      createdAt: DateTime(2026, 1, 2),
      actor: 'Receiver',
      reference: 'PO:po-1;RECEIPT:GRN-1',
    );
    expect(
      WarehouseMovement.fromJson(movement.toJson()).reference,
      movement.reference,
    );
    expect(
      WarehouseMovement.fromJson({
        'id': 'old',
        'storeId': 'store',
        'warehouseId': 'warehouse',
        'type': 'RECEIVE',
        'productId': 'p1',
        'quantity': 1,
        'createdAt': '2025-01-01T00:00:00.000',
        'actor': 'User',
      }).reference,
      isEmpty,
    );
  });
}
