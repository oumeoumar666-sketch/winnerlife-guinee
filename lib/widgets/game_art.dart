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
];

GameUniverse gameUniverseById(String id) =>
    gameUniverses.firstWhere((game) => game.id == id);
