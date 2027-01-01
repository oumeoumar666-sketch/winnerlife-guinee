import 'package:flutter/material.dart';

import '../football/football_cart.dart';
import '../theme/app_theme.dart';
import 'competition_screen.dart';
import 'coupon_screen.dart';
import 'games_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';

/// Coque principale : barre de navigation flottante et cinq sections
/// (Accueil, Compétition, Coupon, Jeux, Profil).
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
        onOpenGames: () => _openTab(3),
        onOpenCoupon: () => _openTab(2),
      ),
      1 => const CompetitionScreen(),
      2 => const CouponScreen(),
      3 => const GamesScreen(),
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
      icon: Icons.receipt_long_outlined,
      selected: Icons.receipt_long_rounded,
      label: 'Coupon',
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
        child: ListenableBuilder(
          listenable: footballCouponCart,
          builder: (context, _) {
            final couponCount = footballCouponCart.count;
            return Container(
              height: 70,
              decoration: BoxDecoration(
                color: AppColors.night.withValues(alpha: 0.97),
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppColors.border),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.gold.withValues(alpha: 0.22),
                    blurRadius: 26,
                    offset: const Offset(0, 10),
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
                        badge: i == 2 ? couponCount : 0,
                        badgeKey: i == 2 ? const Key('nav-coupon-badge') : null,
                        onTap: () => _openTab(i),
                      ),
                    ),
                ],
              ),
            );
          },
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
    this.badge = 0,
    this.badgeKey,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int badge;
  final Key? badgeKey;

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
            Stack(
              clipBehavior: Clip.none,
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
                if (badge > 0)
                  Positioned(
                    right: -7,
                    top: -5,
                    child: Container(
                      key: badgeKey,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      constraints: const BoxConstraints(minWidth: 17),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.gold,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.night, width: 1.5),
                      ),
                      child: Text(
                        badge > 9 ? '9+' : '$badge',
                        style: const TextStyle(
                          color: AppColors.onPrimary,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          height: 1.15,
                        ),
                      ),
                    ),
                  ),
              ],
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
