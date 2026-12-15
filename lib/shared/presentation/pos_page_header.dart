import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';

class PosPageHeader extends StatelessWidget {
  const PosPageHeader({
    required this.title,
    required this.icon,
    this.subtitle,
    this.actions = const [],
    this.onBack,
    this.backLabel = 'Back to Register',
    super.key,
  });

  final String title;
  final IconData icon;
  final String? subtitle;
  final List<Widget> actions;
  final VoidCallback? onBack;
  final String backLabel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final heading = Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.card),
            ),
            child: Icon(icon, color: Theme.of(context).colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
              ],
            ),
          ),
        ],
      );
      final trailing = <Widget>[
        ...actions,
        if (onBack != null)
          OutlinedButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back),
            label: Text(backLabel),
          ),
      ];

      if (constraints.maxWidth < 620) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading,
            if (trailing.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: trailing,
              ),
            ],
          ],
        );
      }

      return Row(
        children: [
          Expanded(child: heading),
          if (trailing.isNotEmpty) ...[
            const SizedBox(width: 16),
            Wrap(spacing: 8, runSpacing: 8, children: trailing),
          ],
        ],
      );
    },
  );
}
