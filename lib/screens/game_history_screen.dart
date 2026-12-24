import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Historique des parties terminées et statistiques du joueur.
class GameHistoryScreen extends StatefulWidget {
  const GameHistoryScreen({super.key});

  @override
  State<GameHistoryScreen> createState() => _GameHistoryScreenState();
}

class _GameHistoryScreenState extends State<GameHistoryScreen> {
  List<Map<String, dynamic>> _games = const [];
  Map<String, dynamic>? _stats;
  int? _rank;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final history = await ApiService.fetchGameHistory();
    final stats = await ApiService.fetchMyStats();
    if (!mounted) return;
    setState(() {
      _loading = false;
      final raw = history['games'];
      _games = raw is List
          ? raw
                .whereType<Map>()
                .map((game) => Map<String, dynamic>.from(game))
                .toList()
          : const [];
      if (history['success'] != true) {
        _error = '${history['error'] ?? 'Historique indisponible'}';
      } else if (stats['success'] != true) {
        _error = '${stats['error'] ?? 'Statistiques indisponibles'}';
      } else {
        _error = null;
        final rawStats = stats['stats'];
        _stats = rawStats is Map ? Map<String, dynamic>.from(rawStats) : null;
        final rank = stats['rank'];
        _rank = rank is num ? rank.toInt() : int.tryParse('$rank');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Historique des parties'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            if (_loading && _games.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 64),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              _StatsCard(stats: _stats, rank: _rank, games: _games.length),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Card(
                  color: AppColors.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: Colors.orange.withValues(alpha: 0.35),
                    ),
                  ),
                  child: ListTile(
                    leading: const Icon(Icons.cloud_off, color: Colors.orange),
                    title: const Text('Données partielles'),
                    subtitle: Text(_error!),
                    trailing: TextButton(
                      onPressed: _load,
                      child: const Text('Réessayer'),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              if (_games.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(28),
                    child: Column(
                      children: [
                        Icon(
                          Icons.sports_esports,
                          size: 44,
                          color: AppColors.gold,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'Aucune partie terminée',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Jouez une partie en ligne ou un tournoi : le '
                          'résultat apparaîtra ici, archivé par le serveur.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                const Text(
                  'Mes parties',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                ..._games.map(_GameHistoryTile.new),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _StatsCard extends StatelessWidget {
  const _StatsCard({
    required this.stats,
    required this.rank,
    required this.games,
  });

  final Map<String, dynamic>? stats;
  final int? rank;
  final int games;

  int _value(String key) {
    final value = stats?[key];
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final played = stats == null ? games : _value('games');
    final wins = _value('wins');
    final draws = _value('draws');
    final losses = _value('losses');
    final points = _value('points');
    final winRate = played == 0 ? 0 : (wins * 100 / played).round();

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: AppColors.nightGradient,
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Mon bilan',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              const Spacer(),
              if (rank != null)
                Chip(
                  label: Text('#$rank'),
                  backgroundColor: Colors.white,
                  labelStyle: const TextStyle(
                    color: Color(0xFF21180A),
                    fontWeight: FontWeight.bold,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _Stat(label: 'Parties', value: '$played'),
              _Stat(label: 'Victoires', value: '$wins'),
              _Stat(label: 'Nulles', value: '$draws'),
              _Stat(label: 'Défaites', value: '$losses'),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '$points points • $winRate % de victoires',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _GameHistoryTile extends StatelessWidget {
  const _GameHistoryTile(this.game);

  final Map<String, dynamic> game;

  String get _me => ApiService.userId ?? '';

  bool get _isWhite => game['whiteUserId'] == _me;

  String get _opponent {
    final name = _isWhite ? game['blackName'] : game['whiteName'];
    if (name is String && name.isNotEmpty) return name;
    final id = _isWhite ? game['blackUserId'] : game['whiteUserId'];
    return id == null ? 'Adversaire' : 'Joueur ${shortId('$id')}';
  }

  String get _result {
    if (game['resultStatus'] == 'draw') return 'Nulle';
    final winner = game['winner'];
    final mySide = _isWhite ? 'white' : 'black';
    return winner == mySide ? 'Victoire' : 'Défaite';
  }

  Color _color(BuildContext context) {
    return switch (_result) {
      'Victoire' => Colors.green,
      'Défaite' => Colors.red,
      _ => Colors.blueGrey,
    };
  }

  String get _reason {
    return switch (game['resultReason']) {
      'resignation' => 'Abandon',
      'timeout' => 'Temps écoulé',
      'noPieces' => 'Toutes les pièces prises',
      'noMoves' => 'Plus de coup possible',
      'threefoldRepetition' => 'Triple répétition',
      'checkmate' => 'Échec et mat',
      'stalemate' => 'Pat',
      'fiftyMoveRule' => 'Règle des 50 coups',
      'insufficientMaterial' => 'Matériel insuffisant',
      'abandonment' => 'Déconnexion',
      'agreement' => 'Nulle par accord',
      'draw' => 'Nulle',
      _ => 'Partie terminée',
    };
  }

  @override
  Widget build(BuildContext context) {
    final color = _color(context);
    final finishedAt = game['finishedAt'];
    final date = finishedAt is String ? formatDateTime(finishedAt) : '';
    final moves = game['moveCount'];
    final whiteSide = _isWhite ? 'Blancs' : 'Noirs';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          child: Icon(
            switch (_result) {
              'Victoire' => Icons.emoji_events,
              'Défaite' => Icons.close,
              _ => Icons.remove,
            },
            color: color,
            size: 22,
          ),
        ),
        title: Row(
          children: [
            Text(
              _result,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'vs $_opponent',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
        subtitle: Text(
          [
            gameLabel(game['game'] is String ? '${game['game']}' : null),
            whiteSide,
            if (moves is num) '$moves coups',
            _reason,
            if (date.isNotEmpty) date,
          ].join(' • '),
          style: const TextStyle(fontSize: 11),
        ),
      ),
    );
  }
}
