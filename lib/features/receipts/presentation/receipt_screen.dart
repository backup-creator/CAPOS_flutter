import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../../../core/persistence/pos_database.dart';
import '../../../core/network/online_action_policy.dart';
import '../../../core/printing/pos_printer_transport.dart';
import '../../../shared/presentation/pos_page_header.dart';
import '../../printing/presentation/thermal_print_button.dart';
import '../../operations/presentation/pin_pad_dialog.dart';
import '../../../theme/app_theme.dart';

class ReceiptScreen extends StatefulWidget {
  const ReceiptScreen({
    required this.receipt,
    required this.settings,
    required this.database,
    required this.storeSettings,
    required this.printerSettings,
    required this.printController,
    required this.cloudMode,
    required this.onVoidSale,
    this.onlineActionsAvailable,
    this.onRefundSale,
    this.onConfirmRefundSettlement,
    super.key,
  });

  final Map<String, dynamic> receipt;
  final Map<String, dynamic> settings;
  final PosDatabase database;
  final Map<String, dynamic> storeSettings;
  final Map<String, dynamic> printerSettings;
  final PosPrintController printController;
  final bool cloudMode;
  final bool Function()? onlineActionsAvailable;
  final Future<Map<String, dynamic>?> Function(
    Map<String, dynamic> receipt,
    String reason,
    String managerPin,
  )
  onVoidSale;
  final Future<Map<String, dynamic>?> Function(
    Map<String, dynamic> receipt,
    Map<String, dynamic> refundRequest,
    String managerPin,
  )?
  onRefundSale;
  final Future<bool> Function(String settlementId, String managerPin)?
  onConfirmRefundSettlement;

