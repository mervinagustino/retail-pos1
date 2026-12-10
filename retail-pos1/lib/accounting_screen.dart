import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'accounting_models.dart';
import 'main.dart' show AppState;

class AccountingScreen extends StatefulWidget {
  const AccountingScreen({super.key});

  @override
  State<AccountingScreen> createState() => _AccountingScreenState();
}

class _AccountingScreenState extends State<AccountingScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final TextEditingController _search = TextEditingController();
  DateTimeRange? _range;

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (state.isAdmin || !state.hasPermission('ACCOUNTING')) {
      return const Scaffold(
        body: Center(
          child: Text('Accounting access is not available for this account.'),
        ),
      );
    }
    final entries =
        state.accountingJournalEntries
            .where((entry) => entry.storeId == state.currentStore?.id)
            .where((entry) {
              final query = _search.text.trim().toLowerCase();
              final matches =
                  query.isEmpty ||
                  '${entry.entryNumber} ${entry.memo} ${entry.reference} ${entry.status}'
                      .toLowerCase()
                      .contains(query);
              final range = _range;
              final date = entry.entryDate;
              final matchesDate =
                  range == null ||
                  (!date.isBefore(
                        DateTime(
                          range.start.year,
                          range.start.month,
                          range.start.day,
                        ),
                      ) &&
                      !date.isAfter(
                        DateTime(
                          range.end.year,
                          range.end.month,
                          range.end.day,
                          23,
                          59,
                          59,
                        ),
                      ));
              return matches && matchesDate;
            })
            .toList()
          ..sort((a, b) => b.entryDate.compareTo(a.entryDate));
    final posted = entries.where(
      (entry) => entry.status == 'POSTED' || entry.status == 'REVERSED',
    );
    final debitTotal = posted.fold<double>(
      0,
      (sum, entry) => sum + entry.totalDebit,
    );
    final creditTotal = posted.fold<double>(
      0,
      (sum, entry) => sum + entry.totalCredit,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Accounting journal'),
        actions: [
          IconButton(
            tooltip: 'Create reviewable drafts from POS sales, refunds, and supplier invoices',
            onPressed: () => _importTransactions(state),
            icon: const Icon(Icons.playlist_add),
          ),
          IconButton(
            tooltip: 'Export journal CSV',
            onPressed: entries.isEmpty ? null : () => _exportCsv(entries),
            icon: const Icon(Icons.download),
          ),
          IconButton(
            tooltip: 'Filter dates',
            onPressed: _selectRange,
            icon: const Icon(Icons.date_range),
          ),
          if (_range != null)
            IconButton(
              tooltip: 'Clear date filter',
              onPressed: () => setState(() => _range = null),
              icon: const Icon(Icons.filter_alt_off),
            ),
        ],
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabs: const [
            Tab(text: 'Journal entries', icon: Icon(Icons.menu_book)),
            Tab(text: 'Accounts & balances', icon: Icon(Icons.account_balance)),
            Tab(text: 'Trial balance', icon: Icon(Icons.balance)),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editEntry(state),
        icon: const Icon(Icons.add),
        label: const Text('New journal entry'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                _metric('Posted debits', debitTotal),
                _metric('Posted credits', creditTotal),
                Chip(
                  label: Text(
                    '${entries.length} entries • ${state.currentStore?.name ?? 'Branch'}',
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _entryList(state, entries),
                _accountList(entries),
                _trialBalance(entries),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, double amount) => Chip(
    avatar: const Icon(Icons.payments_outlined, size: 18),
    label: Text('$label: ${amount.toStringAsFixed(2)}'),
  );

  Widget _entryList(AppState state, List<AccountingJournalEntry> entries) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            controller: _search,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search number, memo, reference or status',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? const Center(child: Text('No journal entries match this view.'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 88),
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    final canEdit = entry.status == 'DRAFT';
                    return Card(
                      child: ExpansionTile(
                        leading: CircleAvatar(
                          child: Text(entry.status.substring(0, 1)),
                        ),
                        title: Text('${entry.entryNumber} • ${entry.memo}'),
                        subtitle: Text(
                          '${entry.entryDate.toLocal().toString().split(' ').first} • ${entry.status} • Dr ${entry.totalDebit.toStringAsFixed(2)} / Cr ${entry.totalCredit.toStringAsFixed(2)}${entry.reference.isEmpty ? '' : ' • Ref ${entry.reference}'}',
                        ),
                        children: [
                          for (final line in entry.lines)
                            ListTile(
                              dense: true,
                              title: Text(
                                '${line.accountCode} • ${line.accountName}',
                              ),
                              subtitle: Text(line.description),
                              trailing: Text(
                                'Dr ${line.debit.toStringAsFixed(2)}   Cr ${line.credit.toStringAsFixed(2)}',
                              ),
                            ),
                          if (entry.status == 'POSTED')
                            ListTile(
                              title: Text(
                                'Posted by ${entry.postedBy} • ${entry.postedAt?.toLocal() ?? '—'}',
                              ),
                              leading: const Icon(Icons.verified),
                            ),
                          OverflowBar(
                            children: [
                              if (canEdit) ...[
                                TextButton.icon(
                                  onPressed: () => _editEntry(state, entry),
                                  icon: const Icon(Icons.edit),
                                  label: const Text('Edit draft'),
                                ),
                                TextButton.icon(
                                  onPressed: () => _confirmDelete(state, entry),
                                  icon: const Icon(Icons.delete_outline),
                                  label: const Text('Delete draft'),
                                ),
                                FilledButton.icon(
                                  onPressed:
                                      entry.isBalanced &&
                                          entry.lines.length >= 2
                                      ? () => _post(state, entry)
                                      : null,
                                  icon: const Icon(Icons.publish),
                                  label: const Text('Post entry'),
                                ),
                              ],
                              if (entry.status == 'POSTED')
                                TextButton.icon(
                                  onPressed: () => _reverse(state, entry),
                                  icon: const Icon(Icons.undo),
                                  label: const Text('Reverse entry'),
                                ),
                              if (entry.reversalOf.isNotEmpty)
                                const Chip(label: Text('Reversal entry')),
                              if (entry.reversedBy.isNotEmpty)
                                const Chip(label: Text('Reversed')),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _accountList(List<AccountingJournalEntry> entries) {
    final rows = _balances(entries);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
      children: [
        const Text(
          'Standard chart of accounts',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Account balances use posted entries only. Add account mappings to source transactions before enabling automatic posting.',
          ),
        ),
        for (final account in AccountingAccount.chart)
          ListTile(
            leading: CircleAvatar(child: Text(account.code.substring(0, 1))),
            title: Text('${account.code} • ${account.name}'),
            subtitle: Text(
              '${account.type} • normal ${account.normalBalance.toLowerCase()} balance',
            ),
            trailing: Text(rows[account.code]!.toStringAsFixed(2)),
          ),
      ],
    );
  }

  Widget _trialBalance(List<AccountingJournalEntry> entries) {
    final rows = _balances(entries);
    double debits = 0;
    double credits = 0;
    for (final account in AccountingAccount.chart) {
      final balance = rows[account.code] ?? 0;
      if (balance >= 0) {
        if (account.normalBalance == 'DEBIT') {
          debits += balance;
        } else {
          credits += balance;
        }
      } else if (account.normalBalance == 'DEBIT') {
        credits += -balance;
      } else {
        debits += -balance;
      }
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
      children: [
        const Text(
          'Trial balance',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const ListTile(
          title: Text(
            'Only posted journal entries are included. Reversed entries and their reversals offset one another.',
          ),
        ),
        for (final account in AccountingAccount.chart)
          ListTile(
            title: Text('${account.code} • ${account.name}'),
            subtitle: Text(account.type),
            trailing: _trialBalanceColumns(
              rows[account.code] ?? 0,
              account.normalBalance,
            ),
          ),
        const Divider(),
        ListTile(
          title: const Text(
            'Trial balance totals',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          trailing: Text(
            'Dr ${debits.toStringAsFixed(2)} • Cr ${credits.toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        if ((debits - credits).abs() >= 0.005)
          const ListTile(
            leading: Icon(Icons.warning_amber),
            title: Text('Totals are out of balance. Review posted entries.'),
          ),
      ],
    );
  }

  Widget _trialBalanceColumns(double balance, String normalBalance) {
    final isDebit = (balance >= 0) == (normalBalance == 'DEBIT');
    return Text(
      isDebit
          ? 'Dr ${balance.abs().toStringAsFixed(2)}'
          : 'Cr ${balance.abs().toStringAsFixed(2)}',
    );
  }

  Map<String, double> _balances(List<AccountingJournalEntry> entries) {
    final result = {
      for (final account in AccountingAccount.chart) account.code: 0.0,
    };
    for (final entry in entries) {
      if (entry.status != 'POSTED' && entry.status != 'REVERSED') continue;
      for (final line in entry.lines) {
        final account = AccountingAccount.byCode(line.accountCode);
        if (account == null) continue;
        final debitNormal = account.normalBalance == 'DEBIT';
        result[line.accountCode] =
            (result[line.accountCode] ?? 0) +
            (debitNormal ? line.debit - line.credit : line.credit - line.debit);
      }
    }
    return result;
  }

  Future<void> _editEntry(
    AppState state, [
    AccountingJournalEntry? existing,
  ]) async {
    final number = TextEditingController(
      text:
          existing?.entryNumber ??
          'JE-${DateTime.now().millisecondsSinceEpoch}',
    );
    final memo = TextEditingController(text: existing?.memo ?? '');
    final reference = TextEditingController(text: existing?.reference ?? '');
    var date = existing?.entryDate ?? DateTime.now();
    final lines = existing == null
        ? <AccountingJournalLine>[
            AccountingJournalLine(
              accountCode: '1000',
              accountName: 'Cash on Hand',
            ),
            AccountingJournalLine(
              accountCode: '4000',
              accountName: 'Sales Revenue',
            ),
          ]
        : existing.lines
              .map((line) => AccountingJournalLine.fromJson(line.toJson()))
              .toList();
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) {
          final totalDebit = lines.fold<double>(
            0,
            (sum, line) => sum + line.debit,
          );
          final totalCredit = lines.fold<double>(
            0,
            (sum, line) => sum + line.credit,
          );
          return AlertDialog(
            title: Text(
              existing == null
                  ? 'New journal entry'
                  : 'Edit draft ${existing.entryNumber}',
            ),
            content: SizedBox(
              width: 760,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: number,
                      decoration: const InputDecoration(
                        labelText: 'Entry number',
                      ),
                    ),
                    TextField(
                      controller: memo,
                      decoration: const InputDecoration(
                        labelText: 'Description / memo',
                      ),
                    ),
                    TextField(
                      controller: reference,
                      decoration: const InputDecoration(
                        labelText: 'Reference (optional)',
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Journal date: ${date.toLocal().toString().split(' ').first}',
                      ),
                      trailing: const Icon(Icons.calendar_month),
                      onTap: () async {
                        final chosen = await showDatePicker(
                          context: context,
                          initialDate: date,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (chosen != null) setDialog(() => date = chosen);
                      },
                    ),
                    for (var index = 0; index < lines.length; index++)
                      _lineEditor(lines[index], index, lines, setDialog),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setDialog(
                          () => lines.add(
                            AccountingJournalLine(
                              accountCode: AccountingAccount.chart.first.code,
                              accountName: AccountingAccount.chart.first.name,
                            ),
                          ),
                        ),
                        icon: const Icon(Icons.add),
                        label: const Text('Add journal line'),
                      ),
                    ),
                    ListTile(
                      title: Text(
                        'Debits ${totalDebit.toStringAsFixed(2)} • Credits ${totalCredit.toStringAsFixed(2)}',
                      ),
                      subtitle: Text(
                        (totalDebit - totalCredit).abs() < 0.005 &&
                                totalDebit > 0
                            ? 'Balanced'
                            : 'Draft may be saved unbalanced; posting requires equal, positive totals.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  if (number.text.trim().isEmpty ||
                      memo.text.trim().isEmpty ||
                      lines.length < 2)
                    return;
                  final entry = AccountingJournalEntry(
                    id:
                        existing?.id ??
                        'journal-${DateTime.now().microsecondsSinceEpoch}',
                    storeId: state.currentStore?.id ?? '',
                    entryNumber: number.text.trim(),
                    entryDate: date,
                    memo: memo.text.trim(),
                    reference: reference.text.trim(),
                    lines: lines,
                    status: 'DRAFT',
                    createdBy:
                        existing?.createdBy ??
                        state.currentUser?.displayName ??
                        'Owner',
                    createdAt: existing?.createdAt ?? DateTime.now(),
                  );
                  if (state.saveAccountingJournalDraft(entry))
                    Navigator.pop(dialogContext, true);
                },
                child: const Text('Save draft'),
              ),
            ],
          );
        },
      ),
    );
    for (final controller in [number, memo, reference]) {
      controller.dispose();
    }
    if (result == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Journal draft saved.')));
    }
  }

  Widget _lineEditor(
    AccountingJournalLine line,
    int index,
    List<AccountingJournalLine> lines,
    StateSetter setDialog,
  ) => _JournalLineEditor(
    key: ObjectKey(line),
    line: line,
    index: index,
    lines: lines,
    setDialog: setDialog,
  );

  Future<void> _post(AppState state, AccountingJournalEntry entry) async {
    final ok = state.postAccountingJournalEntry(entry.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok ? 'Journal entry posted.' : 'Could not post: check debit/credit balance and draft status.',
          ),
        ),
      );
    }
  }

  Future<void> _reverse(AppState state, AccountingJournalEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reverse posted entry?'),
        content: Text(
          'This creates a new posted entry with debit and credit amounts reversed. ${entry.entryNumber} remains in the audit trail.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Create reversal'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = state.reverseAccountingJournalEntry(entry.id);
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok ? 'Reversal posted.' : 'This entry cannot be reversed.',
          ),
        ),
      );
  }

  Future<void> _confirmDelete(
    AppState state,
    AccountingJournalEntry entry,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete draft?'),
        content: Text(
          'Delete ${entry.entryNumber}? Only drafts can be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) state.deleteAccountingJournalDraft(entry.id);
  }

  Future<void> _selectRange() async {
    final selected = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDateRange: _range,
    );
    if (selected != null) setState(() => _range = selected);
  }

  void _importTransactions(AppState state) {
    final count = state.createAccountingDraftsFromTransactions();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count == 0
              ? 'No new supported transactions to import. Existing source entries are skipped.'
              : '$count balanced transaction draft${count == 1 ? '' : 's'} created. Review and post them when ready.',
        ),
      ),
    );
  }

  Future<void> _exportCsv(List<AccountingJournalEntry> entries) async {
    final rows = <List<dynamic>>[
      [
        'Entry No',
        'Date',
        'Status',
        'Reference',
        'Memo',
        'Account Code',
        'Account',
        'Line Description',
        'Debit',
        'Credit',
      ],
      for (final entry in entries)
        for (final line in entry.lines)
          [
            entry.entryNumber,
            entry.entryDate.toIso8601String(),
            entry.status,
            entry.reference,
            entry.memo,
            line.accountCode,
            line.accountName,
            line.description,
            line.debit.toStringAsFixed(2),
            line.credit.toStringAsFixed(2),
          ],
    ];
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Export accounting journal',
      fileName:
          'accounting_journal_${DateTime.now().millisecondsSinceEpoch}.csv',
      type: FileType.custom,
      allowedExtensions: const ['csv'],
      bytes: Uint8List.fromList(
        const ListToCsvConverter().convert(rows).codeUnits,
      ),
    );
    if (path != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Journal exported: $path')));
    }
  }
}

