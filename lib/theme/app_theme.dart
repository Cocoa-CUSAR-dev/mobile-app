import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:cocoa_supply/theme/app_colors.dart';
import 'package:cocoa_supply/theme/app_text_theme.dart';

/// Central ThemeData for the app -- was previously built inline in
/// main.dart with just a primarySwatch, leaving every screen to hardcode
/// its own brown color literal instead of reading it from a shared
/// ColorScheme.
class AppTheme {
  AppTheme._();

  static ThemeData get light {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      primary: AppColors.primary,
      secondary: AppColors.accent,
      // Overriding secondary without this leaves onSecondary as the white
      // fromSeed derived for the old value: 3.27:1 against accent, under
      // WCAG AA. Black is 6.42:1. Nothing reads the pair yet, but accent
      // is designated for the #40 task-card badges, and this audience is
      // reading Thai text outdoors.
      onSecondary: Colors.black,
      surface: AppColors.surface,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: AppColors.background,
      fontFamily: AppTextTheme.fontFamily,
      textTheme: AppTextTheme.scale,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: ZoomPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      // One input look for every TextField (docs-and-plan#343): a border
      // and hint that can actually be seen (the old grey.shade300 border
      // was 1.24:1 on the page), a white fill so the field stands out from
      // the surface, and error text large and dark enough to read.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        hintStyle: AppTextTheme.scale.bodyLarge?.copyWith(color: AppColors.textSecondary),
        errorStyle: AppTextTheme.scale.bodyMedium?.copyWith(
          color: AppColors.error,
          fontWeight: FontWeight.w500,
        ),
        errorMaxLines: 3,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.inputBorder, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.inputBorder, width: 1.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.error, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.error, width: 2),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        titleTextStyle: AppTextTheme.scale.titleLarge?.copyWith(color: Colors.white),
      ),
    );
  }
}
