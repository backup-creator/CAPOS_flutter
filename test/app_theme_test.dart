import 'package:ca_pos_mobile/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('Fintech theme uses Slate, Blue, White and tabular figures', () {
    final theme = AppTheme.light;
    const tabularFigures = FontFeature.tabularFigures();
    final textStyles = [
      theme.textTheme.displayLarge,
      theme.textTheme.headlineMedium,
      theme.textTheme.titleMedium,
      theme.textTheme.bodyLarge,
      theme.textTheme.bodyMedium,
      theme.textTheme.labelLarge,
    ];

    expect(theme.scaffoldBackgroundColor, const Color(0xFFF8FAFC));
    expect(theme.colorScheme.surface, const Color(0xFFFFFFFF));
    expect(theme.colorScheme.primary, const Color(0xFF2563EB));
    expect(AppColors.inkPrimary, const Color(0xFF0F172A));
    expect(AppTextStyles.price.fontFeatures, contains(tabularFigures));
    expect(
      textStyles.every(
        (style) => style?.fontFeatures?.contains(tabularFigures) ?? false,
      ),
      isTrue,
    );
  });

  test('curated themes apply their selected seed color', () {
    for (final entry in AppTheme.seedColors.entries) {
      expect(
        AppTheme.lightFor(entry.key).colorScheme.primary,
        entry.value,
        reason: '${AppTheme.themeNames[entry.key]} should apply its own seed',
      );
    }
  });
}
