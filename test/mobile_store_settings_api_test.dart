import 'dart:convert';
import 'dart:typed_data';

import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'workspace settings patch includes the selected branch and updated_at',
    () async {
      final api = MobileApi(
        const FlutterSecureStorage(),
        selectedStoreUuidReader: () async => 'branch-uuid',
        tokenReader: () async => null,
      );
      addTearDown(api.dispose);
      api.dio.options.baseUrl = 'https://candera.site/';
      final adapter = _SettingsAdapter();
      api.dio.httpClientAdapter = adapter;

      await api.patchStoreSettings({
        'updated_at': '2026-12-13T10:00:00+00:00',
        'allow_negative_stock': false,
        'receipt_tin': 'TIN-123456',
        'receipt_header_note': 'Thank you for shopping locally',
        'vat_registered': true,
        'vat_rate': 10.5,
      });

      expect(adapter.requestUri?.path, '/api/v1/mobile/store-settings');
      expect(adapter.requestMethod, 'PATCH');
      expect(adapter.requestBody, {
        'updated_at': '2026-12-13T10:00:00+00:00',
        'allow_negative_stock': false,
        'receipt_tin': 'TIN-123456',
        'receipt_header_note': 'Thank you for shopping locally',
        'vat_registered': true,
        'vat_rate': 10.5,
        'store_uuid': 'branch-uuid',
      });
    },
  );
}

class _SettingsAdapter implements HttpClientAdapter {
  Uri? requestUri;
  String? requestMethod;
  Map<String, dynamic>? requestBody;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestUri = options.uri;
    requestMethod = options.method;
    final body = requestStream == null
        ? ''
        : await utf8.decoder.bind(requestStream).join();
    requestBody = jsonDecode(body) as Map<String, dynamic>;

    return ResponseBody.fromString(
      jsonEncode({'store_settings': {}}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
