import 'package:material_ui/material_ui.dart';

Future<String?> showAdminPinDialog(BuildContext context) => showDialog<String>(
  context: context,
  barrierDismissible: false,
  builder: (context) => const _AdminPinDialog(),
);

class _AdminPinDialog extends StatefulWidget {
  const _AdminPinDialog();

  @override
  State<_AdminPinDialog> createState() => _AdminPinDialogState();
}

class _AdminPinDialogState extends State<_AdminPinDialog> {
  final _formKey = GlobalKey<FormState>();
  final _pin = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Owner / Manager PIN'),
    content: SizedBox(
      width: 360,
      child: Form(
        key: _formKey,
        child: TextFormField(
          controller: _pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(
            labelText: '4–6 digit PIN',
            counterText: '',
            prefixIcon: Icon(Icons.lock_outline),
          ),
          validator: (value) =>
              value != null && RegExp(r'^\d{4,6}$').hasMatch(value)
              ? null
              : 'Enter a 4–6 digit PIN.',
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Continue')),
    ],
  );

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(_pin.text);
  }
}