class _JournalLineEditor extends StatefulWidget {
  const _JournalLineEditor({
    super.key,
    required this.line,
    required this.index,
    required this.lines,
    required this.setDialog,
  });

  final AccountingJournalLine line;
  final int index;
  final List<AccountingJournalLine> lines;
  final StateSetter setDialog;

  @override
  State<_JournalLineEditor> createState() => _JournalLineEditorState();
}

class _JournalLineEditorState extends State<_JournalLineEditor> {
  late final TextEditingController debit;
  late final TextEditingController credit;
  late final TextEditingController description;

  @override
  void initState() {
    super.initState();
    debit = TextEditingController(
      text: widget.line.debit == 0 ? '' : widget.line.debit.toString(),
    );
    credit = TextEditingController(
      text: widget.line.credit == 0 ? '' : widget.line.credit.toString(),
    );
    description = TextEditingController(text: widget.line.description);
  }

  @override
  void dispose() {
    debit.dispose();
    credit.dispose();
    description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue:
                        AccountingAccount.byCode(line.accountCode)?.code ??
                        AccountingAccount.chart.first.code,
                    decoration: InputDecoration(
                      labelText: 'Account • ${line.accountCode}',
                    ),
                    items: AccountingAccount.chart
                        .map(
                          (account) => DropdownMenuItem(
                            value: account.code,
                            child: Text(
                              '${account.code} • ${account.name}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (code) {
                      if (code == null) return;
                      final account = AccountingAccount.byCode(code)!;
                      widget.setDialog(() {
                        line.accountCode = account.code;
                        line.accountName = account.name;
                      });
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'Remove line',
                  onPressed: widget.lines.length <= 2
                      ? null
                      : () => widget.setDialog(
                          () => widget.lines.removeAt(widget.index),
                        ),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ],
            ),
            TextField(
              controller: description,
              decoration: const InputDecoration(
                labelText: 'Line description (optional)',
              ),
              onChanged: (value) => line.description = value,
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: debit,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Debit'),
                    onChanged: (value) => widget.setDialog(() {
                      line.debit = double.tryParse(value) ?? 0;
                      if (line.debit > 0) {
                        line.credit = 0;
                        credit.clear();
                      }
                    }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: credit,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Credit'),
                    onChanged: (value) => widget.setDialog(() {
                      line.credit = double.tryParse(value) ?? 0;
                      if (line.credit > 0) {
                        line.debit = 0;
                        debit.clear();
                      }
                    }),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
