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

/// Logo officiel d'un club (URL fournie par ESPN), avec un repli neutre quand
/// le match n'a pas de logo (saisie manuelle) ou si l'image ne se charge pas.
class FootballTeamLogo extends StatelessWidget {
  const FootballTeamLogo({
    super.key,
    required this.url,
    this.sport = 'football',
    this.size = 28,
  });

  final String? url;
  final String sport;
  final double size;

  @override
  Widget build(BuildContext context) {
    final link = url;
    if (link == null || link.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.surfaceHigh,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.border),
        ),
        child: Icon(
          footballSportIcon(sport),
          size: size * 0.52,
          color: AppColors.muted,
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.12),
      decoration: BoxDecoration(
        color: AppColors.cream,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.border),
      ),
      child: Image.network(
        link,
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: (context, error, stackTrace) => Icon(
          footballSportIcon(sport),
          size: size * 0.48,
          color: AppColors.muted,
        ),
      ),
    );
  }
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