  @override
  State<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends State<ReceiptScreen> {
  late Map<String, dynamic> _receipt;
  bool _voiding = false;
  bool _refunding = false;
  List<Map<String, dynamic>> _pendingSettlements = [];
  List<Map<String, dynamic>> _refundableLines = [];

  @override
  void initState() {
    super.initState();
    _receipt = Map<String, dynamic>.from(widget.receipt);
    _loadPendingSettlements();
  }

  Map<String, dynamic> get sale {
    final value = _receipt['sale'];
    return value is Map ? Map<String, dynamic>.from(value) : _receipt;
  }

  String get orderNumber {
    final number = _receipt['daily_order_no'] ?? sale['daily_order_no'];
    if (number is num) return number.toInt().toString().padLeft(3, '0');
    return '${_receipt['receipt_no'] ?? 'Pending'}';
  }

  bool get _isVoided =>
      (sale['status'] ?? _receipt['status'])?.toString() == 'voided';

  int get _reprintCount => _receipt['reprint_count'] is num
      ? (_receipt['reprint_count'] as num).toInt()
      : 0;

  dynamic _taxValue(String key) {
    final snapshot = _receipt['tax_snapshot'];
    if (_receipt[key] != null) return _receipt[key];
    return snapshot is Map ? snapshot[key] : null;
  }

  String _receiptText({int? reprintNumber}) {
    final items = sale['sale_items'] is List
        ? sale['sale_items'] as List
        : const [];
    final loyalty = sale['receipt_loyalty'] ?? _receipt['loyalty'];
    final pointsLoyalty =
        sale['receipt_loyalty_points'] ?? _receipt['receipt_loyalty_points'];
    final voidedBy = sale['voided_by_user'] ?? _receipt['voided_by_user'];
    final storeSettings = _receipt['store_settings'];
    final taxRegime =
        '${sale['tax_regime'] ?? _receipt['tax_regime'] ?? (storeSettings is Map ? storeSettings['tax_regime'] : null) ?? 'NON_VAT'}';
    final lines = <String>[
      if (reprintNumber != null) '*** REPRINT #$reprintNumber ***',
      if (_isVoided) '*** VOIDED ***',
      if (widget.settings['receipt_header'] is String)
        ...(widget.settings['receipt_header'] as String)
            .split('\n')
            .where((line) => line.trim().isNotEmpty),
      '${widget.settings['store_name'] ?? 'CA POS'}',
      if (widget.settings['receipt_address'] != null)
        '${widget.settings['receipt_address']}',
      if (widget.settings['receipt_contact'] != null)
        '${widget.settings['receipt_contact']}',
      if (widget.settings['tin'] != null &&
          '${widget.settings['tin']}'.trim().isNotEmpty)
        'TIN: ${widget.settings['tin']}',
      'Order #$orderNumber',
      'Receipt: ${_receipt['receipt_no'] ?? sale['order_number'] ?? 'Offline'}',
      if ('${sale['order_type'] ?? ''}'.trim().isNotEmpty)
        'Order Type: ${switch ('${sale['order_type']}'.toLowerCase()) {
          'dine_in' => 'Dine-In',
          'take_out' => 'Take-Out',
          'delivery' => 'Delivery',
          _ => '${sale['order_type']}',
        }}',
      if ('${sale['table_label'] ?? ''}'.trim().isNotEmpty &&
          '${sale['order_type']}'.toLowerCase() == 'dine_in')
        'Table: ${sale['table_label']}',
      '--------------------------------',
      for (final entry in items.whereType<Map>()) _receiptItemText(entry),
      '--------------------------------',
      'Subtotal       PHP ${_money(sale['subtotal'])}',
      if (_number(sale['discount_amount']) > 0)
        'Discount ${sale['discount_reason'] ?? ''} PHP ${_money(sale['discount_amount'])}',
      if (sale['sc_pwd_name'] != null || sale['sc_pwd_id'] != null)
        'SC/PWD: ${sale['sc_pwd_name'] ?? ''} · ID ${sale['sc_pwd_id'] ?? ''}',
      if (taxRegime == 'PERCENTAGE_TAX')
        'PERCENTAGE TAX · business-level regime; no receipt tax added'
      else if (taxRegime == 'NON_VAT' || _receipt['non_vat'] == true)
        'NON-VAT'
      else ...[
        'VATable Sales PHP ${_money(_taxValue('taxable_sales_total'))}',
        'VAT Amount PHP ${_money(_taxValue('vat_amount'))}',
        'VAT-Exempt Sales PHP ${_money(_taxValue('vat_exempt_sales_total'))}',
        'Zero-Rated Sales PHP ${_money(_taxValue('zero_rated_sales_total'))}',
        'Senior/PWD Discount PHP ${_money(_taxValue('senior_pwd_discount_amount'))}',
      ],
      'TOTAL          PHP ${_money(sale['grand_total'])}',
      if (_isVoided)
        'VOID REASON: ${sale['void_reason'] ?? _receipt['void_reason']}',
      if (_isVoided) 'VOIDED AT: ${sale['voided_at'] ?? _receipt['voided_at']}',
      if (_isVoided && voidedBy is Map)
        'VOIDED BY: ${voidedBy['name'] ?? 'Manager'}',
      if (loyalty is Map)
        'Stamps: ${loyalty['stamps_balance']} · +${loyalty['stamps_earned']} · Redeemed ${loyalty['stamps_redeemed']}',
      if (pointsLoyalty is Map)
        'Points · ${pointsLoyalty['customer_name'] ?? 'Member'}: +${pointsLoyalty['points_earned']} earned · ${pointsLoyalty['points_redeemed']} redeemed · Balance ${pointsLoyalty['points_balance']}',
      if (loyalty == null && _receipt['client_sale_id'] != null)
        'Loyalty balance updates when this sale syncs',
      'Payment: ${_paymentText()}',
      '',
      '${widget.settings['receipt_footer_note'] ?? 'Thank you for supporting local!'}',
    ];
    return lines.join('\n');
  }

  String _receiptItemText(Map entry) {
    final note = '${entry['item_note'] ?? ''}'.trim();
    final lineDiscount = _number(entry['line_discount_centavos']);
    final cartDiscount = _number(entry['allocated_cart_discount_centavos']);
    return '${entry['quantity']} x ${entry['product_name']}\n  PHP ${_money(entry['line_total'])}'
        '${note.isEmpty ? '' : '\n  Note: $note'}'
        '${lineDiscount > 0 ? '\n  Line discount PHP ${_money(lineDiscount / 100)}' : ''}'
        '${cartDiscount > 0 ? '\n  Cart discount PHP ${_money(cartDiscount / 100)}' : ''}';
  }

  String _paymentText() {
    final payments = sale['payments'];
    if (payments is List && payments.isNotEmpty) {
      return payments
          .whereType<Map>()
          .map(
            (payment) =>
                '${payment['method']}: PHP ${_money(payment['amount'])}',
          )
          .join(', ');
    }
    final breakdown = _receipt['payment_breakdown'];
    if (breakdown is List) {
      return breakdown
          .whereType<Map>()
          .map(
            (payment) =>
                '${payment['method']}: PHP ${_money(payment['amount'])}',
          )
          .join(', ');
    }
    return 'Offline queued';
  }

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static String _money(dynamic value) => _number(value).toStringAsFixed(2);

  Future<void> _print() async {
    final id = '${_receipt['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
    if (id.isEmpty) return;
    final count = await widget.database.recordReceiptReprint(id);
    if (!mounted) return;
    setState(() => _receipt['reprint_count'] = count);
    final paperWidth = widget.settings['receipt_paper_width'] == '80mm'
        ? 80.0
        : 58.0;
    final pageFormat = PdfPageFormat(
      paperWidth * PdfPageFormat.mm,
      250 * PdfPageFormat.mm,
      marginAll: 4 * PdfPageFormat.mm,
    );
    await Printing.layoutPdf(
      onLayout: (_) async {
        final document = pw.Document();
        document.addPage(
          pw.Page(
            pageFormat: pageFormat,
            build: (_) => pw.Text(
              _receiptText(reprintNumber: count > 1 ? count - 1 : null),
              style: pw.TextStyle(font: pw.Font.courier(), fontSize: 9),
            ),
          ),
        );
        return document.save();
      },
    );
  }

  Future<void> _printThermal() async {
    await widget.printController.printSaleReceipt(
      receipt: _receipt,
      receiptSettings: widget.settings,
      storeSettings: widget.storeSettings,
      printerSettings: widget.printerSettings,
      cashierName: sale['cashier_name']?.toString(),
    );
  }

  Future<void> _voidSale() async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const VoidSaleReasonDialog(),
    );
    if (!mounted || reason == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final managerPin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          const PinPadDialog(title: 'Owner / Manager PIN to void sale'),
    );
    if (!mounted || managerPin == null) return;
    setState(() => _voiding = true);
    try {
      final updated = await widget.onVoidSale(_receipt, reason, managerPin);
      if (!mounted) return;
      if (updated != null) setState(() => _receipt = updated);
    } finally {
      if (mounted) setState(() => _voiding = false);
    }
  }

  Future<void> _refundSale() async {
    if (widget.onRefundSale == null) return;
    if (widget.onlineActionsAvailable?.call() == false) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text(requiresInternetConnectionMessage)),
        );
      return;
    }
    final id = '${_receipt['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
    if (id.isEmpty) return;
    final refundLines = await widget.database.refundableSaleLines(id);
    if (!mounted || refundLines.isEmpty) return;
    final draft = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => RefundSaleDialog(items: refundLines),
    );
    if (!mounted || draft == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final managerPin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          const PinPadDialog(title: 'Owner / Manager PIN to refund sale'),
    );
    if (!mounted || managerPin == null) return;
    setState(() => _refunding = true);
    try {
      final id = const Uuid().v4();
      final settlementId = const Uuid().v4();
      final items = draft['items'] as List<Map<String, dynamic>>;
      final amount = items.fold<int>(
        0,
        (sum, line) => sum + (line['refundAmountCentavos']! as int),
      );
      final request = <String, dynamic>{
        'refundId': id,
        'reason': draft['reason'],
        'items': items,
        'settlements': [
          {
            'id': settlementId,
            'method': draft['method'],
            'amountCentavos': amount,
            'state': draft['state'],
          },
        ],
      };
      final result = await widget.onRefundSale!(_receipt, request, managerPin);
      if (!mounted || result == null) return;
      await _loadPendingSettlements();
    } finally {
      if (mounted) setState(() => _refunding = false);
    }
  }

  Future<void> _loadPendingSettlements() async {
    final id = '${_receipt['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
    if (id.isEmpty) return;
    final pending = await widget.database.pendingRefundSettlements(id);
    final lines = await widget.database.refundableSaleLines(id);
    if (!mounted) return;
    setState(() {
      _pendingSettlements = pending;
      _refundableLines = lines;
    });
  }

  Future<void> _confirmRefundSettlement(String settlementId) async {
    final callback = widget.onConfirmRefundSettlement;
    if (callback == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final managerPin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PinPadDialog(
        title: 'Owner / Manager PIN to confirm refund payout',
      ),
    );
    if (!mounted || managerPin == null) return;
    setState(() => _refunding = true);
    try {
      final confirmed = await callback(settlementId, managerPin);
      if (!mounted || !confirmed) return;
      await _loadPendingSettlements();
    } finally {
      if (mounted) setState(() => _refunding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    final paperWidth = widget.settings['receipt_paper_width'] == '80mm'
        ? 80.0
        : 58.0;
    final receiptWidth = paperWidth * 96 / 25.4;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PosPageHeader(
                      icon: Icons.receipt_long_outlined,
                      title: 'Order #$orderNumber',
                      subtitle:
                          'Review receipt details and transaction actions.',
                      actions: [],
                    ),
                    const SizedBox(height: 16),
                    if (_isVoided)
                      Container(
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.dangerSoft,
                          border: Border.all(color: semantic.danger),
                          borderRadius: BorderRadius.circular(
                            AppRadius.control,
                          ),
                        ),
                        child: Text(
                          'VOIDED\n${sale['void_reason'] ?? _receipt['void_reason'] ?? ''}\n'
                          '${sale['voided_at'] ?? _receipt['voided_at'] ?? ''}\n'
                          '${(sale['voided_by_user'] ?? _receipt['voided_by_user']) is Map ? ((sale['voided_by_user'] ?? _receipt['voided_by_user']) as Map)['name'] ?? 'Manager' : 'Manager'}',
                          style: TextStyle(
                            color: semantic.danger,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Center(
                          child: Container(
                            width: math
                                .min(
                                  receiptWidth,
                                  math.max(0.0, constraints.maxWidth - 72),
                                )
                                .toDouble(),
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              border: Border.all(color: AppColors.border),
                              borderRadius: BorderRadius.circular(
                                AppRadius.control,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.settings['store_logo_blob']
                                    is Uint8List)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: Image.memory(
                                      widget.settings['store_logo_blob']
                                          as Uint8List,
                                      height: 64,
                                      fit: BoxFit.contain,
                                    ),
                                  ),
                                SelectableText(
                                  _receiptText(
                                    reprintNumber: _reprintCount > 1
                                        ? _reprintCount - 1
                                        : null,
                                  ),
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final reprintButtons = [
                        OutlinedButton.icon(
                          onPressed: _print,
                          icon: const Icon(Icons.print_outlined),
                          label: const Text('Reprint PDF'),
                        ),
                        ThermalPrintButton(
                          label: 'Thermal Reprint',
                          onPrint: _printThermal,
                        ),
                      ];
                      if (constraints.maxWidth < 520) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            reprintButtons[0],
                            const SizedBox(height: 8),
                            reprintButtons[1],
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: reprintButtons[0]),
                          const SizedBox(width: 12),
                          Expanded(child: reprintButtons[1]),
                        ],
                      );
                    },
                  ),
                  if (!_isVoided && sale['status'] == 'completed') ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _voiding ? null : _voidSale,
                        icon: const Icon(Icons.cancel_outlined),
                        label: Text(_voiding ? 'Voiding…' : 'Void Sale'),
                      ),
                    ),
                    if (widget.onRefundSale != null &&
                        _refundableLines.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed:
                              _refunding ||
                                  widget.onlineActionsAvailable?.call() == false
                              ? null
                              : _refundSale,
                          icon: const Icon(Icons.currency_exchange),
                          label: Text(
                            _refunding ? 'Refunding…' : 'Refund items',
                          ),
                        ),
                      ),
                    ],
                    if (widget.cloudMode &&
                        widget.onlineActionsAvailable?.call() == false)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.warningSoft,
                            borderRadius: BorderRadius.circular(
                              AppRadius.control,
                            ),
                            border: Border.all(color: AppColors.warning),
                          ),
                          child: const Text(
                            'Refunds require an active internet connection and are not queued for offline sync.',
                            style: TextStyle(
                              color: AppColors.inkPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                  for (final settlement in _pendingSettlements)
                    if (widget.onConfirmRefundSettlement != null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _refunding
                              ? null
                              : () => _confirmRefundSettlement(
                                  '${settlement['id']}',
                                ),
                          icon: const Icon(Icons.check_circle_outline),
                          label: Text(
                            'Confirm ${settlement['refund_method']} refund payout · '
                            'PHP ${((settlement['amount_centavos'] as num) / 100).toStringAsFixed(2)}',
                          ),
                        ),
                      ),
                    ],
                  for (final settlement in _pendingSettlements)
                    if (widget.onConfirmRefundSettlement == null) ...[
                      const SizedBox(height: 8),
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.info_outline),
                        title: Text(
                          'Pending ${settlement['refund_method']} refund payout',
                        ),
                        subtitle: const Text(
                          'V1 cannot update payout status after refund creation. Set the correct status when recording the refund.',
                        ),
                      ),
                    ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RefundSaleDialog extends StatefulWidget {
  const RefundSaleDialog({required this.items, super.key});

  final List<Map<String, dynamic>> items;

  @override
  State<RefundSaleDialog> createState() => _RefundSaleDialogState();
}

