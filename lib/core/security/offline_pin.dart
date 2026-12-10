import 'dart:convert';

import 'package:crypto/crypto.dart';

String pinVerifier(String salt, String pin) {
  final bytes = utf8.encode('$salt:$pin');
  return sha256.convert(bytes).toString();
}

bool verifyOfflinePin({
  required String pin,
  required String salt,
  required String expectedHash,
}) {
  if (!RegExp(r'^\d{4,6}$').hasMatch(pin) ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(salt) ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedHash)) {
    return false;
  }
  final actual = pinVerifier(salt, pin);
  var difference = 0;
  for (var index = 0; index < actual.length; index++) {
    difference |= actual.codeUnitAt(index) ^ expectedHash.codeUnitAt(index);
  }
  return difference == 0;
}
