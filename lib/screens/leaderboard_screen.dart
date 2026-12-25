import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';

/// Classement des joueurs d'échecs : victoire = 3 points, nulle = 1 point.
/// Consultable depuis le salon du jeu Échecs.
class LeaderboardScreen extends StatefulWidget {
  const LeaderboardScreen({super.key});

  @override
  State<LeaderboardScreen> createState() => _LeaderboardScreenState();
}

class _LeaderboardScreenState extends State<LeaderboardScreen> {
  List<Map<String, dynamic>> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final response = await ApiService.fetchLeaderboard();
    if (!mounted) return;
    setState(() {
      _loading = false;
      final raw = response['leaderboard'];
      _rows = raw is List
          ? raw
                .whereType<Map>()
                .map((row) => Map<String, dynamic>.from(row))
                .toList()
          : const [];
      _error = response['success'] == true
          ? null
          : '${response['error'] ?? 'Classement indisponible'}';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Classement des échecs'),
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
            if (_loading && _rows.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 64),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _rows.isEmpty)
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
                  title: const Text('Classement indisponible'),
                  subtitle: Text(_error!),
                  trailing: TextButton(
                    onPressed: _load,
                    child: const Text('Réessayer'),
                  ),
                ),
              )
            else if (_rows.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Column(
                    children: [
                      Icon(Icons.leaderboard, size: 44, color: AppColors.gold),
                      SizedBox(height: 12),
                      Text(
                        'Aucun joueur classé',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Le classement s\'ouvre dès la première partie '
                        'terminée. À vous de jouer !',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              const Card(
                color: AppColors.surfaceHigh,
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Text(
                    'Victoire = 3 points • Nulle = 1 point. '
                    'Les parties sont arbitrées et archivées par le serveur.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ..._rows.map((row) => _LeaderboardTile(row: row)),
            ],
          ],
        ),
      ),
    );
  }
}

class _LeaderboardTile extends StatelessWidget {
  const _LeaderboardTile({required this.row});

  final Map<String, dynamic> row;

  int _int(String key) {
    final value = row[key];
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final rank = _int('rank');
    final isMe = row['userId'] == ApiService.userId;
    final medal = switch (rank) {
      1 => Colors.amber.shade600,
      2 => Colors.grey.shade500,
      3 => Colors.brown.shade400,
      _ => AppColors.gold,
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: isMe ? AppColors.gold.withValues(alpha: 0.08) : null,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: rank <= 3
              ? medal.withValues(alpha: 0.18)
              : AppColors.surfaceHigh,
          child: rank <= 3
              ? Icon(Icons.emoji_events, color: medal, size: 22)
              : Text(
                  '$rank',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppColors.muted,
                  ),
                ),
        ),
        title: Text(
          '${row['displayName'] ?? 'Joueur'}${isMe ? ' (vous)' : ''}',
          style: TextStyle(
            fontWeight: isMe ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        subtitle: Text(
          '${_int('games')} parties • ${_int('wins')} V • '
          '${_int('draws')} N • ${_int('losses')} D',
          style: const TextStyle(fontSize: 12),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '${_int('points')}',
              style: const TextStyle(
                color: AppColors.gold,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            const Text(
              'points',
              style: TextStyle(fontSize: 10, color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}
