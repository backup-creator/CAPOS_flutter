import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

enum LicenseStatus {
  free,
  pro,
  malformed,
  invalidJson,
  unsupportedVersion,
  invalidSignature,
  storeUuidMismatch,
  expired,
  clockTampered,
}

class LicenseVerificationResult {
  const LicenseVerificationResult({
    required this.isPro,
    required this.status,
    this.licensee,
    this.expiresAt,
    this.errorMessage,
  });

  factory LicenseVerificationResult.free([
    LicenseStatus status = LicenseStatus.free,
    String? errorMessage,
  ]) => LicenseVerificationResult(
    isPro: false,
    status: status,
    errorMessage: errorMessage,
  );

  final bool isPro;
  final LicenseStatus status;
  final String? licensee;
  final DateTime? expiresAt;
  final String? errorMessage;

  static String humanMessage(LicenseStatus status) => switch (status) {
    LicenseStatus.storeUuidMismatch =>
      'This license key belongs to a different Store ID',
    LicenseStatus.invalidSignature => 'Invalid license signature',
    LicenseStatus.expired => 'License has expired',
    LicenseStatus.clockTampered => 'System clock appears to be set backward. Restore the correct date and time.',
    LicenseStatus.malformed => 'License key format is invalid',
    LicenseStatus.invalidJson => 'License payload is invalid',
    LicenseStatus.unsupportedVersion => 'This license version is not supported',
    LicenseStatus.free => 'No active license',
    LicenseStatus.pro => 'License is active',
  };
}

class OfflineLicenseVerifier {
  OfflineLicenseVerifier({required this.publicKeyBytes})
    : assert(publicKeyBytes.length == 32);

  final List<int> publicKeyBytes;

  Future<LicenseVerificationResult> verify({
    required String token,
    required String localStoreUuid,
    required DateTime nowUtc,
    DateTime? lastSeenUtc,
  }) async {
    final parts = token.trim().split('.');
    if (parts.length != 3 || parts[0] != 'CAPOS1') {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.malformed,
        errorMessage: 'License key format is invalid',
      );
    }

    Map<String, dynamic> payload;
    try {
      final payloadBytes = _decodeBase64UrlNoPadding(parts[1]);
      final decoded = jsonDecode(utf8.decode(payloadBytes));
      if (decoded is! Map) {
        return const LicenseVerificationResult(
          isPro: false,
          status: LicenseStatus.invalidJson,
          errorMessage: 'License payload is invalid',
        );
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.invalidJson,
        errorMessage: 'License payload is invalid',
      );
    }

    List<int> signatureBytes;
    try {
      signatureBytes = _decodeBase64UrlNoPadding(parts[2]);
    } catch (_) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.malformed,
        errorMessage: 'License key format is invalid',
      );
    }
    if (signatureBytes.length != 64) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.invalidSignature,
        errorMessage: 'Invalid license signature',
      );
    }

    final algorithm = Ed25519();
    final publicKey = SimplePublicKey(
      Uint8List.fromList(publicKeyBytes),
      type: KeyPairType.ed25519,
    );
    final signedMessage = utf8.encode('CAPOS1.${parts[1]}');
    final isValid = await algorithm.verify(
      signedMessage,
      signature: Signature(
        Uint8List.fromList(signatureBytes),
        publicKey: publicKey,
      ),
    );
    if (!isValid) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.invalidSignature,
        errorMessage: 'Invalid license signature',
      );
    }

    if (payload['v'] != 1) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.unsupportedVersion,
        errorMessage: 'This license version is not supported',
      );
    }
    if (payload['tier'] != 'PRO' ||
        payload['store_uuid'] is! String ||
        payload['issued_at'] is! String) {
      return LicenseVerificationResult.free(
        LicenseStatus.malformed,
        'License payload is invalid',
      );
    }

    final boundUuid = (payload['store_uuid'] as String).trim();
    if (boundUuid != localStoreUuid) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.storeUuidMismatch,
        errorMessage: 'This license key belongs to a different Store ID',
      );
    }

    DateTime? issuedAt;
    try {
      issuedAt = DateTime.parse(payload['issued_at'] as String).toUtc();
    } catch (_) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.invalidJson,
        errorMessage: 'License issue date is invalid',
      );
    }
    if (issuedAt.isAfter(nowUtc.toUtc().add(const Duration(minutes: 5)))) {
      return const LicenseVerificationResult(
        isPro: false,
        status: LicenseStatus.invalidJson,
        errorMessage:
            "License date is ahead of this device's clock. Correct the date/time on this device and the computer that generated the key, then try again.",
      );
    }

    DateTime? expiresAt;
    final expiresRaw = payload['expires_at'];
    if (expiresRaw != null) {
      try {
        expiresAt = DateTime.parse('$expiresRaw').toUtc();
      } catch (_) {
        return const LicenseVerificationResult(
          isPro: false,
          status: LicenseStatus.invalidJson,
          errorMessage: 'License expiration is invalid',
        );
      }
      final utcNow = nowUtc.toUtc();
      if (utcNow.isAfter(expiresAt)) {
        return LicenseVerificationResult(
          isPro: false,
          status: LicenseStatus.expired,
          expiresAt: expiresAt,
          errorMessage: 'License has expired',
        );
      }
      if (lastSeenUtc != null &&
          utcNow.isBefore(
            lastSeenUtc.toUtc().subtract(const Duration(minutes: 5)),
          )) {
        return LicenseVerificationResult(
          isPro: false,
          status: LicenseStatus.clockTampered,
          expiresAt: expiresAt,
          errorMessage: 'System clock appears to be set backward. Restore the correct date and time.',
        );
      }
    }

    return LicenseVerificationResult(
      isPro: true,
      status: LicenseStatus.pro,
      licensee: payload['licensee'] is String
          ? payload['licensee'] as String
          : null,
      expiresAt: expiresAt,
      errorMessage: null,
    );
  }

  List<int> _decodeBase64UrlNoPadding(String value) {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
      throw const FormatException('Invalid base64url characters.');
    }
    final decoded = base64Url.decode(base64Url.normalize(value));
    if (base64UrlEncode(decoded).replaceAll('=', '') != value) {
      throw const FormatException('Non-canonical base64url encoding.');
    }
    return decoded;
  }
}
