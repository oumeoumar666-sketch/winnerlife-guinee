import 'package:flutter/material.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Concours de pronostics football : l'administrateur compose un concours de
/// 1 à 20 matchs, les joueurs pronostiquent le 1/X/2 avant la clôture et le
/// serveur répartit la dotation selon le classement (3 points par pronostic
/// exact, départage par bulletin le plus ancien).
class PronosticsScreen extends StatefulWidget {
  const PronosticsScreen({super.key});

  @override
  State<PronosticsScreen> createState() => _PronosticsScreenState();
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

class _PronosticsScreenState extends State<PronosticsScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _contests = const [];
  List<Map<String, dynamic>> _myEntries = const [];
  int? _balance;
  bool _balanceLoading = true;
  int _pointsPerExact = 3;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final authenticated = ApiService.isAuthenticated;
    final responses = await Future.wait<Map<String, dynamic>>([
      ApiService.fetchPronosticContests(),
      if (authenticated) ApiService.fetchMyPronosticEntries(),
    ]);
    if (!mounted) return;
    final response = responses.first;
    if (response['success'] != true) {
      setState(() {
        _loading = false;
        _error =
            '${response['error'] ?? 'Les concours de pronostics sont momentanément indisponibles.'}';
      });
      return;
    }
    final mine = authenticated ? responses[1] : null;
    final mineOk = mine?['success'] == true;
    final config = _asMap(response['config']);
    setState(() {
      _loading = false;
      _error = null;
      _contests = _asMapList(response['contests']);
      if (config != null) {
        _pointsPerExact = _asInt(config['pointsPerExact'], _pointsPerExact);
      }
      if (mineOk) {
        _myEntries = _asMapList(mine?['entries']);
        final balance = mine?['balanceGNF'];
        if (balance is num) _balance = balance.toInt();
        _balanceLoading = false;
      } else if (!authenticated) {
        _myEntries = const [];
        _balance = null;
        _balanceLoading = false;
      }
    });
  }

  Future<void> _openAuth() async {
    await Navigator.pushNamed(context, AppRoutes.auth);
    if (!mounted) return;
    await _load();
  }

  Future<void> _openContest(String contestId) async {
    await Navigator.pushNamed(
      context,
      AppRoutes.pronostic,
      arguments: contestId,
    );
    if (mounted) await _load(silent: true);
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
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 8.5,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Widget _buildHeroCard() {
    return Container(
      key: const Key('pronostics-hero'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3B1F33), Color(0xFF171120)],
        ),
        border: Border.all(color: const Color(0xFFF06292).withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFF06292).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.quiz_rounded,
                  color: Color(0xFFF06292),
                  size: 21,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Pronostiquez le 1/X/2',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.cream,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '$_pointsLabel par pronostic exact · bulletin le plus '
                      'ancien départage les ex æquo',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: AppColors.muted,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          const Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _PayoutChip(label: '1 joueur : 100 %'),
              _PayoutChip(label: '2 joueurs : 60/40'),
              _PayoutChip(label: '3 et + : 50/30/20'),
            ],
          ),
        ],
      ),
    );
  }

  String get _pointsLabel => '$_pointsPerExact pts';

  Widget _buildContestCard(Map<String, dynamic> contest) {
    final id = '${contest['id'] ?? ''}';
    final title = '${contest['title'] ?? 'Concours'}';
    final description = '${contest['description'] ?? ''}'.trim();
    final status = '${contest['status'] ?? ''}';
    final fee = _asInt(contest['entryFeeGnf'], 0);
    final pool = _asInt(contest['prizePoolGnf'], 0);
    final matches = _asMapList(contest['matches']);
    final entries = _asInt(contest['entriesCount'], 0);
    final closesAt = contest['closesAt'] == null
        ? ''
        : formatDateTime('${contest['closesAt']}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: Key('pronostic-card-$id'),
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openContest(id),
          child: Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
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
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.cream,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _statusChip(status),
                  ],
                ),
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.muted,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  children: [
                    _ContestFact(
                      icon: Icons.confirmation_number_outlined,
                      label: fee == 0 ? 'Gratuit' : formatGnf(fee),
                    ),
                    _ContestFact(
                      icon: Icons.emoji_events_outlined,
                      label: 'Dotation ${formatGnf(pool)}',
                      highlight: true,
                    ),
                    _ContestFact(
                      icon: Icons.sports_soccer_rounded,
                      label: '${matches.length} match${matches.length > 1 ? 's' : ''}',
                    ),
                    _ContestFact(
                      icon: Icons.groups_outlined,
                      label: '$entries bulletin${entries > 1 ? 's' : ''}',
                    ),
                    if (closesAt.isNotEmpty)
                      _ContestFact(
                        icon: Icons.schedule_rounded,
                        label: 'Clôture $closesAt',
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Voir le concours et pronostiquer',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFF06292),
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 19,
                      color: AppColors.muted,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMyEntries() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 14, bottom: 7),
          child: Text(
            'Mes bulletins',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 14.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        if (!ApiService.isAuthenticated)
          Container(
            key: const Key('pronostic-mine-login'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Connectez-vous pour suivre vos bulletins et vos gains.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                  ),
                ),
                TextButton(
                  onPressed: _openAuth,
                  child: const Text('Se connecter'),
                ),
              ],
            ),
          )
        else if (_myEntries.isEmpty)
          Container(
            key: const Key('pronostic-mine-empty'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: const Text(
              'Vous n’avez encore participé à aucun concours.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
          )
        else
          for (final entry in _myEntries) _buildEntryCard(entry),
      ],
    );
  }

  Widget _buildEntryCard(Map<String, dynamic> entry) {
    final entryId = '${entry['id'] ?? ''}';
    final contestId = '${entry['contestId'] ?? ''}';
    final title = '${entry['contestTitle'] ?? 'Concours'}';
    final status = entry['contestStatus'] as String?;
    final points = _asInt(entry['points'], 0);
    final correct = _asInt(entry['correctCount'], 0);
    final payout = _asInt(entry['payoutGNF'], 0);
    final rank = entry['rank'];
    final createdAt = entry['createdAt'] == null
        ? ''
        : formatDateTime('${entry['createdAt']}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          key: Key('pronostic-my-entry-$entryId'),
          borderRadius: BorderRadius.circular(15),
          onTap: contestId.isEmpty ? null : () => _openContest(contestId),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.cream,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _statusChip(status),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 3,
                  children: [
                    Text(
                      '$points pt${points > 1 ? 's' : ''} · $correct pronostic${correct > 1 ? 's' : ''} exact${correct > 1 ? 's' : ''}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.gold,
                      ),
                    ),
                    if (rank != null)
                      Text(
                        'Rang $rank',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.muted,
                        ),
                      ),
                    if (payout > 0)
                      Text(
                        'Gain +${formatGnf(payout)}',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: AppColors.green,
                        ),
                      ),
                    if (createdAt.isNotEmpty)
                      Text(
                        createdAt,
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.muted,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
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
                key: const Key('pronostics-retry'),
                onPressed: _load,
                child: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      color: AppColors.gold,
      backgroundColor: AppColors.surface,
      child: ListView(
        key: const Key('pronostics-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
        children: [
          if (ApiService.isAuthenticated) ...[
            CasinoBalanceBanner(
              key: const Key('pronostics-balance'),
              balance: _balance,
              loading: _balanceLoading,
              compact: true,
              onRefresh: () => _load(silent: true),
            ),
            const SizedBox(height: 8),
          ],
          _buildHeroCard(),
          const Padding(
            padding: EdgeInsets.only(top: 14, bottom: 7),
            child: Text(
              'Concours',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 14.5,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          if (_contests.isEmpty)
            Container(
              key: const Key('pronostics-empty'),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border),
              ),
              child: const Text(
                'Aucun concours de pronostics programmé pour le moment.',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
            )
          else
            for (final contest in _contests) _buildContestCard(contest),
          _buildMyEntries(),
          const SizedBox(height: 8),
          Text(
            'Les concours de pronostics sont des jeux de compétence : les '
            'résultats dépendent de vos connaissances du football. Le serveur '
            'reste seul juge des points et des paiements. Interdit aux moins '
            'de 18 ans.',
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Concours de pronostics'),
        actions: [
          IconButton(
            key: const Key('pronostics-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading ? null : () => _load(),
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

class _PayoutChip extends StatelessWidget {
  const _PayoutChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: AppColors.cream,
        ),
      ),
    );
  }
}

class _ContestFact extends StatelessWidget {
  const _ContestFact({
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
