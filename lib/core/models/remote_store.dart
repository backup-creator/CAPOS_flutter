class AuthorizedRemoteStore {
  const AuthorizedRemoteStore({required this.uuid, required this.name});

  final String uuid;
  final String name;

  factory AuthorizedRemoteStore.fromMap(Map value) {
    final uuid = value['store_uuid'] ?? value['uuid'];
    final uuidString = uuid == null ? '' : '$uuid'.trim();
    final name = value['store_name'] ?? value['name'] ?? value['label'];
    if (uuidString.isEmpty) {
      throw const FormatException('An authorized store is missing its UUID.');
    }
    return AuthorizedRemoteStore(
      uuid: uuidString,
      name: name == null || '$name'.trim().isEmpty
          ? 'Store $uuidString'
          : '$name'.trim(),
    );
  }

  Map<String, dynamic> toJson() => {'store_uuid': uuid, 'store_name': name};
}

List<AuthorizedRemoteStore> authorizedStoresFromLogin(
  Map<String, dynamic> response,
) {
  final user = response['user'];
  final values =
      response['authorized_stores'] ??
      response['stores'] ??
      (user is Map ? user['authorized_stores'] ?? user['stores'] : null);
  if (values is! List) {
    throw const FormatException(
      'The server did not return the authorized stores list.',
    );
  }
  final stores = <AuthorizedRemoteStore>[];
  final seen = <String>{};
  for (final value in values.whereType<Map>()) {
    final store = AuthorizedRemoteStore.fromMap(value);
    if (seen.add(store.uuid)) stores.add(store);
  }
  if (stores.isEmpty) {
    throw const FormatException('No authorized stores are available.');
  }
  return stores;
}

String? resolveRemoteStoreSelection(
  List<AuthorizedRemoteStore> stores,
  String? savedUuid,
) {
  if (savedUuid != null &&
      stores.any((store) => store.uuid == savedUuid.trim())) {
    return savedUuid.trim();
  }
  return stores.length == 1 ? stores.single.uuid : null;
}
