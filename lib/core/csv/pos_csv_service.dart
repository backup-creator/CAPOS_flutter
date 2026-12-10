import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../persistence/pos_database.dart';

enum CsvDuplicateMode { failOnDuplicate, skipExisting, updateExisting }

extension CsvDuplicateModeLabel on CsvDuplicateMode {
  String get label => switch (this) {
    CsvDuplicateMode.failOnDuplicate => 'Fail on Duplicates',
    CsvDuplicateMode.skipExisting => 'Skip Existing',
    CsvDuplicateMode.updateExisting => 'Update Existing',
  };
}

class CsvRowValidationError {
  const CsvRowValidationError({
    required this.rowNumber,
    required this.field,
    required this.message,
  });

  final int rowNumber;
  final String field;
  final String message;

  @override
  String toString() => 'Row $rowNumber · $field: $message';
}

class CsvProductImportRow {
  const CsvProductImportRow({
    required this.rowNumber,
    required this.sku,
    required this.barcode,
    required this.name,
    required this.category,
    required this.sellingPriceCentavos,
    required this.stockQuantity,
    required this.trackInventory,
    required this.scPwdEligible,
    required this.variants,
    required this.costPriceCentavos,
    required this.reorderLevel,
    required this.hasCostColumn,
    required this.hasReorderColumn,
    required this.existingProductId,
    required this.errors,
  });

  final int rowNumber;
  final String? sku;
  final String? barcode;
  final String name;
  final String? category;
  final int? sellingPriceCentavos;
  final double? stockQuantity;
  final bool? trackInventory;
  final bool? scPwdEligible;
  final List<Map<String, dynamic>>? variants;
  final int? costPriceCentavos;
  final double? reorderLevel;
  final bool hasCostColumn;
  final bool hasReorderColumn;
  final int? existingProductId;
  final List<CsvRowValidationError> errors;

  bool get isExisting => existingProductId != null;

  CsvProductImportRow withModeErrors(
    CsvDuplicateMode mode, {
    required bool hasDuplicateIdentifierInFile,
  }) {
    final modeErrors = <CsvRowValidationError>[
      ...errors.where(
        (error) =>
            error.field != 'in_file_duplicate' &&
            error.field != 'duplicate_mode',
      ),
      if (hasDuplicateIdentifierInFile)
        CsvRowValidationError(
          rowNumber: rowNumber,
          field: 'in_file_duplicate',
          message: 'SKU or barcode is repeated in this CSV file.',
        ),
      if (mode == CsvDuplicateMode.failOnDuplicate && isExisting)
        CsvRowValidationError(
          rowNumber: rowNumber,
          field: 'duplicate_mode',
          message: 'This row matches an existing catalog product.',
        ),
    ];
    return CsvProductImportRow(
      rowNumber: rowNumber,
      sku: sku,
      barcode: barcode,
      name: name,
      category: category,
      sellingPriceCentavos: sellingPriceCentavos,
      stockQuantity: stockQuantity,
      trackInventory: trackInventory,
      scPwdEligible: scPwdEligible,
      variants: variants,
      costPriceCentavos: costPriceCentavos,
      reorderLevel: reorderLevel,
      hasCostColumn: hasCostColumn,
      hasReorderColumn: hasReorderColumn,
      existingProductId: existingProductId,
      errors: modeErrors,
    );
  }
}

class CsvImportPreview {
  const CsvImportPreview({required this.rows, required this.mode});

  final List<CsvProductImportRow> rows;
  final CsvDuplicateMode mode;

  List<CsvRowValidationError> get errors =>
      rows.expand((row) => row.errors).toList();

  int get validNewCount =>
      rows.where((row) => row.errors.isEmpty && !row.isExisting).length;

  int get willUpdateCount => mode == CsvDuplicateMode.updateExisting
      ? rows.where((row) => row.errors.isEmpty && row.isExisting).length
      : 0;

  int get willSkipCount => mode == CsvDuplicateMode.skipExisting
      ? rows.where((row) => row.errors.isEmpty && row.isExisting).length
      : 0;

  int get actionableCount => validNewCount + willUpdateCount;

