import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:provider/provider.dart';

import 'main.dart';
import 'purchasing_models.dart';
import 'warehouse_models.dart';

class WarehouseManagementScreen extends StatefulWidget {
  const WarehouseManagementScreen({super.key});

  @override
  State<WarehouseManagementScreen> createState() =>
      _WarehouseManagementScreenState();
}

class _WarehouseManagementScreenState extends State<WarehouseManagementScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _createWarehouse(BuildContext context, AppState state) async {
    final name = TextEditingController();
    final location = TextEditingController();
    var facilityType = 'WAREHOUSE';
    final form = await showDialog<(String, String, String)>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add warehouse'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: facilityType,
              decoration: const InputDecoration(labelText: 'Facility type'),
              items: const [
                DropdownMenuItem(value: 'WAREHOUSE', child: Text('Warehouse')),
                DropdownMenuItem(
                  value: 'OFFICE',
                  child: Text('Office / central stockroom'),
                ),
              ],
              onChanged: (value) => facilityType = value ?? facilityType,
            ),
            TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Warehouse name'),
            ),
            TextField(
              controller: location,
              decoration: const InputDecoration(
                labelText: 'Location / address',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, (
              name.text.trim(),
              location.text.trim(),
              facilityType,
            )),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    name.dispose();
    location.dispose();
    if (form != null && context.mounted) {
      final saved = state.saveWarehouse(
        name: form.$1,
        location: form.$2,
        facilityType: form.$3,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved
                ? 'Warehouse saved and synchronized.'
                : 'Could not save warehouse. Check its name and permissions.',
          ),
        ),
      );
    }
  }

  Future<void> _editWarehouse(
    BuildContext context,
    AppState state,
    Warehouse warehouse,
  ) async {
    final name = TextEditingController(text: warehouse.name);
    final location = TextEditingController(text: warehouse.location);
    final form = await showDialog<(String, String)?>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          'Edit ${warehouse.facilityType == 'OFFICE' ? 'office' : 'warehouse'}',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Facility type and branch scope'),
              subtitle: Text(
                '${warehouse.facilityType == 'OFFICE' ? 'Universal office / stockroom' : 'Branch warehouse'} • ${warehouse.isUniversal ? 'Shared with all branches' : state.currentStore?.name ?? 'Current branch'}',
              ),
            ),
            TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Warehouse name'),
            ),
            TextField(
              controller: location,
              decoration: const InputDecoration(
                labelText: 'Location / address',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, (
              name.text.trim(),
              location.text.trim(),
            )),
            child: const Text('Save changes'),
          ),
        ],
      ),
    );
    name.dispose();
    location.dispose();
    if (form == null || !context.mounted) return;
    final saved = state.updateWarehouse(
      warehouseId: warehouse.id,
      name: form.$1,
      location: form.$2,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Warehouse updated and synchronized.'
              : 'Could not update warehouse. Check its name and permissions.',
        ),
      ),
    );
  }

  Future<void> _viewWarehouse(
    BuildContext context,
    AppState state,
    Warehouse warehouse,
  ) async {
    final stockLines =
        warehouse.quantities.entries.where((entry) => entry.value > 0).toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    final totalUnits = stockLines.fold<int>(
      0,
      (total, entry) => total + entry.value,
    );
    final retailValue = stockLines.fold<double>(0, (total, entry) {
      final product = state.products
          .where((item) => item.id == entry.key)
          .firstOrNull;
      return total + (product?.retailPrice ?? 0) * entry.value;
    });
    final wholesaleValue = stockLines.fold<double>(0, (total, entry) {
      final product = state.products
          .where((item) => item.id == entry.key)
          .firstOrNull;
      return total + (product?.wholesalePrice ?? 0) * entry.value;
    });
    final movements =
        state.warehouseMovements
            .where((movement) => movement.warehouseId == warehouse.id)
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(warehouse.name),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Facility: ${warehouse.facilityType == 'OFFICE' ? 'Office / central stockroom' : 'Warehouse'}',
                ),
                Text(
                  'Scope: ${warehouse.isUniversal ? 'Universal — shared with all branches' : state.stores.where((store) => store.id == warehouse.storeId).firstOrNull?.name ?? warehouse.storeId}',
                ),
                Text(
                  'Location: ${warehouse.location.isEmpty ? 'Not set' : warehouse.location}',
                ),
                Text('Status: ${warehouse.active ? 'Active' : 'Inactive'}'),
                const Divider(),
                Text(
                  'On hand: $totalUnits units across ${stockLines.length} products',
                ),
                Text('Retail value: ${retailValue.toStringAsFixed(2)}'),
                Text('Wholesale value: ${wholesaleValue.toStringAsFixed(2)}'),
                const SizedBox(height: 8),
                Text(
                  'Products',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (stockLines.isEmpty)
                  const ListTile(title: Text('No stock on hand.')),
                ...stockLines.map((entry) {
                  final product = state.products
                      .where((item) => item.id == entry.key)
                      .firstOrNull;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(product?.name ?? 'Unknown product'),
                    subtitle: Text(
                      'SKU ${product?.sku ?? '—'} • Retail ${(product?.retailPrice ?? 0).toStringAsFixed(2)} • Wholesale ${(product?.wholesalePrice ?? 0).toStringAsFixed(2)}',
                    ),
                    trailing: Text('${entry.value}'),
                  );
                }),
                const Divider(),
                Text(
                  'Recent movement history',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (movements.isEmpty)
                  const ListTile(title: Text('No movement history yet.')),
                ...movements.take(20).map((movement) {
                  final product = state.products
                      .where((item) => item.id == movement.productId)
                      .firstOrNull;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${movement.type} • ${product?.name ?? movement.productId}',
                    ),
                    subtitle: Text(
                      '${movement.createdAt.toLocal()} • ${movement.actor}${movement.reference.isEmpty ? '' : ' • ${movement.reference}'}',
                    ),
                    trailing: Text('${movement.quantity}'),
                  );
                }),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _receive(
    BuildContext context,
    AppState state,
    Warehouse warehouse,
  ) async {
    String? productId = state.products.firstOrNull?.id;
    final quantity = TextEditingController();
    final reference = TextEditingController();
    final result = await showDialog<(String, int, String)?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Receive stock into warehouse'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: productId,
                decoration: const InputDecoration(labelText: 'Product'),
                items: state.products
                    .map(
                      (p) => DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          '${p.name} • ${p.sku}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (value) => setDialogState(() => productId = value),
              ),
              TextField(
                controller: quantity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Quantity'),
              ),
              TextField(
                controller: reference,
                decoration: const InputDecoration(
                  labelText: 'Receipt / PO reference (optional)',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final count = int.tryParse(quantity.text.trim());
                if (productId != null && count != null && count > 0)
                  Navigator.pop(dialogContext, (
                    productId!,
                    count,
                    reference.text.trim(),
                  ));
              },
              child: const Text('Receive'),
            ),
          ],
        ),
      ),
    );
    quantity.dispose();
    reference.dispose();
    if (result == null || !context.mounted) return;
    final ok = state.receiveWarehouseStock(
      warehouseId: warehouse.id,
      productId: result.$1,
      quantity: result.$2,
      note: result.$3,
      reference: result.$3,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Warehouse receipt recorded and synchronized.'
              : 'Unable to complete receipt.',
        ),
      ),
    );
  }

  Future<void> _transferPreview(
    BuildContext context,
    AppState state,
    Warehouse warehouse,
  ) async {
    final destinations = state.stores
        .where((s) => s.id != state.currentStore?.id)
        .where(
          (s) =>
              warehouse.isUniversal || s.ownerId == state.currentStore?.ownerId,
        )
        .toList();
    if (destinations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No eligible destination branches found.'),
        ),
      );
      return;
    }
    String destinationId = destinations.first.id;
    final quantities = <String, TextEditingController>{
      for (final p in state.products) p.id: TextEditingController(),
    };
    final note = TextEditingController();
    final productSearch = TextEditingController();
    String assignedRole = state.currentRoleName.isEmpty
        ? 'Warehouse'
        : state.currentRoleName;
    var submitted = false;
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final query = productSearch.text.trim().toLowerCase();
          final visibleProducts = state.products
              .where(
                (p) =>
                    query.isEmpty ||
                    '${p.name} ${p.sku} ${p.barcode}'.toLowerCase().contains(
                      query,
                    ),
              )
              .toList();
          final chosen = state.products
              .where((p) => (int.tryParse(quantities[p.id]!.text) ?? 0) > 0)
              .toList();
          final units = chosen.fold<int>(
            0,
            (sum, p) => sum + (int.tryParse(quantities[p.id]!.text) ?? 0),
          );
          final retail = chosen.fold<double>(
            0,
            (sum, p) =>
                sum +
                p.retailPrice * (int.tryParse(quantities[p.id]!.text) ?? 0),
          );
          final wholesale = chosen.fold<double>(
            0,
            (sum, p) =>
                sum +
                p.wholesalePrice * (int.tryParse(quantities[p.id]!.text) ?? 0),
          );
          return AlertDialog(
            title: const Text('Transfer multiple products to branch'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: destinationId,
                      decoration: const InputDecoration(
                        labelText: 'Destination branch',
                      ),
                      items: destinations
                          .map(
                            (s) => DropdownMenuItem(
                              value: s.id,
                              child: Text(s.name),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setDialogState(
                        () => destinationId = v ?? destinationId,
                      ),
                    ),
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Transfer date'),
                      subtitle: Text(DateTime.now().toLocal().toString()),
                      trailing: const Icon(Icons.calendar_today_outlined),
                    ),
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Actor: ${state.currentUser?.displayName ?? 'User'}',
                      ),
                      subtitle: Text('Date/time: ${DateTime.now().toLocal()}'),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: assignedRole,
                      decoration: const InputDecoration(
                        labelText: 'Role assigned to transfer',
                      ),
                      items:
                          <String>{
                                assignedRole,
                                ...state.roles.map((r) => r.name),
                              }
                              .map(
                                (r) =>
                                    DropdownMenuItem(value: r, child: Text(r)),
                              )
                              .toList(),
                      onChanged: (v) => setDialogState(
                        () => assignedRole = v ?? assignedRole,
                      ),
                    ),
                    TextField(
                      controller: productSearch,
                      decoration: const InputDecoration(
                        labelText: 'Search / scan product, SKU or barcode',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    ...visibleProducts.map(
                      (p) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${p.name}\n${p.sku.isEmpty ? 'No SKU' : p.sku} • available ${warehouse.quantityFor(p.id)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            SizedBox(
                              width: 88,
                              child: TextField(
                                controller: quantities[p.id],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Qty',
                                ),
                                onChanged: (_) => setDialogState(() {}),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    TextField(
                      controller: note,
                      decoration: const InputDecoration(
                        labelText: 'Transfer note (optional)',
                      ),
                    ),
                    const Divider(),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Grand total: $units units\nRetail value: ${retail.toStringAsFixed(2)}\nWholesale cost: ${wholesale.toStringAsFixed(2)}',
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: chosen.isEmpty
                    ? null
                    : () {
                        final batch = <String, int>{
                          for (final p in chosen)
                            p.id: int.parse(quantities[p.id]!.text),
                        };
                        submitted = state.transferWarehouseItems(
                          warehouseId: warehouse.id,
                          destinationStoreId: destinationId,
                          quantities: batch,
                          note: note.text.trim(),
                          assignedRole: assignedRole,
                        );
                        if (submitted) Navigator.pop(dialogContext, true);
                      },
                icon: const Icon(Icons.send),
                label: const Text('Send transfer'),
              ),
            ],
          );
        },
      ),
    );
    for (final controller in quantities.values) {
      controller.dispose();
    }
    productSearch.dispose();
    note.dispose();
    if (submitted && context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Multi-item transfer sent and branch inventory synchronized.',
          ),
        ),
      );
  }

  Future<void> _exportReceipt(
    BuildContext context,
    AppState state,
    PurchaseOrder order, {
    required bool pdf,
  }) async {
    final warehouse = state.warehouses
        .where((w) => w.id == order.receivingWarehouseId)
        .firstOrNull;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final filename = order.receiptNumber.isEmpty
        ? order.poNumber
        : order.receiptNumber;
    final file = File(
      '${Directory.systemTemp.path}/receipt_${filename}_$stamp.${pdf ? 'pdf' : 'csv'}',
    );
    if (pdf) {
      final doc = pw.Document();
      doc.addPage(
        pw.MultiPage(
          build: (_) => [
            pw.Header(level: 0, child: pw.Text('Warehouse goods receipt')),
            pw.Text(
              'Receipt: ${order.receiptNumber.isEmpty ? 'Pending' : order.receiptNumber}',
            ),
            pw.Text('PO: ${order.poNumber} • Supplier: ${order.supplierName}'),
            pw.Text(
              'Warehouse: ${warehouse?.name ?? order.receivingWarehouseId} • Received by: ${order.receivedBy} • ${order.receivedAt?.toLocal() ?? '—'}',
            ),
            pw.TableHelper.fromTextArray(
              headers: const [
                'Product',
                'SKU',
                'Ordered',
                'Received',
                'Unit cost',
                'Manufacturing date',
              ],
              data: order.lines
                  .map(
                    (line) => [
                      line.productName,
                      line.sku,
                      '${line.orderedQuantity}',
                      '${line.receivedQuantity}',
                      '${order.currency} ${line.unitCost.toStringAsFixed(2)}',
                      line.manufacturingDate?.toLocal().toString().substring(
                            0,
                            10,
                          ) ??
                          '—',
                    ],
                  )
                  .toList(),
            ),
          ],
        ),
      );
      await file.writeAsBytes(await doc.save());
    } else {
      final rows = <List<dynamic>>[
        [
          'Receipt',
          'PO',
          'Supplier',
          'Warehouse',
          'Product',
          'SKU',
          'Ordered',
          'Received',
          'Currency',
          'Unit cost',
          'Manufacturing date',
          'Received by',
          'Received at',
        ],
        ...order.lines.map(
          (line) => [
            order.receiptNumber,
            order.poNumber,
            order.supplierName,
            warehouse?.name ?? order.receivingWarehouseId,
            line.productName,
            line.sku,
            line.orderedQuantity,
            line.receivedQuantity,
            order.currency,
            line.unitCost,
            line.manufacturingDate?.toIso8601String() ?? '',
            order.receivedBy,
            order.receivedAt?.toIso8601String() ?? '',
          ],
        ),
      ];
      await file.writeAsString(const ListToCsvConverter().convert(rows));
    }
    if (!context.mounted) return;
    final path = await state.saveReportToExternalStorage(file);
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            path == null
                ? 'Receipt export saved internally: ${file.path}'
                : 'Receipt export saved: $path',
          ),
        ),
      );
  }

  Future<void> _export(
    BuildContext context,
    AppState state,
    Warehouse warehouse, {
    required bool pdf,
  }) async {
    final query = _search.text.trim().toLowerCase();
    final products = state.products
        .where(
          (p) =>
              warehouse.quantityFor(p.id) > 0 &&
              (query.isEmpty ||
                  '${p.name} ${p.sku} ${p.barcode}'.toLowerCase().contains(
                    query,
                  )),
        )
        .toList();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final file = File(
      '${Directory.systemTemp.path}/warehouse_${warehouse.id}_$stamp.${pdf ? 'pdf' : 'csv'}',
    );
    if (pdf) {
      final doc = pw.Document();
      doc.addPage(
        pw.MultiPage(
          build: (_) => [
            pw.Header(
              level: 0,
              child: pw.Text('Warehouse inventory — ${warehouse.name}'),
            ),
            pw.Text(
              'Branch: ${state.currentStore?.name ?? ''}    Date: ${DateTime.now().toLocal()}',
            ),
            pw.TableHelper.fromTextArray(
              headers: const [
                'Product',
                'SKU',
                'Barcode',
                'Qty',
                'Retail value',
                'Wholesale cost',
              ],
              data: products.map((p) {
                final q = warehouse.quantityFor(p.id);
                return [
                  p.name,
                  p.sku,
                  p.barcode,
                  '$q',
                  (q * p.retailPrice).toStringAsFixed(2),
                  (q * p.wholesalePrice).toStringAsFixed(2),
                ];
              }).toList(),
            ),
          ],
        ),
      );
      await file.writeAsBytes(await doc.save());
    } else {
      final rows = <List<dynamic>>[
        [
          'Warehouse',
          'Branch',
          'Product',
          'SKU',
          'Barcode',
          'Quantity',
          'Retail value',
          'Wholesale cost',
        ],
        ...products.map((p) {
          final q = warehouse.quantityFor(p.id);
          return [
            warehouse.name,
            state.currentStore?.name ?? '',
            p.name,
            p.sku,
            p.barcode,
            q,
            (q * p.retailPrice).toStringAsFixed(2),
            (q * p.wholesalePrice).toStringAsFixed(2),
          ];
        }),
      ];
      await file.writeAsString(const ListToCsvConverter().convert(rows));
    }
    if (!context.mounted) return;
    final path = await state.saveReportToExternalStorage(file);
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            path == null
                ? 'Export saved internally: ${file.path}'
                : 'Export saved: $path',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final branchId = state.currentStore?.id;
    final warehouses = state.warehouses
        .where((w) => w.storeId == branchId || w.isUniversal)
        .toList();
    final universalWarehouseIds = state.warehouses
        .where((warehouse) => warehouse.isUniversal)
        .map((warehouse) => warehouse.id)
        .toSet();
    final movements =
        state.warehouseMovements
            .where(
              (movement) =>
                  movement.storeId == branchId ||
                  universalWarehouseIds.contains(movement.warehouseId),
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final query = _search.text.trim().toLowerCase();
    final receipts =
        state.purchaseOrders
            .where(
              (po) =>
                  po.storeId == branchId &&
                  po.lines.any((line) => line.receivedQuantity > 0) &&
                  (query.isEmpty ||
                      '${po.poNumber} ${po.supplierName} ${po.receiptNumber} ${po.receivingWarehouseId} ${po.lines.map((line) => '${line.productName} ${line.sku}').join(' ')}'
                          .toLowerCase()
                          .contains(query)),
            )
            .toList()
          ..sort(
            (a, b) => (b.receivedAt ?? b.orderDate).compareTo(
              a.receivedAt ?? a.orderDate,
            ),
          );
    return Scaffold(
      appBar: AppBar(
        title: Text('Warehouses • ${state.currentStore?.name ?? 'Branch'}'),
        actions: [
          IconButton(
            tooltip: 'Add warehouse',
            onPressed: () => _createWarehouse(context, state),
            icon: const Icon(Icons.add_business),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Warehouse stock is tracked separately from POS shelf stock. Receiving adds units to warehouse on-hand; branch transfers deduct warehouse stock and add the same units to branch inventory.',
              ),
            ),
          ),
          TextField(
            controller: _search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Search product name, SKU or barcode',
              suffixIcon: IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () {
                  _search.clear();
                  setState(() {});
                },
              ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (warehouses.isEmpty)
            const Card(
              child: ListTile(
                title: Text(
                  'No warehouses or universal stockrooms available yet.',
                ),
                subtitle: Text('Use the add button to create one.'),
              ),
            ),
          ...warehouses.map((warehouse) {
            final lines = warehouse.quantities.entries
                .where((e) => e.value > 0)
                .where((e) {
                  final p = state.products
                      .where((x) => x.id == e.key)
                      .firstOrNull;
                  return query.isEmpty ||
                      (p != null &&
                          '${p.name} ${p.sku} ${p.barcode}'
                              .toLowerCase()
                              .contains(query));
                })
                .toList();
            final totalUnits = warehouse.quantities.values.fold<int>(
              0,
              (a, b) => a + b,
            );
            final visibleRetail = lines.fold<double>(0, (sum, e) {
              final p = state.products.where((x) => x.id == e.key).firstOrNull;
              return sum + (p?.retailPrice ?? 0) * e.value;
            });
            final visibleWholesale = lines.fold<double>(0, (sum, e) {
              final p = state.products.where((x) => x.id == e.key).firstOrNull;
              return sum + (p?.wholesalePrice ?? 0) * e.value;
            });
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 6),
              child: ExpansionTile(
                leading: const Icon(Icons.warehouse_outlined),
                title: Text(
                  '${warehouse.facilityType == 'OFFICE' ? 'Office' : 'Warehouse'} • ${warehouse.name}',
                ),
                subtitle: Text(
                  '${warehouse.location.isEmpty ? 'No location set' : warehouse.location} • $totalUnits units on hand',
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Visible inventory value • Retail ${visibleRetail.toStringAsFixed(2)} • Wholesale ${visibleWholesale.toStringAsFixed(2)}',
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      children: [
                        TextButton.icon(
                          onPressed: () =>
                              _viewWarehouse(context, state, warehouse),
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('View details'),
                        ),
                        TextButton.icon(
                          onPressed: () =>
                              _editWarehouse(context, state, warehouse),
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Edit'),
                        ),
                        TextButton.icon(
                          onPressed: state.products.isEmpty
                              ? null
                              : () => _receive(context, state, warehouse),
                          icon: const Icon(Icons.move_to_inbox),
                          label: const Text('Receive stock'),
                        ),
                        TextButton.icon(
                          onPressed:
                              warehouse.quantities.values.every((q) => q == 0)
                              ? null
                              : () =>
                                    _transferPreview(context, state, warehouse),
                          icon: const Icon(Icons.outbox),
                          label: const Text('Transfer to any branch'),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'Export inventory',
                          onSelected: (v) => _export(
                            context,
                            state,
                            warehouse,
                            pdf: v == 'pdf',
                          ),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'csv',
                              child: Text('Export CSV'),
                            ),
                            PopupMenuItem(
                              value: 'pdf',
                              child: Text('Export PDF'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (lines.isEmpty)
                    ListTile(
                      title: Text(
                        query.isEmpty
                            ? 'No inventory in this warehouse.'
                            : 'No matching inventory.',
                      ),
                    ),
                  ...lines.map((e) {
                    final p = state.products
                        .where((x) => x.id == e.key)
                        .firstOrNull;
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.inventory_2),
                      title: Text(p?.name ?? 'Unknown product'),
                      subtitle: Text(
                        'SKU ${p?.sku ?? '—'} • Barcode ${p?.barcode.isNotEmpty == true ? p!.barcode : '—'} • Retail ${(p?.retailPrice ?? 0).toStringAsFixed(2)} • Wholesale ${(p?.wholesalePrice ?? 0).toStringAsFixed(2)}',
                      ),
                      trailing: Text('${e.value}'),
                    );
                  }),
                ],
              ),
            );
          }),
          const SizedBox(height: 12),
          Text(
            'Recent warehouse movements',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (movements.isEmpty)
            const ListTile(title: Text('No warehouse movement history yet.')),
          ...movements.take(50).map((m) {
            final p = state.products
                .where((x) => x.id == m.productId)
                .firstOrNull;
            final destination = state.stores
                .where((s) => s.id == m.destinationStoreId)
                .firstOrNull;
            return ListTile(
              leading: Icon(
                (m.type == 'RECEIVE' || m.type.contains('RECEIPT'))
                    ? Icons.move_to_inbox
                    : Icons.outbox,
              ),
              title: Text(
                '${(m.type == 'RECEIVE' || m.type.contains('RECEIPT')) ? 'Received' : 'Transferred'} ${m.quantity} • ${p?.name ?? 'Product'}',
              ),
              subtitle: Text(
                '${m.type == 'TRANSFER' ? 'To ${destination?.name ?? m.destinationStoreId} • ' : ''}${m.createdAt.toLocal()} • ${m.actor}${m.reference.isEmpty ? '' : ' • Ref ${m.reference}'}${m.note.isEmpty ? '' : ' • ${m.note}'}',
              ),
            );
          }),
          Text(
            'Purchase-order receipts',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (receipts.isEmpty)
            const ListTile(title: Text('No matching purchase-order receipts.')),
          ...receipts.map(
            (po) => Card(
              child: ListTile(
                leading: const Icon(Icons.receipt_long),
                title: Text(
                  'Receipt ${po.receiptNumber.isEmpty ? 'pending' : po.receiptNumber} • PO ${po.poNumber}',
                ),
                subtitle: Text(
                  '${po.supplierName} • ${po.lines.fold<int>(0, (sum, line) => sum + line.receivedQuantity)} units • ${po.receivedBy} • ${po.receivedAt?.toLocal() ?? po.orderDate.toLocal()}',
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: 'Export receipt',
                  onSelected: (format) =>
                      _exportReceipt(context, state, po, pdf: format == 'pdf'),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'pdf',
                      child: Text('Export receipt PDF'),
                    ),
                    PopupMenuItem(
                      value: 'csv',
                      child: Text('Export receipt CSV (Excel)'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
