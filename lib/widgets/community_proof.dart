import 'package:flutter/material.dart';

import '../models/public_stats.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Blocs de preuve sociale partagés par la page publique, la connexion et
/// l'accueil. Tous les chiffres viennent de `GET /api/stats/public` : aucun
/// nombre ni gagnant n'est fabriqué côté application.

const List<List<Color>> _avatarGradients = [
  [Color(0xFFA8C8FF), Color(0xFF4C86FF)],
  [Color(0xFFB3BFFF), Color(0xFF5B6CFF)],
  [Color(0xFF8FE3C4), Color(0xFF22A878)],
  [Color(0xFFFFB3AB), Color(0xFFE25555)],
];

String winnerInitials(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (parts.isEmpty) return 'W';
  final first = parts.first.characters.first.toUpperCase();
  if (parts.length == 1) return first;
  final last = parts.last.replaceAll(RegExp(r'[^A-Za-zÀ-ÿ0-9]'), '');
  if (last.isEmpty) return first;
  return '$first${last.characters.first.toUpperCase()}';
}

String winnerRelativeDay(DateTime? at) {
  if (at == null) return '';
  final local = at.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Aujourd’hui';
  if (diff == 1) return 'Hier';
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.day)}/${two(local.month)}';
}

/// Montant compact pour les petites tuiles de statistiques.
String formatCompactGnf(int value) {
  if (value >= 1000000000) {
    return '${(value / 1000000000).toStringAsFixed(1).replaceAll('.', ',')} Md GNF';
  }
  if (value >= 1000000) {
    return '${(value / 1000000).toStringAsFixed(1).replaceAll('.', ',')} M GNF';
  }
  if (value >= 10000) {
    return '${(value / 1000).round()} k GNF';
  }
  return formatGnf(value);
}

String _playersLabel(int count) {
  final amount = formatAmount(count);
  return count > 1 ? '$amount joueurs' : '$amount joueur';
}

class WinnerAvatar extends StatelessWidget {
  const WinnerAvatar({
    super.key,
    required this.name,
    this.size = 38,
    this.index = 0,
  });

  final String name;
  final double size;
  final int index;

