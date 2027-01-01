import 'package:flutter/material.dart';

/// Un univers de jeu : son visuel, sa couleur et son accroche.
class GameUniverse {
  const GameUniverse({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.asset,
    required this.badge,
    required this.accent,
    required this.icon,
  });

  final String id;
  final String title;
  final String subtitle;
  final String asset;
  final String badge;
  final Color accent;
  final IconData icon;
}

/// Les univers de jeu de l'application, dans l'ordre de mise en avant.
const List<GameUniverse> gameUniverses = [
  GameUniverse(
    id: 'roulette',
    title: 'Roulette',
    subtitle: 'Tapis complet, jetons et roue européenne',
    asset: 'assets/games/roulette.jpg',
    badge: 'CASINO',
    accent: Color(0xFFE9C46A),
    icon: Icons.casino_outlined,
  ),
  GameUniverse(
    id: 'chess',
    title: 'Échecs',
    subtitle: 'Duels 1v1 arbitrés par le serveur',
    asset: 'assets/games/chess.jpg',
    badge: 'STRATÉGIE',
    accent: Color(0xFF9C85FF),
    icon: Icons.grid_on_rounded,
  ),
  GameUniverse(
    id: 'aviator',
    title: 'Aviator',
    subtitle: 'L’avion décolle, encaisse avant le crash',
    asset: '',
    badge: 'CASINO',
    accent: Color(0xFF4ADEA0),
    icon: Icons.flight_takeoff_rounded,
  ),
  GameUniverse(
    id: 'slots',
    title: 'Machine à sous',
    subtitle: 'Trois rouleaux, gains jusqu’à ×50',
    asset: '',
    badge: 'CASINO',
    accent: Color(0xFF9C85FF),
    icon: Icons.casino_rounded,
  ),
  GameUniverse(
    id: 'mines',
    title: 'Mines',
    subtitle: 'Grille 5×5, évitez les mines et encaissez à tout moment',
    asset: 'assets/games/mines.jpg',
    badge: 'CASINO',
    accent: Color(0xFFE85D75),
    icon: Icons.grid_view_rounded,
  ),
  GameUniverse(
    id: 'plinko',
    title: 'Plinko',
    subtitle: 'Lâchez la bille : 13 cases et des gains jusqu’à ×160',
    asset: 'assets/games/plinko.jpg',
    badge: 'CASINO',
    accent: Color(0xFF4DD0E1),
    icon: Icons.account_tree_rounded,
  ),
  GameUniverse(
    id: 'wheel',
    title: 'Roue de la fortune',
    subtitle: '24 segments, multiplicateurs jusqu’à ×5',
    asset: 'assets/games/wheel.jpg',
    badge: 'CASINO',
    accent: Color(0xFFFFB74D),
    icon: Icons.toys_rounded,
  ),
  GameUniverse(
    id: 'penalty',
    title: 'Penalty Kick',
    subtitle: 'Déjouez le gardien et marquez jusqu’à ×1,26',
    asset: 'assets/games/penalty.jpg',
    badge: 'CASINO',
    accent: Color(0xFF66BB6A),
    icon: Icons.sports_soccer_rounded,
  ),
  GameUniverse(
    id: 'virtual',
    title: 'Ligue WinnerLife',
    subtitle: '4 matchs virtuels par journée, toutes les 3 minutes',
    asset: 'assets/games/virtual.jpg',
    badge: 'SPORT VIRTUEL',
    accent: Color(0xFF26C6DA),
    icon: Icons.stadium_rounded,
  ),
  GameUniverse(
    id: 'loto',
    title: 'Loto / Tombola',
    subtitle: 'Deux tirages par jour, 5 numéros sur 36',
    asset: '',
    badge: 'LOTO',
    accent: Color(0xFFFF8A65),
    icon: Icons.confirmation_number_rounded,
  ),
  GameUniverse(
    id: 'jackpot',
    title: 'Jackpot progressif',
    subtitle: 'La cagnotte commune alimentée par chaque mise éligible',
    asset: 'assets/games/jackpot.jpg',
    badge: 'JACKPOT',
    accent: Color(0xFFFFD54F),
    icon: Icons.workspace_premium_rounded,
  ),
  GameUniverse(
    id: 'challenges',
    title: 'Défis 1v1',
    subtitle: 'Échecs avec mise : le vainqueur empoche la cagnotte',
    asset: '',
    badge: 'DÉFIS',
    accent: Color(0xFF64B5F6),
    icon: Icons.emoji_events_rounded,
  ),
  GameUniverse(
    id: 'pronostics',
    title: 'Pronostics',
    subtitle: 'Concours 1/X/2 : pronostiquez les matchs et gagnez la dotation',
    asset: '',
    badge: 'CONCOURS',
    accent: Color(0xFFF06292),
    icon: Icons.quiz_rounded,
  ),
];

GameUniverse gameUniverseById(String id) =>
    gameUniverses.firstWhere((game) => game.id == id);
