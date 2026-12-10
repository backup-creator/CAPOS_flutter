import 'package:material_ui/material_ui.dart';

import '../../../theme/app_theme.dart';

class PinPadDialog extends StatefulWidget {
  const PinPadDialog({this.title = 'Enter PIN', super.key});

  final String title;

  @override
  State<PinPadDialog> createState() => _PinPadDialogState();
}

class _PinPadDialogState extends State<PinPadDialog> {
  String _pin = '';

  void _key(String value) {
    setState(() {
      if (value == 'clear') {
        _pin = '';
      } else if (value == 'back') {
        if (_pin.isNotEmpty) _pin = _pin.substring(0, _pin.length - 1);
      } else if (_pin.length < 6) {
        _pin += value;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final dialogHeight = (screenSize.height - bottomInset - 32)
        .clamp(220.0, 620.0)
        .toDouble();
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: (screenSize.width - 32).clamp(240.0, 420.0).toDouble(),
          height: dialogHeight,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                SizedBox(
                  height: 36,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  List.filled(_pin.length, '●').join(' '),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: GridView.count(
                    padding: EdgeInsets.zero,
                    crossAxisCount: 3,
                    childAspectRatio: 1.65,
                    children: [
                      for (var number = 1; number <= 9; number++)
                        _keyButton('$number'),
                      _keyButton('clear', icon: Icons.clear_all),
                      _keyButton('0'),
                      _keyButton('back', icon: Icons.backspace_outlined),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                        ),
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 44),
                        ),
                        onPressed: _pin.length >= 4
                            ? () => Navigator.pop(context, _pin)
                            : null,
                        child: const Text('Continue'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _keyButton(String key, {IconData? icon}) => Padding(
    padding: const EdgeInsets.all(2),
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: AppColors.surfaceSubtle,
        foregroundColor: AppColors.inkPrimary,
        side: const BorderSide(color: AppColors.border),
        minimumSize: const Size(0, 44),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: () => _key(key),
      child: icon == null
          ? Text(
              key,
              style: AppTextStyles.tabularText(
                const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
              ),
            )
          : Icon(icon),
    ),
  );
}
