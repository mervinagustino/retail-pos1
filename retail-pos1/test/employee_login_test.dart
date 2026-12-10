import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/main.dart';
import 'package:retail_pos_app/warehouse_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState state;

  setUp(() {
    state = AppState();
  });

  tearDown(() async {
    state.posLockTimer?.cancel();
    state.dispose();
    await Future<void>.delayed(Duration.zero);
  });

  test('cashier can sign in with email from the Store Owner portal', () {
    state.employees.add(
      Employee(
        id: 'employee-cashier-1',
        fullName: 'Casey Cashier',
        assignedStoreId: 's1',
        role: 'Cashier',
        username: 'casey.cashier',
        email: 'casey@example.com',
        password: 'Cashier123!',
      ),
    );

    final signedIn = state.signIn(
      email: 'CASEY@example.com',
      password: 'Cashier123!',
      role: PosAccountRole.storeOwner,
      requestedRoleName: 'Store Owner',
    );

    expect(signedIn, isTrue);
    expect(state.currentRoleName, 'Cashier');
    expect(state.currentStore?.id, 's1');
    expect(state.hasPermission('POS_REGISTER'), isTrue);
    expect(state.hasPermission('ACCESS_ROLES'), isFalse);
  });

  test('seeded Admin credentials authenticate with the Admin role', () {
    expect(
      state.signIn(
        email: PosDemoAccounts.adminEmail,
        password: PosDemoAccounts.adminPassword,
        role: PosAccountRole.admin,
        requestedRoleName: 'Admin',
      ),
      isTrue,
    );
    expect(state.currentUser?.isAdmin, isTrue);
    expect(state.currentRoleName, 'Admin');
  });

  test('Admin app accepts Superadmin credentials through Admin selector', () {
    state.adminAccounts.add(
      AdminAccount(
        id: 'admin-super-1',
        fullName: 'Sam Superadmin',
        email: 'super@example.com',
        username: 'superadmin',
        password: 'SuperSecure123!',
        roleName: 'Superadmin',
      ),
    );
    expect(
      state.signIn(
        email: 'superadmin',
        password: 'SuperSecure123!',
        role: PosAccountRole.admin,
        requestedRoleName: 'Admin',
      ),
      isTrue,
    );
    expect(state.currentRoleName, 'Superadmin');
  });

  test(
    'universal office stock transfers to another owner registered branch',
    () {
      expect(
        state.signIn(
          email: PosDemoAccounts.ownerEmail,
          password: PosDemoAccounts.ownerPassword,
          role: PosAccountRole.storeOwner,
        ),
        isTrue,
      );
      expect(state.products, isNotEmpty);
      final product = state.products.first;
      final office = Warehouse(
        id: 'universal-office-test',
        storeId: '*',
        name: 'Universal Stockroom',
        facilityType: 'OFFICE',
        isUniversal: true,
        quantities: {product.id: 9},
      );
      state.warehouses.add(office);
      state.stores.add(
        Store(
          id: 'other-owner-branch',
          name: 'Other Owner Branch',
          address: '',
          phone: '',
          ownerId: 'other-owner',
        ),
      );
      product.setStockForStore('other-owner-branch', 2);

      expect(
        state.transferWarehouseItems(
          warehouseId: office.id,
          destinationStoreId: 'other-owner-branch',
          quantities: {product.id: 4},
        ),
        isTrue,
      );
      expect(office.quantityFor(product.id), 5);
      expect(product.stockForStore('other-owner-branch'), 6);
      expect(state.warehouseMovements, isNotEmpty);
      expect(
        state.warehouseMovements.last.destinationStoreId,
        'other-owner-branch',
      );
    },
  );

  test('Admin login rejects a mismatched Owner account type', () {
    expect(
      state.signIn(
        email: PosDemoAccounts.adminEmail,
        password: PosDemoAccounts.adminPassword,
        role: PosAccountRole.storeOwner,
        requestedRoleName: 'Store Owner',
      ),
      isFalse,
    );
    expect(state.currentUser, isNull);
  });

  test(
    'manager can sign in with username and receives manager permissions',
    () {
      state.employees.add(
        Employee(
          id: 'employee-manager-1',
          fullName: 'Morgan Manager',
          assignedStoreId: 's2',
          role: 'Manager',
          username: 'morgan.manager',
          password: 'Manager123!',
        ),
      );

      final signedIn = state.signIn(
        email: 'MORGAN.MANAGER',
        password: 'Manager123!',
        role: PosAccountRole.storeOwner,
        requestedRoleName: 'Store Owner',
      );

      expect(signedIn, isTrue);
      expect(state.currentRoleName, 'Manager');
      expect(state.currentStore?.id, 's2');
      expect(state.hasPermission('ACCESS_ROLES'), isTrue);
    },
  );

  test(
    'employee cannot sign in with a wrong password or missing store assignment',
    () {
      state.employees.add(
        Employee(
          id: 'employee-invalid-store',
          fullName: 'Unassigned Staff',
          assignedStoreId: 'missing-store',
          role: 'Cashier',
          username: 'unassigned.staff',
          password: 'Cashier123!',
        ),
      );

      expect(
        state.signIn(
          email: 'unassigned.staff',
          password: 'WrongPassword!',
          role: PosAccountRole.storeOwner,
          requestedRoleName: 'Store Owner',
        ),
        isFalse,
      );
      expect(
        state.signIn(
          email: 'unassigned.staff',
          password: 'Cashier123!',
          role: PosAccountRole.storeOwner,
          requestedRoleName: 'Store Owner',
        ),
        isFalse,
      );
      expect(state.currentUser, isNull);
      expect(state.currentStore, isNull);
    },
  );
}
