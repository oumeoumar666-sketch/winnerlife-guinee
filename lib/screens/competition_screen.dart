import 'package:flutter/material.dart';

import '../football/competition_identity.dart';
import '../football/football_screen.dart';
import '../routes.dart';
import '../theme/app_theme.dart';

/// Compétitions de paris sportifs suivies par WinnerLife : 21 compétitions de
/// football, 2 de basketball et 2 de football américain (libellés identiques à
/// ceux du service IA et de Gestion WinnerLife).
///
/// Les tournois d'échecs ne figurent volontairement pas ici : ils se jouent et
/// s'inscrivent depuis le salon du jeu Échecs (`ChessCompetitions`).
class CompetitionScreen extends StatelessWidget {
  const CompetitionScreen({super.key});

  static const _sections = [
    (sport: 'football', title: 'Football', icon: Icons.sports_soccer_rounded),
    (
      sport: 'basketball',
      title: 'Basketball',
      icon: Icons.sports_basketball_rounded,
    ),
    (
      sport: 'american_football',
      title: 'Football américain',
      icon: Icons.sports_football_rounded,
    ),
  ];

  static int _countFor(String sport) =>
      competitionIdentities.where((league) => league.sport == sport).length;

  void _openLeague(BuildContext context, String name, String sport) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            FootballScreen(initialCompetition: name, initialSport: sport),
      ),
    );
  }

  void _openAllMatches(BuildContext context) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const FootballScreen()));
  }

  void _openChess(BuildContext context) {
    Navigator.of(context).pushNamed(
      AppRoutes.gameRoom,
      arguments: const GameRoomArgs(
        gameId: 'chess_online',
        gameTitle: 'Échecs',
        gameType: 'chess',
      ),
    );
  }

  Widget _leagueTile(BuildContext context, CompetitionIdentity league) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: AppColors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AppColors.border),
        ),
        child: ListTile(
          onTap: () => _openLeague(context, league.name, league.sport),
          leading: CompetitionEmblem(
            key: Key('competition-emblem-${league.slug}'),
            identity: league,
            size: 48,
          ),
          title: Text(
            league.name,
            style: const TextStyle(
              color: AppColors.cream,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            '${league.region} · Voir les matchs',
            style: const TextStyle(color: AppColors.muted),
          ),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: AppColors.muted,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(title: const Text('Compétitions')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 118),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: AppColors.nightGradient,
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.24)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.gold.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.sports_rounded,
                        color: AppColors.gold,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Paris sportifs',
                            style: TextStyle(
                              color: AppColors.cream,
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${competitionIdentities.length} compétitions suivies',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () => _openAllMatches(context),
                    icon: const Icon(Icons.list_alt_rounded, size: 18),
                    label: const Text('Tous les matchs'),
                  ),
                ),
              ],
            ),
          ),
          for (final section in _sections) ...[
            const SizedBox(height: 20),
            Row(
              children: [
                Icon(section.icon, color: AppColors.gold, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    section.title,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.gold.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.gold.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(
                    '${_countFor(section.sport)} compétitions',
                    style: const TextStyle(
                      color: AppColors.gold,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Touchez une compétition pour voir ses matchs à venir.',
              style: TextStyle(color: AppColors.muted, fontSize: 11.5),
            ),
            const SizedBox(height: 10),
            for (final league in competitionIdentities)
              if (league.sport == section.sport) _leagueTile(context, league),
          ],
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: AppColors.violet.withValues(alpha: 0.3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.violet.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.sports_esports_rounded,
                        color: AppColors.violet,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Compétitions d’échecs',
                        style: TextStyle(
                          color: AppColors.cream,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Les tournois et compétitions d’échecs se déroulent dans le '
                  'salon du jeu Échecs, avec les inscriptions et les parties.',
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => _openChess(context),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                  label: const Text('Ouvrir le jeu Échecs'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
