import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/accounting_models.dart';
import 'package:retail_pos_app/main.dart' as pos;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('POS sale tax is separated from sales revenue in journal lines', () {
    final settlementAccount = AccountingAccount.byCode('1000');
    expect(settlementAccount, isNotNull);

    final sale = pos.SaleRecord(
      id: 'receipt-taxed',
      createdAt: DateTime(2026, 12, 8),
      storeId: 'branch-1',
      cashierName: 'Cashier',
      total: 112,
      paymentType: 'CASH',
      taxTotal: 12,
    );

    final lines = pos.buildSaleAccountingLines(
      sale: sale,
      settlementAccount: settlementAccount!,
    );

    expect(lines.map((line) => line.accountCode).toList(), [
      '1000',
      '4000',
      '2100',
    ]);
    expect(lines[0].debit, 112);
    expect(lines[1].credit, 100);
    expect(lines[2].credit, 12);
    expect(lines.fold<double>(0, (sum, line) => sum + line.debit), 112);
    expect(lines.fold<double>(0, (sum, line) => sum + line.credit), 112);
  });

  test('legacy POS sale without tax remains a balanced revenue journal', () {
    final settlementAccount = AccountingAccount.byCode('1000');
    expect(settlementAccount, isNotNull);

    final sale = pos.SaleRecord(
      id: 'receipt-legacy',
      createdAt: DateTime(2026, 12, 8),
      storeId: 'branch-1',
      cashierName: 'Cashier',
      total: 80,
      paymentType: 'CASH',
    );

    final lines = pos.buildSaleAccountingLines(
      sale: sale,
      settlementAccount: settlementAccount!,
    );

    expect(lines, hasLength(2));
    expect(lines.first.accountCode, '1000');
    expect(lines.first.debit, 80);
    expect(lines.last.accountCode, '4000');
    expect(lines.last.credit, 80);
    expect(
      lines.fold<double>(0, (sum, line) => sum + line.debit),
      lines.fold<double>(0, (sum, line) => sum + line.credit),
    );
  });
}
