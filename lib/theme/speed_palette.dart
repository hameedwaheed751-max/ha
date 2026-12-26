import 'package:flutter/material.dart';

import 'app_design.dart';

/// ألوان شاشة اختبار السرعة: مشرقة في الوضع الفاتح (خلفية التطبيق وبطاقات
/// بيضاء) وخضراء داكنة في الوضع الداكن، بدل خلفية ثابتة لا تتبع التطبيق.
class SpeedPalette {
  const SpeedPalette._({
    required this.bg,
    required this.panel,
    required this.panelStrong,
    required this.border,
    required this.track,
    required this.text,
    required this.muted,
    required this.accent,
    required this.accentSoft,
    required this.buttonSide,
    required this.error,
    required this.shadow,
  });

  final Color bg;
  final Color panel;
  final Color panelStrong;
  final Color border;
  final Color track;
  final Color text;
  final Color muted;
  final Color accent;
  final Color accentSoft;
  final Color buttonSide;
  final Color error;
  final Color shadow;

  static const light = SpeedPalette._(
    bg: AppColors.canvas,
    panel: Colors.white,
    panelStrong: Colors.white,
    border: Color(0xFFD5E3DD),
    track: Color(0xFFE1EBE7),
    text: AppColors.ink,
    muted: AppColors.inkSoft,
    accent: AppColors.emerald,
    accentSoft: Color(0xFF0F9F74),
    buttonSide: AppColors.emerald,
    error: AppColors.redInk,
    shadow: Color(0x1F0F7A55),
  );

  static const dark = SpeedPalette._(
    bg: Color(0xFF032420),
    panel: Color(0xFF082D27),
    panelStrong: Color(0xFF0A3A30),
    border: Color(0xFF1F5A4C),
    track: Color(0xFF0C3A32),
    text: Colors.white,
    muted: Color(0xFF9FC9BC),
    accent: Color(0xFF35D3A4),
    accentSoft: Color(0xFF7CF0C9),
    buttonSide: Color(0xFF7FA89B),
    error: Color(0xFFFF829F),
    shadow: Color(0x5535D3A4),
  );

  static SpeedPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}
