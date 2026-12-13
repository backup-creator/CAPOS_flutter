class CloudEntitlements {
  const CloudEntitlements({
    required this.planSlug,
    required this.planName,
    required this.planCode,
    required this.availableModules,
    required this.enabledModules,
    required this.features,
    required this.limits,
  });

  const CloudEntitlements.free()
    : planSlug = 'free',
      planName = 'Free',
      planCode = 'starter_free',
      availableModules = const [],
      enabledModules = const [],
      features = const {},
      limits = const {};

  final String planSlug;
  final String planName;
  final String planCode;
  final List<String> availableModules;
  final List<String> enabledModules;
  final Map<String, bool> features;
  final Map<String, dynamic> limits;

  bool get isPremium => planSlug == 'premium';

  bool hasFeature(String key) => features[key] == true;

  factory CloudEntitlements.fromMap(Map<String, dynamic>? value) {
    if (value == null) return const CloudEntitlements.free();
    final plan = value['plan'] is Map
        ? Map<String, dynamic>.from(value['plan'] as Map)
        : const <String, dynamic>{};
    final rawFeatures = value['features'] is Map
        ? Map<String, dynamic>.from(value['features'] as Map)
        : const <String, dynamic>{};
    final rawLimits = value['limits'] is Map
        ? Map<String, dynamic>.from(value['limits'] as Map)
        : const <String, dynamic>{};
    final slug = '${plan['slug'] ?? plan['code'] ?? 'free'}'
        .trim()
        .toLowerCase();
    final normalizedSlug = switch (slug) {
      'pro' || 'cloud_premium' => 'premium',
      'cloud_standard' => 'standard',
      'starter_free' => 'free',
      _ => slug,
    };

    return CloudEntitlements(
      planSlug: normalizedSlug,
      planName: '${plan['name'] ?? _displayName(normalizedSlug)}',
      planCode: '${plan['code'] ?? _codeFor(normalizedSlug)}',
      availableModules: _stringList(value['available_modules']),
      enabledModules: _stringList(value['enabled_modules']),
      features: {
        for (final entry in rawFeatures.entries) entry.key: entry.value == true,
      },
      limits: rawLimits,
    );
  }

  static List<String> _stringList(dynamic value) => value is List
      ? value.whereType<String>().toList(growable: false)
      : const [];

  static String _displayName(String slug) => switch (slug) {
    'premium' => 'Premium',
    'standard' => 'Standard',
    _ => 'Free',
  };

  static String _codeFor(String slug) => switch (slug) {
    'premium' => 'cloud_premium',
    'standard' => 'cloud_standard',
    _ => 'starter_free',
  };
}
