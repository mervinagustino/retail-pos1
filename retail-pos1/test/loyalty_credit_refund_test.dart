import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('customer profile round-trips loyalty, credit, and category', () {
    final customer = Customer(
      id: 'customer-1',
      name: 'Test Customer',
      loyaltyCode: 'LP-001',
      loyaltyPoints: 42.5,
      customerCredit: 125.75,
      rfidCardNumber: 'NFC-01',
      loyaltyCategoryId: 'tier-gold',
      password: 'do-not-sync-this',
    );
    final restored = Customer.fromJson(customer.toJson());
    expect(restored.loyaltyPoints, 42.5);
    expect(restored.customerCredit, 125.75);
    expect(restored.rfidCardNumber, 'NFC-01');
    expect(restored.loyaltyCategoryId, 'tier-gold');

    final cloud = customer.toCloudJson();
    expect(cloud['loyaltyCategoryId'], 'tier-gold');
    expect(cloud.containsKey('password'), isFalse);
    expect(cloud.containsKey('pin'), isFalse);
  });

  test('sale JSON records loyalty, customer, and kiosk order type', () {
    final sale = SaleRecord(
      id: 'receipt-1',
      createdAt: DateTime(2026, 1, 1),
      storeId: 's1',
      cashierName: 'Cashier',
      total: 100,
      paymentType: 'CASH',
      loyaltyRedeemedCash: 20,
      customerCreditUsed: 30,
      customerId: 'customer-1',
      orderType: 'DINE_IN',
      lines: const [
        SaleLineRecord(
          productId: 'product-1',
          productName: 'Weighted product',
          quantity: 1,
          total: 75,
          weightKg: 0.375,
        ),
      ],
    );
    final json = sale.toJson();
    expect(json['loyaltyRedeemedCash'], 20);
    expect(json['customerCreditUsed'], 30);
    expect(json['customerId'], 'customer-1');
    expect(json['orderType'], 'DINE_IN');
    final restored = SaleRecord.fromJson(json);
    expect(restored.orderType, 'DINE_IN');
    expect(restored.lines.single.productId, 'product-1');
    expect(restored.lines.single.weightKg, 0.375);
  });

  test(
    'refunds selected items incrementally without exceeding sold quantity',
    () {
      final state = AppState();
      addTearDown(() async {
        state.posLockTimer?.cancel();
        state.dispose();
        await Future<void>.delayed(Duration.zero);
      });
      state.products.clear();
      state.products.add(
        Product(
          id: 'p1',
          name: 'Item',
          price: 10,
          categoryId: 'c1',
          stock: 0,
          imageUrl: '',
          stockByStore: {'s1': 0},
        ),
      );
      state.sales.add(
        SaleRecord(
          id: 'receipt-refund',
          createdAt: DateTime(2026, 1, 1),
          storeId: 's1',
          cashierName: 'Cashier',
          total: 20,
          paymentType: 'CASH',
          lines: const [
            SaleLineRecord(
              productId: 'p1',
              productName: 'Item',
              quantity: 2,
              total: 20,
            ),
          ],
        ),
      );
      const authorization = RefundAuthorization(
        approverId: 'manager-1',
        approverName: 'Manager',
        approverRole: 'Manager',
        method: 'PIN',
      );

      expect(
        state.refundSale(
          'receipt-refund',
          selectedQuantities: {'p1': 1},
          authorization: authorization,
        ),
        isTrue,
      );
      expect(
        state.products
            .firstWhere((product) => product.id == 'p1')
            .stockForStore('s1'),
        1,
      );
      expect(state.refundedReceiptIds.contains('receipt-refund'), isFalse);
      expect(
        state.refundSale(
          'receipt-refund',
          selectedQuantities: {'p1': 2},
          authorization: authorization,
        ),
        isFalse,
      );
      expect(
        state.refundSale(
          'receipt-refund',
          selectedQuantities: {'p1': 1},
          authorization: authorization,
        ),
        isTrue,
      );
      expect(
        state.products
            .firstWhere((product) => product.id == 'p1')
            .stockForStore('s1'),
        2,
      );
      expect(state.refundedReceiptIds.contains('receipt-refund'), isTrue);
      expect(
        state.refundSale(
          'receipt-refund',
          selectedQuantities: {'p1': 1},
          authorization: authorization,
        ),
        isFalse,
      );
      expect(
        state.refundRecords.map((record) => record.total).toList(),
        [10, 10],
      );
    },
  );

  test('sale rejects loyalty redemption greater than the sale total', () async {
    final state = _stateWithSaleCart();
    addTearDown(() async {
      state.posLockTimer?.cancel();
      state.dispose();
      await Future<void>.delayed(Duration.zero);
    });

    final completed = await state.completeSale(
      paymentType: 'CASH',
      cashPaid: 0,
      loyaltyRedeemedCash: 11,
    );

    expect(completed, isFalse);
    expect(state.cart, hasLength(1));
    expect(state.selectedCustomer?.loyaltyPoints, 100);
  });

  test('sale rejects customer credit as an unsupported split tender', () async {
    final state = _stateWithSaleCart();
    addTearDown(() async {
      state.posLockTimer?.cancel();
      state.dispose();
      await Future<void>.delayed(Duration.zero);
    });

    final completed = await state.completeSale(
      paymentType: 'CASH',
      cashPaid: 5,
      customerCreditUsed: 5,
    );

    expect(completed, isFalse);
    expect(state.cart, hasLength(1));
    expect(state.selectedCustomer?.customerCredit, 100);
  });

  test('sale rejects a non-finite cash tender', () async {
    final state = _stateWithSaleCart();
    addTearDown(() async {
      state.posLockTimer?.cancel();
      state.dispose();
      await Future<void>.delayed(Duration.zero);
    });

    final completed = await state.completeSale(
      paymentType: 'CASH',
      cashPaid: double.infinity,
    );

    expect(completed, isFalse);
    expect(state.cart, hasLength(1));
  });

  test('partial refunds reverse only the matching earned loyalty points', () {
    final state = AppState();
    addTearDown(() async {
      state.posLockTimer?.cancel();
      state.dispose();
      await Future<void>.delayed(Duration.zero);
    });
    final customer = Customer(
      id: 'customer-points',
      name: 'Points Customer',
      loyaltyPoints: 12,
    );
    state.customers
      ..clear()
      ..add(customer);
    state.products.add(
      Product(
        id: 'points-item',
        name: 'Item',
        price: 10,
        categoryId: 'c1',
        stock: 0,
        imageUrl: '',
        stockByStore: {'s1': 0},
      ),
    );
    state.sales.add(
      SaleRecord(
        id: 'receipt-points',
        createdAt: DateTime(2026, 1, 1),
        storeId: 's1',
        cashierName: 'Cashier',
        total: 20,
        paymentType: 'CASH',
        customerId: customer.id,
        loyaltyPointsEarned: 2,
        lines: const [
          SaleLineRecord(
            productId: 'points-item',
            productName: 'Item',
            quantity: 2,
            total: 20,
          ),
        ],
      ),
    );
    const authorization = RefundAuthorization(
      approverId: 'manager-1',
      approverName: 'Manager',
      approverRole: 'Manager',
      method: 'PIN',
    );

    expect(
      state.refundSale(
        'receipt-points',
        selectedQuantities: {'points-item': 1},
        authorization: authorization,
      ),
      isTrue,
    );
    expect(customer.loyaltyPoints, 11);
    expect(state.refundRecords.single.loyaltyPointsReversed, 1);

    expect(
      state.refundSale(
        'receipt-points',
        selectedQuantities: {'points-item': 1},
        authorization: authorization,
      ),
      isTrue,
    );
    expect(customer.loyaltyPoints, 10);
    expect(
      state.refundRecords
          .map((record) => record.loyaltyPointsReversed)
          .toList(),
      [1, 1],
    );
  });
}

AppState _stateWithSaleCart() {
  final state = AppState();
  state.pointsToCashConversionRate = 1;
  state.selectedCustomer = Customer(
    id: 'customer-1',
    name: 'Test Customer',
    loyaltyPoints: 100,
    customerCredit: 100,
  );
  state.cart
    ..clear()
    ..add(
      CartItem(
        product: Product(
          id: 'p1',
          name: 'Item',
          price: 10,
          categoryId: 'c1',
          stock: 2,
          imageUrl: '',
          stockByStore: {'s1': 2, '': 2},
        ),
        quantity: 1,
      ),
    );
  return state;
}
