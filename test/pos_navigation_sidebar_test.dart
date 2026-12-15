import 'package:ca_pos_mobile/core/models/mobile_permissions.dart';
import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_navigation_sidebar.dart';
import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_order_and_loyalty_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('collapsed sidebar keeps Sign Out icon-only and actionable', (
    tester,
  ) async {
    PosNavigationAction? selectedAction;
    int? selectedDestination;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'owner',
            isStandalone: true,
            isOnline: false,
            permissions: const MobileBackofficePermissions(),
            storeName: 'Local Store',
            selectedIndex: 0,
            pendingCount: 0,
            initiallyExpanded: false,
            onDestinationSelected: (index) => selectedDestination = index,
            onAction: (action) => selectedAction = action,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Dashboard'), findsOneWidget);
    expect(find.byTooltip('Counter / POS'), findsNothing);
    expect(find.byTooltip('Shifts & Cash'), findsNothing);
    await tester.tap(find.byTooltip('Dashboard'));
    expect(selectedDestination, 2);

    expect(find.byTooltip('Sign Out'), findsOneWidget);
    expect(find.text('Sign Out'), findsNothing);
    await tester.tap(find.byTooltip('Sign Out'));
    expect(selectedAction, PosNavigationAction.signOut);
  });

  testWidgets('expanded sidebar places Dashboard above navigation groups', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'owner',
            isStandalone: true,
            isOnline: false,
            permissions: const MobileBackofficePermissions(),
            storeName: 'Local Store',
            selectedIndex: 2,
            pendingCount: 0,
            onDestinationSelected: (_) {},
            onAction: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('Dashboard')).dy,
      lessThan(tester.getTopLeft(find.text('Counter / POS')).dy),
    );
  });

  testWidgets('Settings is a single Manager and Owner destination', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    PosNavigationAction? selectedAction;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'owner',
            isStandalone: true,
            isOnline: false,
            permissions: const MobileBackofficePermissions(),
            storeName: 'Local Store',
            selectedIndex: 0,
            pendingCount: 0,
            onDestinationSelected: (_) {},
            onAction: (action) => selectedAction = action,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('POS Controls'), findsNothing);
    expect(find.text('Printer & Device'), findsNothing);
    expect(find.text('Unlock Settings'), findsNothing);
    await tester.ensureVisible(find.text('Settings'));
    await tester.tap(find.text('Settings'));
    expect(selectedAction, PosNavigationAction.settings);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PosNavigationSidebar(
            role: 'cashier',
            isStandalone: true,
            isOnline: false,
            permissions: const MobileBackofficePermissions(),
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

    expect(find.text('Settings'), findsNothing);
  });

  testWidgets('order controls offer Delivery and hide Dine-In table field', (
    tester,
  ) async {
    String orderType = 'dine_in';
    String tableLabel = 'Table 4';
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: PosOrderAndLoyaltyControls(
              isRestaurant: true,
              orderType: orderType,
              onOrderTypeChanged: (value) => setState(() {
                orderType = value;
                if (value != 'dine_in') tableLabel = '';
              }),
              onTableLabelChanged: (value) => tableLabel = value,
              hasLoyalty: false,
              loyaltySearchController: TextEditingController(),
              onLoyaltyLookup: () {},
              onAddLoyaltyCustomer: () {},
              customer: null,
              customerMatches: const [],
              requiredStamps: 0,
              requiredStampsLabel: '0',
              loyaltyRedeem: false,
              onToggleLoyaltyRedeem: (_) {},
              onSelectCustomer: (_) {},
              pointsEnabled: false,
              pointsSearchController: TextEditingController(),
              redeemPointsController: TextEditingController(),
              pointsCustomer: null,
              pointsCustomerMatches: const [],
              pointsPerPoint: 0,
              onPointsLookup: () {},
              onAddPointsCustomer: () {},
              onAdjustPoints: () {},
              onRemovePointsCustomer: () {},
              onSelectPointsCustomer: (_) {},
              onRedeemPointsChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Dine-In'), findsOneWidget);
    expect(find.text('Take-Out'), findsOneWidget);
    expect(find.text('Delivery'), findsOneWidget);
    expect(find.text('Table'), findsOneWidget);

    await tester.tap(find.text('Delivery'));
    await tester.pumpAndSettle();
    expect(find.text('Table'), findsNothing);
    expect(orderType, 'delivery');
    expect(tableLabel, '');
  });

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
        find.text('Settings'),
        250,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.text('Catalog & Categories'), findsOneWidget);
      expect(find.text('Inventory & Stock'), findsOneWidget);
      expect(find.text('Staff & PINs'), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Store, Tax & Receipt'), findsNothing);
      expect(find.text('POS & Security'), findsNothing);
      expect(find.text('Printer & Device'), findsNothing);
      expect(find.text('Web Admin Portal'), findsNothing);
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
    await tester.scrollUntilVisible(
      find.text('Settings'),
      250,
      scrollable: find.byType(Scrollable).first,
    );

    expect(find.text('Read-only while Cloud is offline'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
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
