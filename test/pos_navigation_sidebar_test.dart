import 'package:ca_pos_mobile/core/models/mobile_permissions.dart';
import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_navigation_sidebar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'Cloud Manager sees permitted tools but not Owner-only settings',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PosNavigationSidebar(
              role: 'manager',
              isStandalone: false,
              isOnline: true,
              permissions: const MobileBackofficePermissions(
                canManageCatalog: true,
                canAdjustStock: true,
                canManageStaff: true,
              ),
              storeName: 'Cloud Store',
              selectedIndex: 0,
              pendingCount: 0,
              isPhoneDrawer: true,
              onDestinationSelected: (_) {},
              onAction: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('POS Controls'),
        250,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.text('Catalog & Categories'), findsOneWidget);
      expect(find.text('Inventory & Stock'), findsOneWidget);
      expect(find.text('Staff & PINs'), findsNothing);
      expect(find.text('Store, Tax & Receipt'), findsNothing);
      expect(find.text('POS Controls'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Web Admin Portal'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Printer & Device'), findsOneWidget);
      expect(find.text('Web Admin Portal'), findsOneWidget);
    },
  );

  testWidgets('Cloud offline hides portal and labels catalog read-only', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'tenant_admin',
            isStandalone: false,
            isOnline: false,
            permissions: const MobileBackofficePermissions(
              canManageCatalog: true,
              canAdjustStock: true,
              canManageStaff: true,
            ),
            storeName: 'Cloud Store',
            selectedIndex: 0,
            pendingCount: 0,
            isPhoneDrawer: true,
            onDestinationSelected: (_) {},
            onAction: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Read-only while Cloud is offline'), findsOneWidget);
    expect(find.text('Web Admin Portal'), findsNothing);
    expect(find.text('Staff & PINs'), findsOneWidget);
    expect(find.text('Backup & Restore'), findsNothing);
  });

  testWidgets('Cashier gets one PIN escalation and no backoffice groups', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'cashier',
            isStandalone: true,
            isOnline: false,
            permissions: const MobileBackofficePermissions(
              canManageCatalog: true,
              canAdjustStock: true,
              canManageStaff: true,
            ),
            storeName: 'Local Store',
            selectedIndex: 0,
            pendingCount: 0,
            isPhoneDrawer: true,
            onDestinationSelected: (_) {},
            onAction: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Manager / Owner Tools'), findsOneWidget);
    expect(find.text('Store-Floor Backoffice'), findsNothing);
    expect(find.text('Catalog & Categories'), findsNothing);
    expect(find.text('Staff & PINs'), findsNothing);
    expect(find.text('Backup & Restore'), findsNothing);
  });
}
