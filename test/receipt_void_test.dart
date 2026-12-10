import 'package:ca_pos_mobile/features/receipts/presentation/receipt_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'void reason controller survives confirmation and route teardown',
    (tester) async {
      String? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showDialog<String>(
                    context: context,
                    builder: (_) => const VoidSaleReasonDialog(),
                  );
                },
                child: const Text('Open void dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open void dialog'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Wrong item');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(result, 'Wrong item');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('void reason dialog can be cancelled cleanly', (tester) async {
    String? result = 'pending';

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  builder: (_) => const VoidSaleReasonDialog(),
                );
              },
              child: const Text('Open void dialog'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open void dialog'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });
}
