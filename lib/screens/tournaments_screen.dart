import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/tournament_status_chip.dart';

/// Liste des tournois WinnerLife, toutes disciplines confondues.
///
/// Les tournois sont créés par l'administration depuis Gestion WinnerLife.
/// L'inscription se finalise dans l'écran de détail : les frais en GNF sont
/// débités par le serveur, jamais par l'application.
class TournamentsScreen extends StatefulWidget {
  const TournamentsScreen({super.key});

  @override
  State<TournamentsScreen> createState() => _TournamentsScreenState();
}

class _TournamentsScreenState extends State<TournamentsScreen> {
  static const List<String> _gameOrder = ['chess', 'roulette', 'slots'];

  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;
  String _selectedGame = 'all';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await ApiService.fetchTournaments();
      if (!mounted) return;
      final raw = response['tournaments'];
      setState(() {
        _loading = false;
        if (response['success'] != true) {
          _error =
              '${response['error'] ?? 'Impossible de charger les tournois.'}';
          return;
        }
        _items = raw is List
            ? raw
                  .whereType<Map>()
                  .map((item) => Map<String, dynamic>.from(item))
                  .toList()
            : <Map<String, dynamic>>[];
        if (_selectedGame != 'all' &&
            !_items.any((item) => item['game'] == _selectedGame)) {
          _selectedGame = 'all';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Impossible de charger les tournois.';
      });
    }
  }

  List<String> get _games {
    final present = <String>{};
    for (final item in _items) {
      final game = '${item['game'] ?? ''}';
      if (_gameOrder.contains(game)) present.add(game);
    }
    return _gameOrder.where(present.contains).toList();
  }

  List<Map<String, dynamic>> get _visibleItems {
    final filtered = _selectedGame == 'all'
        ? _items
        : _items.where((item) => item['game'] == _selectedGame).toList();
    int rank(String? status) => switch (status) {
      'open' => 0,
      'running' => 1,
      'finished' => 2,
      _ => 3,
    };
    final indexed = filtered.asMap().entries.toList();
    indexed.sort((a, b) {
      final byStatus = rank('${a.value['status'] ?? ''}')
          .compareTo(rank('${b.value['status'] ?? ''}'));
      return byStatus != 0 ? byStatus : a.key.compareTo(b.key);
    });
    return indexed.map((entry) => entry.value).toList();
  }

  Future<void> _openTournament(String id) async {
    await Navigator.pushNamed(context, AppRoutes.tournament, arguments: id);
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tournois WinnerLife'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 60),
            const Icon(Icons.cloud_off, size: 48, color: Colors.orange),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted),
            ),
            const SizedBox(height: 16),
            Center(
              child: OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Réessayer'),
              ),
            ),
          ],
        ),
      );
    }

    final visible = _visibleItems;
    final games = _games;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.border),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.emoji_events_rounded, color: AppColors.gold),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Les tournois sont créés par l’équipe WinnerLife. '
                    'L’inscription débite les frais en GNF depuis votre '
                    'portefeuille, avec vérification de la place disponible '
                    'par le serveur.',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (games.isNotEmpty) ...[
            const SizedBox(height: 14),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _gameChip('all', 'Tous'),
                  for (final game in games) ...[
                    const SizedBox(width: 8),
                    _gameChip(game, gameLabel(game)),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  const Icon(
                    Icons.emoji_events_outlined,
                    size: 48,
                    color: AppColors.muted,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _selectedGame == 'all'
                        ? 'Aucun tournoi pour le moment.'
                        : 'Aucun tournoi pour ce jeu.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Revenez bientôt : les nouveaux tournois sont publiés '
                    'depuis Gestion WinnerLife.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.muted, fontSize: 12.5),
                  ),
                ],
              ),
            )
          else
            for (final item in visible) ...[
              _TournamentCard(
                key: Key('tournament-card-${item['id'] ?? ''}'),
                tournament: item,
                onTap: () {
                  final id = '${item['id'] ?? ''}';
                  if (id.isEmpty) return;
                  _openTournament(id);
                },
              ),
              const SizedBox(height: 12),
            ],
        ],
      ),
    );
  }

  Widget _gameChip(String value, String label) {
    return ChoiceChip(
      key: Key('tournament-filter-$value'),
      label: Text(label),
      selected: _selectedGame == value,
      onSelected: (_) => setState(() => _selectedGame = value),
    );
  }
}

class _TournamentCard extends StatelessWidget {
  const _TournamentCard({
    super.key,
    required this.tournament,
    required this.onTap,
  });

  final Map<String, dynamic> tournament;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final entryFee = (tournament['entryFeeGNF'] as num?)?.toInt() ?? 0;
    final players = (tournament['players'] as num?)?.toInt() ?? 0;
    final maxPlayers = (tournament['maxPlayers'] as num?)?.toInt() ?? 0;
    final prizePool = (tournament['prizePoolGNF'] as num?)?.toInt() ?? 0;
    final status = '${tournament['status'] ?? ''}';
    final startsAt = tournament['startsAt'];

    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.emoji_events_rounded,
                      color: AppColors.gold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${tournament['name'] ?? 'Tournoi'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.cream,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${gameLabel('${tournament['game'] ?? ''}')} · '
                          '${tournamentFormatLabel('${tournament['format'] ?? ''}')}',
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TournamentStatusChip(status: status),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _InfoPill(
                    icon: Icons.login,
                    label: entryFee == 0
                        ? 'Entrée gratuite'
                        : formatGnf(entryFee),
                  ),
                  _InfoPill(
                    icon: Icons.groups,
                    label: '$players/$maxPlayers joueurs',
                  ),
                  if (prizePool > 0)
                    _InfoPill(
                      icon: Icons.savings_outlined,
                      label: 'Cagnotte ${formatGnf(prizePool)}',
                    ),
                  if (startsAt is String && startsAt.isNotEmpty)
                    _InfoPill(
                      icon: Icons.event,
                      label: formatDateTime(startsAt),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppColors.muted),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
