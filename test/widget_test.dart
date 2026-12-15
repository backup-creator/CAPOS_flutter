import 'package:ca_pos_mobile/features/auth/presentation/local_store_screens.dart';
import 'package:ca_pos_mobile/features/operations/presentation/pin_pad_dialog.dart';
import 'package:ca_pos_mobile/features/operations/presentation/shift_pin_amount_dialog.dart';
import 'package:ca_pos_mobile/shared/presentation/pin_code_keypad.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'PIN pad keeps its final keypad row and actions above system bar',
    (tester) async {
      tester.view.physicalSize = const Size(360, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(bottom: 24),
              viewPadding: const EdgeInsets.only(bottom: 24),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<String>(
                  context: context,
                  builder: (_) => const PinPadDialog(
                    title: 'Admin PIN to start business day',
                  ),
                ),
                child: const Text('Open PIN'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open PIN'));
      await tester.pumpAndSettle();

      final continueButton = find.text('Continue');
      final lastKey = find.text('0');
      expect(continueButton, findsOneWidget);
      expect(lastKey, findsOneWidget);
      expect(tester.getRect(continueButton).bottom, lessThanOrEqualTo(444));
      expect(tester.getRect(lastKey).bottom, lessThanOrEqualTo(444));
      expect(find.byType(Scrollable), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PIN pad stays compact on large desktop viewports', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<String>(
                context: context,
                builder: (_) => const PinPadDialog(
                  title: 'Owner / Manager PIN for Store Backoffice',
                ),
              ),
              child: const Text('Open PIN'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open PIN'));
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(const ValueKey('pin-pad-panel'))).height,
      lessThanOrEqualTo(280),
    );
    expect(find.text('SECURE ENTRY'), findsOneWidget);
    expect(find.byKey(const ValueKey('pin-keyboard-field')), findsOneWidget);
    expect(find.byType(PinCodeKeypad), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(1280, 800), const Size(1024, 768)]) {
    testWidgets('standalone setup has no overflow at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: const LocalStoreSetupScreen(checkRestoreAvailability: false),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('restore-standalone-backup')),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    'standalone setup action scrolls clear of the Android bottom inset',
    (tester) async {
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(bottom: 48),
                viewPadding: const EdgeInsets.only(bottom: 48),
              ),
              child: const LocalStoreSetupScreen(
                checkRestoreAvailability: false,
              ),
            ),
          ),
        ),
      );

      final restoreAction = find.byKey(
        const ValueKey('restore-standalone-backup'),
      );
      await tester.ensureVisible(restoreAction);
      await tester.pumpAndSettle();

      expect(tester.getRect(restoreAction).bottom, lessThanOrEqualTo(852));
    },
  );

  testWidgets('PIN pad accepts a four-digit PIN using touch keys', (
    tester,
  ) async {
    String? entered;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                entered = await showDialog<String>(
                  context: context,
                  builder: (_) => const PinPadDialog(),
                );
              },
              child: const Text('Open keypad'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open keypad'));
    await tester.pumpAndSettle();
    for (var index = 0; index < 4; index++) {
      await tester.tap(find.text('1').first);
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(entered, '1111');
  });

  testWidgets('End Shift verifies PIN and cash in one dialog route', (
    tester,
  ) async {
    final result = await _runShiftAmountFlow(
      tester,
      title: 'End Shift',
      amountTitle: 'Actual cash count',
      amountLabel: 'Cash counted',
      actionLabel: 'End shift',
    );
    expect(result.pin, '1111');
    expect(result.amount, 100);
    expect(result.member['id'], 25);
  });

  testWidgets(
    'Start Shift verifies PIN and opening float in one dialog route',
    (tester) async {
      final result = await _runShiftAmountFlow(
        tester,
        title: 'Start Shift',
        amountTitle: 'Opening float',
        amountLabel: 'Opening cash',
        actionLabel: 'Start shift',
      );
      expect(result.pin, '1111');
      expect(result.amount, 100);
      expect(result.member['id'], 25);
    },
  );
}

Future<ShiftPinAmountInput> _runShiftAmountFlow(
  WidgetTester tester, {
  required String title,
  required String amountTitle,
  required String amountLabel,
  required String actionLabel,
}) async {
  ShiftPinAmountInput? result;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await showDialog<ShiftPinAmountInput>(
                context: context,
                builder: (_) => ShiftPinAmountDialog(
                  title: title,
                  amountTitle: amountTitle,
                  amountLabel: amountLabel,
                  actionLabel: actionLabel,
                  verifyPin: (pin) async => pin == '1111' ? {'id': 25} : null,
                ),
              );
            },
            child: Text('Open $title'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open $title'));
  await tester.pumpAndSettle();
  for (var index = 0; index < 4; index++) {
    await tester.tap(find.text('1').first);
    await tester.pump();
  }
  await tester.tap(find.text('Verify PIN'));
  await tester.pumpAndSettle();
  expect(find.text(amountTitle), findsOneWidget);
  await tester.enterText(find.byType(TextFormField), '100');
  await tester.tap(find.text(actionLabel));
  await tester.pumpAndSettle();
  return result!;
}
