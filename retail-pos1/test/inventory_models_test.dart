import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/main.dart' as app;

void main() {
  group('Inventory model synchronization', () {
    test('product stock stays scoped to each branch and round-trips', () {
      final product = app.Product(
        id: 'shared-item',
        name: 'Shared catalog item',
        price: 12,
        categoryId: 'category-1',
        stock: 9,
        imageUrl: '',
        stockByStore: {'branch-a': 9, 'branch-b': 2},
        stockWeightByStore: {'branch-a': 4.5, 'branch-b': 1.25},
      );
      expect(product.stockForStore('branch-a'), 9);
      expect(product.stockForStore('branch-b'), 2);
      expect(product.stockForStore('branch-c'), 0);
      expect(product.stockWeightForStore('branch-a'), 4.5);
      expect(product.stockWeightForStore('branch-b'), 1.25);
      expect(product.stockWeightForStore('branch-c'), 0);

      final restored = app.Product.fromJson(product.toJson());
      expect(restored.id, product.id);
      expect(restored.stockByStore, {'branch-a': 9, 'branch-b': 2});
      expect(restored.stockForStore('branch-a'), 9);
      expect(restored.stockForStore('branch-b'), 2);
      expect(restored.stockForStore('branch-c'), 0);
      expect(restored.stockWeightByStore, {'branch-a': 4.5, 'branch-b': 1.25});
    });

    test(
      'legacy product global stock remains readable before branch mapping',
      () {
        final legacy = app.Product(
          id: 'legacy-item',
          name: 'Legacy item',
          price: 5,
          categoryId: 'category-1',
          stock: 4,
          imageUrl: '',
        );
        expect(legacy.stockForStore('branch-a'), 4);
        legacy.setStockForStore('branch-a', 7);
        expect(legacy.stockForStore('branch-a'), 7);
        expect(legacy.stockForStore('branch-b'), 0);
      },
    );

    test('wholesale pack quantities deduct base retail units', () {
      final product = app.Product(
        id: 'pack-item',
        name: 'Bottled water',
        price: 120,
        wholesalePrice: 120,
        retailPrice: 22,
        priceType: 'WHOLESALE',
        retailUnit: 'pc',
        wholesaleUnit: 'bundle',
        wholesaleUnitQuantity: 6,
        categoryId: 'drinks',
        stock: 18,
        imageUrl: '',
        stockByStore: {'branch-a': 18, 'branch-b': 5},
      );
      final cartItem = app.CartItem(product: product, quantity: 2);

      expect(cartItem.sellingUnit, 'bundle');
      expect(cartItem.unitsPerSale, 6);
      expect(cartItem.baseUnitQuantity, 12);
      expect(cartItem.baseTotal, 240);

      final restored = app.Product.fromJson(product.toJson());
      expect(restored.retailUnit, 'pc');
      expect(restored.wholesaleUnit, 'bundle');
      expect(restored.wholesaleUnitQuantity, 6);
      expect(restored.stockForStore('branch-a'), 18);
      expect(restored.stockForStore('branch-b'), 5);
    });

    test('weight stock remains decimal and isolated by branch', () {
      final product = app.Product(
        id: 'kg-item',
        name: 'Rice',
        price: 80,
        categoryId: 'grocery',
        stock: 0,
        imageUrl: '',
        isWeightBased: true,
        pricePerKg: 80,
        stockWeightKg: 0.735,
        stockWeightByStore: {'branch-a': 0.735, 'branch-b': 2.125},
      );

      final restored = app.Product.fromJson(product.toJson());
      expect(restored.stockWeightForStore('branch-a'), 0.735);
      expect(restored.stockWeightForStore('branch-b'), 2.125);
      expect(restored.stockWeightForStore('branch-c'), 0);
    });

    test(
      'kiosk order serialization keeps dine-in and pack conversion data',
      () {
        final product = app.Product(
          id: 'drink',
          name: 'Soda',
          price: 120,
          wholesalePrice: 120,
          priceType: 'WHOLESALE',
          retailUnit: 'pc',
          wholesaleUnit: 'pack',
          wholesaleUnitQuantity: 6,
          categoryId: 'drinks',
          stock: 12,
          imageUrl: '',
        );
        final order = app.KioskOrder(
          id: 'kiosk-1',
          receiptNumber: 'KSK-1',
          createdAt: DateTime.utc(2026, 1, 1),
          items: [app.CartItem(product: product)],
          total: 120,
          paymentType: 'PAY_TO_CASHIER',
          customerName: 'Guest',
          orderType: 'DINE_IN',
        );

        final json = order.toJson();
        final serializedItem = (json['items'] as List).single as Map;
        expect(json['orderType'], 'DINE_IN');
        expect(serializedItem['sellingUnit'], 'pack');
        expect(serializedItem['unitsPerSale'], 6);
      },
    );

    test('stock transfer round-trips status, quantities, and audit fields', () {
      final createdAt = DateTime.utc(2026, 2, 3, 4, 5);
      final transfer = app.StockTransfer(
        id: 'transfer-1',
        fromStoreId: 'branch-a',
        toStoreId: 'branch-b',
        direction: 'TRANSFER',
        quantities: {'item-1': 4, 'item-2': 2},
        receivedQuantities: {'item-1': 3},
        status: 'IN_TRANSIT',
        createdAt: createdAt,
        inTransitAt: createdAt,
        createdByName: 'Alex',
        createdByRole: 'Manager',
        lastAction: 'IN_TRANSIT',
        lastActionByName: 'Alex',
        lastActionByRole: 'Manager',
        lastActionAt: createdAt,
        senderStockDeducted: true,
      );

      final restored = app.StockTransfer.fromJson(transfer.toJson());
      expect(restored.quantities, {'item-1': 4, 'item-2': 2});
      expect(restored.receivedQuantities, {'item-1': 3});
      expect(restored.status, 'IN_TRANSIT');
      expect(restored.createdByRole, 'Manager');
      expect(restored.senderStockDeducted, isTrue);
      expect(restored.lastActionAt, createdAt);
    });

    test(
      'stock adjustment round-trips application audit and reads legacy JSON',
      () {
        final adjustment = app.StockAdjustment(
          id: 'adjust-1',
          storeId: 'branch-a',
          productId: 'item-1',
          previousQuantity: 8,
          adjustmentQuantity: -2,
          newQuantity: 6,
          reasonId: 'damage',
          status: 'APPLIED',
          createdByName: 'Sam',
          createdByRole: 'Owner',
          createdAt: DateTime.utc(2026, 2, 3),
          appliedAt: DateTime.utc(2026, 2, 3, 1),
        );
        final restored = app.StockAdjustment.fromJson(adjustment.toJson());
        expect(restored.newQuantity, 6);
        expect(restored.createdByName, 'Sam');
        expect(restored.appliedAt, DateTime.utc(2026, 2, 3, 1));

        final legacy = app.StockAdjustment.fromJson({
          'id': 'old',
          'storeId': 'branch-a',
          'productId': 'item-1',
          'previousQuantity': 1,
          'adjustmentQuantity': 2,
          'newQuantity': 3,
          'reasonId': 'count',
        });
        expect(legacy.status, 'DRAFT');
        expect(legacy.createdByName, isEmpty);
      },
    );

    test('reconciliation lines and timestamps round-trip', () {
      final date = DateTime.utc(2026, 4, 5, 6, 7);
      final reconciliation = app.StockReconciliation(
        id: 'recon-1',
        storeId: 'branch-a',
        lines: [
          app.StockReconciliationLine(
            productId: 'item-1',
            systemQuantity: 10,
            countedQuantity: 9,
            reasonId: 'damage',
            notes: 'One unit damaged',
          ),
        ],
        createdByName: 'Taylor',
        createdByRole: 'Supervisor',
        createdAt: date,
        appliedAt: date,
      );
      final restored = app.StockReconciliation.fromJson(
        reconciliation.toJson(),
      );
      expect(restored.lines.single.variance, -1);
      expect(restored.lines.single.notes, 'One unit damaged');
      expect(restored.createdByRole, 'Supervisor');
      expect(restored.appliedAt, date);
    });
  });
}
