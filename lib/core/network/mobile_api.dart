import 'package:dio/dio.dart';

import '../models/offline_sale.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class PosRemoteDataSource {
  Uri get serverOrigin;

  Future<void> configureBaseUrl(String value);
  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    required String deviceName,
  });
  Future<Map<String, dynamic>> bootstrap();
  Future<AdminBridgeSession> requestAdminBridgeUrl({
    required String pin,
    String target = '/dashboard',
  });
  Future<Map<String, dynamic>> post(String path, {Map<String, dynamic>? data});
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
  });
  Future<Map<String, dynamic>> syncSales(List<Map<String, dynamic>> sales);
}

class MobileApi implements PosRemoteDataSource {
  MobileApi(this.storage)
    : dio = Dio(
        BaseOptions(
          baseUrl: defaultBaseUrl,
          connectTimeout: const Duration(seconds: 12),
          receiveTimeout: const Duration(seconds: 20),
          headers: const {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
        ),
      ) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final token = await storage.read(key: 'sanctum_token');
          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          handler.next(options);
        },
      ),
    );
  }

  static const defaultBaseUrl = 'http://10.0.2.2:8000';
  static const adminTargets = {
    '/dashboard',
    '/products',
    '/inventory',
    '/sales',
    '/reports',
    '/settings',
  };
  final FlutterSecureStorage storage;
  final Dio dio;

  @override
  Uri get serverOrigin {
    final server = Uri.parse(dio.options.baseUrl);
    return Uri(
      scheme: server.scheme,
      host: server.host,
      port: server.hasPort ? server.port : null,
    );
  }

  @override
  Future<void> configureBaseUrl(String value) async {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.hasScheme ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException(
        'Enter a valid http:// or https:// server URL.',
      );
    }
    final normalized = value.trim().replaceFirst(RegExp(r'/+$'), '');
    dio.options.baseUrl = '$normalized/';
    await storage.write(key: 'server_url', value: normalized);
  }

  @override
  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    required String deviceName,
  }) async {
    final response = await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/auth/login',
      data: {'email': email, 'password': password, 'device_name': deviceName},
    );
    return response.data!;
  }

  @override
  Future<Map<String, dynamic>> bootstrap() async =>
      (await dio.get<Map<String, dynamic>>('api/v1/mobile/bootstrap')).data!;

  @override
  Future<AdminBridgeSession> requestAdminBridgeUrl({
    required String pin,
    String target = '/dashboard',
  }) async {
    if (!adminTargets.contains(target)) {
      throw ArgumentError.value(target, 'target', 'Unsupported admin target');
    }
    final response = await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/admin-bridge-token',
      data: {'pin': pin, 'target': target},
    );
    final data = response.data;
    final bridgeUrl = data?['bridge_url'];
    final expiresIn = data?['expires_in'];
    if (bridgeUrl is! String || expiresIn is! num || expiresIn <= 0) {
      throw const FormatException('The server returned an invalid admin link.');
    }
    return AdminBridgeSession(
      url: resolveAdminBridgeUrl(bridgeUrl, serverOrigin),
      expiresIn: Duration(seconds: expiresIn.toInt()),
    );
  }

  static Uri resolveAdminBridgeUrl(String bridgeUrl, Uri configuredOrigin) {
    final parsed = Uri.tryParse(bridgeUrl);
    if (parsed == null ||
        !parsed.hasScheme ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      throw const FormatException('The server returned an invalid admin link.');
    }
    final isLoopback =
        parsed.host == '127.0.0.1' ||
        parsed.host == 'localhost' ||
        parsed.host == '::1';
    final resolved = isLoopback && _isLanOrEmulatorHost(configuredOrigin.host)
        ? parsed.replace(
            scheme: configuredOrigin.scheme,
            host: configuredOrigin.host,
            port: configuredOrigin.hasPort ? configuredOrigin.port : null,
          )
        : parsed;
    if (resolved.scheme != configuredOrigin.scheme ||
        resolved.host != configuredOrigin.host ||
        resolved.port != configuredOrigin.port) {
      throw const FormatException(
        'The admin link does not match the configured server origin.',
      );
    }
    return resolved;
  }

  static bool _isLanOrEmulatorHost(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) return false;
      octets.add(octet);
    }
    return octets[0] == 10 ||
        (octets[0] == 192 && octets[1] == 168) ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31);
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? data,
  }) async => (await dio.post<Map<String, dynamic>>(
    'api/v1/mobile/$path',
    data: data,
  )).data!;

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async => (await dio.get<Map<String, dynamic>>(
    'api/v1/mobile/$path',
    queryParameters: queryParameters,
  )).data!;

  @override
  Future<Map<String, dynamic>> syncSales(List<Map<String, dynamic>> sales) =>
      post(
        'sales/sync',
        data: {'sales': sales.map(sanitizeSalePayload).toList()},
      );
}

class AdminBridgeSession {
  const AdminBridgeSession({required this.url, required this.expiresIn});

  final Uri url;
  final Duration expiresIn;
}
