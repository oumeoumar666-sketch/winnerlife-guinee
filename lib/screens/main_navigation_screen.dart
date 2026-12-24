import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'competition_screen.dart';
import 'games_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';

/// Coque principale : barre de navigation flottante et quatre sections.
class MainNavigationScreen extends StatefulWidget {
  const MainNavigationScreen({super.key});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _currentIndex = 0;

  void _openTab(int index) {
    if (index == _currentIndex) return;
    setState(() => _currentIndex = index);
  }

  Widget _screenFor(int index) {
    return switch (index) {
      0 => HomeScreen(
        onOpenCompetitions: () => _openTab(1),
        onOpenGames: () => _openTab(2),
      ),
      1 => const CompetitionScreen(),
      2 => const GamesScreen(),
      _ => const ProfileScreen(),
    };
  }

  static const List<({IconData icon, IconData selected, String label})>
  _destinations = [
    (icon: Icons.home_outlined, selected: Icons.home_rounded, label: 'Accueil'),
    (
      icon: Icons.emoji_events_outlined,
      selected: Icons.emoji_events_rounded,
      label: 'Compétition',
    ),
    (
      icon: Icons.sports_esports_outlined,
      selected: Icons.sports_esports_rounded,
      label: 'Jeux',
    ),
    (
      icon: Icons.person_outline_rounded,
      selected: Icons.person_rounded,
      label: 'Profil',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      body: _screenFor(_currentIndex),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Container(
          height: 70,
          decoration: BoxDecoration(
            color: AppColors.night.withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: AppColors.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 26,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Row(
            children: [
              for (var i = 0; i < _destinations.length; i++)
                Expanded(
                  child: _NavItem(
                    icon: _destinations[i].icon,
                    selectedIcon: _destinations[i].selected,
                    label: _destinations[i].label,
                    selected: _currentIndex == i,
                    onTap: () => _openTab(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              width: 40,
              height: 30,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.gold.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                selected ? selectedIcon : icon,
                size: 22,
                color: selected ? AppColors.gold : AppColors.muted,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? AppColors.gold : AppColors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
