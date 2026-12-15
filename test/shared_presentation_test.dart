import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/features/auth/presentation/local_store_screens.dart';
import 'package:ca_pos_mobile/shared/presentation/pin_code_keypad.dart';
import 'package:ca_pos_mobile/shared/presentation/pos_page_header.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final size in [const Size(390, 844), const Size(1440, 900)]) {
    testWidgets('page header fits and navigates at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var wentBack = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: PosPageHeader(
                icon: Icons.point_of_sale_outlined,
                title: 'My Shift & X-Reading',
                subtitle: 'Review your shift or finish counting out.',
                actions: [
                  OutlinedButton(
                    onPressed: () {},
                    child: const Text('Shift action'),
                  ),
                ],
                onBack: () => wentBack = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('My Shift & X-Reading'), findsOneWidget);
      expect(find.text('Back to Register'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Back to Register'));
      expect(wentBack, isTrue);
    });
  }

  testWidgets(
    'shared PIN keypad supports entry, max length, delete, and clear',
    (tester) async {
      var pin = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SizedBox(
                height: 320,
                child: PinCodeKeypad(
                  value: pin,
                  onChanged: (value) => setState(() => pin = value),
                ),
              ),
            ),
          ),
        ),
      );

      for (final digit in ['1', '2', '3', '4', '5', '6', '7']) {
        await tester.tap(find.byTooltip(digit).first);
        await tester.pump();
      }
      expect(pin, '123456');
      expect(
        find.bySemanticsLabel('PIN, 6 of 6 digits entered'),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Delete last digit'));
      await tester.pump();
      expect(pin, '12345');

      await tester.tap(find.byTooltip('Clear PIN'));
      await tester.pump();
      expect(pin, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('desktop PIN entry uses the physical keyboard field', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    var pin = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => PinCodeKeypad(
              value: pin,
              onChanged: (value) => setState(() => pin = value),
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('pin-keyboard-field')), findsOneWidget);
    expect(find.text('1'), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('pin-keyboard-field')),
      '1234',
    );
    expect(pin, '1234');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Standalone unlock uses the shared keypad on a short screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late final PosDatabase database;
    await tester.runAsync(() async {
      database = await PosDatabase.open(databasePath: ':memory:');
    });
    addTearDown(() async => tester.runAsync(database.close));

    await tester.pumpWidget(
      MaterialApp(
        home: LocalStoreUnlockScreen(
          database: database,
          storeName: 'Local Store',
          onUnlocked: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PinCodeKeypad), findsOneWidget);
    expect(find.text('Unlock register'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Unlock register'),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });
}
