import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Largeur maximale du contenu sur les écrans larges (PC, tablette).
const double kAppFrameMaxWidth = 640;

/// Largeur à partir de laquelle le contenu est centré dans un cadre.
const double kAppFrameBreakpoint = 720;

/// Encadre l'application sur les grands écrans (navigateur PC, tablette) :
/// le contenu garde une largeur confortable et reste centré sur le fond
/// bleu et blanc. Sur téléphone, l'enfant est rendu tel quel, pleine largeur.
class AppFrame extends StatelessWidget {
  const AppFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width < kAppFrameBreakpoint) return child;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.night, AppColors.midnight],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kAppFrameMaxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.midnight,
              border: const Border.symmetric(
                vertical: BorderSide(color: AppColors.border),
              ),
              boxShadow: [
                BoxShadow(
                  color: AppColors.gold.withValues(alpha: 0.10),
                  blurRadius: 40,
                  spreadRadius: 4,
                ),
              ],
            ),
            child: SizedBox.expand(child: child),
          ),
        ),
      ),
    );
  }
}
