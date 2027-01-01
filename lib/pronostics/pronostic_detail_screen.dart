import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Détail d'un concours de pronostics : matchs à pronostiquer en 1/X/2,
/// bulletin du joueur et classement (dévoilé par le serveur uniquement une
/// fois le concours réglé).
class PronosticDetailScreen extends StatefulWidget {
  const PronosticDetailScreen({super.key, required this.contestId});

  final String contestId;

  @override
  State<PronosticDetailScreen> createState() => _PronosticDetailScreenState();
}

Map<String, dynamic>? _asMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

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

String? _outcomeOf(Map<String, dynamic> match) {
  if ('${match['status'] ?? ''}' != 'settled') return null;
  final score = _asMap(match['score']);
  if (score == null) return null;
  final home = score['homeGoals'];
  final away = score['awayGoals'];
  if (home is! num || away is! num) return null;
  if (home > away) return 'home';
  if (home < away) return 'away';
  return 'draw';
}

class _PronosticDetailScreenState extends State<PronosticDetailScreen> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _contest;
  Map<String, dynamic>? _myEntry;
  List<Map<String, dynamic>> _leaderboard = const [];
  Map<String, String> _picks = <String, String>{};
  int _pointsPerExact = 3;
  bool _submitting = false;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final response = await ApiService.fetchPronosticContest(widget.contestId);
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() {
        _loading = false;
        _error = '${response['error'] ?? 'Concours indisponible pour le moment.'}';
      });
      return;
    }
    final contest = _asMap(response['contest']);
    final myEntry = _asMap(response['myEntry']);
    final leaderboard = _asMapList(response['leaderboard']);
    final config = _asMap(response['config']);
    setState(() {
      _loading = false;
      _error = null;
      _contest = contest;
      _myEntry = myEntry;
      _leaderboard = leaderboard;
      if (config != null) {
        _pointsPerExact = _asInt(config['pointsPerExact'], _pointsPerExact);
      }
      if (myEntry != null) {
        final raw = myEntry['predictions'];
        if (raw is Map) {
          _picks = {
            for (final entry in raw.entries) '${entry.key}': '${entry.value}',
          };
        }
      }
    });
  }

  Future<void> _openAuth() async {
    await Navigator.pushNamed(context, AppRoutes.auth);
    if (!mounted) return;
    await _load();
  }

  bool _closesPassed(Map<String, dynamic>? contest) {
    final raw = contest?['closesAt'];
    if (raw == null) return false;
    final date = DateTime.tryParse('$raw');
    if (date == null) return false;
    return !date.isAfter(DateTime.now());
  }

  bool get _openNow {
    final contest = _contest;
    if (contest == null) return false;
    return '${contest['status'] ?? ''}' == 'open' && !_closesPassed(contest);
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final contest = _contest;
    if (contest == null) return;
    if (!ApiService.isAuthenticated) {
      await _openAuth();
      return;
    }
    final matches = _asMapList(contest['matches']);
    final predictions = <String, String>{};
    for (final match in matches) {
      final id = '${match['id'] ?? ''}';
      final pick = _picks[id];
      if (id.isEmpty || pick == null || pick.isEmpty) {
        _toast(
          'Pronostiquez chacun des ${matches.length} matchs du concours.',
        );
        return;
      }
      predictions[id] = pick;
    }
    if (predictions.isEmpty) return;
    final fingerprint =
        '${widget.contestId}|${matches.map((match) => '${match['id']}=${predictions['${match['id']}']}').join(',')}';
    final key = _guard.keyFor('pronostic', fingerprint);
    setState(() => _submitting = true);
    final response = await ApiService.enterPronosticContest(
      contestId: widget.contestId,
      predictions: predictions,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _submitting = false);
      showCasinoError(context, response);
      return;
    }
    _guard.reset();
    HapticFeedback.selectionClick();
    final entry = _asMap(response['entry']);
    final updatedContest = _asMap(response['contest']);
    setState(() {
      _submitting = false;
      if (entry != null) _myEntry = entry;
      if (updatedContest != null) _contest = updatedContest;
    });
    _toast('${response['message'] ?? 'Bulletin enregistré'}');
    await _load(silent: true);
  }

  Widget _statusChip(String? status) {
    final (Color color, String label) = switch (status) {
      'open' => (AppColors.green, pronosticStatusLabel(status)),
      'closed' => (AppColors.gold, pronosticStatusLabel(status)),
      'settled' => (AppColors.violet, pronosticStatusLabel(status)),
      'cancelled' => (AppColors.red, pronosticStatusLabel(status)),
      _ => (AppColors.muted, pronosticStatusLabel(status)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Widget _buildSummaryCard(Map<String, dynamic> contest) {
    final title = '${contest['title'] ?? 'Concours'}';
    final description = '${contest['description'] ?? ''}'.trim();
    final fee = _asInt(contest['entryFeeGnf'], 0);
    final pool = _asInt(contest['prizePoolGnf'], 0);
    final matches = _asMapList(contest['matches']);
    final entries = _asInt(contest['entriesCount'], 0);
    final closesAt = contest['closesAt'] == null
        ? ''
        : formatDateTime('${contest['closesAt']}');
    return Container(
      key: const Key('pronostic-detail-summary'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFE6EE), Color(0xFFFFFFFF)],
        ),
        border: Border.all(color: const Color(0xFFD81B60).withValues(alpha: 0.38)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  key: const Key('pronostic-detail-title'),
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    height: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _statusChip('${contest['status'] ?? ''}'),
            ],
          ),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              description,
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 9),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _DetailFact(
                icon: Icons.confirmation_number_outlined,
                label: fee == 0 ? 'Participation gratuite' : 'Frais ${formatGnf(fee)}',
              ),
              _DetailFact(
                icon: Icons.emoji_events_outlined,
                label: 'Dotation ${formatGnf(pool)}',
                highlight: true,
              ),
              _DetailFact(
                icon: Icons.sports_soccer_rounded,
                label: '${matches.length} match${matches.length > 1 ? 's' : ''}',
              ),
              _DetailFact(
                icon: Icons.groups_outlined,
                label: '$entries bulletin${entries > 1 ? 's' : ''}',
              ),
              _DetailFact(
                icon: Icons.stars_rounded,
                label: '$_pointsPerExact pts par exact',
              ),
              if (closesAt.isNotEmpty)
                _DetailFact(
                  icon: Icons.schedule_rounded,
                  label: 'Clôture $closesAt',
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMyEntryCard() {
    final entry = _myEntry;
    if (entry == null) return const SizedBox.shrink();
    final points = _asInt(entry['points'], 0);
    final correct = _asInt(entry['correctCount'], 0);
    final payout = _asInt(entry['payoutGNF'], 0);
    final rank = entry['rank'];
    final status = '${_contest?['status'] ?? ''}';
    final String message;
    if (status == 'settled') {
      message = 'Concours réglé : retrouvez votre rang et le classement ci-dessous.';
    } else if (status == 'cancelled') {
      message = 'Concours annulé : les frais d’entrée sont remboursés.';
    } else if (status == 'closed') {
      message = 'Bulletin enregistré · en attente des résultats des matchs.';
    } else {
      message = 'Bulletin enregistré · en attente de la clôture du concours.';
    }
    return Container(
      key: const Key('pronostic-my-entry'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.green.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.check_circle_rounded,
                color: AppColors.green,
                size: 18,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Votre bulletin',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (rank != null)
                Text(
                  'Rang $rank',
                  style: const TextStyle(
                    color: AppColors.gold,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                '$points pt${points > 1 ? 's' : ''}',
                key: const Key('pronostic-my-points'),
                style: const TextStyle(
                  color: AppColors.gold,
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                ),
              ),
              Text(
                '$correct pronostic${correct > 1 ? 's' : ''} exact${correct > 1 ? 's' : ''}',
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 11,
                ),
              ),
              if (payout > 0)
                Text(
                  'Gain +${formatGnf(payout)}',
                  style: const TextStyle(
                    color: AppColors.green,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            message,
            style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildPickButton({
    required Key key,
    required String shortLabel,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected
                  ? AppColors.gold.withValues(alpha: 0.18)
                  : AppColors.surfaceHigh,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected ? AppColors.gold : AppColors.border,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  shortLabel,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: selected ? AppColors.gold : AppColors.cream,
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 8.5, color: AppColors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _factPill({
    required Key? key,
    required String label,
    required Color color,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Widget _buildMatchCard(
    int index,
    Map<String, dynamic> match, {
    required bool canPick,
    required bool hasEntry,
  }) {
    final id = '${match['id'] ?? ''}';
    final homeTeam = '${match['homeTeam'] ?? 'Domicile'}';
    final awayTeam = '${match['awayTeam'] ?? 'Extérieur'}';
    final competition = '${match['competition'] ?? ''}'.trim();
    final startsAt = match['startsAt'] == null
        ? ''
        : formatDateTime('${match['startsAt']}');
    final matchStatus = '${match['status'] ?? ''}';
    final score = _asMap(match['score']);
    final outcome = _outcomeOf(match);
    final pick = _picks[id];
    final subtitleParts = [
      if (competition.isNotEmpty) competition,
      if (startsAt.isNotEmpty) startsAt,
    ];
    final scoreText = score != null
        ? '${score['homeGoals']} - ${score['awayGoals']}'
        : matchStatus == 'cancelled'
        ? 'Annulé'
        : '';
    final isCancelled = matchStatus == 'cancelled';

    return Container(
      key: Key('pronostic-match-$id'),
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFFD81B60).withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFFD81B60),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$homeTeam - $awayTeam',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9.5,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (scoreText.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  scoreText,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: isCancelled ? AppColors.red : AppColors.gold,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          if (canPick)
            Row(
              children: [
                _buildPickButton(
                  key: Key('pronostic-pick-$id-home'),
                  shortLabel: '1',
                  label: 'Domicile',
                  selected: pick == 'home',
                  onTap: () => setState(() => _picks[id] = 'home'),
                ),
                const SizedBox(width: 6),
                _buildPickButton(
                  key: Key('pronostic-pick-$id-draw'),
                  shortLabel: 'X',
                  label: 'Nul',
                  selected: pick == 'draw',
                  onTap: () => setState(() => _picks[id] = 'draw'),
                ),
                const SizedBox(width: 6),
                _buildPickButton(
                  key: Key('pronostic-pick-$id-away'),
                  shortLabel: '2',
                  label: 'Extérieur',
                  selected: pick == 'away',
                  onTap: () => setState(() => _picks[id] = 'away'),
                ),
              ],
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 5,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (pick != null && pick.isNotEmpty)
                  _factPill(
                    key: Key('pronostic-pick-view-$id'),
                    label: 'Votre pronostic : ${pronosticSelectionLabel(pick)}',
                    color: AppColors.gold,
                  )
                else if (!isCancelled)
                  Text(
                    'Pronostics clôturés',
                    style: TextStyle(
                      fontSize: 10,
                      color: AppColors.muted.withValues(alpha: 0.9),
                    ),
                  ),
                if (outcome != null)
                  _factPill(
                    key: Key('pronostic-result-$id'),
                    label: 'Résultat : ${pronosticSelectionLabel(outcome)}',
                    color: AppColors.violet,
                  )
                else if (isCancelled)
                  _factPill(
                    key: Key('pronostic-result-$id'),
                    label: 'Match annulé : ignoré',
                    color: AppColors.muted,
                  ),
                if (hasEntry && outcome != null && pick != null && pick.isNotEmpty)
                  _factPill(
                    key: Key('pronostic-outcome-$id'),
                    label: pick == outcome
                        ? 'Exact +$_pointsPerExact pts'
                        : 'Manqué',
                    color: pick == outcome ? AppColors.green : AppColors.red,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildLeaderboard() {
    if (_leaderboard.isEmpty) {
      return Container(
        key: const Key('pronostic-leaderboard-empty'),
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        child: const Text(
          'Aucun bulletin enregistré pour ce concours.',
          style: TextStyle(fontSize: 11.5, color: AppColors.muted),
        ),
      );
    }
    final currentUserId = ApiService.userId;
    return Container(
      key: const Key('pronostic-leaderboard'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.leaderboard_rounded, color: AppColors.gold, size: 18),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Classement final',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          for (var i = 0; i < _leaderboard.length; i += 1)
            _leaderboardRow(i, _leaderboard[i], currentUserId),
        ],
      ),
    );
  }

  Widget _leaderboardRow(int index, Map<String, dynamic> entry, String? me) {
    final rank = entry['rank'] is num ? (entry['rank'] as num).toInt() : index + 1;
    final name = '${entry['displayName'] ?? 'Joueur'}';
    final points = _asInt(entry['points'], 0);
    final correct = _asInt(entry['correctCount'], 0);
    final payout = _asInt(entry['payoutGNF'], 0);
    final isMe = me != null && '${entry['userId'] ?? ''}' == me;
    return Container(
      key: Key('pronostic-leaderboard-row-$rank'),
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: isMe
            ? AppColors.gold.withValues(alpha: 0.12)
            : AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(11),
        border: isMe ? Border.all(color: AppColors.gold.withValues(alpha: 0.5)) : null,
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: (rank <= 3 ? AppColors.gold : AppColors.muted).withValues(
                alpha: 0.16,
              ),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$rank',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                color: rank <= 3 ? AppColors.gold : AppColors.muted,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMe ? '$name (vous)' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
                Text(
                  '$points pt${points > 1 ? 's' : ''} · $correct exact${correct > 1 ? 's' : ''}',
                  style: const TextStyle(fontSize: 9.5, color: AppColors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (payout > 0)
            Text(
              '+${formatGnf(payout)}',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: AppColors.green,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, color: AppColors.muted, size: 40),
            const SizedBox(height: 10),
            Text(
              _error ?? 'Concours indisponible pour le moment.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('pronostic-detail-retry'),
              onPressed: _load,
              child: const Text('Réessayer'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _contest == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _contest == null) return _buildError();
    final contest = _contest;
    if (contest == null) {
      return const Center(
        child: Text(
          'Concours introuvable.',
          style: TextStyle(color: AppColors.muted),
        ),
      );
    }
    final status = '${contest['status'] ?? ''}';
    final matches = _asMapList(contest['matches']);
    final hasEntry = _myEntry != null;
    final canPick = _openNow && !hasEntry;
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      color: AppColors.gold,
      backgroundColor: AppColors.surface,
      child: ListView(
        key: const Key('pronostic-detail-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
        children: [
          _buildSummaryCard(contest),
          _buildMyEntryCard(),
          const Padding(
            padding: EdgeInsets.only(top: 13, bottom: 7),
            child: Text(
              'Matchs du concours',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 14,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          if (matches.isEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: const Text(
                'Aucun match rattaché à ce concours.',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
            )
          else
            for (var i = 0; i < matches.length; i += 1)
              _buildMatchCard(
                i,
                matches[i],
                canPick: canPick,
                hasEntry: hasEntry,
              ),
          if (status == 'settled' || _leaderboard.isNotEmpty)
            _buildLeaderboard(),
          if (status == 'closed')
            Container(
              key: const Key('pronostic-closed-note'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: AppColors.gold.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.gold.withValues(alpha: 0.28)),
              ),
              child: const Text(
                'Les pronostics sont clôturés : le classement et les gains '
                'seront publiés dès que tous les matchs seront réglés.',
                style: TextStyle(
                  fontSize: 10.5,
                  color: AppColors.muted,
                  height: 1.35,
                ),
              ),
            ),
          if (status == 'cancelled')
            Container(
              key: const Key('pronostic-cancelled-note'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: AppColors.red.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.red.withValues(alpha: 0.3)),
              ),
              child: const Text(
                'Ce concours a été annulé. Les frais d’entrée des participants '
                'sont remboursés par le serveur.',
                style: TextStyle(
                  fontSize: 10.5,
                  color: AppColors.muted,
                  height: 1.35,
                ),
              ),
            ),
          const SizedBox(height: 6),
          Text(
            'Le serveur vérifie chaque pronostic et calcule les points : '
            '3 points par pronostic exact. Les matchs annulés sont ignorés.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 9.5,
              height: 1.4,
              color: AppColors.muted.withValues(alpha: 0.9),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildDock() {
    final contest = _contest;
    if (contest == null || _loading || _error != null) return null;
    if (!_openNow || _myEntry != null) return null;
    final matches = _asMapList(contest['matches']);
    final fee = _asInt(contest['entryFeeGnf'], 0);
    final selected = matches
        .where((match) => (_picks['${match['id'] ?? ''}'] ?? '').isNotEmpty)
        .length;
    final missing = matches.length - selected;
    final authenticated = ApiService.isAuthenticated;
    final canSubmit =
        authenticated &&
        !_submitting &&
        matches.isNotEmpty &&
        missing == 0;

    final String label;
    if (!authenticated) {
      label = 'Se connecter pour participer';
    } else if (_submitting) {
      label = 'Envoi du bulletin…';
    } else if (missing > 0) {
      label =
          'Choisissez encore $missing match${missing > 1 ? 's' : ''} ($selected/${matches.length})';
    } else {
      label = fee == 0
          ? 'Valider mon bulletin · Gratuit'
          : 'Valider mon bulletin · ${formatGnf(fee)}';
    }

    return CasinoDock(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  authenticated
                      ? 'Votre bulletin : $selected/${matches.length} pronostics renseignés'
                      : 'Connectez-vous pour valider votre bulletin',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
                ),
              ),
              if (authenticated)
                Text(
                  fee == 0 ? 'Gratuit' : formatGnf(fee),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: AppColors.gold,
                  ),
                ),
            ],
          ),
        ),
        FilledButton.icon(
          key: const Key('pronostic-submit'),
          onPressed: !authenticated
              ? _openAuth
              : (canSubmit ? _submit : null),
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  authenticated ? Icons.task_alt_rounded : Icons.login_rounded,
                  size: 19,
                ),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Concours de pronostics'),
        actions: [
          IconButton(
            key: const Key('pronostic-detail-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(width: double.infinity, child: _buildBody()),
        ),
      ),
      bottomNavigationBar: _buildDock(),
    );
  }
}

class _DetailFact extends StatelessWidget {
  const _DetailFact({
    required this.icon,
    required this.label,
    this.highlight = false,
  });

  final IconData icon;
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final color = highlight ? AppColors.gold : AppColors.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: (highlight ? AppColors.gold : Colors.white).withValues(
          alpha: highlight ? 0.10 : 0.05,
        ),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: highlight ? AppColors.cream : AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}
