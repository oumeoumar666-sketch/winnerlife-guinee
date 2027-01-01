import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Jackpot progressif : cagnotte commune alimentée par une part de chaque mise
/// éligible. Le serveur décide du gain et crédite la cagnotte entière dans la
/// même transaction que la mise. L'écran est public : il affiche le montant,
/// les règles, les jeux éligibles et les derniers gagnants (noms abrégés).
class JackpotScreen extends StatefulWidget {
  const JackpotScreen({super.key});

  @override
  State<JackpotScreen> createState() => _JackpotScreenState();
}

const List<String> _fallbackEligibleGames = [
  'roulette',
  'slots',
  'plinko',
  'wheel',
  'penalty',
  'mines',
  'aviator',
  'virtual',
];

List<Map<String, dynamic>> _asMapList(dynamic value) {
  if (value is! List) return const <Map<String, dynamic>>[];
  return value
      .whereType<Map>()
      .map(Map<String, dynamic>.from)
      .toList(growable: false);
}

int _asInt(dynamic value, int fallback) {
  if (value is num) return value.toInt();
  return int.tryParse('${value ?? ''}') ?? fallback;
}

String? _routeForGame(String id) => switch (id) {
  'roulette' => AppRoutes.roulette,
  'slots' => AppRoutes.slots,
  'plinko' => AppRoutes.plinko,
  'wheel' => AppRoutes.wheel,
  'penalty' => AppRoutes.penalty,
  'mines' => AppRoutes.mines,
  'aviator' => AppRoutes.aviator,
  'virtual' => AppRoutes.virtual,
  _ => null,
};

IconData _iconForGame(String id) => switch (id) {
  'roulette' => Icons.casino_outlined,
  'slots' => Icons.casino_rounded,
  'plinko' => Icons.account_tree_rounded,
  'wheel' => Icons.toys_rounded,
  'penalty' => Icons.sports_soccer_rounded,
  'mines' => Icons.grid_view_rounded,
  'aviator' => Icons.flight_takeoff_rounded,
  'virtual' => Icons.stadium_rounded,
  _ => Icons.videogame_asset_rounded,
};

class _JackpotScreenState extends State<JackpotScreen> {
  bool _loading = true;
  String? _error;

