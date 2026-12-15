import 'package:material_ui/material_ui.dart';

import '../../../shared/presentation/pin_code_keypad.dart';
import '../../../theme/app_theme.dart';

class PinPadDialog extends StatefulWidget {
  const PinPadDialog({this.title = 'Enter PIN', super.key});

  final String title;

  @override
  State<PinPadDialog> createState() => _PinPadDialogState();
}

class _PinPadDialogState extends State<PinPadDialog> {
  String _pin = '';

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final verticalInsets =
        MediaQuery.paddingOf(context).vertical +
        MediaQuery.viewInsetsOf(context).vertical;
    final maximumHeight = PinCodeKeypad.usesPhysicalKeyboard ? 280.0 : 440.0;
    final minimumHeight = PinCodeKeypad.usesPhysicalKeyboard ? 240.0 : 240.0;
    final dialogHeight = (screenSize.height - verticalInsets - 24)
        .clamp(minimumHeight, maximumHeight)
        .toDouble();
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 8),
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        constraints: BoxConstraints(
          minWidth: 260,
          maxWidth: 420,
          maxHeight: dialogHeight,
        ),
        child: SizedBox(
          key: const ValueKey('pin-pad-panel'),
          width: (screenSize.width - 40).clamp(260.0, 420.0).toDouble(),
          height: dialogHeight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              children: [
                SizedBox(
                  height: 32,
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Close PIN entry',
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 36,
                          height: 36,
                        ),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                      const Spacer(),
                      Text(
                        'SECURE ENTRY',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.w700,
                          color: AppColors.inkMuted,
                        ),
                      ),
                      const Spacer(),
                      const SizedBox(width: 36),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (PinCodeKeypad.usesPhysicalKeyboard) ...[
                  const SizedBox(height: 16),
                  PinCodeKeypad(
                    value: _pin,
                    onChanged: (value) => setState(() => _pin = value),
                  ),
                  const SizedBox(height: 16),
                ] else
                  Expanded(
                    child: PinCodeKeypad(
                      value: _pin,
                      onChanged: (value) => setState(() => _pin = value),
                    ),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                        ),
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 40),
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
}
