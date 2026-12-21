import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Persisted theme preference supporting system-adaptive, light, and dark modes.
final themeModeProvider = StateProvider<ThemeMode>((_) => ThemeMode.system);

ThemeMode parseThemeMode(String? raw) => switch (raw) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

String encodeThemeMode(ThemeMode mode) => switch (mode) {
  ThemeMode.light => 'light',
  ThemeMode.dark => 'dark',
  ThemeMode.system => 'system',
};

String themeModeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '浅色',
  ThemeMode.dark => '深色',
};

@immutable
class PeachTokens extends ThemeExtension<PeachTokens> {
  const PeachTokens({
    required this.canvas,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceTonal,
    required this.border,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.accentText,
    required this.leaf,
    required this.leafSoft,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkTertiary,
    required this.scrim,
  });

  final Color canvas;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceTonal;
  final Color border;
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color accentText;
  final Color leaf;
  final Color leafSoft;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkTertiary;
  final Color scrim;

  static const dark = PeachTokens(
    canvas: Color(0xFF121015),
    surface: Color(0xFF1A171F),
    surfaceElevated: Color(0xFF231E29),
    surfaceTonal: Color(0xFF2D2634),
    border: Color(0xFF332C3A),
    accent: Color(0xFFF2877E),
    onAccent: Color(0xFF2B0B0D),
    accentSoft: Color(0xFF382025),
    accentText: Color(0xFFFFB4AC),
    leaf: Color(0xFFA7DC99),
    leafSoft: Color(0xFF1E2D1E),
    inkPrimary: Color(0xFFF5F1F3),
    inkSecondary: Color(0xFFB7ABB2),
    inkTertiary: Color(0xFF8C7F88),
    scrim: Color(0xCC0A080C),
  );

