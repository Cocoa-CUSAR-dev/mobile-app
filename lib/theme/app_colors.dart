import 'package:flutter/material.dart';

/// Single source of truth for the app's brand colors. Every widget that
/// used to hardcode the cacao-brown literal directly now reads it from
/// here, so the palette can be adjusted in one place.
class AppColors {
  AppColors._();

  /// Cacao-brown brand color -- app bar, primary buttons, selected states.
  static const Color primary = Color(0xFF794C46);

  /// primary at ~53% opacity, used for placeholder/disabled input borders.
  static const Color primaryMuted = Color(0x88794C46);

  /// primary at ~10% opacity, used for subtle tinted fills (e.g. a filled
  /// GIS/location preview) where the full primary would be too heavy.
  static const Color primaryFaint = Color(0x1A794C46);

  /// Warm terracotta accent -- for badges, highlights, and other small
  /// details that need to stand out from the primary brown without
  /// clashing with it.
  static const Color accent = Color(0xFFC97B4A);

  /// Warm off-white background, slightly less stark than pure white/grey.
  static const Color background = Color(0xFFFAF6F3);

  /// Neutral card/input fill, unchanged from the previous literal.
  static const Color surface = Color(0xFFF8F8F8);

  // --- Task status (docs-and-plan#343) ---
  // Each status is a dark ink on a light tint. White on the old solid
  // Material colors measured 2.2-3.7:1, under WCAG AA's 4.5:1, and the
  // orange "not started" pill -- the most common one -- was the worst.
  // Every ink below is over 7:1 on its tint and over 4.5:1 on white, so
  // it also works for the status icon on the white task card.

  static const Color statusDone = Color(0xFF1B5E20);
  static const Color statusDoneTint = Color(0xFFE8F5E9);

  static const Color statusInProgress = Color(0xFF0D47A1);
  static const Color statusInProgressTint = Color(0xFFE3F2FD);

  static const Color statusOverdue = Color(0xFFB71C1C);
  static const Color statusOverdueTint = Color(0xFFFDECEA);

  static const Color statusTodo = Color(0xFF8A4500);
  static const Color statusTodoTint = Color(0xFFFFF3E0);

  // --- Inputs ---

  /// Input border at rest: 3.25:1 on [surface], the 3:1 WCAG 1.4.11 asks
  /// of a control's boundary. grey.shade300 was 1.24:1, so fields blended
  /// into the page.
  static const Color inputBorder = Color(0xFF8A8A8A);

  /// Placeholder and secondary text: 5.7:1 on white.
  static const Color textSecondary = Color(0xFF616161);

  /// Error text and error borders: 6.5:1 on white.
  static const Color error = Color(0xFFB3261E);
}
