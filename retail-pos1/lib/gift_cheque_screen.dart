import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'gift_cheque_models.dart';
import 'main.dart';

class GiftChequeScreen extends StatefulWidget {
  const GiftChequeScreen({super.key});
  @override
  State<GiftChequeScreen> createState() => _GiftChequeScreenState();
}

class _GiftChequeScreenState extends State<GiftChequeScreen> {
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _issue(BuildContext context, AppState state) async {
    final amount = TextEditingController();
    final customer = TextEditingController();
    final validity = TextEditingController(text: '12');
    var targetStoreId = state.currentStore?.id ?? '__ALL__';
    final form = await showDialog<(double, String, int, String)?>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Issue gift cheque'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: targetStoreId,
                decoration: const InputDecoration(labelText: 'Issue for'),
                items: [
                  const DropdownMenuItem(
                    value: '__ALL__',
                    child: Text('All stores / branches'),
                  ),
                  ...state.ownerStores.map(
                    (store) => DropdownMenuItem(
                      value: store.id,
                      child: Text(store.name),
                    ),
                  ),
                ],
                onChanged: (value) => targetStoreId = value ?? targetStoreId,
              ),
              TextField(
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Value',
                  prefixText: '₱ ',
                ),
              ),
              TextField(
                controller: customer,
                decoration: const InputDecoration(
                  labelText: 'Customer name (optional)',
                ),
              ),
              TextField(
                controller: validity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Validity in months',
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Unused balance remains on the cheque and is not refunded in cash.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(amount.text.trim());
              final months = int.tryParse(validity.text.trim());
              if (value != null &&
                  value > 0 &&
                  months != null &&
                  months > 0 &&
                  months <= 60) {
                Navigator.pop(dialogContext, (
                  value,
                  customer.text.trim(),
                  months,
                  targetStoreId == '__ALL__' ? '*' : targetStoreId,
                ));
              }
            },
            child: const Text('Issue'),
          ),
        ],
      ),
    );
    amount.dispose();
    customer.dispose();
    validity.dispose();
    if (form == null || !context.mounted) return;
    final ok = state.issueGiftCheque(
      value: form.$1,
      customerName: form.$2,
      validityMonths: form.$3,
      targetStoreId: form.$4,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Gift cheque issued and synchronized.'
              : 'Could not issue the cheque. Check permission and value.',
        ),
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    AppState state,
    GiftCheque cheque,
  ) async {
    final name = TextEditingController(text: cheque.customerName);
    final number = TextEditingController(text: cheque.number);
    final hasRedemptions = state.giftChequeRedemptions.any(
      (entry) => entry.chequeId == cheque.id,
    );
    var expiry = cheque.expiresAt;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Edit issue details'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: number,
                decoration: const InputDecoration(
                  labelText: 'Gift cheque number',
                ),
              ),
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Customer name'),
              ),
              if (!hasRedemptions) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final chosen = await showDatePicker(
                      context: context,
                      initialDate: expiry.isBefore(DateTime.now())
                          ? DateTime.now()
                          : expiry,
                      firstDate: DateTime.now(),
                      lastDate: DateTime.now().add(
                        const Duration(days: 365 * 10),
                      ),
                    );
                    if (chosen != null) setDialogState(() => expiry = chosen);
                  },
                  icon: const Icon(Icons.calendar_month),
                  label: Text(
                    'Expires ${expiry.toLocal().toString().substring(0, 10)}',
                  ),
                ),
              ] else
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Expiry is locked because this cheque has redemption history.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              const SizedBox(height: 8),
              const Text(
                'Issued value, remaining balance, and redemption history cannot be edited. Number changes are blocked once redeemed.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    final updatedName = name.text.trim();
    final updatedNumber = number.text.trim();
    name.dispose();
    number.dispose();
    if (result != true || !context.mounted) return;
    final updated = GiftCheque(
      id: cheque.id,
      number: updatedNumber,
      originalValue: cheque.originalValue,
      remainingBalance: cheque.remainingBalance,
      issuedAt: cheque.issuedAt,
      expiresAt: hasRedemptions ? cheque.expiresAt : expiry,
      issuedBy: cheque.issuedBy,
      storeId: cheque.storeId,
      customerName: updatedName,
      status: cheque.status,
      barcode: updatedNumber,
    );
    final ok = state.updateGiftCheque(updated);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? 'Issue details updated and synchronized.' : 'Could not update cheque details; permission or validation failed.',
        ),
      ),
    );
  }

  Future<void> _exportPdf(
    BuildContext context,
    AppState state,
    GiftCheque cheque,
  ) async {
    try {
      final document = pw.Document();
      final barcodeData = cheque.barcode.isEmpty
          ? cheque.number
          : cheque.barcode;
      document.addPage(
        pw.Page(
          build: (page) => pw.Center(
            child: pw.Container(
              padding: const pw.EdgeInsets.all(30),
              decoration: pw.BoxDecoration(border: pw.Border.all(width: 2)),
              child: pw.Column(
                mainAxisAlignment: pw.MainAxisAlignment.center,
                children: [
                  pw.Text(
                    'GIFT CHEQUE',
                    style: pw.TextStyle(
                      fontSize: 24,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 20),
                  pw.Text(
                    cheque.number,
                    style: const pw.TextStyle(fontSize: 18),
                  ),
                  pw.SizedBox(height: 12),
                  pw.Text('Value: ₱${cheque.originalValue.toStringAsFixed(2)}'),
                  pw.Text(
                    'Remaining balance: ₱${cheque.remainingBalance.toStringAsFixed(2)}',
                  ),
                  if (cheque.customerName.isNotEmpty)
                    pw.Text('Customer: ${cheque.customerName}'),
                  pw.Text(
                    'Expires: ${cheque.expiresAt.toLocal().toString().substring(0, 10)}',
                  ),
                  pw.SizedBox(height: 20),
                  pw.BarcodeWidget(
                    barcode: pw.Barcode.qrCode(),
                    data: barcodeData,
                    width: 110,
                    height: 110,
                  ),
                  pw.SizedBox(height: 14),
                  pw.BarcodeWidget(
                    barcode: pw.Barcode.code128(),
                    data: barcodeData,
                    width: 250,
                    height: 55,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final directory = await getApplicationDocumentsDirectory();
      final exportDirectory = Directory('${directory.path}/RetailPOS/exports');
      await exportDirectory.create(recursive: true);
      final file = File(
        '${exportDirectory.path}/gift_cheque_${cheque.number}_${DateTime.now().millisecondsSinceEpoch}.pdf',
      );
      await file.writeAsBytes(await document.save(), flush: true);
      if (!context.mounted) return;
      final saveExternally = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('PDF exported'),
          content: Text(
            'Saved an internal copy to ${file.path}. Save another copy to shared storage?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Done'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save externally'),
            ),
          ],
        ),
      );
      if (saveExternally == true && context.mounted) {
        final destination = await state.saveReportToExternalStorage(file);
        if (context.mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                destination == null
                    ? 'Internal PDF copy saved; external save was cancelled.'
                    : 'PDF saved to $destination',
              ),
            ),
          );
      } else if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Internal PDF copy saved.')),
        );
      }
    } catch (error) {
      if (context.mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not export PDF: $error')));
    }
  }

  Future<void> _changeStatus(
    BuildContext context,
    AppState state,
    String id,
    String status,
  ) async {
    if (status == 'VOID') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Void gift cheque?'),
          content: const Text(
            'This prevents the remaining balance from being used. You may reactivate it later if it still has value.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Void cheque'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    final ok = state.setGiftChequeStatus(id, status);
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Gift cheque updated and synchronized.'
                : 'Gift cheque status could not be changed.',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final storeId = state.currentStore?.id;
    final query = search.text.trim().toLowerCase();
    final cheques =
        state.giftCheques
            .where(
              (cheque) =>
                  (cheque.storeId == '*' || cheque.storeId == storeId) &&
                  (query.isEmpty ||
                      cheque.number.toLowerCase().contains(query) ||
                      cheque.customerName.toLowerCase().contains(query)),
            )
            .toList()
          ..sort((a, b) => b.issuedAt.compareTo(a.issuedAt));
    final redemptions =
        state.giftChequeRedemptions
            .where(
              (entry) =>
                  entry.storeId == storeId &&
                  (query.isEmpty ||
                      entry.chequeNumber.toLowerCase().contains(query) ||
                      entry.cashierName.toLowerCase().contains(query) ||
                      entry.saleId.toLowerCase().contains(query)),
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final canManage = state.hasPermission('GIFT_CHEQUES');
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Gift Cheques'),
          actions: [
            if (canManage)
              IconButton(
                onPressed: () => _issue(context, state),
                icon: const Icon(Icons.add_card),
                tooltip: 'Issue gift cheque',
              ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Cheques', icon: Icon(Icons.card_giftcard)),
              Tab(text: 'Redemptions', icon: Icon(Icons.receipt_long)),
            ],
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Search cheque, customer, receipt, or cashier',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  cheques.isEmpty
                      ? const Center(
                          child: Text('No gift cheques found for this branch.'),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 12),
                          itemCount: cheques.length,
                          itemBuilder: (context, index) {
                            final cheque = cheques[index];
                            final expired = !DateTime.now().isBefore(
                              cheque.expiresAt,
                            );
                            final shownStatus =
                                expired && cheque.status == 'ACTIVE'
                                ? 'EXPIRED'
                                : cheque.status;
                            return Card(
                              margin: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 5,
                              ),
                              child: ListTile(
                                leading: SizedBox(
                                  width: 58,
                                  height: 58,
                                  child: QrImageView(
                                    data: cheque.barcode.isEmpty
                                        ? cheque.number
                                        : cheque.barcode,
                                  ),
                                ),
                                title: Text(
                                  '${cheque.number} • ₱${cheque.remainingBalance.toStringAsFixed(2)} remaining',
                                ),
                                subtitle: Text(
                                  '$shownStatus • issued ₱${cheque.originalValue.toStringAsFixed(2)} • expires ${cheque.expiresAt.toLocal().toString().substring(0, 10)}${cheque.customerName.isEmpty ? '' : ' • ${cheque.customerName}'}\nIssued by ${cheque.issuedBy}',
                                ),
                                isThreeLine: true,
                                trailing: canManage
                                    ? PopupMenuButton<String>(
                                        onSelected: (action) {
                                          if (action == 'EDIT')
                                            _edit(context, state, cheque);
                                          else if (action == 'PDF')
                                            _exportPdf(context, state, cheque);
                                          else
                                            _changeStatus(
                                              context,
                                              state,
                                              cheque.id,
                                              action,
                                            );
                                        },
                                        itemBuilder: (_) => [
                                          const PopupMenuItem(
                                            value: 'PDF',
                                            child: Text('Export PDF'),
                                          ),
                                          const PopupMenuItem(
                                            value: 'EDIT',
                                            child: Text('Edit issue details'),
                                          ),
                                          if (cheque.status != 'VOID')
                                            const PopupMenuItem(
                                              value: 'VOID',
                                              child: Text('Void'),
                                            ),
                                          if (cheque.status == 'VOID' &&
                                              cheque.remainingBalance > 0 &&
                                              !expired)
                                            const PopupMenuItem(
                                              value: 'ACTIVE',
                                              child: Text('Reactivate'),
                                            ),
                                        ],
                                      )
                                    : IconButton(
                                        onPressed: () =>
                                            _exportPdf(context, state, cheque),
                                        icon: const Icon(Icons.picture_as_pdf),
                                        tooltip: 'Export PDF',
                                      ),
                              ),
                            );
                          },
                        ),
                  redemptions.isEmpty
                      ? const Center(
                          child: Text(
                            'No redemptions recorded for this branch.',
                          ),
                        )
                      : ListView.builder(
                          itemCount: redemptions.length,
                          itemBuilder: (_, index) {
                            final entry = redemptions[index];
                            return ListTile(
                              leading: const Icon(Icons.payments_outlined),
                              title: Text(
                                '${entry.chequeNumber} • ₱${entry.amount.toStringAsFixed(2)}',
                              ),
                              subtitle: Text(
                                'Receipt ${entry.saleId} • ${entry.createdAt.toLocal()}\nCashier: ${entry.cashierName}',
                              ),
                            );
                          },
                        ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(
                'To redeem, select Gift Cheque as the tender at POS and scan or enter the cheque number. The POS validates status, expiry, and available balance, then records the sale and redemption.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