  @override
  Widget build(BuildContext context) {
    final gradient = _avatarGradients[index % _avatarGradients.length];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradient,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        winnerInitials(name),
        style: TextStyle(
          color: const Color(0xFF1B1226),
          fontSize: size * 0.34,
          fontWeight: FontWeight.w900,
          height: 1.05,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class WinnerAvatarStack extends StatelessWidget {
  const WinnerAvatarStack({
    super.key,
    required this.winners,
    this.size = 40,
    this.maxVisible = 4,
  });

  final List<PublicWinner> winners;
  final double size;
  final int maxVisible;

  @override
  Widget build(BuildContext context) {
    if (winners.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.gold.withValues(alpha: 0.16),
          border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
        ),
        alignment: Alignment.center,
        child: Icon(
          Icons.groups_rounded,
          color: AppColors.gold,
          size: size * 0.52,
        ),
      );
    }
    final visible = winners.take(maxVisible).toList(growable: false);
    final step = size * 0.68;
    final width = size + (visible.length - 1) * step;
    return SizedBox(
      width: width,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = visible.length - 1; i >= 0; i--)
            Positioned(
              left: i * step,
              child: Container(
                padding: const EdgeInsets.all(1.8),
                decoration: const BoxDecoration(
                  color: AppColors.night,
                  shape: BoxShape.circle,
                ),
                child: WinnerAvatar(
                  name: visible[i].name,
                  size: size - 4,
                  index: i,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 14.5,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

/// Carte « communauté » : chiffres réels et visages des derniers gagnants.
/// À n'afficher que lorsque `stats.hasCommunity` est vrai.
class CommunityHighlights extends StatelessWidget {
  const CommunityHighlights({super.key, required this.stats});

  final PublicStats stats;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      _StatTile(
        value: formatAmount(stats.playersCount),
        label: stats.playersCount > 1 ? 'JOUEURS INSCRITS' : 'JOUEUR INSCRIT',
      ),
      if (stats.betsCount > 0)
        _StatTile(value: formatAmount(stats.betsCount), label: 'PARIS & TOURS'),
      if (stats.totalWonGNF > 0)
        _StatTile(
          value: formatCompactGnf(stats.totalWonGNF),
          label: 'GAINS VERSÉS',
        ),
      if (stats.betsCount == 0 &&
          stats.totalWonGNF == 0 &&
          stats.activeTournaments > 0)
        _StatTile(
          value: formatAmount(stats.activeTournaments),
          label: stats.activeTournaments > 1
              ? 'TOURNOIS ACTIFS'
              : 'TOURNOI ACTIF',
        ),
    ];

    return Container(
      key: const Key('community-highlights'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE3EEFF), Color(0xFFFFFFFF)],
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.22)),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.14),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              WinnerAvatarStack(winners: stats.recentWinners),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: AppColors.green,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.green.withValues(alpha: 0.55),
                                blurRadius: 7,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'COMMUNAUTÉ WINNERLIFE',
                          style: TextStyle(
                            color: AppColors.gold,
                            fontSize: 8.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_playersLabel(stats.playersCount)} nous font confiance',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.3,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (tiles.length > 1) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                for (var i = 0; i < tiles.length && i < 3; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: tiles[i]),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _WinnerRow extends StatelessWidget {
  const _WinnerRow({required this.winner, required this.index});

  final PublicWinner winner;
  final int index;

  @override
  Widget build(BuildContext context) {
    final when = winnerRelativeDay(winner.at);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          WinnerAvatar(name: winner.name, size: 36, index: index),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  winner.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  when.isEmpty ? winner.label : '${winner.label} · $when',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 10.5,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '+${formatGnf(winner.amountGNF)}',
            style: const TextStyle(
              color: AppColors.green,
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fil des derniers gains réels (masqué automatiquement s'il n'y en a pas).
class WinnersFeedCard extends StatelessWidget {
  const WinnersFeedCard({super.key, required this.stats, this.maxWinners = 3});

  final PublicStats stats;
  final int maxWinners;

  @override
  Widget build(BuildContext context) {
    final winners = stats.recentWinners
        .take(maxWinners)
        .toList(growable: false);
    if (winners.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const Key('winners-feed'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: AppColors.green,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.green.withValues(alpha: 0.45),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Derniers gains sur WinnerLife',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              const Icon(
                Icons.verified_rounded,
                color: AppColors.gold,
                size: 16,
              ),
            ],
          ),
          const SizedBox(height: 3),
          const Text(
            'Gains réels crédités par le serveur',
            style: TextStyle(color: AppColors.muted, fontSize: 10.5),
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < winners.length; i++) ...[
            if (i > 0) const Divider(height: 1, color: AppColors.border),
            _WinnerRow(winner: winners[i], index: i),
          ],
        ],
      ),
    );
  }
}

/// Bandeau compact de preuve sociale pour l'écran de connexion / inscription.
class SocialProofBanner extends StatelessWidget {
  const SocialProofBanner({
    super.key,
    required this.stats,
    this.showWinners = true,
  });

  final PublicStats stats;

  /// Masque les visages des gagnants quand les derniers gains sont coupés.
  final bool showWinners;

  String get _activityLine {
    final parts = <String>[];
    if (stats.betsCount > 0) {
      parts.add('${formatAmount(stats.betsCount)} paris');
    }
    if (stats.totalWonGNF > 0) {
      parts.add('${formatCompactGnf(stats.totalWonGNF)} de gains versés');
    }
    if (parts.isEmpty) return 'Rejoins la communauté dès aujourd’hui';
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('auth-social-proof'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE3EEFF), Color(0xFFFFFFFF)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          WinnerAvatarStack(
            winners: showWinners
                ? stats.recentWinners
                : const <PublicWinner>[],
            size: 34,
            maxVisible: 3,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_playersLabel(stats.playersCount)} nous font confiance',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _activityLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 10,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.verified_rounded, color: AppColors.gold, size: 15),
        ],
      ),
    );
  }
}

/// Petites pastilles de confiance factuelles (aucun chiffre inventé).
class TrustChipsRow extends StatelessWidget {
  const TrustChipsRow({super.key});

  @override
  Widget build(BuildContext context) {
    const chips = <({IconData icon, String label})>[
      (icon: Icons.smartphone_rounded, label: 'Mobile Money'),
      (icon: Icons.shield_outlined, label: 'Validation serveur'),
      (icon: Icons.bolt_rounded, label: 'Inscription gratuite'),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final chip in chips)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(chip.icon, color: AppColors.gold, size: 12),
                const SizedBox(width: 5),
                Text(
                  chip.label,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.1,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
