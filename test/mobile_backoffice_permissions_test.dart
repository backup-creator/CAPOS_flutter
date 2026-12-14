import 'package:ca_pos_mobile/core/models/mobile_permissions.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('permissions are parsed only from server-provided capability flags', () {
    expect(
      MobileBackofficePermissions.fromResponse({
        'role': 'manager',
        'permissions': {
          'can_manage_catalog': true,
          'can_adjust_stock': 1,
          'can_manage_staff': 'false',
        },
      }).toJson(),
      {
        'can_manage_catalog': true,
        'can_adjust_stock': true,
        'can_manage_staff': false,
      },
    );
    expect(
      MobileBackofficePermissions.fromResponse({'role': 'tenant_admin'})
          .toJson(),
      {
        'can_manage_catalog': false,
        'can_adjust_stock': false,
        'can_manage_staff': false,
      },
    );
  });

  test(
    'bootstrap hydration persists the capability flags in local session data',
    () async {
      final database = await PosDatabase.open(databasePath: ':memory:');
      addTearDown(database.close);

      await database.hydrate({
        'permissions': {
          'can_manage_catalog': true,
          'can_adjust_stock': true,
          'can_manage_staff': false,
        },
        'tenant': const {},
        'entitlements': const {},
        'receipt_settings': const {},
        'store_settings': const {},
        'categories': const [],
        'products': const [],
        'staff': const [],
        'loyalty_customers': const [],
        'loyalty_program': null,
        'business_day': null,
        'current_shift': null,
      });

      expect(await database.appData('permissions'), {
        'can_manage_catalog': true,
        'can_adjust_stock': true,
        'can_manage_staff': false,
      });
    },
  );
}
