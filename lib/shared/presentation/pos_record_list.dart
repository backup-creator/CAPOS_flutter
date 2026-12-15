import 'package:material_ui/material_ui.dart';

class PosRecordList extends StatelessWidget {
  const PosRecordList({
    required this.itemCount,
    required this.itemBuilder,
    required this.emptyLabel,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 16),
    super.key,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final String emptyLabel;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (itemCount == 0) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            emptyLabel,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: padding,
      itemCount: itemCount,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: itemBuilder(context, index),
      ),
    );
  }
}