  CsvImportPreview withMode(CsvDuplicateMode nextMode) {
    final duplicateIdentifiers = <String, Set<int>>{};
    for (final row in rows) {
      for (final entry in [('sku', row.sku), ('barcode', row.barcode)]) {
        final value = entry.$2;
        final identifier = value == null
            ? null
            : '${entry.$1}:${value.trim().toLowerCase()}';
        if (identifier == null || identifier.isEmpty) continue;
        duplicateIdentifiers
            .putIfAbsent(identifier, () => <int>{})
            .add(row.rowNumber);
      }
    }
    return CsvImportPreview(
      mode: nextMode,
      rows: [
        for (final row in rows)
          row.withModeErrors(
            nextMode,
            hasDuplicateIdentifierInFile:
                [('sku', row.sku), ('barcode', row.barcode)].any((entry) {
                  final value = entry.$2;
                  final identifier = value == null
                      ? null
                      : '${entry.$1}:${value.trim().toLowerCase()}';
                  return identifier != null &&
                      identifier.isNotEmpty &&
                      (duplicateIdentifiers[identifier]?.length ?? 0) > 1;
                }),
          ),
      ],
    );
  }
}

abstract interface class CsvFileDelivery {
  Future<String?> deliver({required String fileName, required String contents});
}

class PlatformCsvFileDelivery implements CsvFileDelivery {
  @override
  Future<String?> deliver({
    required String fileName,
    required String contents,
  }) async {
    final bytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(contents)];
    if (!kIsWeb && Platform.isWindows) {
      final selectedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save CSV file',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const ['csv'],
      );
      if (selectedPath == null) return null;
      final targetPath = path.extension(selectedPath).isEmpty
          ? '$selectedPath.csv'
          : selectedPath;
      await File(targetPath).writeAsBytes(bytes, flush: true);
      return targetPath;
    }
    final directory = await getTemporaryDirectory();
    final file = File(path.join(directory.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(title: fileName, files: [XFile(file.path)]),
    );
    return 'shared';
  }
}

class PosCsvService {
  PosCsvService(this.database, {CsvFileDelivery? fileDelivery})
    : fileDelivery = fileDelivery ?? PlatformCsvFileDelivery();

  final PosDatabase database;
  final CsvFileDelivery fileDelivery;

  static const inventoryHeaders = [
    'sku',
    'barcode',
    'name',
    'category',
    'selling_price',
    'stock_qty',
    'track_inventory',
    'is_sc_pwd_eligible',
    'variants_json',
    'cost_price',
    'reorder_level',
  ];

  static const salesHeaders = [
    'sale_id',
    'shift_id',
    'created_at',
    'status',
    'tax_regime',
    'gross_amount',
    'sc_pwd_discount',
    'promo_discount',
    'vat_exempt_sales',
    'vat_amount',
    'net_amount',
    'cash_applied',
    'ewallet_amount',
    'refunded_amount',
    'sc_pwd_id',
  ];

  static const productTemplate = '''sku,barcode,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible,variants_json,cost_price,reorder_level
SKU-001,0123456789012,"Sample Product",Snacks,49.50,10,true,false,[],30.00,5''';

  Future<String> exportInventoryCsv() async {
    final products = await database.products();
    final categories = await database.categories();
    final categoryById = {
      for (final category in categories)
        category['id']: '${category['name'] ?? ''}',
    };
    final rows = <List<Object?>>[inventoryHeaders];
    final activeProducts =
        products.where((product) => product['is_active'] != false).toList()
          ..sort((a, b) {
            final skuOrder = '${a['sku'] ?? ''}'.compareTo('${b['sku'] ?? ''}');
            if (skuOrder != 0) return skuOrder;
            final nameOrder = '${a['name']}'.toLowerCase().compareTo(
              '${b['name']}'.toLowerCase(),
            );
            return nameOrder != 0
                ? nameOrder
                : '${a['id']}'.compareTo('${b['id']}');
          });
    for (final product in activeProducts) {
      rows.add([
        product['sku'] ?? '',
        product['barcode'] ?? '',
        product['name'] ?? '',
        categoryById[product['category_id']] ?? '',
        _decimal(_moneyToCentavos(product['selling_price'])),
        _quantity(product['stock_qty']),
        product['track_inventory'] == true,
        product['sc_pwd_eligible'] == true,
        jsonEncode(_maps(product['variants'])),
        product['cost_price'] == null
            ? ''
            : _decimal(_moneyToCentavos(product['cost_price'])),
        product['reorder_level'] ?? '',
      ]);
    }
    return formatCsv(rows);
  }