  static const light = PeachTokens(
    canvas: Color(0xFFF9F6F5),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFFFFFF),
    surfaceTonal: Color(0xFFF2EAE8),
    border: Color(0xFFE5DAD8),
    accent: Color(0xFFD8565E),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFFCEBE9),
    accentText: Color(0xFFA9363F),
    leaf: Color(0xFF3F7E44),
    leafSoft: Color(0xFFE8F4E7),
    inkPrimary: Color(0xFF1C1619),
    inkSecondary: Color(0xFF61555B),
    inkTertiary: Color(0xFF84777E),
    scrim: Color(0xB8140F12),
  );

  @override
  PeachTokens copyWith({
    Color? canvas,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceTonal,
    Color? border,
    Color? accent,
    Color? onAccent,
    Color? accentSoft,
    Color? accentText,
    Color? leaf,
    Color? leafSoft,
    Color? inkPrimary,
    Color? inkSecondary,
    Color? inkTertiary,
    Color? scrim,
  }) => PeachTokens(
    canvas: canvas ?? this.canvas,
    surface: surface ?? this.surface,
    surfaceElevated: surfaceElevated ?? this.surfaceElevated,
    surfaceTonal: surfaceTonal ?? this.surfaceTonal,
    border: border ?? this.border,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    accentSoft: accentSoft ?? this.accentSoft,
    accentText: accentText ?? this.accentText,
    leaf: leaf ?? this.leaf,
    leafSoft: leafSoft ?? this.leafSoft,
    inkPrimary: inkPrimary ?? this.inkPrimary,
    inkSecondary: inkSecondary ?? this.inkSecondary,
    inkTertiary: inkTertiary ?? this.inkTertiary,
    scrim: scrim ?? this.scrim,
  );

  @override
  PeachTokens lerp(ThemeExtension<PeachTokens>? other, double t) {
    if (other is! PeachTokens) return this;
    return PeachTokens(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceTonal: Color.lerp(surfaceTonal, other.surfaceTonal, t)!,
      border: Color.lerp(border, other.border, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      leaf: Color.lerp(leaf, other.leaf, t)!,
      leafSoft: Color.lerp(leafSoft, other.leafSoft, t)!,
      inkPrimary: Color.lerp(inkPrimary, other.inkPrimary, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkTertiary: Color.lerp(inkTertiary, other.inkTertiary, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}

extension PeachThemeContext on BuildContext {
  PeachTokens get peach =>
      Theme.of(this).extension<PeachTokens>() ??
      (Theme.of(this).brightness == Brightness.dark
          ? PeachTokens.dark
          : PeachTokens.light);
}

class PeachTheme {
  static const double radiusSm = 10;
  static const double radiusMd = 14;
  static const double radiusLg = 18;
  static const double radiusPill = 999;

  static ThemeData get dark => _build(Brightness.dark, PeachTokens.dark);
  static ThemeData get light => _build(Brightness.light, PeachTokens.light);

  static ThemeData _build(Brightness brightness, PeachTokens t) {
    final isDark = brightness == Brightness.dark;
    final scheme = ColorScheme(
      brightness: brightness,
      primary: t.accent,
      onPrimary: t.onAccent,
      primaryContainer: t.accentSoft,
      onPrimaryContainer: t.accentText,
      secondary: t.leaf,
      onSecondary: isDark ? const Color(0xFF102010) : Colors.white,
      secondaryContainer: t.accentSoft,
      onSecondaryContainer: t.accentText,
      tertiary: t.leaf,
      onTertiary: isDark ? const Color(0xFF102010) : Colors.white,
      tertiaryContainer: t.leafSoft,
      onTertiaryContainer: t.leaf,
      error: isDark ? const Color(0xFFFF8A8A) : const Color(0xFFC6363C),
      onError: isDark ? const Color(0xFF32080A) : Colors.white,
      errorContainer: isDark
          ? const Color(0xFF421A1D)
          : const Color(0xFFFDE8E9),
      onErrorContainer: isDark
          ? const Color(0xFFFFB8B8)
          : const Color(0xFF8C1D22),
      surface: t.surface,
      onSurface: t.inkPrimary,
      surfaceContainerLowest: t.canvas,
      surfaceContainerLow: t.surface,
      surfaceContainer: t.surfaceElevated,
      surfaceContainerHigh: t.surfaceElevated,
      surfaceContainerHighest: t.surfaceTonal,
      onSurfaceVariant: t.inkSecondary,
      outline: t.border,
      outlineVariant: t.border,
      shadow: Colors.black,
      scrim: t.scrim,
      inverseSurface: isDark
          ? PeachTokens.light.surface
          : PeachTokens.dark.surface,
      onInverseSurface: isDark
          ? PeachTokens.light.inkPrimary
          : PeachTokens.dark.inkPrimary,
      inversePrimary: isDark
          ? PeachTokens.light.accent
          : PeachTokens.dark.accent,
    );

    final baseText =
        (isDark ? Typography.whiteMountainView : Typography.blackMountainView)
            .apply(bodyColor: t.inkPrimary, displayColor: t.inkPrimary);

    final textTheme = baseText.copyWith(
      headlineSmall: baseText.headlineSmall?.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        height: 1.28,
        letterSpacing: -0.25,
      ),
      titleLarge: baseText.titleLarge?.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        height: 1.3,
        letterSpacing: -0.15,
      ),
      titleMedium: baseText.titleMedium?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
      bodyLarge: baseText.bodyLarge?.copyWith(fontSize: 15, height: 1.5),
      bodyMedium: baseText.bodyMedium?.copyWith(fontSize: 14, height: 1.4),
      bodySmall: baseText.bodySmall?.copyWith(
        fontSize: 12,
        height: 1.35,
        color: t.inkSecondary,
      ),
      labelLarge: baseText.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      labelMedium: baseText.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
      labelSmall: baseText.labelSmall?.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: t.canvas,
      textTheme: textTheme,
      extensions: [t],
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: t.canvas,
        foregroundColor: t.inkPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: 16,
        titleTextStyle: textTheme.titleLarge,
        systemOverlayStyle: isDark
            ? SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: t.surface,
                systemNavigationBarIconBrightness: Brightness.light,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: t.surface,
                systemNavigationBarIconBrightness: Brightness.dark,
              ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 68,
        indicatorColor: t.accentSoft,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusPill),
        ),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 22,
            color: selected ? t.accent : t.inkSecondary,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? t.accentText : t.inkSecondary,
          );
        }),
      ),
      cardTheme: CardThemeData(
        color: t.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(color: t.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.surfaceTonal,
        hintStyle: TextStyle(color: t.inkTertiary, fontSize: 14),
        labelStyle: TextStyle(color: t.inkSecondary, fontSize: 14),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: t.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: t.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: t.accent, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: scheme.error),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: t.accent,
          foregroundColor: t.onAccent,
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: t.inkPrimary,
          backgroundColor: t.surfaceElevated,
          side: BorderSide(color: t.border),
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: t.accent,
          minimumSize: const Size(48, 40),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusSm),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: t.surfaceElevated,
        selectedColor: t.accentSoft,
        side: BorderSide(color: t.border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusPill),
        ),
        labelStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: t.inkPrimary,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return t.accentSoft;
            return t.surface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return t.accentText;
            return t.inkSecondary;
          }),
          side: WidgetStatePropertyAll(BorderSide(color: t.border)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radiusMd),
            ),
          ),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          visualDensity: VisualDensity.standard,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: t.surface,
        showDragHandle: true,
        dragHandleColor: t.border,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: t.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: BorderSide(color: t.border),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark
            ? const Color(0xFF2B2431)
            : const Color(0xFF241D21),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
      dividerTheme: DividerThemeData(color: t.border, thickness: 1, space: 1),
      listTileTheme: ListTileThemeData(
        iconColor: t.inkSecondary,
        textColor: t.inkPrimary,
        subtitleTextStyle: textTheme.bodySmall,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: t.accent,
        linearTrackColor: t.surfaceTonal,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return t.onAccent;
          return t.inkSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return t.accent;
          return t.surfaceTonal;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return t.border;
        }),
      ),
    );
  }
}

/// Branded PeachCine squircle icon mark backed by `icon/peachcine_icon.png`.
class PeachBrandMark extends StatelessWidget {
  const PeachBrandMark({this.size = 44, this.elevated = true, super.key});

  final double size;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.24);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: elevated
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.16),
                  blurRadius: size * 0.28,
                  offset: Offset(0, size * 0.1),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.asset(
          'icon/peachcine_icon.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => DecoratedBox(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFFFAC9C), Color(0xFFD95B66)],
              ),
              borderRadius: radius,
            ),
            child: Icon(
              Icons.play_arrow_rounded,
              color: Colors.white,
              size: size * 0.54,
            ),
          ),
        ),
      ),
    );
  }
}
