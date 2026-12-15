import 'dart:io';

import 'package:ca_pos_mobile/core/network/online_action_policy.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final action in ['refund', 'petty cash', 'loyalty points']) {
    test(
      '$action is blocked offline in Cloud mode with the required message',
      () async {
        var calls = 0;
        final messages = <String>[];
        final result = await runOnlineOnlyAction<int>(
          available: canRunOnlineAction(online: false, localMode: false),
          action: () async {
            return calls++;
          },
          onMessage: messages.add,
        );

        expect(result, isNull);
        expect(calls, 0);
        expect(messages, [requiresInternetConnectionMessage]);
      },
    );

    test('$action network errors use the required message', () async {
      final messages = <String>[];
      final result = await runOnlineOnlyAction<int>(
        available: true,
        action: () async {
          throw DioException(
            requestOptions: RequestOptions(path: '/mobile/$action'),
            type: DioExceptionType.connectionError,
          );
        },
        onMessage: messages.add,
      );

      expect(result, isNull);
      expect(messages, [requiresInternetConnectionMessage]);
    });
  }

  test('local mode cannot run remote-only actions', () {
    expect(canRunOnlineAction(online: true, localMode: true), isFalse);
  });

  test('raw socket failures use the required message', () async {
    final messages = <String>[];
    await runOnlineOnlyAction<int>(
      available: true,
      action: () async => throw const SocketException('disconnected'),
      onMessage: messages.add,
    );

    expect(messages, [requiresInternetConnectionMessage]);
  });
}
