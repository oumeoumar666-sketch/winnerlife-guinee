import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/chess_competitions.dart';

/// Lobby des parties en ligne : créer une partie ou en rejoindre une par code.
///
/// L'arbitrage (coups, horloge, résultat) est côté serveur : voir
/// `backend/src/games.js`.
class GameRoomScreen extends StatefulWidget {
  final String gameId;
  final String gameTitle;

  /// Type arbitré par le serveur : `chess`.
  final String gameType;

  const GameRoomScreen({
    super.key,
    required this.gameId,
    required this.gameTitle,
    this.gameType = 'chess',
  });

  @override
  State<GameRoomScreen> createState() => _GameRoomScreenState();
}

class _GameRoomScreenState extends State<GameRoomScreen> {
  static const List<int> _cadences = [30000, 60000, 180000, 300000, 600000];

  final TextEditingController _codeController = TextEditingController();
  late Future<List<Map<String, dynamic>>> _openGames;
  int _perMoveMs = 60000;

  String _cadenceLabel(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    if (seconds < 60) return '$seconds s';
    return '${seconds ~/ 60} min';
  }

  @override
  void initState() {
    super.initState();
    _openGames = ApiService.listOpenGames(gameType: widget.gameType);
  }

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _refreshOpenGames() async {
    final future = ApiService.listOpenGames(gameType: widget.gameType);
    if (mounted) setState(() => _openGames = future);
    await future;
  }

  Future<void> _openOnlineGame([String? gameId]) async {
    await Navigator.pushNamed(
      context,
      AppRoutes.onlineChess,
      arguments: OnlineChessArgs(
        gameId: gameId,
        perMoveMs: gameId == null ? _perMoveMs : null,
      ),
    );
    if (!mounted) return;
    // Au retour, la liste a peut-être changé (partie créée, rejointe, finie).
    await _refreshOpenGames();
  }

  Widget _openGamesSection() {
    if (!ApiService.isAuthenticated) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Connectez-vous pour voir les parties en attente.',
            style: TextStyle(color: AppColors.muted),
          ),
        ),
      );
    }

    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _openGames,
      builder: (context, snapshot) {
        final games = snapshot.data;
        if (snapshot.connectionState == ConnectionState.waiting &&
            games == null) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (games == null || games.isEmpty) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Aucune partie en attente pour le moment.\n'
                'Créez la vôtre : elle apparaîtra ici pour les autres joueurs.',
                style: TextStyle(color: AppColors.muted, fontSize: 13),
              ),
            ),
          );
        }

        return Card(
          child: Column(
            children: [
              for (var i = 0; i < games.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _openGameTile(games[i]),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _openGameTile(Map<String, dynamic> game) {
    final gameId = game['gameId'] as String? ?? '';
    final mine = game['createdBy'] == ApiService.userId;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: mine
            ? AppColors.gold.withValues(alpha: 0.14)
            : AppColors.surfaceHigh,
        child: Icon(
          mine ? Icons.person : Icons.group,
          size: 20,
          color: mine ? AppColors.gold : AppColors.muted,
        ),
      ),
      title: Text('Partie ${shortId(gameId)}'),
      subtitle: Text(
        '${mine ? 'Votre partie' : 'Adversaire recherché'} • '
        '${perMoveLabel(game['perMoveMs'])}',
        style: const TextStyle(fontSize: 12),
      ),
      trailing: FilledButton.tonal(
        onPressed: () => _openOnlineGame(gameId),
        child: Text(mine ? 'Ouvrir' : 'Rejoindre'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.gameTitle),
        actions: [
          IconButton(
            tooltip: 'Rafraîchir les parties ouvertes',
            onPressed: _refreshOpenGames,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshOpenGames,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Créer une partie',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Vous jouez les blancs. Choisissez la cadence : un code '
                      'est généré, votre adversaire le saisit pour rejoindre.',
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Cadence (temps par coup)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final cadence in _cadences)
                          ChoiceChip(
                            label: Text(_cadenceLabel(cadence)),
                            selected: _perMoveMs == cadence,
                            onSelected: (_) =>
                                setState(() => _perMoveMs = cadence),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => _openOnlineGame(),
                      icon: const Icon(Icons.add_circle_outline),
                      label: const Text('Créer la partie'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Parties ouvertes',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
                TextButton.icon(
                  onPressed: _refreshOpenGames,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Actualiser'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _openGamesSection(),
            if (widget.gameType == 'chess') ...[
              const SizedBox(height: 24),
              Card(
                key: const Key('chess-leaderboard-card'),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  onTap: () =>
                      Navigator.pushNamed(context, AppRoutes.leaderboard),
                  leading: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.leaderboard_rounded,
                      color: AppColors.gold,
                      size: 22,
                    ),
                  ),
                  title: const Text(
                    'Classement des échecs',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: const Text(
                    'Victoire = 3 points · Nulle = 1 point',
                    style: TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: AppColors.gold,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const ChessCompetitions(),
            ],
            const SizedBox(height: 24),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Rejoindre par code',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Saisissez le code transmis par l\'organisateur.',
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _codeController,
                      decoration: const InputDecoration(
                        labelText: 'Code de la partie',
                        hintText: 'game_…',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () {
                        final code = _codeController.text.trim();
                        if (code.isEmpty) return;
                        _openOnlineGame(code);
                      },
                      icon: const Icon(Icons.login),
                      label: const Text('Rejoindre'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'Les coups, l\'horloge et le résultat sont validés par le '
              'serveur : l\'application ne peut pas décider seule du vainqueur.',
              style: TextStyle(color: Colors.grey, fontSize: 12),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
