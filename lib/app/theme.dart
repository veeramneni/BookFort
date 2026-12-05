import 'package:flutter/material.dart';

/// BookFort brand palette: warm "paper" surfaces with bright, friendly accents.
abstract final class SpColors {
  static const ink = Color(0xFF2B2350);
  static const inkSoft = Color(0xFF6E6890);
  static const paper = Color(0xFFFFF8EE);
  static const paperDeep = Color(0xFFF7EBD9);
  static const card = Colors.white;
  static const line = Color(0xFFEDE3D3);

  static const grape = Color(0xFF6C4CE0);
  static const grapeSoft = Color(0xFFEDE7FF);
  static const coral = Color(0xFFFF7A59);
  static const coralSoft = Color(0xFFFFE9E2);
  static const sunshine = Color(0xFFFFC94A);
  static const sunshineSoft = Color(0xFFFFF4D6);
  static const mint = Color(0xFF2FBF95);
  static const mintSoft = Color(0xFFDDF7EE);
  static const sky = Color(0xFF4DA8E8);
  static const skySoft = Color(0xFFE2F2FD);

  /// Distinct, kid-friendly colors used to tint authors and characters.
  static const authorPalette = [grape, coral, mint, sky, sunshine];

  static Color forIndex(int i) => authorPalette[i % authorPalette.length];
}

abstract final class SpRadii {
  static const sm = 12.0;
  static const md = 18.0;
  static const lg = 24.0;
  static const xl = 32.0;
}

abstract final class SpShadows {
  static const soft = [
    BoxShadow(color: Color(0x142B2350), blurRadius: 24, offset: Offset(0, 10)),
    BoxShadow(color: Color(0x0A2B2350), blurRadius: 4, offset: Offset(0, 1)),
  ];
  static const lifted = [
    BoxShadow(color: Color(0x262B2350), blurRadius: 32, offset: Offset(0, 16)),
  ];
}

abstract final class SpTheme {
  static const display = 'Fredoka';
  static const body = 'Nunito';

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: SpColors.grape,
      brightness: Brightness.light,
    ).copyWith(
      primary: SpColors.grape,
      onPrimary: Colors.white,
      secondary: SpColors.coral,
      tertiary: SpColors.mint,
      surface: SpColors.paper,
      onSurface: SpColors.ink,
      surfaceContainerHighest: SpColors.paperDeep,
      outline: SpColors.line,
      error: const Color(0xFFD9485F),
    );

    TextStyle d(double size, FontWeight w, {double h = 1.15}) => TextStyle(
      fontFamily: display,
      fontSize: size,
      fontWeight: w,
      height: h,
      color: SpColors.ink,
      letterSpacing: -0.2,
    );
    TextStyle b(double size, FontWeight w, {double h = 1.45}) => TextStyle(
      fontFamily: body,
      fontSize: size,
      fontWeight: w,
      height: h,
      color: SpColors.ink,
    );

    final textTheme = TextTheme(
      displayLarge: d(48, FontWeight.w700),
      displayMedium: d(40, FontWeight.w700),
      displaySmall: d(32, FontWeight.w700),
      headlineLarge: d(30, FontWeight.w700),
      headlineMedium: d(26, FontWeight.w600),
      headlineSmall: d(22, FontWeight.w600),
      titleLarge: d(20, FontWeight.w600),
      titleMedium: d(17, FontWeight.w600),
      titleSmall: d(15, FontWeight.w600),
      bodyLarge: b(17, FontWeight.w600),
      bodyMedium: b(15, FontWeight.w600),
      bodySmall: b(13, FontWeight.w600, h: 1.35).copyWith(
        color: SpColors.inkSoft,
      ),
      labelLarge: d(16, FontWeight.w600),
      labelMedium: b(13, FontWeight.w700),
      labelSmall: b(11, FontWeight.w800).copyWith(letterSpacing: 0.6),
    );

    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(SpRadii.md),
    );
    const buttonPadding = EdgeInsets.symmetric(horizontal: 22, vertical: 16);

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: SpColors.paper,
      fontFamily: body,
      textTheme: textTheme,
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: SpColors.paper,
        surfaceTintColor: Colors.transparent,
        foregroundColor: SpColors.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: buttonShape,
          padding: buttonPadding,
          textStyle: textTheme.labelLarge,
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: buttonShape,
          padding: buttonPadding,
          foregroundColor: SpColors.ink,
          side: const BorderSide(color: SpColors.line, width: 2),
          textStyle: textTheme.labelLarge,
          backgroundColor: Colors.white,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: SpColors.grape,
          textStyle: textTheme.labelLarge,
          shape: buttonShape,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        errorMaxLines: 6,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 16,
        ),
        hintStyle: b(16, FontWeight.w600).copyWith(
          color: SpColors.inkSoft.withValues(alpha: 0.6),
        ),
        labelStyle: b(15, FontWeight.w700).copyWith(color: SpColors.inkSoft),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SpRadii.md),
          borderSide: const BorderSide(color: SpColors.line, width: 2),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SpRadii.md),
          borderSide: const BorderSide(color: SpColors.line, width: 2),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SpRadii.md),
          borderSide: const BorderSide(color: SpColors.grape, width: 2.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SpRadii.md),
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: Colors.white,
        selectedColor: SpColors.grapeSoft,
        side: const BorderSide(color: SpColors.line, width: 1.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
        labelStyle: b(14, FontWeight.w700),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: SpColors.paper,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(SpRadii.xl)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: SpColors.paper,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpRadii.lg),
        ),
        titleTextStyle: textTheme.headlineSmall,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: SpColors.ink,
        contentTextStyle: b(15, FontWeight.w700).copyWith(color: Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpRadii.md),
        ),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: SpColors.grape,
        linearTrackColor: SpColors.grapeSoft,
      ),
      dividerTheme: const DividerThemeData(color: SpColors.line, thickness: 1.5),
    );
  }
}
