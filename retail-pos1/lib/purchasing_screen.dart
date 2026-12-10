import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'main.dart' show AppState;
import 'purchasing_models.dart';
import 'printer_service.dart';

class PurchasingScreen extends StatefulWidget {
  const PurchasingScreen({super.key});

  @override
  State<PurchasingScreen> createState() => _PurchasingScreenState();
}

class _PurchasingScreenState extends State<PurchasingScreen>
    with SingleTickerProviderStateMixin {
  late final tabs = TabController(length: 3, vsync: this);

  @override
  void dispose() {
    tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Supplier Purchasing'),
        bottom: TabBar(
          controller: tabs,
          tabs: const [
            Tab(text: 'Suppliers'),
            Tab(text: 'Purchase Orders'),
            Tab(text: 'Invoices'),
          ],
        ),
      ),
      body: TabBarView(
        controller: tabs,
        children: [_suppliers(state), _orders(state), _invoices(state)],
      ),
    );
  }

  Widget _page(Widget body, String label, VoidCallback? action) => Column(
    children: [
      Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: action,
            icon: const Icon(Icons.add),
            label: Text(label),
          ),
        ),
      ),
      Expanded(child: body),
    ],
  );

  Widget _suppliers(AppState state) => _page(
    state.suppliers.isEmpty
        ? const Center(child: Text('No suppliers yet.'))
        : ListView(
            children: state.suppliers
                .map(
                  (supplier) => Card(
                    child: ListTile(
                      leading: const Icon(Icons.business),
                      title: Text(supplier.name),
                      subtitle: Text(
                        '${supplier.contactPerson} • ${supplier.phone}\nTerms: ${supplier.paymentTerms}',
                      ),
                      isThreeLine: true,
                      onTap: state.canEditSupplierRecords
                          ? () => _supplierDialog(state, supplier)
                          : null,
                    ),
                  ),
                )
                .toList(),
          ),
    'Add supplier',
    state.canEditSupplierRecords ? () => _supplierDialog(state) : null,
  );

  String _warehouseDescription(AppState state, String id) {
    final warehouse = state.warehouses.where((w) => w.id == id).firstOrNull;
    if (warehouse == null) return id;
    final facility = warehouse.facilityType.replaceAll('_', ' ');
    return '${warehouse.name} • $facility${warehouse.isUniversal ? ' • Universal' : ''}${warehouse.location.isEmpty ? '' : ' • ${warehouse.location}'}';
  }

  Widget _orders(AppState state) => _page(
    state.purchaseOrders.isEmpty
        ? const Center(child: Text('No purchase orders yet.'))
        : ListView(
            children: state.purchaseOrders
                .map(
                  (order) => Card(
                    child: ExpansionTile(
                      title: Text('${order.poNumber} • ${order.supplierName}'),
                      subtitle: Text(
                        '${order.status} • ${order.currency} ${order.total.toStringAsFixed(2)}',
                      ),
                      children: [
                        ListTile(
                          leading: const Icon(Icons.warehouse_outlined),
                          title: Text(
                            'Receiving: ${_warehouseDescription(state, order.receivingWarehouseId)}',
                          ),
                          subtitle: Text(
                            'Receipt: ${order.receiptNumber.isEmpty ? 'Not received yet' : order.receiptNumber}\nReceived by: ${order.receivedBy.isEmpty ? '—' : order.receivedBy} • ${order.receivedAt?.toLocal() ?? '—'}',
                          ),
                          isThreeLine: true,
                        ),
                        for (final line in order.lines)
                          ListTile(
                            title: Text(line.productName),
                            subtitle: Text(
                              'SKU ${line.sku} • Ordered ${line.orderedQuantity} • Received ${line.receivedQuantity} • ${order.currency} ${line.unitCost.toStringAsFixed(2)} • Discount ${line.discountPercent.toStringAsFixed(1)}%',
                            ),
                          ),
                        Wrap(
                          spacing: 6,
                          children: [
                            TextButton.icon(
                              onPressed: () =>
                                  _printPurchaseOrder(state, order),
                              icon: const Icon(Icons.print),
                              label: const Text('Print purchase order'),
                            ),
                            if (order.lines.any(
                              (line) => line.receivedQuantity > 0,
                            ))
                              TextButton.icon(
                                onPressed: () => _printPurchaseOrder(
                                  state,
                                  order,
                                  receivedReceipt: true,
                                ),
                                icon: const Icon(Icons.receipt_long),
                                label: const Text('Print received items'),
                              ),
                            TextButton.icon(
                              onPressed: () => _exportPurchaseOrder(
                                state,
                                order,
                                pdf: false,
                              ),
                              icon: const Icon(Icons.table_view),
                              label: const Text('CSV'),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  _exportPurchaseOrder(state, order, pdf: true),
                              icon: const Icon(Icons.picture_as_pdf),
                              label: const Text('PDF'),
                            ),
                          ],
                        ),
                        OverflowBar(
                          children: [
                            if (state.canTransactWithSuppliers &&
                                order.status == 'DRAFT')
                              TextButton(
                                onPressed: () =>
                                    state.submitPurchaseOrder(order.id),
                                child: const Text('Submit to supplier'),
                              ),
                            if (state.canTransactWithSuppliers &&
                                order.status == 'SUBMITTED')
                              FilledButton(
                                onPressed: () =>
                                    state.approvePurchaseOrder(order.id),
                                child: const Text('Validate and approve'),
                              ),
                            if (state.canTransactWithSuppliers &&
                                (order.status == 'APPROVED' ||
                                    order.status == 'PARTIALLY_RECEIVED'))
                              FilledButton(
                                onPressed: () => _receiveDialog(state, order),
                                child: const Text('Validate and receive'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
    'Create purchase order',
    !state.canTransactWithSuppliers ||
            state.suppliers.isEmpty ||
            !state.warehouses.any(
              (w) =>
                  w.active &&
                  (w.storeId == state.currentStore?.id || w.isUniversal),
            )
        ? null
        : () => _orderDialog(state),
  );

  Widget _invoices(AppState state) => _page(
    state.supplierInvoices.isEmpty
        ? const Center(child: Text('No supplier invoices yet.'))
        : ListView(
            children: state.supplierInvoices
                .map(
                  (invoice) => Card(
                    child: Column(
                      children: [
                        ListTile(
                          title: Text(
                            '${invoice.invoiceNumber} • ${invoice.supplierName}',
                          ),
                          subtitle: Text(
                            '${invoice.status} • Total PHP ${invoice.total.toStringAsFixed(2)} • Balance PHP ${invoice.balance.toStringAsFixed(2)}',
                          ),
                          trailing: invoice.balance <= 0
                              ? const Icon(
                                  Icons.check_circle,
                                  color: Colors.green,
                                )
                              : null,
                        ),
                        Wrap(
                          spacing: 6,
                          children: [
                            if (invoice.balance > 0 &&
                                state.canTransactWithSuppliers)
                              TextButton.icon(
                                onPressed: () => _paymentDialog(state, invoice),
                                icon: const Icon(Icons.payments),
                                label: const Text('Record payment'),
                              ),
                            TextButton.icon(
                              onPressed: () => _printInvoice(state, invoice),
                              icon: const Icon(Icons.print),
                              label: const Text('Print'),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  _exportInvoice(state, invoice, pdf: false),
                              icon: const Icon(Icons.table_view),
                              label: const Text('CSV'),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  _exportInvoice(state, invoice, pdf: true),
                              icon: const Icon(Icons.picture_as_pdf),
                              label: const Text('PDF'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
    'Record supplier invoice',
    !state.canTransactWithSuppliers || state.suppliers.isEmpty
        ? null
        : () => _invoiceDialog(state),
  );

  Future<String?> _saveExport(
    AppState state,
    String filename,
    List<List<dynamic>> rows, {
    required bool pdf,
    required String title,
  }) async {
    try {
      return await _saveExportFile(
        state,
        filename,
        rows,
        pdf: pdf,
        title: title,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Export failed: $error')));
      }
      return null;
    }
  }

  Future<String?> _saveExportFile(
    AppState state,
    String filename,
    List<List<dynamic>> rows, {
    required bool pdf,
    required String title,
  }) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final safeName = filename.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    late Directory exportDirectory;
    try {
      final documents = await getApplicationDocumentsDirectory();
      exportDirectory = Directory(
        '${documents.path}/RetailPOS/purchasing_exports',
      );
    } catch (_) {
      exportDirectory = Directory.systemTemp;
    }
    await exportDirectory.create(recursive: true);
    final file = File(
      '${exportDirectory.path}/${safeName}_$stamp.${pdf ? 'pdf' : 'csv'}',
    );
    if (pdf) {
      final document = pw.Document();
      final headers = rows.isEmpty
          ? <String>[]
          : rows.first.map((value) => value.toString()).toList();
      final normalizedRows = rows.length < 2
          ? <List<String>>[]
          : rows.skip(1).map((row) {
              final values = row.map((value) => value.toString()).toList();
              return List<String>.generate(
                headers.length,
                (index) => index < values.length ? values[index] : '',
              );
            }).toList();
      document.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          build: (_) => [
            pw.Header(level: 0, child: pw.Text(title)),
            pw.TableHelper.fromTextArray(
              headers: headers,
              data: normalizedRows,
              cellStyle: const pw.TextStyle(fontSize: 7),
              headerStyle: const pw.TextStyle(
                fontSize: 7,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
        ),
      );
      await file.writeAsBytes(await document.save(), flush: true);
    } else {
      await file.writeAsString(
        const ListToCsvConverter().convert(rows),
        flush: true,
      );
    }
    final destination = await state.saveReportToExternalStorage(file);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'Save cancelled. Export retained in app storage: ${file.path}'
                : 'Saved to $destination',
          ),
        ),
      );
    }
    return destination;
  }

  Future<void> _exportPurchaseOrder(
    AppState state,
    PurchaseOrder order, {
    required bool pdf,
  }) async {
    List<dynamic> summaryRow(String label, dynamic value) => [
      label,
      ...List<dynamic>.filled(13, ''),
      value,
    ];

    final rows = <List<dynamic>>[
      [
        'PO',
        'Supplier',
        'Order date',
        'Expected date',
        'Status',
        'Warehouse',
        'Currency',
        'Product',
        'SKU',
        'Ordered',
        'Received',
        'Unit cost',
        'Discount %',
        'Tax %',
        'Line total',
      ],
      ...order.lines.map(
        (line) => [
          order.poNumber,
          order.supplierName,
          _fmt(order.orderDate),
          order.expectedDate == null ? '' : _fmt(order.expectedDate!),
          order.status,
          _warehouseDescription(state, order.receivingWarehouseId),
          order.currency,
          line.productName,
          line.sku,
          line.orderedQuantity,
          line.receivedQuantity,
          line.unitCost,
          line.discountPercent,
          line.taxRate,
          line.netSubtotal + line.tax,
        ],
      ),
      summaryRow('Subtotal', order.subtotal),
      summaryRow('Discount', order.discountTotal),
      summaryRow('Tax', order.taxTotal),
      summaryRow('Total', order.total),
      summaryRow('Receipt number', order.receiptNumber),
    ];
    await _saveExport(
      state,
      'purchase_order_${order.poNumber}',
      rows,
      pdf: pdf,
      title: 'Purchase order ${order.poNumber}',
    );
  }

  Future<void> _exportInvoice(
    AppState state,
    SupplierInvoice invoice, {
    required bool pdf,
  }) async {
    final rows = <List<dynamic>>[
      [
        'Invoice',
        'Supplier',
        'Invoice date',
        'Due date',
        'Status',
        'PO reference',
        'Subtotal',
        'Tax',
        'Shipping',
        'Discount',
        'Paid',
        'Balance',
        'Total',
        'Notes',
      ],
      [
        invoice.invoiceNumber,
        invoice.supplierName,
        _fmt(invoice.invoiceDate),
        invoice.dueDate == null ? '' : _fmt(invoice.dueDate!),
        invoice.status,
        invoice.purchaseOrderId,
        invoice.subtotal,
        invoice.tax,
        invoice.shipping,
        invoice.discount,
        invoice.amountPaid,
        invoice.balance,
        invoice.total,
        invoice.notes,
      ],
    ];
    await _saveExport(
      state,
      'supplier_invoice_${invoice.invoiceNumber}',
      rows,
      pdf: pdf,
      title: 'Supplier invoice ${invoice.invoiceNumber}',
    );
  }

  Future<void> _printPurchaseOrder(
    AppState state,
    PurchaseOrder order, {
    bool receivedReceipt = false,
  }) async {
    final store = state.currentStore;
    int quantityFor(PurchaseOrderLine line) =>
        receivedReceipt ? line.receivedQuantity : line.orderedQuantity;
    double ratioFor(PurchaseOrderLine line) => line.orderedQuantity <= 0
        ? 0
        : quantityFor(line) / line.orderedQuantity;
    final subtotal = receivedReceipt
        ? order.lines.fold<double>(
            0,
            (sum, line) => sum + line.subtotal * ratioFor(line),
          )
        : order.subtotal;
    final discount = receivedReceipt
        ? order.lines.fold<double>(
                0,
                (sum, line) => sum + line.discount * ratioFor(line),
              ) +
              (order.subtotal > 0
                  ? order.discount * subtotal / order.subtotal
                  : 0)
        : order.discountTotal;
    final tax = receivedReceipt
        ? order.lines.fold<double>(
            0,
            (sum, line) => sum + line.tax * ratioFor(line),
          )
        : order.taxTotal;
    final receipt = SaleReceipt(
      receiptNumber: receivedReceipt
          ? (order.receiptNumber.isEmpty ? order.poNumber : order.receiptNumber)
          : order.poNumber,
      createdAt: receivedReceipt
          ? (order.receivedAt ?? DateTime.now())
          : order.orderDate,
      storeName: store?.name ?? 'Retail POS',
      storeAddress: store?.address ?? '',
      cashierName: receivedReceipt
          ? order.receivedBy
          : (order.createdBy.isEmpty ? 'Purchasing' : order.createdBy),
      posName: 'PURCHASING',
      lines: order.lines
          .map(
            (line) => ReceiptLine(
              name: '${line.productName} • ${line.sku}',
              quantity: quantityFor(line),
              total: (line.netSubtotal + line.tax) * ratioFor(line),
            ),
          )
          .where((line) => line.quantity > 0)
          .toList(),
      subtotal: subtotal,
      discount: discount,
      loyaltyRedeemed: 0,
      taxTotal: tax,
      total: subtotal - discount + tax,
      currencyCode: order.currency,
      referenceLabel: receivedReceipt ? 'Receiving receipt' : 'Purchase order',
      paymentType: receivedReceipt
          ? 'GOODS RECEIVED • ${order.status}'
          : 'PURCHASE ORDER • ${order.status}',
      templateHeader: receivedReceipt
          ? 'GOODS RECEIVING RECEIPT'
          : 'PURCHASE ORDER ${order.poNumber}',
      templateFooter:
          'Supplier: ${order.supplierName} • ${order.receivingWarehouseId}${receivedReceipt ? ' • Received by ${order.receivedBy}' : ''}',
    );
    final ok = await state.printer.printSaleReceipt(receipt);
    if (mounted && !ok)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(state.printer.message ?? 'Print failed.')),
      );
  }

  Future<void> _printInvoice(AppState state, SupplierInvoice invoice) async {
    final store = state.currentStore;
    final receipt = SaleReceipt(
      receiptNumber: invoice.invoiceNumber,
      createdAt: invoice.invoiceDate,
      storeName: store?.name ?? 'Retail POS',
      storeAddress: store?.address ?? '',
      cashierName: state.currentUser?.displayName ?? 'Purchasing',
      posName: 'PURCHASING',
      lines: [
        ReceiptLine(name: 'Subtotal', quantity: 1, total: invoice.subtotal),
        ReceiptLine(name: 'Tax', quantity: 1, total: invoice.tax),
        ReceiptLine(name: 'Shipping', quantity: 1, total: invoice.shipping),
        ReceiptLine(name: 'Discount', quantity: 1, total: -invoice.discount),
      ],
      subtotal: invoice.subtotal,
      discount: invoice.discount,
      loyaltyRedeemed: 0,
      taxTotal: invoice.tax,
      total: invoice.total,
      paymentType: 'SUPPLIER INVOICE • ${invoice.status}',
      templateHeader: 'SUPPLIER INVOICE',
      templateFooter:
          '${invoice.supplierName} • PO ${invoice.purchaseOrderId} • Due date ${invoice.dueDate == null ? '—' : _fmt(invoice.dueDate!)} • Paid PHP ${invoice.amountPaid.toStringAsFixed(2)} • Due PHP ${invoice.balance.toStringAsFixed(2)}${invoice.notes.trim().isEmpty ? '' : ' • ${invoice.notes.trim()}'}',
      referenceLabel: 'Invoice',
    );
    final ok = await state.printer.printSaleReceipt(receipt);
    if (mounted && !ok)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(state.printer.message ?? 'Print failed.')),
      );
  }

  Future<void> _supplierDialog(AppState state, [Supplier? old]) async {
    if (!state.canEditSupplierRecords) return;
    final name = TextEditingController(text: old?.name ?? '');
    final contact = TextEditingController(text: old?.contactPerson ?? '');
    final phone = TextEditingController(text: old?.phone ?? '');
    final terms = TextEditingController(
      text: old?.paymentTerms ?? 'Due on receipt',
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(old == null ? 'Add supplier' : 'Edit supplier'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              TextField(
                controller: contact,
                decoration: const InputDecoration(labelText: 'Contact person'),
              ),
              TextField(
                controller: phone,
                decoration: const InputDecoration(labelText: 'Phone'),
              ),
              TextField(
                controller: terms,
                decoration: const InputDecoration(labelText: 'Payment terms'),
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
              final saved = state.saveSupplier(
                Supplier(
                  id:
                      old?.id ??
                      'supplier-${DateTime.now().microsecondsSinceEpoch}',
                  name: name.text.trim(),
                  contactPerson: contact.text.trim(),
                  phone: phone.text.trim(),
                  paymentTerms: terms.text.trim(),
                ),
              );
              if (saved) Navigator.pop(dialogContext);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    for (final controller in [name, contact, phone, terms]) {
      controller.dispose();
    }
  }

  Future<DateTime?> _date(BuildContext context, DateTime? initial) =>
      showDatePicker(
        context: context,
        initialDate: initial ?? DateTime.now(),
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
      );

  String _fmt(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Future<void> _orderDialog(AppState state) async {
    final currentStoreId = state.currentStore?.id ?? '';
    final activeWarehouses = state.warehouses
        .where(
          (w) => w.active && (w.storeId == currentStoreId || w.isUniversal),
        )
        .toList();
    if (activeWarehouses.isEmpty || state.suppliers.isEmpty) return;
    final supplier = ValueNotifier<String?>(state.suppliers.first.id);
    final warehouse = ValueNotifier<String?>(activeWarehouses.first.id);
    final orderDate = ValueNotifier<DateTime>(DateTime.now());
    final dueDate = ValueNotifier<DateTime?>(null);
    final number = TextEditingController(
      text: 'PO-${DateTime.now().millisecondsSinceEpoch}',
    );
    final search = TextEditingController();
    final currency = TextEditingController(text: 'PHP');
    final discount = TextEditingController(text: '0');
    final notes = TextEditingController();
    final lines = <PurchaseOrderLine>[];
    final rebuild = ValueNotifier<int>(0);

    void addProduct(dynamic product) {
      if (lines.any((line) => line.productId == product.id)) return;
      lines.add(
        PurchaseOrderLine(
          productId: product.id,
          productName: product.name,
          sku: product.sku,
          orderedQuantity: 1,
          unitCost: product.wholesalePrice,
        ),
      );
      search.clear();
      rebuild.value++;
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('Create purchase order'),
          content: SizedBox(
            width: 650,
            child: SingleChildScrollView(
              child: ValueListenableBuilder<int>(
                valueListenable: rebuild,
                builder: (context, _, __) {
                  final query = search.text.trim().toLowerCase();
                  final matches = query.isEmpty
                      ? const []
                      : state.products
                            .where(
                              (p) => '${p.name} ${p.sku} ${p.barcode}'
                                  .toLowerCase()
                                  .contains(query),
                            )
                            .take(8)
                            .toList();
                  final lineSubtotal = lines.fold<double>(
                    0,
                    (sum, line) => sum + line.netSubtotal,
                  );
                  final orderDiscount = double.tryParse(discount.text) ?? 0;
                  final tax = lines.fold<double>(
                    0,
                    (sum, line) => sum + line.tax,
                  );
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: number,
                        decoration: const InputDecoration(
                          labelText: 'PO number',
                        ),
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: supplier.value,
                        decoration: const InputDecoration(
                          labelText: 'Supplier',
                        ),
                        items: state.suppliers
                            .map(
                              (s) => DropdownMenuItem(
                                value: s.id,
                                child: Text(s.name),
                              ),
                            )
                            .toList(),
                        onChanged: (value) => supplier.value = value,
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: warehouse.value,
                        decoration: const InputDecoration(
                          labelText: 'Receiving warehouse',
                        ),
                        items: activeWarehouses
                            .map(
                              (w) => DropdownMenuItem(
                                value: w.id,
                                child: Text(
                                  '${w.name} • ${w.facilityType.replaceAll('_', ' ')}${w.isUniversal ? ' • Universal' : ''}${w.location.isEmpty ? '' : ' • ${w.location}'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (value) => warehouse.value = value,
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: ValueListenableBuilder<DateTime>(
                              valueListenable: orderDate,
                              builder: (context, date, _) => TextButton.icon(
                                onPressed: () async {
                                  final chosen = await _date(context, date);
                                  if (chosen != null) orderDate.value = chosen;
                                },
                                icon: const Icon(Icons.calendar_today),
                                label: Text('Purchase: ${_fmt(date)}'),
                              ),
                            ),
                          ),
                          Expanded(
                            child: ValueListenableBuilder<DateTime?>(
                              valueListenable: dueDate,
                              builder: (context, date, _) => TextButton.icon(
                                onPressed: () async {
                                  final chosen = await _date(context, date);
                                  if (chosen != null) dueDate.value = chosen;
                                },
                                icon: const Icon(Icons.event),
                                label: Text(
                                  'Due: ${date == null ? 'Select' : _fmt(date)}',
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      TextField(
                        controller: currency,
                        decoration: const InputDecoration(
                          labelText: 'Currency code (for example PHP)',
                        ),
                      ),
                      TextField(
                        controller: search,
                        decoration: const InputDecoration(
                          labelText:
                              'Search or scan product name, SKU, or barcode',
                          prefixIcon: Icon(Icons.search),
                        ),
                        onChanged: (_) => rebuild.value++,
                      ),
                      for (final product in matches)
                        ListTile(
                          dense: true,
                          title: Text(product.name),
                          subtitle: Text(
                            'SKU ${product.sku} • Barcode ${product.barcode}',
                          ),
                          trailing: const Icon(Icons.add),
                          onTap: () => addProduct(product),
                        ),
                      for (final line in lines)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${line.productName} • ${line.sku}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      onPressed: () {
                                        lines.remove(line);
                                        rebuild.value++;
                                      },
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                                  ],
                                ),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    SizedBox(
                                      width: 90,
                                      child: TextFormField(
                                        key: ValueKey('qty-${line.productId}'),
                                        initialValue: '${line.orderedQuantity}',
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Quantity',
                                        ),
                                        onChanged: (value) {
                                          line.orderedQuantity =
                                              int.tryParse(value) ?? 0;
                                          rebuild.value++;
                                        },
                                      ),
                                    ),
                                    SizedBox(
                                      width: 120,
                                      child: TextFormField(
                                        key: ValueKey('cost-${line.productId}'),
                                        initialValue: line.unitCost
                                            .toStringAsFixed(2),
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        decoration: const InputDecoration(
                                          labelText: 'Supplier unit cost',
                                        ),
                                        onChanged: (value) {
                                          line.unitCost =
                                              double.tryParse(value) ?? 0;
                                          rebuild.value++;
                                        },
                                      ),
                                    ),
                                    SizedBox(
                                      width: 100,
                                      child: TextFormField(
                                        key: ValueKey(
                                          'discount-${line.productId}',
                                        ),
                                        initialValue: '${line.discountPercent}',
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        decoration: const InputDecoration(
                                          labelText: 'Discount %',
                                        ),
                                        onChanged: (value) {
                                          line.discountPercent =
                                              double.tryParse(value) ?? 0;
                                          rebuild.value++;
                                        },
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () async {
                                        final chosen = await _date(
                                          context,
                                          line.manufacturingDate,
                                        );
                                        if (chosen != null) {
                                          line.manufacturingDate = chosen;
                                          rebuild.value++;
                                        }
                                      },
                                      child: Text(
                                        'Mfg: ${line.manufacturingDate == null ? 'Set date' : _fmt(line.manufacturingDate!)}',
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  'Line total: ${currency.text} ${line.netSubtotal.toStringAsFixed(2)}',
                                ),
                              ],
                            ),
                          ),
                        ),
                      TextField(
                        controller: discount,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Order discount amount',
                        ),
                        onChanged: (_) => rebuild.value++,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Grand total: ${currency.text} ${(lineSubtotal - orderDiscount + tax).toStringAsFixed(2)}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      TextField(
                        controller: notes,
                        maxLines: 2,
                        decoration: const InputDecoration(labelText: 'Notes'),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final selectedSupplier = state.suppliers
                    .where((s) => s.id == supplier.value)
                    .firstOrNull;
                final parsedDiscount = double.tryParse(discount.text) ?? -1;
                final valid =
                    selectedSupplier != null &&
                    number.text.trim().isNotEmpty &&
                    currency.text.trim().isNotEmpty &&
                    lines.isNotEmpty &&
                    lines.every(
                      (line) =>
                          line.orderedQuantity > 0 &&
                          line.unitCost >= 0 &&
                          line.discountPercent >= 0 &&
                          line.discountPercent <= 100,
                    ) &&
                    parsedDiscount >= 0 &&
                    parsedDiscount <=
                        lines.fold<double>(
                          0,
                          (sum, line) => sum + line.netSubtotal,
                        );
                if (!valid) return;
                final order = PurchaseOrder(
                  id: 'po-${DateTime.now().microsecondsSinceEpoch}',
                  storeId: currentStoreId,
                  supplierId: selectedSupplier.id,
                  supplierName: selectedSupplier.name,
                  poNumber: number.text.trim(),
                  orderDate: orderDate.value,
                  expectedDate: dueDate.value,
                  lines: List.of(lines),
                  receivingWarehouseId: warehouse.value ?? '',
                  currency: currency.text.trim().toUpperCase(),
                  discount: parsedDiscount,
                  notes: notes.text.trim(),
                );
                if (state.savePurchaseOrder(order))
                  Navigator.pop(dialogContext);
              },
              child: const Text('Save to draft'),
            ),
          ],
        ),
      ),
    );
    supplier.dispose();
    warehouse.dispose();
    orderDate.dispose();
    dueDate.dispose();
    for (final controller in [number, search, currency, discount, notes]) {
      controller.dispose();
    }
    rebuild.dispose();
  }

  Future<void> _receiveDialog(AppState state, PurchaseOrder order) async {
    final quantities = {
      for (final line in order.lines)
        line.productId: TextEditingController(
          text: line.remainingQuantity.toString(),
        ),
    };
    final costs = {
      for (final line in order.lines)
        line.productId: TextEditingController(
          text: line.unitCost.toStringAsFixed(2),
        ),
    };
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Validate and receive ${order.poNumber}'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Warehouse: ${_warehouseDescription(state, order.receivingWarehouseId)}',
                ),
                Text(
                  'Receipt number: ${order.receiptNumber.isEmpty ? 'Generated on receipt' : order.receiptNumber}',
                ),
                Text(
                  'Validated by: ${state.currentUser?.displayName ?? 'User'} • ${DateTime.now().toLocal()}',
                ),
                for (final line in order.lines) ...[
                  TextField(
                    controller: quantities[line.productId],
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText:
                          '${line.productName} received quantity (max ${line.remainingQuantity})',
                    ),
                  ),
                  TextField(
                    controller: costs[line.productId],
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText:
                          '${line.productName} validated unit cost (${order.currency})',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final received = <String, int>{};
              final unitCosts = <String, double>{};
              for (final line in order.lines) {
                final quantity =
                    int.tryParse(quantities[line.productId]!.text) ?? 0;
                final cost = double.tryParse(costs[line.productId]!.text) ?? -1;
                if (quantity > 0) {
                  received[line.productId] = quantity;
                  unitCosts[line.productId] = cost;
                }
              }
              if (state.receivePurchaseOrder(
                order.id,
                received,
                unitCosts: unitCosts,
              ))
                Navigator.pop(dialogContext);
            },
            child: const Text('Receive into warehouse'),
          ),
        ],
      ),
    );
    for (final controller in [...quantities.values, ...costs.values]) {
      controller.dispose();
    }
  }

  Future<void> _invoiceDialog(AppState state) async {
    final supplier = ValueNotifier<String?>(state.suppliers.firstOrNull?.id);
    final number = TextEditingController();
    final subtotal = TextEditingController(text: '0');
    final tax = TextEditingController(text: '0');
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Record supplier invoice'),
        content: SingleChildScrollView(
          child: ValueListenableBuilder<String?>(
            valueListenable: supplier,
            builder: (context, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: number,
                  decoration: const InputDecoration(
                    labelText: 'Invoice number',
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: value,
                  items: state.suppliers
                      .map(
                        (s) =>
                            DropdownMenuItem(value: s.id, child: Text(s.name)),
                      )
                      .toList(),
                  onChanged: (next) => supplier.value = next,
                  decoration: const InputDecoration(labelText: 'Supplier'),
                ),
                TextField(
                  controller: subtotal,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Subtotal'),
                ),
                TextField(
                  controller: tax,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Tax'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final selected = state.suppliers
                  .where((s) => s.id == supplier.value)
                  .firstOrNull;
              if (selected == null) return;
              final saved = state.saveSupplierInvoice(
                SupplierInvoice(
                  id: 'invoice-${DateTime.now().microsecondsSinceEpoch}',
                  storeId: state.currentStore?.id ?? '',
                  supplierId: selected.id,
                  supplierName: selected.name,
                  invoiceNumber: number.text.trim(),
                  purchaseOrderId: '',
                  invoiceDate: DateTime.now(),
                  subtotal: double.tryParse(subtotal.text) ?? -1,
                  tax: double.tryParse(tax.text) ?? 0,
                ),
              );
              if (saved) Navigator.pop(dialogContext);
            },
            child: const Text('Save invoice'),
          ),
        ],
      ),
    );
    supplier.dispose();
    for (final controller in [number, subtotal, tax]) {
      controller.dispose();
    }
  }

  Future<void> _paymentDialog(AppState state, SupplierInvoice invoice) async {
    final amount = TextEditingController(
      text: invoice.balance.toStringAsFixed(2),
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Pay ${invoice.invoiceNumber}'),
        content: TextField(
          controller: amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Amount'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (state.recordSupplierPayment(
                invoice.id,
                double.tryParse(amount.text) ?? 0,
              ))
                Navigator.pop(dialogContext);
            },
            child: const Text('Record payment'),
          ),
        ],
      ),
    );
    amount.dispose();
  }
}
