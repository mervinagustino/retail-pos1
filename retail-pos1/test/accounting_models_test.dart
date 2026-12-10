import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/accounting_models.dart';

void main() {
  group('Accounting journal models', () {
    test(
      'standard account chart has distinct codes and valid account types',
      () {
        final codes = AccountingAccount.chart
            .map((account) => account.code)
            .toList();
        expect(codes.toSet(), hasLength(codes.length));
        expect(AccountingAccount.byCode('1000')?.name, 'Cash on Hand');
        expect(AccountingAccount.byCode('2000')?.normalBalance, 'CREDIT');
        expect(AccountingAccount.byCode('unknown'), isNull);
      },
    );

    test('journal is balanced only when positive debits equal credits', () {
      final entry = AccountingJournalEntry(
        id: 'journal-1',
        storeId: 'store-1',
        entryNumber: 'JE-1',
        entryDate: DateTime(2026, 11, 16),
        memo: 'Opening cash',
        lines: [
          AccountingJournalLine(
            accountCode: '1000',
            accountName: 'Cash on Hand',
            debit: 125,
          ),
          AccountingJournalLine(
            accountCode: '3000',
            accountName: "Owner's Equity",
            credit: 125,
          ),
        ],
      );
      expect(entry.isBalanced, isTrue);
      entry.lines.last.credit = 124.99;
      expect(entry.isBalanced, isFalse);
      entry.lines.last.credit = 0;
      expect(entry.isBalanced, isFalse);
    });

    test(
      'entry, posting audit, and reversal links survive JSON round-trip',
      () {
        final entry = AccountingJournalEntry(
          id: 'journal-2',
          storeId: 'store-2',
          entryNumber: 'JE-2',
          entryDate: DateTime(2026, 11, 16),
          memo: 'Cash sale',
          reference: 'POS-RECEIPT-2',
          status: 'REVERSED',
          createdBy: 'Owner',
          createdAt: DateTime(2026, 11, 16, 10),
          updatedAt: DateTime(2026, 11, 16, 10, 6),
          postedBy: 'Bookkeeper',
          postedAt: DateTime(2026, 11, 16, 10, 5),
          reversedBy: 'journal-reversal-2',
          lines: [
            AccountingJournalLine(
              accountCode: '1000',
              accountName: 'Cash on Hand',
              debit: 50,
              description: 'Till',
            ),
            AccountingJournalLine(
              accountCode: '4000',
              accountName: 'Sales Revenue',
              credit: 50,
            ),
          ],
        );
        final restored = AccountingJournalEntry.fromJson(entry.toJson());
        expect(restored.status, 'REVERSED');
        expect(restored.storeId, 'store-2');
        expect(restored.reversedBy, 'journal-reversal-2');
        expect(restored.postedBy, 'Bookkeeper');
        expect(restored.updatedAt, DateTime(2026, 11, 16, 10, 6));
        expect(restored.lines.first.description, 'Till');
        expect(restored.isBalanced, isTrue);
      },
    );
  });
}
