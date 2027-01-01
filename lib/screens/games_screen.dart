import 'package:flutter/material.dart';

import '../routes.dart';
import '../theme/app_theme.dart';
import '../widgets/game_art.dart';
import '../widgets/game_hero_card.dart';

/// Espace jeux : les univers WinnerLife et les parties de stratégie.
class GamesScreen extends StatelessWidget {
  const GamesScreen({super.key});

  void _openChess(BuildContext context) {
    Navigator.pushNamed(
      context,
      AppRoutes.gameRoom,
      arguments: const GameRoomArgs(
        gameId: 'chess_online',
        gameTitle: 'Échecs',
        gameType: 'chess',
      ),
    );
  }

  void _openGame(BuildContext context, GameUniverse game) {
    switch (game.id) {
      case 'roulette':
        Navigator.pushNamed(context, AppRoutes.roulette);
      case 'chess':
        _openChess(context);
      case 'aviator':
        Navigator.pushNamed(context, AppRoutes.aviator);
      case 'slots':
        Navigator.pushNamed(context, AppRoutes.slots);
      case 'mines':
        Navigator.pushNamed(context, AppRoutes.mines);
      case 'plinko':
        Navigator.pushNamed(context, AppRoutes.plinko);
      case 'wheel':
        Navigator.pushNamed(context, AppRoutes.wheel);
      case 'penalty':
        Navigator.pushNamed(context, AppRoutes.penalty);
      case 'virtual':
        Navigator.pushNamed(context, AppRoutes.virtual);
      case 'loto':
        Navigator.pushNamed(context, AppRoutes.loto);
      case 'jackpot':
        Navigator.pushNamed(context, AppRoutes.jackpot);
      case 'challenges':
        Navigator.pushNamed(context, AppRoutes.challenges);
      case 'pronostics':
        Navigator.pushNamed(context, AppRoutes.pronostics);
      case 'football':
        Navigator.pushNamed(context, AppRoutes.football);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Espace jeux'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.gold.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(
                  color: AppColors.gold.withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                '${gameUniverses.length} JEUX',
                style: TextStyle(
                  color: AppColors.gold,
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                ),
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 118),
        children: [
          const Text(
            'Choisis ton arène',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 30,
              fontWeight: FontWeight.w900,
              letterSpacing: -1.2,
              height: 1.05,
            ),
          ),
          const SizedBox(height: 7),
          const Text(
            'Casino, sport et stratégie : choisis ton prochain défi.',
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: gameUniverses.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.92,
            ),
            itemBuilder: (context, index) {
              final game = gameUniverses[index];
              return GameHeroCard(
                game: game,
                compact: true,
                height: 200,
                onTap: () => _openGame(context, game),
              );
            },
          ),
          const SizedBox(height: 26),
          const SectionHeader(title: 'Tournois'),
          const SizedBox(height: 12),
          _GameModeCard(
            key: const Key('games-tournaments'),
            icon: Icons.emoji_events_rounded,
            accent: AppColors.gold,
            title: 'Tournois WinnerLife',
            subtitle:
                'Échecs, roulette et machines à sous — inscription en GNF',
            tag: 'GNF',
            onTap: () => Navigator.pushNamed(context, AppRoutes.tournaments),
          ),
          const SizedBox(height: 26),
          const SectionHeader(title: 'Paris sportifs'),
          const SizedBox(height: 12),
          _GameModeCard(
            icon: Icons.sports_soccer_rounded,
            accent: AppColors.green,
            title: 'Football',
            subtitle: '1X2, double chance, plus ou moins de buts',
            tag: 'GNF',
            onTap: () => Navigator.pushNamed(context, AppRoutes.football),
          ),
          const SizedBox(height: 18),
          _GameModeCard(
            key: const Key('games-pronostics'),
            icon: Icons.quiz_rounded,
            accent: const Color(0xFFD81B60),
            title: 'Concours de pronostics',
            subtitle: 'Pronostiquez le 1/X/2 des matchs et gagnez la dotation',
            tag: 'CONCOURS',
            onTap: () => Navigator.pushNamed(context, AppRoutes.pronostics),
          ),
          const SizedBox(height: 26),
          const SectionHeader(title: 'Défis 1v1'),
          const SizedBox(height: 12),
          _GameModeCard(
            key: const Key('games-challenges'),
            icon: Icons.emoji_events_rounded,
            accent: const Color(0xFF1E88E5),
            title: 'Défis 1v1',
            subtitle: 'Échecs avec mise : le vainqueur empoche la cagnotte',
            tag: 'P2P',
            onTap: () => Navigator.pushNamed(context, AppRoutes.challenges),
          ),
          const SizedBox(height: 26),
          const SectionHeader(title: 'Parties de stratégie'),
          const SizedBox(height: 12),
          _GameModeCard(
            icon: Icons.grid_on_rounded,
            accent: const Color(0xFF9C85FF),
            title: 'Échecs',
            subtitle: 'Prépare ta stratégie, coup après coup',
            tag: 'EN LIGNE',
            onTap: () => _openChess(context),
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.border),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lightbulb_outline_rounded, color: AppColors.gold),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Les parties en ligne sont arbitrées par le serveur pour '
                    'que les coups et les résultats restent cohérents.',
                    style: TextStyle(
                      color: AppColors.muted,
                      height: 1.45,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GameModeCard extends StatelessWidget {
  const _GameModeCard({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.tag,
    required this.onTap,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final String tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(icon, color: accent, size: 25),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.cream,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tag,
                          style: TextStyle(
                            color: accent,
                            fontSize: 8.5,
                            letterSpacing: 0.7,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11.5,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.muted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
