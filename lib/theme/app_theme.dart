import 'package:flutter/material.dart';

import 'app_design.dart';

/// ثيم التطبيق الفاتح والليلي. يغيّر الألوان والخطوط والحواف فقط؛
/// ترتيب الشاشات ووظائفها لا يتأثر.
abstract final class AppTheme {
  static ThemeData light({PageTransitionsTheme? transitions}) =>
      _build(Brightness.light, transitions ?? const PageTransitionsTheme());

  static ThemeData dark({PageTransitionsTheme? transitions}) =>
      _build(Brightness.dark, transitions ?? const PageTransitionsTheme());

  static ThemeData _build(Brightness brightness, PageTransitionsTheme pages) {
    final isDark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: AppColors.emerald,
          brightness: brightness,
        ).copyWith(
          primary: isDark ? AppColors.mint : AppColors.emerald,
          onPrimary: isDark ? AppColors.emeraldNight : Colors.white,
          secondary: AppColors.gold,
          onSecondary: AppColors.goldInk,
          surface: isDark ? AppColors.darkSurface : AppColors.surface,
          onSurface: isDark ? const Color(0xFFE4EFEA) : AppColors.ink,
          onSurfaceVariant: isDark
              ? const Color(0xFF9DB3AA)
              : AppColors.inkSoft,
          error: AppColors.red,
        );
    final accent = isDark ? AppColors.mint : AppColors.emerald;
    final fieldFill = isDark
        ? const Color(0xFF172B25)
        : const Color(0xFFF6F9F7);
    final fieldBorder = isDark ? AppColors.darkLine : const Color(0xFFD7E5DE);
    final rounded12 = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    final menuColor = isDark ? AppColors.darkSurface : Colors.white;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: AppFonts.body,
      pageTransitionsTheme: pages,
      scaffoldBackgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
      canvasColor: isDark ? AppColors.darkCanvas : null,
      dividerColor: isDark ? AppColors.darkLine : AppColors.line,
      dividerTheme: DividerThemeData(
        color: isDark ? AppColors.darkLine : AppColors.line,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: isDark ? AppColors.darkSurface : Colors.white,
        surfaceTintColor: Colors.transparent,
        shadowColor: const Color(0x2210201B),
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          side: BorderSide(
            color: isDark ? AppColors.darkLine : const Color(0xFFE4ECE8),
          ),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.emeraldDeep,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: AppFonts.displayStyle(
          size: 18,
          weight: FontWeight.w600,
          color: Colors.white,
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(22)),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.emerald,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: rounded12,
          textStyle: const TextStyle(
            fontFamily: AppFonts.body,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.emerald,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: rounded12,
          textStyle: const TextStyle(
            fontFamily: AppFonts.body,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: accent,
          side: BorderSide(color: accent, width: 1.3),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: rounded12,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accent,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.emerald,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
        side: BorderSide(color: fieldBorder),
        selectedColor: isDark
            ? const Color(0xFF1C4A3C)
            : const Color(0xFFD8F1E6),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: fieldFill,
        labelStyle: TextStyle(
          color: isDark ? const Color(0xFFC9D9D2) : AppColors.ink,
        ),
        hintStyle: TextStyle(
          color: isDark ? const Color(0xFF8AA197) : const Color(0xFF6B7F77),
        ),
        prefixIconColor: accent,
        suffixIconColor: accent,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: fieldBorder, width: 1.2),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: accent, width: 1.8),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.red, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.red, width: 1.8),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(menuColor),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: menuColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: TextStyle(
          fontFamily: AppFonts.body,
          color: isDark ? const Color(0xFFE4EFEA) : AppColors.ink,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: menuColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titleTextStyle: AppFonts.displayStyle(
          size: 18,
          weight: FontWeight.w600,
          color: isDark ? const Color(0xFFE4EFEA) : AppColors.ink,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: menuColor,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: menuColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.emeraldNight,
        contentTextStyle: const TextStyle(
          fontFamily: AppFonts.body,
          color: Colors.white,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      listTileTheme: ListTileThemeData(
        textColor: isDark ? const Color(0xFFE4EFEA) : null,
        iconColor: isDark ? const Color(0xFFB7CBC3) : null,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
        indicatorColor: isDark
            ? const Color(0xFF1C4A3C)
            : const Color(0xFFD8F1E6),
      ),
      tabBarTheme: const TabBarThemeData(
        labelStyle: TextStyle(
          fontFamily: AppFonts.body,
          fontWeight: FontWeight.w700,
        ),
      ),
      dataTableTheme: isDark
          ? const DataTableThemeData(
              headingRowColor: WidgetStatePropertyAll(Color(0xFF1A322B)),
              dataRowColor: WidgetStatePropertyAll(AppColors.darkSurface),
              headingTextStyle: TextStyle(
                color: AppColors.mint,
                fontWeight: FontWeight.bold,
              ),
              dataTextStyle: TextStyle(color: Color(0xFFE4EFEA)),
              dividerThickness: 0.7,
            )
          : const DataTableThemeData(
              headingRowColor: WidgetStatePropertyAll(Color(0xFFE7F4EE)),
              headingTextStyle: TextStyle(
                color: AppColors.emeraldDeep,
                fontWeight: FontWeight.bold,
              ),
            ),
    );
  }
}
