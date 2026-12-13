import '../persistence/pos_database.dart';
import 'mobile_api.dart';

Future<Map<String, dynamic>> syncQueuedSales({
  required PosDatabase database,
  required PosRemoteDataSource api,
  required List<Map<String, dynamic>> sales,
}) async {
  final response = await api.syncSales(sales);
  await database.markSynced(response);
  return response;
}
