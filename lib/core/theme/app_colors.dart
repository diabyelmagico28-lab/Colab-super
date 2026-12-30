import 'package:flutter/material.dart';

/// Clean minimalist light & dark palette tailored for Colab Super.
abstract final class AppColors {
  // Light mode (default clean canvas)
  static const Color lightBackground = Color(0xFFFFFFFF);
  static const Color lightSheetBg = Color(0xFFF6F6F7);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightPill = Color(0xFFF2F2F4);
  static const Color lightBubble = Color(0xFFF4F4F5);
  static const Color lightBorder = Color(0xFFE7E7EA);
  static const Color lightDivider = Color(0xFFEFEFF2);
  static const Color lightTextPrimary = Color(0xFF111113);
  static const Color lightTextSecondary = Color(0xFF6F7076);
  static const Color lightShadow = Color(0x0D000000);

  // Dark mode
  static const Color darkBackground = Color(0xFF0E0E10);
  static const Color darkSheetBg = Color(0xFF141416);
  static const Color darkSurface = Color(0xFF1B1B1E);
  static const Color darkPill = Color(0xFF252529);
  static const Color darkBubble = Color(0xFF202024);
  static const Color darkBorder = Color(0xFF2D2D33);
  static const Color darkDivider = Color(0xFF26262C);
  static const Color darkTextPrimary = Color(0xFFF2F2F4);
  static const Color darkTextSecondary = Color(0xFF9C9DA4);
  static const Color darkShadow = Color(0x33000000);

  // Brand & semantic accents
  static const Color actionBlue = Color(0xFF1488FA);
  static const Color statusGreen = Color(0xFF10A37F);
  static const Color statusAmber = Color(0xFFD97706);
  static const Color dangerRed = Color(0xFFD93025);

  // Module card icon accents
  static const Color iconBlue = Color(0xFF2393F5);
  static const Color iconAmber = Color(0xFFF5A623);
  static const Color iconPurple = Color(0xFF8B5CF6);
  static const Color iconTeal = Color(0xFF0EA5E9);
  static const Color iconEmerald = Color(0xFF10B981);
  static const Color iconIndigo = Color(0xFF3B82F6);
}
