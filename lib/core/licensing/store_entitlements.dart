enum PosPlanTier { free, pro }

class StoreEntitlements {
  const StoreEntitlements({required this.tier});

  const StoreEntitlements.free() : tier = PosPlanTier.free;
  const StoreEntitlements.pro() : tier = PosPlanTier.pro;

  final PosPlanTier tier;

  bool get isPro => tier == PosPlanTier.pro;
  bool get isFree => !isPro;

  static const int freeActiveSkuLimit = 15;

  bool canAddActiveSku(int currentActiveSkuCount) =>
      isPro || currentActiveSkuCount < freeActiveSkuLimit;

  bool get canBulkImport => isPro;
  bool get canUseLoyaltyPoints => isPro;
  bool get canViewHistoricalProfit => isPro;
  bool get canViewLowStockAlerts => isPro;
  bool get canUploadBranding => isPro;
  bool get canUse80mm => isPro;
  bool get canUseAutomaticDrawerKick => isPro;
}

class ProTierRequiredException extends StateError {
  ProTierRequiredException([
    super.message =
        'CA-POS Pro is required to add more than 15 active products.',
  ]);
}
