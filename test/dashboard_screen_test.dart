import 'package:ca_pos_mobile/features/pos/presentation/dashboard_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('live business-day totals take precedence over top-level sales', () {
    expect(
      DashboardScreen.netSales({
        'net_sales': 12.0,
        'live_totals': {'net_sales': 48.5},
      }),
      48.5,
    );
  });

  for (final standalone in [false, true]) {
    for (final size in [
      const Size(320, 740),
      const Size(600, 900),
      const Size(1280, 800),
    ]) {
      testWidgets(
        'dashboard fits ${standalone ? 'Standalone' : 'Cloud'} at $size',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: DashboardScreen(
                  tenant: const {'name': 'Main Store'},
                  entitlements: const {
                    'plan': {'name': 'Cloud Premium', 'code': 'cloud_premium'},
                  },
                  subscription: const {'status': 'active'},
                  storeSettings: const {
                    'store_name': 'Main Store',
                    'store_uuid': 'main-branch-uuid',
                  },
                  businessDay: const {
                    'business_date': '2026-12-13',
                    'net_sales': 12,
                    'live_totals': {
                      'net_sales': 48.5,
                      'gross_sales': 52,
                      'transactions_count': 4,
                    },
                  },
                  currentShift: null,
                  lowStockCount: 2,
                  pendingOfflineSales: 3,
                  standalone: standalone,
                  online: !standalone,
                  lastCloudRefresh: '2026-12-13T10:00:00Z',
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('Dashboard'), findsOneWidget);
          expect(find.text('Pending Offline Sales'), findsOneWidget);
          expect(find.text('3'), findsOneWidget);
          expect(find.text('₱48.50'), findsOneWidget);
          expect(
            find.text(
              standalone ? 'Standalone Offline Edition' : 'Cloud Premium',
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
