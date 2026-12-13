import 'dart:io';

import 'package:dio/dio.dart';

const requiresInternetConnectionMessage = 'Requires internet connection';

bool canRunOnlineAction({required bool online, required bool localMode}) =>
    online && !localMode;

bool isNetworkFailure(DioException error) =>
    error.type == DioExceptionType.connectionError ||
    error.type == DioExceptionType.connectionTimeout ||
    error.type == DioExceptionType.receiveTimeout ||
    error.type == DioExceptionType.sendTimeout ||
    error.error is SocketException ||
    error.error is HandshakeException;

Future<T?> runOnlineOnlyAction<T>({
  required bool available,
  required Future<T> Function() action,
  required void Function(String message) onMessage,
}) async {
  if (!available) {
    onMessage(requiresInternetConnectionMessage);
    return null;
  }
  try {
    return await action();
  } on DioException catch (error) {
    if (!isNetworkFailure(error)) rethrow;
    onMessage(requiresInternetConnectionMessage);
    return null;
  } on SocketException {
    onMessage(requiresInternetConnectionMessage);
    return null;
  } on HandshakeException {
    onMessage(requiresInternetConnectionMessage);
    return null;
  }
}
