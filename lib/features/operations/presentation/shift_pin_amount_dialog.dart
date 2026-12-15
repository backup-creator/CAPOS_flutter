import 'package:material_ui/material_ui.dart';

import '../../../shared/presentation/pin_code_keypad.dart';

class ShiftPinAmountInput {
  const ShiftPinAmountInput({
    required this.pin,
    required this.amount,
    required this.member,
    this.reason = '',
  });

  final String pin;
  final double amount;
  final Map<String, dynamic> member;
  final String reason;
}

class ShiftPinAmountDialog extends StatefulWidget {
  const ShiftPinAmountDialog({
    required this.title,
    required this.amountTitle,
    required this.amountLabel,
    required this.actionLabel,
    required this.verifyPin,
    this.requireReason = false,
    this.requirePositiveAmount = false,
    this.reasonLabel = 'Reason',
    super.key,
  });

  final String title;
  final String amountTitle;
  final String amountLabel;
  final String actionLabel;
  final Future<Map<String, dynamic>?> Function(String pin) verifyPin;
  final bool requireReason;
  final bool requirePositiveAmount;
  final String reasonLabel;

  @override
  State<ShiftPinAmountDialog> createState() => _ShiftPinAmountDialogState();
}

class _ShiftPinAmountDialogState extends State<ShiftPinAmountDialog> {
  final _cashController = TextEditingController();
  final _reasonController = TextEditingController();
  final _cashFormKey = GlobalKey<FormState>();
  String _pin = '';
  String? _error;
  bool _verified = false;
  bool _busy = false;
  Map<String, dynamic>? _member;

  @override
  void dispose() {
    _cashController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (!RegExp(r'^\d{4,6}$').hasMatch(_pin)) {
      setState(() => _error = 'Enter a 4–6 digit PIN.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final member = await widget.verifyPin(_pin);
    if (!mounted) return;
    setState(() {
      _verified = member != null;
      _member = member;
      _busy = false;
      if (member == null) _error = 'PIN not recognized.';
    });
  }

  void _submit() {
    if (!_cashFormKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      ShiftPinAmountInput(
        pin: _pin,
        amount: double.parse(_cashController.text),
        member: _member!,
        reason: _reasonController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final maximumHeight = PinCodeKeypad.usesPhysicalKeyboard ? 360.0 : 680.0;
    final dialogHeight = (screenSize.height - bottomInset - 32)
        .clamp(240.0, maximumHeight)
        .toDouble();
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: (screenSize.width - 32).clamp(260.0, 480.0).toDouble(),
          height: dialogHeight,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: _verified ? _cashCountStep() : _pinStep(),
          ),
        ),
      ),
    );
  }

  Widget _pinStep() => Column(
    children: [
      Text(
        '${widget.title} · Enter PIN',
        style: Theme.of(context).textTheme.titleLarge,
        textAlign: TextAlign.center,
      ),
      if (_error != null) ...[
        const SizedBox(height: 8),
        Text(
          _error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ],
      const SizedBox(height: 8),
      Expanded(
        child: PinCodeKeypad(
          value: _pin,
          onChanged: (value) => setState(() {
            _pin = value;
            _error = null;
          }),
        ),
      ),
      const SizedBox(height: 4),
      Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _busy ? null : _verify,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Verify PIN'),
            ),
          ),
        ],
      ),
    ],
  );

  Widget _cashCountStep() => Form(
    key: _cashFormKey,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.amountTitle,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _cashController,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            prefixText: '₱ ',
            labelText: widget.amountLabel,
          ),
          validator: (value) {
            final amount = double.tryParse(value ?? '');
            return amount != null &&
                    amount.isFinite &&
                    (widget.requirePositiveAmount ? amount > 0 : amount >= 0)
                ? null
                : widget.requirePositiveAmount
                ? 'Enter an amount greater than zero'
                : 'Enter a valid non-negative cash count';
          },
        ),
        if (widget.requireReason) ...[
          const SizedBox(height: 12),
          TextFormField(
            controller: _reasonController,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: widget.reasonLabel),
            validator: (value) =>
                (value ?? '').trim().isNotEmpty ? null : 'A reason is required',
          ),
        ],
        const SizedBox(height: 20),
        FilledButton(onPressed: _submit, child: Text(widget.actionLabel)),
        TextButton(
          onPressed: () => setState(() {
            _verified = false;
            _cashController.clear();
            _reasonController.clear();
            _pin = '';
          }),
          child: const Text('Back to PIN'),
        ),
      ],
    ),
  );
}
