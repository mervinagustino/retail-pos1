class AccountingAccount {
  const AccountingAccount({
    required this.code,
    required this.name,
    required this.type,
    required this.normalBalance,
  });

  final String code;
  final String name;
  final String type;
  final String normalBalance;

  static const List<AccountingAccount> chart = [
    AccountingAccount(
      code: '1000',
      name: 'Cash on Hand',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '1010',
      name: 'Cash in Bank',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '1100',
      name: 'Accounts Receivable',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '1200',
      name: 'Inventory',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '1300',
      name: 'Input Tax',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '1500',
      name: 'Equipment',
      type: 'ASSET',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '2000',
      name: 'Accounts Payable',
      type: 'LIABILITY',
      normalBalance: 'CREDIT',
    ),
    AccountingAccount(
      code: '2100',
      name: 'Taxes Payable',
      type: 'LIABILITY',
      normalBalance: 'CREDIT',
    ),
    AccountingAccount(
      code: '3000',
      name: "Owner's Equity",
      type: 'EQUITY',
      normalBalance: 'CREDIT',
    ),
    AccountingAccount(
      code: '4000',
      name: 'Sales Revenue',
      type: 'REVENUE',
      normalBalance: 'CREDIT',
    ),
    AccountingAccount(
      code: '4100',
      name: 'Other Income',
      type: 'REVENUE',
      normalBalance: 'CREDIT',
    ),
    AccountingAccount(
      code: '5000',
      name: 'Cost of Goods Sold',
      type: 'EXPENSE',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '6000',
      name: 'Operating Expense',
      type: 'EXPENSE',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '6100',
      name: 'Rent Expense',
      type: 'EXPENSE',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '6200',
      name: 'Utilities Expense',
      type: 'EXPENSE',
      normalBalance: 'DEBIT',
    ),
    AccountingAccount(
      code: '6300',
      name: 'Payroll Expense',
      type: 'EXPENSE',
      normalBalance: 'DEBIT',
    ),
  ];

  static AccountingAccount? byCode(String code) =>
      chart.where((account) => account.code == code).firstOrNull;
}

class AccountingJournalLine {
  AccountingJournalLine({
    required this.accountCode,
    required this.accountName,
    this.description = '',
    this.debit = 0,
    this.credit = 0,
  });

  String accountCode;
  String accountName;
  String description;
  double debit;
  double credit;

  Map<String, dynamic> toJson() => {
    'accountCode': accountCode,
    'accountName': accountName,
    'description': description,
    'debit': debit,
    'credit': credit,
  };

  factory AccountingJournalLine.fromJson(Map<String, dynamic> json) =>
      AccountingJournalLine(
        accountCode: (json['accountCode'] ?? '').toString(),
        accountName: (json['accountName'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        debit: (json['debit'] as num?)?.toDouble() ?? 0,
        credit: (json['credit'] as num?)?.toDouble() ?? 0,
      );
}

class AccountingJournalEntry {
  AccountingJournalEntry({
    required this.id,
    required this.storeId,
    required this.entryNumber,
    required this.entryDate,
    required this.memo,
    required this.lines,
    this.reference = '',
    this.status = 'DRAFT',
    this.createdBy = '',
    this.createdAt,
    this.updatedAt,
    this.postedBy = '',
    this.postedAt,
    this.reversalOf = '',
    this.reversedBy = '',
  });

  final String id;
  String storeId;
  String entryNumber;
  DateTime entryDate;
  String memo;
  String reference;
  List<AccountingJournalLine> lines;
  String status;
  String createdBy;
  DateTime? createdAt;
  DateTime? updatedAt;
  String postedBy;
  DateTime? postedAt;
  String reversalOf;
  String reversedBy;

  double get totalDebit => lines.fold(0, (sum, line) => sum + line.debit);
  double get totalCredit => lines.fold(0, (sum, line) => sum + line.credit);
  bool get isBalanced =>
      totalDebit > 0 && (totalDebit - totalCredit).abs() < 0.005;

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'entryNumber': entryNumber,
    'entryDate': entryDate.toIso8601String(),
    'memo': memo,
    'reference': reference,
    'lines': lines.map((line) => line.toJson()).toList(),
    'status': status,
    'createdBy': createdBy,
    'createdAt': createdAt?.toIso8601String(),
    'journalUpdatedAt': updatedAt?.toIso8601String(),
    'postedBy': postedBy,
    'postedAt': postedAt?.toIso8601String(),
    'reversalOf': reversalOf,
    'reversedBy': reversedBy,
  };

  factory AccountingJournalEntry.fromJson(
    Map<String, dynamic> json,
  ) => AccountingJournalEntry(
    id: (json['id'] ?? '').toString(),
    storeId: (json['storeId'] ?? '').toString(),
    entryNumber: (json['entryNumber'] ?? '').toString(),
    entryDate:
        DateTime.tryParse((json['entryDate'] ?? '').toString()) ??
        DateTime.now(),
    memo: (json['memo'] ?? '').toString(),
    reference: (json['reference'] ?? '').toString(),
    lines: (json['lines'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (line) =>
              AccountingJournalLine.fromJson(Map<String, dynamic>.from(line)),
        )
        .toList(),
    status: (json['status'] ?? 'DRAFT').toString(),
    createdBy: (json['createdBy'] ?? '').toString(),
    createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    updatedAt: DateTime.tryParse((json['journalUpdatedAt'] ?? '').toString()),
    postedBy: (json['postedBy'] ?? '').toString(),
    postedAt: DateTime.tryParse((json['postedAt'] ?? '').toString()),
    reversalOf: (json['reversalOf'] ?? '').toString(),
    reversedBy: (json['reversedBy'] ?? '').toString(),
  );
}
