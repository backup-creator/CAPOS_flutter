import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../theme/app_theme.dart';

class PinCodeKeypad extends StatefulWidget {
  const PinCodeKeypad({
    required this.value,
    required this.onChanged,
    this.maxLength = 6,
    super.key,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final int maxLength;

  static bool get usesPhysicalKeyboard =>
      !kIsWeb &&
      const {
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }.contains(defaultTargetPlatform);

  @override
  State<PinCodeKeypad> createState() => _PinCodeKeypadState();
}

class _PinCodeKeypadState extends State<PinCodeKeypad> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant PinCodeKeypad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && _controller.text != widget.value) {
      _controller
        ..text = widget.value
        ..selection = TextSelection.collapsed(offset: widget.value.length);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _press(String key) {
    final next = switch (key) {
      'clear' => '',
      'back' =>
        widget.value.isEmpty
            ? widget.value
            : widget.value.substring(0, widget.value.length - 1),
      _ =>
        widget.value.length < widget.maxLength
            ? '${widget.value}$key'
            : widget.value,
    };
    if (next != widget.value) widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    if (PinCodeKeypad.usesPhysicalKeyboard) {
      return TextField(
        key: const ValueKey('pin-keyboard-field'),
        controller: _controller,
        obscureText: true,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(widget.maxLength),
        ],
        onChanged: widget.onChanged,
        decoration: InputDecoration(
          labelText: 'Manager / Owner PIN',
          hintText: 'Enter 4–6 digits',
          prefixIcon: const Icon(Icons.lock_outline),
          counterText: '',
          suffixIcon: widget.value.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear PIN',
                  onPressed: () {
                    _controller.clear();
                    widget.onChanged('');
                  },
                  icon: const Icon(Icons.clear),
                ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary
                .withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(AppRadius.control),
            border: Border.all(
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.24),
            ),
          ),
          child: Semantics(
            label:
                'PIN, ${widget.value.length} of ${widget.maxLength} digits entered',
            child: ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var index = 0; index < widget.maxLength; index++) ...[
                    if (index > 0) const SizedBox(width: 10),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: 13,
                      height: 13,
                      decoration: BoxDecoration(
                        color: index < widget.value.length
                            ? Theme.of(context).colorScheme.primary
                            : AppColors.surface,
                        border: Border.all(
                          color: index < widget.value.length
                              ? Theme.of(context).colorScheme.primary
                              : AppColors.inkMuted.withValues(alpha: 0.55),
                          width: 1.5,
                        ),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 330),
          child: Column(
            children: [
              for (final keys in const [
                ['1', '2', '3'],
                ['4', '5', '6'],
                ['7', '8', '9'],
                ['clear', '0', 'back'],
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      for (final key in keys) ...[
                        if (key != keys.first) const SizedBox(width: 8),
                        Expanded(
                          child: Tooltip(
                            message: key == 'clear'
                                ? 'Clear PIN'
                                : key == 'back'
                                ? 'Delete last digit'
                                : key,
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                backgroundColor: AppColors.surface,
                                foregroundColor: AppColors.inkPrimary,
                                side: const BorderSide(color: AppColors.border),
                                minimumSize: const Size(0, 48),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.control,
                                  ),
                                ),
                              ),
                              onPressed: () => _press(key),
                              child: switch (key) {
                                'clear' => const Icon(
                                  Icons.clear_all,
                                  size: 22,
                                ),
                                'back' => const Icon(Icons.backspace_outlined),
                                _ => Text(
                                  key,
                                  style: AppTextStyles.tabularText(
                                    const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              },
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
