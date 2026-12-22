import 'package:flutter/material.dart';

/// ChordChat design tokens.
///
/// Every colour in the UI comes from here: use these instead of hex literals,
/// so the brand can change in one place. Contrast notes are against
/// [AppColors.surface] unless stated.
class AppColors {
  AppColors._();

  // Brand
  /// ChordChat violet. Filled buttons, selection, focus rings.
  /// White text on it is 5.7:1.
  static const primary = Color(0xFF7C3AED);

  /// Darker violet for pressed states and gradient ends.
  static const primaryStrong = Color(0xFF6D28D9);

  /// Violet for text and small icons on dark surfaces (7:1).
  static const primaryText = Color(0xFFA78BFA);

  /// Pale violet for text on violet-tinted surfaces.
  static const primarySoft = Color(0xFFC4B5FD);

  // Surfaces, darkest first
  static const background = Color(0xFF0B0B12);
  static const sidebar = Color(0xFF0F0F17);
  static const surface = Color(0xFF14141E);
  static const surfaceRaised = Color(0xFF1C1C29);
  static const outline = Color(0xFF2A2A3B);

  // Text
  static const textPrimary = Colors.white;

  /// Secondary text, labels and hints (6.4:1).
  static const textSecondary = Color(0xFFA9A9BC);

  /// Lowest-emphasis text that still passes 4.5:1, even on [surfaceRaised].
  static const textMuted = Color(0xFF8B8BA0);

  // Status
  static const success = Color(0xFF10B981);
  static const successText = Color(0xFF34D399);
  static const warning = Color(0xFFF59E0B);
  static const warningText = Color(0xFFFBBF24);
  static const danger = Color(0xFFEF4444);
  static const dangerText = Color(0xFFFCA5A5);

  /// Brand gradient for the few hero accents (logo tile, avatar rings).
  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF8B5CF6), primaryStrong],
  );
}

/// Corner radii.
class AppRadius {
  AppRadius._();
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
}

/// Named screen-width breakpoints, so every layout switches at the same widths.
class Breakpoints {
  Breakpoints._();

  /// Below this the app uses the phone layout (bottom sheets, stacked panels).
  static const double mobile = 700;

  /// From this width the sidebar stays open beside the content.
  static const double wide = 950;

  /// Below this a card or panel stacks its contents vertically.
  static const double compactPanel = 600;
}

/// The theme extension for colours Material's [ColorScheme] has no slot for,
/// so widgets can read them with `Theme.of(context).extension<AppPalette>()`.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.success,
    required this.warning,
    required this.danger,
    required this.sidebar,
    required this.surface,
    required this.surfaceRaised,
    required this.textMuted,
  });

  final Color success;
  final Color warning;
  final Color danger;
  final Color sidebar;
  final Color surface;
  final Color surfaceRaised;
  final Color textMuted;

  static const dark = AppPalette(
    success: AppColors.success,
    warning: AppColors.warning,
    danger: AppColors.danger,
    sidebar: AppColors.sidebar,
    surface: AppColors.surface,
    surfaceRaised: AppColors.surfaceRaised,
    textMuted: AppColors.textMuted,
  );

  @override
  AppPalette copyWith({
    Color? success,
    Color? warning,
    Color? danger,
    Color? sidebar,
    Color? surface,
    Color? surfaceRaised,
    Color? textMuted,
  }) =>
      AppPalette(
        success: success ?? this.success,
        warning: warning ?? this.warning,
        danger: danger ?? this.danger,
        sidebar: sidebar ?? this.sidebar,
        surface: surface ?? this.surface,
        surfaceRaised: surfaceRaised ?? this.surfaceRaised,
        textMuted: textMuted ?? this.textMuted,
      );

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
    );
  }
}

/// The app's one theme: ChordChat violet on near-black, set in Inter.
ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.primary,
    brightness: Brightness.dark,
  ).copyWith(
    primary: AppColors.primary,
    onPrimary: Colors.white,
    secondary: AppColors.primaryText,
    surface: AppColors.surface,
    onSurface: AppColors.textPrimary,
    onSurfaceVariant: AppColors.textSecondary,
    surfaceContainerHighest: AppColors.surfaceRaised,
    // Dialogs use this colour in Material 3. Set here rather than with a
    // dialog theme, whose class name differs between Flutter versions.
    surfaceContainerHigh: AppColors.surface,
    outline: AppColors.outline,
    outlineVariant: AppColors.outline,
    error: AppColors.danger,
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: AppColors.background,
    canvasColor: AppColors.background,
    dividerColor: AppColors.outline,
    extensions: const [AppPalette.dark],
  );

  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: BorderSide(color: color, width: width),
      );

  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.textPrimary,
      displayColor: AppColors.textPrimary,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: 'Inter',
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surfaceRaised,
      labelStyle: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
      floatingLabelStyle:
          const TextStyle(color: AppColors.primaryText, fontSize: 14),
      hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 14),
      prefixIconColor: AppColors.textSecondary,
      border: border(AppColors.outline),
      enabledBorder: border(AppColors.outline),
      focusedBorder: border(AppColors.primary, 1.5),
      errorBorder: border(AppColors.danger),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        minimumSize: const Size(44, 44),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md)),
        textStyle: const TextStyle(
            fontFamily: 'Inter', fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: AppColors.primaryText),
    ),
    popupMenuTheme: const PopupMenuThemeData(
      color: AppColors.surfaceRaised,
      surfaceTintColor: Colors.transparent,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceRaised,
      contentTextStyle: TextStyle(color: AppColors.textPrimary, fontSize: 14),
      actionTextColor: AppColors.primaryText,
      behavior: SnackBarBehavior.floating,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        border: Border.all(color: AppColors.outline),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      textStyle: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected) ? Colors.white : AppColors.textMuted),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.surfaceRaised),
    ),
  );
}