class _RefundSaleDialogState extends State<RefundSaleDialog> {
  late final List<TextEditingController> _quantities;
  late final List<String> _dispositions;
  final _reason = TextEditingController();
  String _method = 'CASH';
  String _state = 'CONFIRMED';

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  @override
  void initState() {
    super.initState();
    _quantities = List.generate(
      widget.items.length,
      (_) => TextEditingController(text: '0'),
    );
    _dispositions = List.filled(widget.items.length, 'RESTOCK');
  }

  @override
  void dispose() {
    for (final controller in _quantities) {
      controller.dispose();
    }
    _reason.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _selectedItems {
    final selected = <Map<String, dynamic>>[];
    for (var index = 0; index < widget.items.length; index++) {
      final source = widget.items[index];
      final quantity = double.tryParse(_quantities[index].text.trim()) ?? 0;
      final originalQuantity = _number(source['quantity']);
      if (quantity <= 0 || !quantity.isFinite || quantity > originalQuantity) {
        continue;
      }
      final lineAmountCents = (_number(source['line_total']) * 100).round();
      final amount = (lineAmountCents * quantity / originalQuantity).round();
      if (amount <= 0) continue;
      selected.add({
        'saleItemId': source['saleItemId'],
        'quantity': quantity,
        'refundAmountCentavos': amount,
        'stockDisposition': _dispositions[index],
      });
    }
    return selected;
  }

  @override
  Widget build(BuildContext context) {
    final selectedItems = _selectedItems;
    final total = selectedItems.fold<int>(
      0,
      (sum, line) => sum + (line['refundAmountCentavos']! as int),
    );
    return AlertDialog(
      title: const Text('Refund sale items'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < widget.items.length; index++)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${widget.items[index]['product_name']} · '
                          'sold ${widget.items[index]['quantity']}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        TextField(
                          controller: _quantities[index],
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Quantity to refund',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        DropdownButtonFormField<String>(
                          initialValue: _dispositions[index],
                          decoration: const InputDecoration(
                            labelText: 'Stock disposition',
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: 'RESTOCK',
                              child: Text('Restock'),
                            ),
                            DropdownMenuItem(
                              value: 'DAMAGED',
                              child: Text('Damaged'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _dispositions[index] = value);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              TextField(
                controller: _reason,
                maxLength: 1000,
                decoration: const InputDecoration(
                  labelText: 'Reason (required)',
                ),
                onChanged: (_) => setState(() {}),
              ),
              DropdownButtonFormField<String>(
                initialValue: _method,
                decoration: const InputDecoration(labelText: 'Refund method'),
                items: const [
                  DropdownMenuItem(value: 'CASH', child: Text('Cash')),
                  DropdownMenuItem(value: 'GCASH', child: Text('GCash')),
                  DropdownMenuItem(value: 'MAYA', child: Text('Maya')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _method = value);
                },
              ),
              DropdownButtonFormField<String>(
                initialValue: _state,
                decoration: const InputDecoration(
                  labelText: 'Settlement status',
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'CONFIRMED',
                    child: Text('Confirmed now'),
                  ),
                  DropdownMenuItem(
                    value: 'PENDING',
                    child: Text('Pending payout'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _state = value);
                },
              ),
              const SizedBox(height: 12),
              Text(
                'Refund total: PHP ${(total / 100).toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: total > 0 && _reason.text.trim().isNotEmpty
              ? () => Navigator.pop(context, {
                  'reason': _reason.text.trim(),
                  'items': selectedItems,
                  'method': _method,
                  'state': _state,
                })
              : null,
          child: const Text('Continue to PIN'),
        ),
      ],
    );
  }
}

class VoidSaleReasonDialog extends StatefulWidget {
  const VoidSaleReasonDialog({super.key});

  @override
  State<VoidSaleReasonDialog> createState() => _VoidSaleReasonDialogState();
}

class _VoidSaleReasonDialogState extends State<VoidSaleReasonDialog> {
  final _reasonController = TextEditingController();

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Void sale'),
    content: TextField(
      controller: _reasonController,
      autofocus: true,
      maxLength: 1000,
      maxLines: 4,
      decoration: const InputDecoration(
        labelText: 'Reason (required)',
        alignLabelWithHint: true,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (_reasonController.text.trim().isEmpty) return;
          Navigator.pop(context, _reasonController.text.trim());
        },
        child: const Text('Continue'),
      ),
    ],
  );
}
