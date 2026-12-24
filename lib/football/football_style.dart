import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'football_logic.dart';

/// Icône associée au sport d'un match.
IconData footballSportIcon(String sport) {
  return switch (normalizeFootballSport(sport)) {
    'basketball' => Icons.sports_basketball_rounded,
    'american_football' => Icons.sports_football_rounded,
    _ => Icons.sports_soccer_rounded,
  };
}

/// Couleur du statut d'un match, cohérente entre la liste et le détail.
Color footballMatchStatusColor(FootballMatch match) {
  if (match.isCancelled) return AppColors.red;
  if (match.isSettled) return AppColors.violet;
  if (match.isLive) return AppColors.green;
  if (match.isBettingOpenAt(DateTime.now())) return AppColors.gold;
  if (match.isOpen) return AppColors.green;
  return AppColors.muted;
}

/// Couleur du statut d'un pari joueur (ou d'une jambe de combiné).
Color footballBetStatusColor(String status) {
  return switch (status) {
    'won' => AppColors.green,
    'lost' => AppColors.red,
    'refunded' => AppColors.violet,
    'void' => AppColors.violet,
    _ => AppColors.gold,
  };
}
