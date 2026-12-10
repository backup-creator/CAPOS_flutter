import 'package:material_ui/material_ui.dart';

abstract final class AppColors {
  static const canvas = Color(0xFFF8FAFC);
  static const surface = Color(0xFFFFFFFF);
  static const surfaceSubtle = Color(0xFFF1F5F9);
  static const border = Color(0xFFE2E8F0);
  static const inkPrimary = Color(0xFF0F172A);
  static const inkSecondary = Color(0xFF334155);
  static const inkMuted = Color(0xFF64748B);
  static const primary = Color(0xFF2563EB);
  static const primaryPressed = Color(0xFF1D4ED8);
  static const primarySoft = Color(0xFFEFF6FF);
  static const primaryBorder = Color(0xFFBFDBFE);
  static const danger = Color(0xFFDC2626);
  static const dangerSoft = Color(0xFFFEF2F2);
  static const warning = Color(0xFFD97706);
  static const warningSoft = Color(0xFFFFFBEB);
  static const success = Color(0xFF059669);
  static const successSoft = Color(0xFFECFDF5);
}

abstract final class AppRadius {
  static const card = 12.0;
  static const control = 10.0;
  static const dialog = 16.0;
}

abstract final class AppTextStyles {
  static const numericFeatures = [FontFeature.tabularFigures()];

  static TextStyle tabularText(TextStyle? style) =>
      (style ?? const TextStyle()).copyWith(fontFeatures: numericFeatures);

  static const price = TextStyle(
    color: AppColors.inkPrimary,
    fontWeight: FontWeight.w700,
    fontFeatures: numericFeatures,
  );
  static const total = TextStyle(
    color: AppColors.inkPrimary,
    fontWeight: FontWeight.w800,
    fontSize: 22,
    fontFeatures: numericFeatures,
  );
  static const quantity = TextStyle(
    color: AppColors.inkPrimary,
    fontWeight: FontWeight.w600,
    fontFeatures: numericFeatures,
  );
}

class PosSemanticColors extends ThemeExtension<PosSemanticColors> {
  const PosSemanticColors({
    this.positive = const Color(0xFF166534),
    this.warning = const Color(0xFF92400E),
    this.danger = const Color(0xFFB91C1C),
  });

  final Color positive;
  final Color warning;
  final Color danger;

  static const locked = PosSemanticColors();

  @override
  PosSemanticColors copyWith({
    Color? positive,
    Color? warning,
    Color? danger,
  }) => PosSemanticColors(
    positive: positive ?? this.positive,
    warning: warning ?? this.warning,
    danger: danger ?? this.danger,
  );

  @override
  PosSemanticColors lerp(covariant PosSemanticColors? other, double t) =>
      other == null
      ? this
      : PosSemanticColors(
          positive: Color.lerp(positive, other.positive, t)!,
          warning: Color.lerp(warning, other.warning, t)!,
          danger: Color.lerp(danger, other.danger, t)!,
        );
}

abstract final class AppTheme {
  static const seedColors = <String, Color>{
    'EMERALD': Color(0xFF047857),
    'OCEAN': Color(0xFF2563EB),
    'AMBER': Color(0xFFB45309),
    'SLATE': Color(0xFF475569),
  };

  static const themeNames = <String, String>{
    'EMERALD': 'Tindahan Green',
    'OCEAN': 'Deep Blue',
    'AMBER': 'Warm Gold',
    'SLATE': 'Classic Charcoal',
  };

  static TextTheme _tabularTextTheme(TextTheme textTheme) => textTheme.copyWith(
    displayLarge: AppTextStyles.tabularText(textTheme.displayLarge),
    displayMedium: AppTextStyles.tabularText(textTheme.displayMedium),
    displaySmall: AppTextStyles.tabularText(textTheme.displaySmall),
    headlineLarge: AppTextStyles.tabularText(textTheme.headlineLarge),
    headlineMedium: AppTextStyles.tabularText(textTheme.headlineMedium),
    headlineSmall: AppTextStyles.tabularText(textTheme.headlineSmall),
    titleLarge: AppTextStyles.tabularText(textTheme.titleLarge),
    titleMedium: AppTextStyles.tabularText(textTheme.titleMedium),
    titleSmall: AppTextStyles.tabularText(textTheme.titleSmall),
    bodyLarge: AppTextStyles.tabularText(textTheme.bodyLarge),
    bodyMedium: AppTextStyles.tabularText(textTheme.bodyMedium),
    bodySmall: AppTextStyles.tabularText(textTheme.bodySmall),
    labelLarge: AppTextStyles.tabularText(textTheme.labelLarge),
    labelMedium: AppTextStyles.tabularText(textTheme.labelMedium),
    labelSmall: AppTextStyles.tabularText(textTheme.labelSmall),
  );

  static ThemeData get light => lightFor('OCEAN');

  static ThemeData lightFor(String themeSeedKey) {
    final seedColor = seedColors[themeSeedKey] ?? seedColors['EMERALD']!;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
        ).copyWith(
          primary: seedColor,
          onPrimary: AppColors.surface,
          secondary: AppColors.inkSecondary,
          surface: AppColors.surface,
          onSurface: AppColors.inkPrimary,
          error: AppColors.danger,
          onError: AppColors.surface,
        );
    const controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(AppRadius.control)),
    );

    return ThemeData(
      colorScheme: scheme,
      extensions: const <ThemeExtension<dynamic>>[PosSemanticColors.locked],
      useMaterial3: true,
      scaffoldBackgroundColor: AppColors.canvas,
      canvasColor: AppColors.surface,
      dividerColor: AppColors.border,
      textTheme: _tabularTextTheme(
        Typography.material2021().black.apply(
          bodyColor: AppColors.inkPrimary,
          displayColor: AppColors.inkPrimary,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.inkPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        toolbarHeight: 56,
        shape: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: const BorderSide(color: AppColors.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.canvas,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        hintStyle: const TextStyle(color: AppColors.inkMuted),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          borderSide: const BorderSide(color: AppColors.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: AppColors.surface,
          overlayColor: scheme.primary.withValues(alpha: 0.8),
          minimumSize: const Size(64, 48),
          shape: controlShape,
          elevation: 0,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          shape: controlShape,
          side: const BorderSide(color: AppColors.border),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: controlShape,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceSubtle,
        selectedColor: scheme.primary.withValues(alpha: 0.10),
        side: const BorderSide(color: AppColors.border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
        ),
        labelStyle: const TextStyle(color: AppColors.inkSecondary),
        secondaryLabelStyle: TextStyle(
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surface,
        indicatorColor: scheme.primary.withValues(alpha: 0.10),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : AppColors.inkSecondary,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.surface,
        indicatorColor: scheme.primary.withValues(alpha: 0.10),
        selectedIconTheme: IconThemeData(color: scheme.primary),
        unselectedIconTheme: IconThemeData(color: AppColors.inkMuted),
      ),
      listTileTheme: ListTileThemeData(
        selectedColor: scheme.primary,
        selectedTileColor: scheme.primary.withValues(alpha: 0.10),
        iconColor: AppColors.inkMuted,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.dialog),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.dialog),
          ),
        ),
      ),
    );
  }
}
