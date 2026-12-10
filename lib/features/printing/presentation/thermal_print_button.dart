import 'package:material_ui/material_ui.dart';

class ThermalPrintButton extends StatefulWidget {
  const ThermalPrintButton({
    required this.label,
    required this.onPrint,
    this.printImmediately,
    this.icon = Icons.print_outlined,
    super.key,
  });

  final String label;
  final Future<void> Function() onPrint;
  final Future<void> Function()? printImmediately;
  final IconData icon;

  @override
  State<ThermalPrintButton> createState() => _ThermalPrintButtonState();
}

class _ThermalPrintButtonState extends State<ThermalPrintButton> {
  bool _printing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final printImmediately = widget.printImmediately;
    if (printImmediately != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runPrint(printImmediately, announceSuccess: false);
      });
    }
  }

  Future<void> _runPrint(
    Future<void> Function() action, {
    bool announceSuccess = true,
  }) async {
    if (!mounted || _printing) return;
    setState(() {
      _printing = true;
      _error = null;
    });
    try {
      await action();
      if (!mounted) return;
      setState(() => _error = null);
      if (announceSuccess) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Thermal print sent.')));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Printer unavailable: $error');
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(_error!),
            action: SnackBarAction(
              label: 'Retry Print',
              onPressed: () => _runPrint(action),
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      OutlinedButton.icon(
        onPressed: _printing ? null : () => _runPrint(widget.onPrint),
        icon: _printing
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(_error == null ? widget.icon : Icons.refresh),
        label: Text(
          _printing
              ? 'Printing…'
              : _error == null
              ? widget.label
              : 'Retry Print',
        ),
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(_error!, style: const TextStyle(color: Colors.red)),
        ),
    ],
  );
}
