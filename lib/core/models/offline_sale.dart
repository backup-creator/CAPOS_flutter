import 'dart:convert';

class OfflineSale {
  const OfflineSale(this.clientSaleId, this.payload);

  final String clientSaleId;
  final Map<String, dynamic> payload;

  String encode() => jsonEncode(sanitizeSalePayload(payload));

  static OfflineSale decode(String clientSaleId, String serialized) {
    final value = jsonDecode(serialized);
    if (value is! Map) {
      throw const FormatException('Queued sale must be a JSON object.');
    }
    return OfflineSale(
      clientSaleId,
      sanitizeSalePayload(Map<String, dynamic>.from(value)),
    );
  }
}

Map<String, dynamic> sanitizeSalePayload(Map<String, dynamic> payload) =>
    _sanitizeMap(payload);

Map<String, dynamic> _sanitizeMap(Map<dynamic, dynamic> value) {
  final sanitized = <String, dynamic>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String || key.toLowerCase().contains('pin')) continue;
    sanitized[key] = _sanitizeValue(entry.value);
  }
  return sanitized;
}

dynamic _sanitizeValue(dynamic value) {
  if (value is Map) return _sanitizeMap(value);
  if (value is List) return value.map(_sanitizeValue).toList();
  return value;
}
