import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'network/mobile_api.dart';
import 'printing/pos_printer_transport.dart';
import 'persistence/pos_database.dart';

final secureStorageProvider = Provider<FlutterSecureStorage>(
  (ref) => const FlutterSecureStorage(),
);

final mobileApiProvider = Provider<MobileApi>((ref) {
  final api = MobileApi(ref.watch(secureStorageProvider));
  ref.onDispose(api.dispose);
  return api;
});

final posRemoteDataSourceProvider = Provider<PosRemoteDataSource>(
  (ref) => ref.watch(mobileApiProvider),
);

final posDatabaseProvider = FutureProvider<PosDatabase>(
  (ref) => PosDatabase.open(),
);

final themeSeedKeyProvider = StateProvider<String>((ref) => 'EMERALD');

final posPrinterTransportProvider = Provider<PosPrinterTransport>(
  (ref) => PlatformPosPrinterTransport(),
);

final posPrintControllerProvider = Provider<PosPrintController>(
  (ref) => PosPrintController(ref.watch(posPrinterTransportProvider)),
);