  int _poolGNF = 0;
  int _seedGNF = 10000;
  int _contributionPercent = 4;
  int? _chanceOneIn;
  String? _updatedAt;
  List<String> _eligibleGames = _fallbackEligibleGames;
  List<Map<String, dynamic>> _winners = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final response = await ApiService.fetchJackpot();
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() {
        _loading = false;
        _error = '${response['error'] ?? 'Jackpot indisponible pour le moment.'}';
      });
      return;
    }
    final rawGames = response['eligibleGames'];
    final games = rawGames is List
        ? rawGames.map((value) => '$value').where((v) => v.isNotEmpty).toList()
        : _fallbackEligibleGames;
    final chance = response['chanceOneIn'];
    setState(() {
      _loading = false;
      _error = null;
      _poolGNF = _asInt(response['poolGNF'], 0);
      _seedGNF = _asInt(response['seedGNF'], 10000);
      _contributionPercent = _asInt(response['contributionPercent'], 4);
      _chanceOneIn = chance is num && chance.toInt() > 0
          ? chance.toInt()
          : null;
      _updatedAt = response['updatedAt'] == null
          ? null
          : '${response['updatedAt']}';
      _eligibleGames = games.isEmpty ? _fallbackEligibleGames : games;
      _winners = _asMapList(response['winners']);
    });
  }

  Widget _buildHeroCard() {
    return Container(
      key: const Key('jackpot-hero'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFF1CC), Color(0xFFFFFFFF), Color(0xFFE9F2FF)],
        ),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.16),
            blurRadius: 16,
            offset: const Offset(0, 8),
          ),
        ],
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
                  color: AppColors.gold.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Icon(
                  Icons.workspace_premium_rounded,
                  color: AppColors.gold,
                  size: 23,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'CAGNOTTE ACTUELLE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.1,
                        color: AppColors.gold,
                      ),
                    ),
                    SizedBox(height: 1),
                    Text(
                      'Jackpot progressif WinnerLife',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.cream,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            formatGnf(_poolGNF),
            key: const Key('jackpot-pool'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w900,
              letterSpacing: -1.2,
              color: AppColors.cream,
              height: 1.05,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _JackpotChip(
                key: const Key('jackpot-contribution'),
                icon: Icons.trending_up_rounded,
                label: '+$_contributionPercent % de chaque mise éligible',
              ),
              _JackpotChip(
                key: const Key('jackpot-seed'),
                icon: Icons.savings_rounded,
                label: 'Dotation de départ : ${formatGnf(_seedGNF)}',
              ),
              if (_chanceOneIn != null)
                _JackpotChip(
                  key: const Key('jackpot-chance'),
                  icon: Icons.auto_awesome_rounded,
                  label: '1 chance sur ${formatAmount(_chanceOneIn!)} par mise',
                ),
            ],
          ),
          if (_updatedAt != null && _updatedAt!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Mis à jour le ${formatDateTime(_updatedAt)}',
              style: const TextStyle(fontSize: 9.5, color: AppColors.muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRulesCard() {
    final rules = [
      '$_contributionPercent % de chaque mise éligible alimente la cagnotte commune, sans prélèvement supplémentaire.',
      'À chaque mise éligible, le serveur effectue un tirage cryptographique pour désigner un gagnant éventuel.',
      'Le gagnant reçoit la totalité de la cagnotte dans la même transaction que sa mise, puis la cagnotte repart de ${formatGnf(_seedGNF)}.',
      'Chaque gain est crédité sur le solde et inscrit au journal des transactions. Le Loto n’alimente pas le jackpot.',
    ];
    return Container(
      key: const Key('jackpot-rules'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Comment ça marche',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          for (var index = 0; index < rules.length; index += 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '${index + 1}',
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: AppColors.gold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      rules[index],
                      style: const TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: AppColors.muted,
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

  Widget _buildEligibleGames() {
    return Container(
      key: const Key('jackpot-games'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Jeux éligibles',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          const Text(
            'Chaque mise dans ces jeux alimente la cagnotte et peut la déclencher.',
            style: TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final game in _eligibleGames)
                ActionChip(
                  key: Key('jackpot-game-$game'),
                  avatar: Icon(
                    _iconForGame(game),
                    size: 16,
                    color: AppColors.gold,
                  ),
                  label: Text(
                    gameLabel(game),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: _routeForGame(game) == null
                      ? null
                      : () => Navigator.pushNamed(
                          context,
                          _routeForGame(game)!,
                        ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWinners() {
    return Container(
      key: const Key('jackpot-winners'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Derniers gagnants',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 7),
          if (_winners.isEmpty)
            const Text(
              'Aucun jackpot remporté pour le moment. La cagnotte continue de grossir.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.muted,
              ),
            )
          else
            for (var index = 0; index < _winners.length; index += 1)
              _buildWinnerRow(index, _winners[index]),
        ],
      ),
    );
  }

  Widget _buildWinnerRow(int index, Map<String, dynamic> winner) {
    final name = '${winner['name'] ?? 'Joueur'}';
    final game = '${winner['game'] ?? ''}';
    final gameName = '${winner['gameLabel'] ?? gameLabel(game)}';
    final prize = _asInt(winner['prizeGNF'], 0);
    final createdAt = winner['createdAt'] == null
        ? ''
        : formatDateTime('${winner['createdAt']}');
    return Container(
      key: Key('jackpot-winner-$index'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.emoji_events_rounded,
            color: AppColors.gold,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  createdAt.isEmpty ? gameName : '$gameName • $createdAt',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '+${formatGnf(prize)}',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
              color: AppColors.green,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                color: AppColors.muted,
                size: 40,
              ),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('jackpot-retry'),
                onPressed: _load,
                child: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      key: const Key('jackpot-scroll'),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      children: [
        _buildHeroCard(),
        const SizedBox(height: 10),
        _buildRulesCard(),
        const SizedBox(height: 10),
        _buildEligibleGames(),
        const SizedBox(height: 10),
        _buildWinners(),
        const SizedBox(height: 10),
        const Text(
          'Le jackpot est financé par une part des mises éligibles : votre solde '
          'n’est jamais débité deux fois et aucun gain n’est décidé par le '
          'client. Jouez avec modération. Interdit aux moins de 18 ans.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 10.5,
            height: 1.4,
            color: AppColors.muted,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Jackpot progressif'),
        actions: [
          IconButton(
            key: const Key('jackpot-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(width: double.infinity, child: _buildContent()),
        ),
      ),
    );
  }
}

class _JackpotChip extends StatelessWidget {
  const _JackpotChip({super.key, required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: AppColors.gold),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: AppColors.cream,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
