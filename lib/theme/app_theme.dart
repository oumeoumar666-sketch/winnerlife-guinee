import 'package:flutter/material.dart';

/// Palette bleu et blanc de WinnerLife.
///
/// Fond clair bleuté, surfaces blanches et accent bleu : l'interface reste
/// lumineuse et lisible, tout en mettant en avant les visuels des jeux et les
/// chiffres du portefeuille. Les noms historiques (`gold`, `cream`, `midnight`,
/// …) sont conservés pour ne pas casser les écrans existants.
class AppColors {
  AppColors._();

  /// Fond général bleu très clair.
  static const Color midnight = Color(0xFFF2F7FF);

  /// Surface blanche (barres, cartes, feuilles).
  static const Color night = Color(0xFFFFFFFF);

  /// Surface principale des cartes.
  static const Color surface = Color(0xFFFFFFFF);

  /// Surface secondaire bleu clair (champs, zones en retrait).
  static const Color surfaceHigh = Color(0xFFE9F2FF);

  /// Accent principal bleu (anciennement « or »).
  static const Color gold = Color(0xFF1D5BFF);

  /// Accent bleu profond (dégradés, états pressés).
  static const Color goldDeep = Color(0xFF0F3FCC);

  /// Texte principal bleu nuit.
  static const Color cream = Color(0xFF0E1B3A);

  /// Texte secondaire gris-bleu (contraste AA sur blanc).
  static const Color muted = Color(0xFF5B6C8F);

  /// Accent secondaire bleu indigo.
  static const Color violet = Color(0xFF4F6BFF);

  /// Gains et validations (vert lisible sur fond clair).
  static const Color green = Color(0xFF0A7F57);

  /// Erreurs et pertes (rouge lisible sur fond clair).
  static const Color red = Color(0xFFD92D20);

  /// Bordures et séparateurs bleutés discrets.
  static const Color border = Color(0x1F1D5BFF);

  /// Texte et icônes sur accent bleu plein.
  static const Color onPrimary = Colors.white;

  /// Texte secondaire sur bandeau bleu profond.
  static const Color heroMuted = Color(0xFFD6E4FF);

  /// Dégradé d'accent bleu (logos, boutons vedettes, bandeaux).
  static const LinearGradient goldGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF4C86FF), gold, goldDeep],
  );

  /// Dégradé clair bleu et blanc des cartes mises en avant.
  static const LinearGradient nightGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFE3EEFF), Color(0xFFF4F8FF), Color(0xFFFFFFFF)],
  );

  /// Dégradé bleu profond réservé aux cartes « héro » à texte blanc
  /// (portefeuille, bilan, bannière tournoi).
  static const LinearGradient heroGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0F3FCC), Color(0xFF1D5BFF), Color(0xFF3E7BFF)],
  );

  /// Halo bleu très discret en arrière-plan des écrans.
  static const RadialGradient glow = RadialGradient(
    center: Alignment(-0.7, -0.9),
    radius: 1.3,
    colors: [Color(0x261D5BFF), Color(0x00F2F7FF)],
  );
}

class AppTheme {
  AppTheme._();

  /// Thème clair bleu et blanc de l'application.
  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.gold,
      brightness: Brightness.light,
      primary: AppColors.gold,
      onPrimary: AppColors.onPrimary,
      secondary: AppColors.violet,
      onSecondary: Colors.white,
      surface: AppColors.surface,
      onSurface: AppColors.cream,
      error: AppColors.red,
      onError: Colors.white,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.midnight,
    );

    final text = base.textTheme
        .apply(bodyColor: AppColors.cream, displayColor: AppColors.cream)
        .copyWith(
          displaySmall: base.textTheme.displaySmall?.copyWith(
            fontWeight: FontWeight.w900,
            letterSpacing: -1.4,
            color: AppColors.cream,
          ),
          headlineMedium: base.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w900,
            letterSpacing: -1.1,
            color: AppColors.cream,
          ),
          headlineSmall: base.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.7,
            color: AppColors.cream,
          ),
          titleLarge: base.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
            color: AppColors.cream,
          ),
          titleMedium: base.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.cream,
          ),
          labelLarge: base.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: 0.2,
          ),
        );

    return base.copyWith(
      textTheme: text,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: AppColors.cream),
        titleTextStyle: TextStyle(
          color: AppColors.cream,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: AppColors.border),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AppColors.border,
        thickness: 1,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.gold,
          foregroundColor: AppColors.onPrimary,
          disabledBackgroundColor: AppColors.gold.withValues(alpha: 0.35),
          disabledForegroundColor: Colors.white70,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.gold,
          side: BorderSide(color: AppColors.gold.withValues(alpha: 0.45)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: AppColors.gold),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surfaceHigh,
        hintStyle: const TextStyle(color: AppColors.muted),
        labelStyle: const TextStyle(color: AppColors.muted),
        prefixIconColor: AppColors.muted,
        suffixIconColor: AppColors.muted,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppColors.gold, width: 1.4),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppColors.red),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.night,
        surfaceTintColor: Colors.transparent,
        indicatorColor: AppColors.gold.withValues(alpha: 0.14),
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w800
                : FontWeight.w600,
            color: states.contains(WidgetState.selected)
                ? AppColors.gold
                : AppColors.muted,
          ),
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 24,
            color: states.contains(WidgetState.selected)
                ? AppColors.gold
                : AppColors.muted,
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.cream,
        contentTextStyle: const TextStyle(color: Colors.white),
        actionTextColor: const Color(0xFF9CC0FF),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.gold,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
    );
  }

  /// Ancien nom conservé pour les tests et écrans existants : renvoie le thème
  /// clair bleu et blanc.
  static ThemeData dark() => light();
}
