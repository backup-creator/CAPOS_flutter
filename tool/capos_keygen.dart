import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

const _secretRelativePath = '.secrets/capos_ed25519_private.key';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty ||
      arguments.first == '--help' ||
      arguments.first == '-h') {
    _printUsage();
    return;
  }

  final projectRoot = File.fromUri(Platform.script).parent.parent;
  final secretsDirectory = Directory(
    '${projectRoot.path}${Platform.pathSeparator}.secrets',
  );
  final secretFile = File(
    '${projectRoot.path}${Platform.pathSeparator}${_secretRelativePath.replaceAll('/', Platform.pathSeparator)}',
  );

  switch (arguments.first) {
    case 'init':
      await _initializeKeypair(
        projectRoot: projectRoot,
        secretsDirectory: secretsDirectory,
        secretFile: secretFile,
        force: arguments.skip(1).contains('--force'),
      );
    case 'sign':
      await _signLicense(secretFile, arguments.skip(1).toList());
    default:
      stderr.writeln('Unknown command: ${arguments.first}');
      _printUsage();
      exitCode = 64;
  }
}

Future<void> _initializeKeypair({
  required Directory projectRoot,
  required Directory secretsDirectory,
  required File secretFile,
  required bool force,
}) async {
  final ignoreFile = File(
    '${projectRoot.path}${Platform.pathSeparator}.gitignore',
  );
  if (!await ignoreFile.exists()) {
    stderr.writeln('Refusing to create a key: project .gitignore is missing.');
    exitCode = 1;
    return;
  }
  final ignoreContents = await ignoreFile.readAsString();
  final ignoresSecrets = ignoreContents
      .split(RegExp(r'\r?\n'))
      .any((line) => RegExp(r'^\s*/?\.secrets/?\s*$').hasMatch(line));
  if (!ignoresSecrets) {
    stderr.writeln(
      'Refusing to create a key until .gitignore contains .secrets/.',
    );
    exitCode = 1;
    return;
  }
  if (await secretFile.exists() && !force) {
    stderr.writeln(
      'Private key already exists at $_secretRelativePath. Use init --force only to replace it.',
    );
    exitCode = 1;
    return;
  }

  await secretsDirectory.create(recursive: true);
  final algorithm = Ed25519();
  final seed = List<int>.generate(32, (_) => Random.secure().nextInt(256));
  final keyPair = await algorithm.newKeyPairFromSeed(seed);
  final publicKey = await keyPair.extractPublicKey();
  final privateSeed = await keyPair.extractPrivateKeyBytes();

  await secretFile.writeAsString(base64Encode(privateSeed), flush: true);
  if (Platform.isWindows) {
    final result = await Process.run('icacls', [
      secretFile.path,
      '/inheritance:r',
      '/grant:r',
      '${Platform.environment['USERNAME']}:F',
    ], runInShell: true);
    if (result.exitCode != 0) {
      throw StateError(
        'Could not restrict private-key file permissions: ${result.stderr}',
      );
    }
  } else {
    final result = await Process.run('chmod', ['600', secretFile.path]);
    if (result.exitCode != 0) {
      throw StateError(
        'Could not restrict private-key file permissions: ${result.stderr}',
      );
    }
  }

  stdout.writeln('Private key saved outside lib/ at $_secretRelativePath.');
  stdout.writeln('Back up this private key securely; it cannot be recovered.');
  stdout.writeln('Public key (Base64): ${base64Encode(publicKey.bytes)}');
  stdout.writeln('Public key Dart bytes:');
  stdout.writeln(_dartBytes(publicKey.bytes));
}

Future<void> _signLicense(File secretFile, List<String> arguments) async {
  final options = _parseOptions(arguments);
  final storeUuid = options['store-uuid'];
  if (storeUuid == null || !_isUuidV4(storeUuid)) {
    stderr.writeln('--store-uuid must be a valid UUID v4.');
    exitCode = 64;
    return;
  }
  if (!await secretFile.exists()) {
    stderr.writeln(
      'Private key not found at $_secretRelativePath. Run init first.',
    );
    exitCode = 1;
    return;
  }

  final daysOption = options['days'];
  int? days;
  if (daysOption != null) {
    days = int.tryParse(daysOption);
    if (days == null || days < 1) {
      stderr.writeln('--days must be a positive whole number.');
      exitCode = 64;
      return;
    }
  }

  final privateKeyText = (await secretFile.readAsString()).trim();
  final seed = base64Decode(privateKeyText);
  if (seed.length != 32) {
    stderr.writeln('The stored private key has an invalid format.');
    exitCode = 1;
    return;
  }

  final now = DateTime.now().toUtc();
  final payload = <String, Object?>{
    'v': 1,
    'store_uuid': storeUuid,
    'tier': 'PRO',
    if (options.containsKey('licensee')) 'licensee': options['licensee'],
    'issued_at': now.toIso8601String(),
    'expires_at': days == null
        ? null
        : now.add(Duration(days: days)).toIso8601String(),
  };
  final payloadEncoded = base64UrlEncode(utf8.encode(jsonEncode(payload)))
      .replaceAll('=', '');
  final signedMessage = utf8.encode('CAPOS1.$payloadEncoded');
  final keyPair = await Ed25519().newKeyPairFromSeed(seed);
  final signature = await Ed25519().sign(signedMessage, keyPair: keyPair);
  final signatureEncoded = base64UrlEncode(signature.bytes).replaceAll('=', '');
  stdout.writeln('CAPOS1.$payloadEncoded.$signatureEncoded');
}

Map<String, String> _parseOptions(List<String> arguments) {
  const allowed = {'--store-uuid', '--licensee', '--days'};
  final result = <String, String>{};
  for (var index = 0; index < arguments.length; index++) {
    final flag = arguments[index];
    if (!allowed.contains(flag)) {
      stderr.writeln('Unknown option: $flag');
      exitCode = 64;
      return {};
    }
    if (index + 1 >= arguments.length ||
        arguments[index + 1].startsWith('--')) {
      stderr.writeln('Expected a value after $flag.');
      exitCode = 64;
      return {};
    }
    final key = flag.substring(2);
    if (result.containsKey(key)) {
      stderr.writeln('$flag was specified more than once.');
      exitCode = 64;
      return {};
    }
    result[key] = arguments[++index];
  }
  return result;
}

bool _isUuidV4(String value) => RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
).hasMatch(value);

String _dartBytes(List<int> bytes) {
  final lines = <String>[];
  for (var start = 0; start < bytes.length; start += 8) {
    final end = min(start + 8, bytes.length);
    lines.add('  ${bytes.sublist(start, end).join(', ')},');
  }
  return 'const caPosEd25519PublicKeyBytes = <int>[\n${lines.join('\n')}\n];';
}

void _printUsage() {
  stdout.writeln('''CA-POS offline license key utility

Commands:
  dart run tool/capos_keygen.dart init [--force]
  dart run tool/capos_keygen.dart sign --store-uuid <UUID> [--licensee <name>] [--days <int>]

Omit --days to issue a lifetime Pro license.''');
}
