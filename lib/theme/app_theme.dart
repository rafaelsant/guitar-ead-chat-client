import 'package:flutter/material.dart';

/// Font families bundled in assets/fonts (Latin subsets, SIL OFL).
class AppFonts {
  AppFonts._();

  /// Body text, labels and controls.
  static const body = 'InstrumentSans';

  /// Headings, the wordmark and big numbers.
  static const display = 'BricolageGrotesque';
}

/// ChordChat design tokens: "Amp room", warm dark wood with tube-amp amber.
///
/// Every colour in the UI comes from here: use these instead of hex literals,
/// so the brand can change in one place. Contrast notes are against
/// [AppColors.surface] unless stated.
class AppColors {
  AppColors._();

  // Brand
  /// ChordChat amber. Filled buttons, selection, focus rings.
  /// Use [onPrimary] for text on it (8.5:1); white on amber fails contrast.
  static const primary = Color(0xFFE9A23B);

  /// Darker amber for pressed states.
  static const primaryStrong = Color(0xFFC9831F);

  /// Text and icons on an amber fill.
  static const onPrimary = Color(0xFF1C1206);

  /// Amber for text and small icons on dark surfaces (9:1).
  static const primaryText = Color(0xFFF2B55C);

  /// Pale amber for text on amber-tinted surfaces.
  static const primarySoft = Color(0xFFF6CD8C);

  /// Background of your own chat messages.
  static const selfBubble = Color(0xFF3D2C17);

  // Surfaces, darkest first
  static const background = Color(0xFF15110E);
  static const sidebar = Color(0xFF1B1612);
  static const surface = Color(0xFF231C17);
  static const surfaceRaised = Color(0xFF2E251E);
  static const outline = Color(0xFF3D3229);

  // Text
  /// Warm off-white, easier on the eyes than pure white (14:1).
  static const textPrimary = Color(0xFFF4EBDD);

  /// Secondary text, labels and hints (7:1).
  static const textSecondary = Color(0xFFB5A693);

  /// Lowest-emphasis text that still passes 4.5:1, even on [surfaceRaised].
  static const textMuted = Color(0xFFAA9982);

  // Status
  static const success = Color(0xFF5FA85A);
  static const successText = Color(0xFF93C98A);
  // Warning is orange so it never reads as the amber brand colour.
  static const warning = Color(0xFFE0703A);
  static const warningText = Color(0xFFF0A06A);
  static const danger = Color(0xFFD9372B);
  static const dangerText = Color(0xFFF59A8F);

  /// Fill for the few hero accents (camera-off avatar). Kept flat on purpose.
  static const brandGradient = LinearGradient(colors: [primary, primary]);
}

/// Corner radii.
class AppRadius {
  AppRadius._();
  static const double sm = 8;
  static const double md = 10;
  static const double lg = 14;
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

/// The app's one theme: amber on warm dark, Instrument Sans with Bricolage Grotesque headings.
ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.primary,
    brightness: Brightness.dark,
  ).copyWith(
    primary: AppColors.primary,
    onPrimary: AppColors.onPrimary,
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
    fontFamily: AppFonts.body,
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
    textTheme: base.textTheme
        .apply(
          bodyColor: AppColors.textPrimary,
          displayColor: AppColors.textPrimary,
        )
        .copyWith(
          displayLarge: base.textTheme.displayLarge?.copyWith(fontFamily: AppFonts.display),
          displayMedium: base.textTheme.displayMedium?.copyWith(fontFamily: AppFonts.display),
          displaySmall: base.textTheme.displaySmall?.copyWith(fontFamily: AppFonts.display),
          headlineLarge: base.textTheme.headlineLarge?.copyWith(fontFamily: AppFonts.display),
          headlineMedium: base.textTheme.headlineMedium?.copyWith(fontFamily: AppFonts.display),
          headlineSmall: base.textTheme.headlineSmall?.copyWith(fontFamily: AppFonts.display),
          titleLarge: base.textTheme.titleLarge?.copyWith(fontFamily: AppFonts.display),
        ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: AppFonts.display,
        fontSize: 17,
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
        foregroundColor: AppColors.onPrimary,
        minimumSize: const Size(44, 44),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md)),
        textStyle: const TextStyle(
            fontFamily: AppFonts.body, fontWeight: FontWeight.w700, fontSize: 15),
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
          s.contains(WidgetState.selected) ? AppColors.onPrimary : AppColors.textMuted),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.surfaceRaised),
    ),
  );
}