  Future<String> exportSalesCsv({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final start = startDate == null
        ? null
        : DateTime(
            startDate.year,
            startDate.month,
            startDate.day,
          ).toUtc().toIso8601String();
    final end = endDate == null
        ? null
        : DateTime(
            endDate.year,
            endDate.month,
            endDate.day,
            23,
            59,
            59,
            999,
          ).toUtc().toIso8601String();
    final clauses = <String>[];
    final args = <Object?>[];
    if (start != null) {
      clauses.add('created_at >= ?');
      args.add(start);
    }
    if (end != null) {
      clauses.add('created_at <= ?');
      args.add(end);
    }
    final rows = await database.db.query(
      'receipts',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at, client_sale_id',
    );
    final refunds = <String, int>{};
    for (final refund in await database.db.query('sale_refunds')) {
      final id = '${refund['original_sale_id']}';
      refunds.update(
        id,
        (total) => total + (refund['total_refund_centavos'] as int),
        ifAbsent: () => refund['total_refund_centavos'] as int,
      );
    }

    final csvRows = <List<Object?>>[salesHeaders];
    for (final row in rows) {
      final rootValue = jsonDecode(row['receipt_json']! as String);
      if (rootValue is! Map) continue;
      final root = Map<String, dynamic>.from(rootValue);
      final rawSale = root['sale'];
      final sale = rawSale is Map ? Map<String, dynamic>.from(rawSale) : root;
      final saleId =
          '${sale['client_sale_id'] ?? sale['sale_id'] ?? row['client_sale_id']}';
      final refunded = refunds[saleId] ?? 0;
      final status = '${sale['status'] ?? root['status'] ?? 'completed'}'
          .toUpperCase();
      final taxSnapshot = root['tax_snapshot'] is Map
          ? Map<String, dynamic>.from(root['tax_snapshot'] as Map)
          : <String, dynamic>{};
      final saleItems = _maps(sale['sale_items']);
      final gross = _centsFromFirst(
        sale,
        ['gross_centavos'],
        fallback: saleItems.fold<int>(
          0,
          (total, item) =>
              total +
              _centsFromFirst(
                item,
                ['gross_centavos'],
                fallback: _moneyToCentavos(
                  item['line_total'] ?? item['total'] ?? 0,
                ),
              ),
        ),
      );
      final scPwd = _centsFromFirst(
        sale,
        ['sc_pwd_discount_centavos'],
        fallback: saleItems.fold<int>(
          0,
          (total, item) =>
              total + _centsFromFirst(item, ['sc_pwd_discount_centavos']),
        ),
      );
      final promo = sale['promo_discount_centavos'] is num
          ? (sale['promo_discount_centavos'] as num).round()
          : sale['line_discount_centavos'] is num ||
                sale['allocated_cart_discount_centavos'] is num
          ? _centsFromFirst(sale, ['line_discount_centavos']) +
                _centsFromFirst(sale, ['allocated_cart_discount_centavos'])
          : saleItems.fold<int>(
              0,
              (total, item) =>
                  total +
                  _centsFromFirst(item, ['line_discount_centavos']) +
                  _centsFromFirst(item, ['allocated_cart_discount_centavos']),
            );
      final vatExempt = _centsFromFirst(
        sale,
        ['vat_exempt_centavos'],
        fallback: saleItems.fold<int>(
          0,
          (total, item) =>
              total + _centsFromFirst(item, ['vat_exempt_centavos']),
        ),
      );
      final vat = _centsFromFirst(
        sale,
        ['vat_amount_centavos'],
        fallback: saleItems.fold<int>(
          0,
          (total, item) =>
              total + _centsFromFirst(item, ['vat_amount_centavos']),
        ),
      );
      final payments = _maps(sale['payments']);
      final cashApplied = payments.fold<int>(0, (total, payment) {
        final method = '${payment['method'] ?? payment['tender_method'] ?? ''}'
            .toUpperCase();
        return method == 'CASH'
            ? total + _centsFromFirst(payment, ['applied_centavos'])
            : total;
      });
      final ewallet = payments.fold<int>(0, (total, payment) {
        final method = '${payment['method'] ?? payment['tender_method'] ?? ''}'
            .toUpperCase();
        return method != 'CASH'
            ? total + _centsFromFirst(payment, ['applied_centavos'])
            : total;
      });
      final net = _centsFromFirst(sale, [
        'net_centavos',
        'grand_total_centavos',
      ], fallback: _moneyToCentavos(sale['grand_total'] ?? sale['total'] ?? 0));
      csvRows.add([
        saleId,
        row['shift_id'] ?? sale['shift_id'] ?? '',
        row['created_at'] ?? '',
        refunded > 0 && status != 'VOIDED' ? 'REFUNDED' : status,
        sale['tax_regime'] ??
            root['tax_regime'] ??
            taxSnapshot['tax_regime'] ??
            'VAT_REGISTERED',
        _decimal(gross),
        _decimal(scPwd),
        _decimal(promo),
        _decimal(vatExempt),
        _decimal(vat),
        _decimal(net),
        _decimal(cashApplied),
        _decimal(ewallet),
        _decimal(refunded),
        sale['sc_pwd_id'] ?? root['sc_pwd_id'] ?? '',
      ]);
    }
    return formatCsv(csvRows);
  }

  Future<CsvImportPreview> previewProductCsvImport(
    String csv, {
    CsvDuplicateMode mode = CsvDuplicateMode.failOnDuplicate,
  }) async {
    final records = parseCsv(csv);
    if (records.isEmpty) throw const FormatException('CSV file is empty.');
    final headers = records.first
        .map((value) => value.trim().toLowerCase())
        .toList();
    const requiredHeaders = [
      'sku',
      'name',
      'category',
      'selling_price',
      'stock_qty',
      'track_inventory',
      'is_sc_pwd_eligible',
    ];
    final missing = requiredHeaders.where(
      (header) => !headers.contains(header),
    );
    if (missing.isNotEmpty) {
      throw FormatException('Missing CSV column(s): ${missing.join(', ')}.');
    }
    final headerIndex = {
      for (var index = 0; index < headers.length; index++)
        headers[index]: index,
    };
    final existingProducts = await database.products();
    final categories = await database.categories();
    final categoryNames = {
      for (final category in categories)
        '${category['name']}'.trim().toLowerCase(),
    };
    final bySku = <String, Map<String, dynamic>>{};
    final byBarcode = <String, Map<String, dynamic>>{};
    final byName = <String, Map<String, dynamic>>{};
    for (final product in existingProducts) {
      final sku = _normalizeIdentifier(product['sku']);
      final barcode = _normalizeIdentifier(product['barcode']);
      if (sku != null) bySku.putIfAbsent(sku, () => product);
      if (barcode != null) byBarcode.putIfAbsent(barcode, () => product);
      byName.putIfAbsent(
        '${product['name']}'.trim().toLowerCase(),
        () => product,
      );
    }
    final rawRows = <CsvProductImportRow>[];
    for (var index = 1; index < records.length; index++) {
      final record = records[index];
      if (record.every((cell) => cell.trim().isEmpty)) continue;
      final rowNumber = index + 1;
      final rowErrors = <CsvRowValidationError>[];
      String value(String header) {
        final cellIndex = headerIndex[header];
        if (cellIndex == null || cellIndex >= record.length) return '';
        return record[cellIndex].trim();
      }

      if (record.length > headers.length &&
          record.skip(headers.length).any((cell) => cell.trim().isNotEmpty)) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'row',
            message: 'Unexpected extra CSV column.',
          ),
        );
      }
      final name = value('name');
      if (name.isEmpty) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'name',
            message: 'Name is required.',
          ),
        );
      }
      final priceCents = _parsePrice(value('selling_price'));
      if (priceCents == null || priceCents <= 0) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'selling_price',
            message: 'Enter a price greater than zero with at most 2 decimals.',
          ),
        );
      }
      final stockText = value('stock_qty');
      final stock = stockText.isEmpty ? 0.0 : double.tryParse(stockText);
      if (stock == null || !stock.isFinite || stock < 0) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'stock_qty',
            message: 'Enter a non-negative number.',
          ),
        );
      }
      final track = _parseBoolean(value('track_inventory'));
      if (track == null) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'track_inventory',
            message: 'Use true/false, 1/0, or yes/no.',
          ),
        );
      }
      final eligible = _parseBoolean(value('is_sc_pwd_eligible'));
      if (eligible == null) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'is_sc_pwd_eligible',
            message: 'Use true/false, 1/0, or yes/no.',
          ),
        );
      }
      final hasCostColumn = headerIndex.containsKey('cost_price');
      final costText = value('cost_price');
      final costCents = costText.isEmpty ? null : _parsePrice(costText);
      if (costText.isNotEmpty && (costCents == null || costCents < 0)) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'cost_price',
            message: 'Enter a non-negative cost with at most 2 decimals.',
          ),
        );
      }
      final hasReorderColumn = headerIndex.containsKey('reorder_level');
      final reorderText = value('reorder_level');
      final reorderLevel = reorderText.isEmpty
          ? null
          : double.tryParse(reorderText);
      if (reorderText.isNotEmpty &&
          (reorderLevel == null ||
              !reorderLevel.isFinite ||
              reorderLevel < 0)) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'reorder_level',
            message: 'Enter a non-negative reorder quantity.',
          ),
        );
      }
      List<Map<String, dynamic>>? variants;
      final variantsJson = value('variants_json');
      if (variantsJson.isNotEmpty) {
        try {
          final decodedVariants = jsonDecode(variantsJson);
          if (decodedVariants is! List ||
              decodedVariants.any((variant) => variant is! Map)) {
            throw const FormatException(
              'Expected an array of variant objects.',
            );
          }
          variants = _maps(decodedVariants);
        } on FormatException {
          rowErrors.add(
            CsvRowValidationError(
              rowNumber: rowNumber,
              field: 'variants_json',
              message: 'Enter a JSON array of variant objects.',
            ),
          );
        }
      }
      final sku = _optional(value('sku'));
      final barcode = _optional(value('barcode'));
      final category = _optional(value('category'));
      if (category != null && !categoryNames.contains(category.toLowerCase())) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'category',
            message: 'Category "$category" does not exist in this store.',
          ),
        );
      }
      final skuMatch = sku == null ? null : bySku[sku.toLowerCase()];
      final barcodeMatch = barcode == null
          ? null
          : byBarcode[barcode.toLowerCase()];
      final nameMatch = sku == null ? byName[name.toLowerCase()] : null;
      if (skuMatch != null &&
          barcodeMatch != null &&
          skuMatch['id'] != barcodeMatch['id']) {
        rowErrors.add(
          CsvRowValidationError(
            rowNumber: rowNumber,
            field: 'catalog_conflict',
            message: 'SKU and barcode match different catalog products.',
          ),
        );
      }
      final existing = skuMatch ?? barcodeMatch ?? nameMatch;
      rawRows.add(
        CsvProductImportRow(
          rowNumber: rowNumber,
          sku: sku,
          barcode: barcode,
          name: name,
          category: category,
          sellingPriceCentavos: priceCents,
          stockQuantity: stock,
          trackInventory: track,
          scPwdEligible: eligible,
          variants: variants,
          costPriceCentavos: costCents,
          reorderLevel: reorderLevel,
          hasCostColumn: hasCostColumn,
          hasReorderColumn: hasReorderColumn,
          existingProductId: existing?['id'] as int?,
          errors: rowErrors,
        ),
      );
    }
    final initial = CsvImportPreview(rows: rawRows, mode: mode);
    return initial.withMode(mode);
  }

  Future<int> commitProductCsvImport(
    CsvImportPreview preview, {
    required Map<String, dynamic> performedBy,
  }) async {
    if (preview.errors.isNotEmpty) {
      throw StateError('Resolve all CSV validation errors before importing.');
    }
    if (preview.actionableCount == 0) {
      throw StateError('There are no products to import.');
    }
    final rows = [
      for (final row in preview.rows)
        if (row.errors.isEmpty &&
            !(preview.mode == CsvDuplicateMode.skipExisting && row.isExisting))
          {
            'row_number': row.rowNumber,
            'sku': row.sku,
            'barcode': row.barcode,
            'name': row.name,
            'category': row.category,
            'selling_price_centavos': row.sellingPriceCentavos,
            'stock_qty': row.stockQuantity,
            'track_inventory': row.trackInventory,
            'sc_pwd_eligible': row.scPwdEligible,
            'variants': row.variants,
            'cost_price_centavos': row.costPriceCentavos,
            'cost_price_provided': row.hasCostColumn,
            'reorder_level': row.reorderLevel,
            'reorder_level_provided': row.hasReorderColumn,
            'existing_product_id': row.existingProductId,
            'update_existing':
                preview.mode == CsvDuplicateMode.updateExisting &&
                row.isExisting,
          },
    ];
    return database.commitCsvProductRows(rows, performedBy: performedBy);
  }

  Future<String?> deliverCsv(String fileName, String contents) =>
      fileDelivery.deliver(fileName: fileName, contents: contents);

  static String formatCsv(List<List<Object?>> rows) =>
      rows.map((row) => row.map(_escapeCsv).join(',')).join('\r\n');

  static List<List<String>> parseCsv(String input) {
    final text = input.startsWith('\uFEFF') ? input.substring(1) : input;
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;
    for (var index = 0; index < text.length; index++) {
      final character = text[index];
      if (inQuotes) {
        if (character == '"') {
          if (index + 1 < text.length && text[index + 1] == '"') {
            cell.write('"');
            index++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(character);
        }
        continue;
      }
      if (character == '"' && cell.isEmpty) {
        inQuotes = true;
      } else if (character == ',') {
        row.add(cell.toString());
        cell.clear();
      } else if (character == '\r' || character == '\n') {
        row.add(cell.toString());
        cell.clear();
        if (row.any((value) => value.isNotEmpty)) rows.add(row);
        row = <String>[];
        if (character == '\r' &&
            index + 1 < text.length &&
            text[index + 1] == '\n') {
          index++;
        }
      } else if (character == '"') {
        throw const FormatException('Unexpected quote in unquoted CSV field.');
      } else {
        cell.write(character);
      }
    }
    if (inQuotes) throw const FormatException('Unclosed quoted CSV field.');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      if (row.any((value) => value.isNotEmpty)) rows.add(row);
    }
    return rows;
  }

  static String _escapeCsv(Object? value) {
    final text = switch (value) {
      null => '',
      bool boolean => boolean ? 'true' : 'false',
      _ => '$value',
    };
    if (!text.contains(RegExp('[,\\r\\n"]'))) return text;
    return '"${text.replaceAll('"', '""')}"';
  }

  static int _moneyToCentavos(dynamic value) {
    if (value is int) return (value * 100);
    final parsed = value is num ? value.toDouble() : double.tryParse('$value');
    return parsed == null || !parsed.isFinite ? 0 : (parsed * 100).round();
  }

  static int _centsFromFirst(
    Map<String, dynamic> source,
    List<String> keys, {
    int fallback = 0,
  }) {
    for (final key in keys) {
      final value = source[key];
      if (value is int) return value;
      if (value is num) return value.round();
      if (value != null) {
        final parsed = int.tryParse('$value');
        if (parsed != null) return parsed;
      }
    }
    return fallback;
  }

  static String _decimal(int centavos) => (centavos / 100).toStringAsFixed(2);

  static String _quantity(dynamic value) {
    final number = value is num ? value.toDouble() : double.tryParse('$value');
    return (number ?? 0).toStringAsFixed(2);
  }

  static int? _parsePrice(String value) {
    final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(value.trim());
    if (match == null) return null;
    final whole = int.tryParse(match.group(1)!);
    if (whole == null) return null;
    final fraction = (match.group(2) ?? '').padRight(2, '0');
    return whole * 100 + (fraction.isEmpty ? 0 : int.parse(fraction));
  }

  static bool? _parseBoolean(String value) =>
      switch (value.trim().toLowerCase()) {
        'true' || '1' || 'yes' => true,
        'false' || '0' || 'no' => false,
        _ => null,
      };

  static String? _normalizeIdentifier(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text.toLowerCase();
  }

  static String? _optional(String value) =>
      value.trim().isEmpty ? null : value.trim();

  static List<Map<String, dynamic>> _maps(dynamic value) => value is List
      ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList()
      : <Map<String, dynamic>>[];
}
