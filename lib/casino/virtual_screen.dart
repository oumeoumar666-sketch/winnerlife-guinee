import 'dart:async';

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

/// Ligue virtuelle WinnerLife : quatre matchs simulés à chaque journée,
/// toutes les trois minutes. Le serveur génère le calendrier, les cotes fixes
/// et le scénario des buts ; l'écran ne fait qu'afficher ce que le serveur
/// révèle (score et buts déjà survenus pendant la phase live) et transmettre
/// les paris avec une clé d'idempotence.
class VirtualScreen extends StatefulWidget {
  const VirtualScreen({super.key});

  @override
  State<VirtualScreen> createState() => _VirtualScreenState();
}

const Map<String, String> _selectionShort = {
  'home': '1',
  'draw': 'N',
  'away': '2',
};

const Map<String, String> _selectionLabels = {
  'home': 'Domicile (1)',
  'draw': 'Match nul (N)',
  'away': 'Extérieur (2)',
};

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

String _formatOdds(int oddsMilli) {
  if (oddsMilli <= 0) return '—';
  return (oddsMilli / 1000).toStringAsFixed(2).replaceAll('.', ',');
}

String _formatCountdown(Duration remaining) {
  final total = remaining.isNegative ? 0 : remaining.inSeconds;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}

class _VirtualScreenState extends State<VirtualScreen> {
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();
  Timer? _ticker;

  int? _balance;
  bool _balanceLoading = true;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  int _minBet = 100;
  int _maxBet = 500000;
  int _amount = 1000;

  Map<String, dynamic>? _round;
  List<Map<String, dynamic>> _standings = const [];
  List<Map<String, dynamic>> _bets = const [];
  String? _selectedMatchId;
  String _selection = 'home';
  bool _placing = false;
  Map<String, dynamic>? _result;
  int _serverOffsetMs = 0;
  int _pollTicks = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _pollTicks += 1;
      final phase = '${_round?['phase'] ?? ''}';
      if (_pollTicks % 4 == 0 && (phase == 'open' || phase == 'live')) {
        _refresh(silent: true);
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    await Future.wait([_loadBalance(), _refresh()]);
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _balance = balance ?? _balance;
      _balanceLoading = false;
    });
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    if (!silent && mounted && !_loading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final response = await ApiService.fetchVirtualState();
    if (!mounted) {
      _refreshing = false;
      return;
    }
    _refreshing = false;
    if (response['success'] != true) {
      if (!silent) {
        setState(() {
          _loading = false;
          _error =
              '${response['error'] ?? 'La Ligue WinnerLife est indisponible.'}';
        });
      }
      return;
    }

    final config = _asMap(response['config']);
    final round = _asMap(response['round']);
    final standings = _asMapList(response['standings']);
    final bets = _asMapList(response['bets']);
    final balance = response['balanceGNF'];
    final matches = _asMapList(round?['matches']);
    final previousRoundId = '${_round?['id'] ?? ''}';
    final newRoundId = '${round?['id'] ?? ''}';

    var offset = _serverOffsetMs;
    final serverNow = DateTime.tryParse('${round?['serverNow'] ?? ''}');
    if (serverNow != null) {
      offset = serverNow.difference(DateTime.now()).inMilliseconds;
    }

    String? selectedMatchId = _selectedMatchId;
    String selection = _selection;
    if (newRoundId != previousRoundId ||
        !matches.any((match) => '${match['id']}' == selectedMatchId)) {
      selectedMatchId = matches.isEmpty ? null : '${matches.first['id']}';
      if (newRoundId != previousRoundId) {
        selection = 'home';
      }
    }

    setState(() {
      _loading = false;
      _error = null;
      if (config != null) {
        _minBet = _asInt(config['minBetGNF'], _minBet);
        _maxBet = _asInt(config['maxBetGNF'], _maxBet);
      }
      if (balance is num) {
        _balance = balance.toInt();
        _balanceLoading = false;
      }
      _round = round;
      _standings = standings;
      _bets = bets;
      _selectedMatchId = selectedMatchId;
      _selection = selection;
      _serverOffsetMs = offset;
      if (newRoundId != previousRoundId) _result = null;
    });
  }

  DateTime _serverNow() =>
      DateTime.now().add(Duration(milliseconds: _serverOffsetMs));

  Map<String, dynamic>? _selectedMatch() {
    final matches = _asMapList(_round?['matches']);
    for (final match in matches) {
      if ('${match['id']}' == _selectedMatchId) return match;
    }
    return matches.isEmpty ? null : matches.first;
  }

  int _oddsFor(Map<String, dynamic> match, String selection) {
    return switch (selection) {
      'home' => _asInt(match['homeOddsMilli'], 0),
      'draw' => _asInt(match['drawOddsMilli'], 0),
      _ => _asInt(match['awayOddsMilli'], 0),
    };
  }

  bool get _bettingOpen => '${_round?['phase']}' == 'open';

  void _pick(String matchId, String selection) {
    if (_placing || !_bettingOpen) return;
    setState(() {
      _selectedMatchId = matchId;
      _selection = selection;
    });
  }

  Future<void> _openBetSettings() async {
    if (_placing || !_bettingOpen) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
                    key: const Key('virtual-settings-sheet'),
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Réglages de la mise',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            tooltip: 'Fermer',
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      CasinoBetPicker(
                        enabled: !_placing,
                        initialAmount: _amount,
                        maxAmount: _balance,
                        onAmountChanged: (amount) {
                          if (mounted) setState(() => _amount = amount);
                          setSheetState(() {});
                        },
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: FilledButton(
                          key: const Key('virtual-settings-done'),
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Terminé'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _placeBet() async {
    if (_placing) return;
    final round = _round;
    final match = _selectedMatch();
    final roundId = '${round?['id'] ?? ''}';
    final matchId = '${match?['id'] ?? ''}';
    if (round == null || match == null || !_bettingOpen) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Les paris sont fermés pour cette journée.'),
        ),
      );
      return;
    }
    if (_amount < _minBet || _amount > _maxBet) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Mise invalide : choisissez un montant entre '
            '${formatGnf(_minBet)} et ${formatGnf(_maxBet)}.',
          ),
        ),
      );
      return;
    }
    final balance = _balance;
    if (balance != null && _amount > balance) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Solde insuffisant : ${formatGnf(balance)} disponibles pour une '
            'mise de ${formatGnf(_amount)}.',
          ),
        ),
      );
      return;
    }

    final key = _guard.keyFor(
      'virtual',
      '$roundId|$matchId|$_selection|$_amount',
    );
    setState(() {
      _placing = true;
      _result = null;
    });

    final response = await ApiService.placeVirtualBet(
      roundId: roundId,
      matchId: matchId,
      selection: _selection,
      amountGNF: _amount,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _placing = false);
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    final newBalance = response['newBalanceGNF'];
    setState(() {
      _placing = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
    });
    await _refresh(silent: true);
  }

  Widget _buildRoundHeader() {
    final round = _round;
    if (round == null) return const SizedBox.shrink();
    final phase = '${round['phase'] ?? 'open'}';
    final startsAt = DateTime.tryParse('${round['startsAt'] ?? ''}');
    final endsAt = DateTime.tryParse('${round['endsAt'] ?? ''}');
    final now = _serverNow();
    final minute = _asInt(round['minute'], 0);

    String phaseLabel;
    String detail;
    Color accent;
    if (phase == 'live') {
      accent = AppColors.green;
      phaseLabel = 'En direct';
      final remaining = endsAt == null
          ? Duration.zero
          : endsAt.difference(now);
      detail = 'Minute $minute • fin dans ${_formatCountdown(remaining)}';
    } else if (phase == 'finished') {
      accent = AppColors.muted;
      phaseLabel = 'Terminée';
      detail = 'Les paris sont réglés, journée suivante en préparation';
    } else {
      accent = AppColors.gold;
      phaseLabel = 'Paris ouverts';
      final remaining = startsAt == null
          ? Duration.zero
          : startsAt.difference(now);
      detail = 'Coup d’envoi dans ${_formatCountdown(remaining)}';
    }

    return Container(
      key: const Key('virtual-round-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF143A44), Color(0xFF171120)],
        ),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(Icons.stadium_rounded, color: accent, size: 23),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Journée ${round['number'] ?? ''} • $phaseLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.muted,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMatchCard(Map<String, dynamic> match) {
    final matchId = '${match['id'] ?? ''}';
    final phase = '${match['phase'] ?? 'open'}';
    final home = '${match['homeTeam'] ?? 'Domicile'}';
    final away = '${match['awayTeam'] ?? 'Extérieur'}';
    final showScore = phase == 'live' || phase == 'finished';
    final homeScore = _asInt(match['homeScore'], 0);
    final awayScore = _asInt(match['awayScore'], 0);
    final events = _asMapList(match['events']);
    final canPick = phase == 'open' && _bettingOpen && !_placing;
    final selectedHere = _selectedMatchId == matchId;

    return Container(
      key: Key('virtual-match-$matchId'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selectedHere
              ? AppColors.gold.withValues(alpha: 0.55)
              : AppColors.border,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  home,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  showScore ? '$homeScore - $awayScore' : 'VS',
                  key: Key('virtual-score-$matchId'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: showScore ? AppColors.gold : AppColors.muted,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  away,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
            ],
          ),
          if (phase == 'live' && events.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              alignment: WrapAlignment.center,
              children: [
                for (final event in events)
                  Text(
                    '⚽ ${_asInt(event['minute'], 0)}’ '
                    '${event['side'] == 'home' ? home : away}',
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: AppColors.green,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 7),
          Row(
            children: [
              for (final code in const ['home', 'draw', 'away']) ...[
                Expanded(
                  child: _VirtualOddButton(
                    key: Key('virtual-pick-$matchId-$code'),
                    code: _selectionShort[code]!,
                    oddsMilli: _oddsFor(match, code),
                    selected: selectedHere && _selection == code,
                    enabled: canPick,
                    onTap: () => _pick(matchId, code),
                  ),
                ),
                if (code != 'away') const SizedBox(width: 6),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBetConfirmation(Map<String, dynamic> result) {
    final bet = _asMap(result['bet']);
    final selection = '${bet?['selection'] ?? _selection}';
    final label = _selectionLabels[selection] ?? selection;
    final home = '${bet?['homeTeam'] ?? ''}';
    final away = '${bet?['awayTeam'] ?? ''}';
    final oddsMilli = _asInt(bet?['oddsMilli'], 0);
    final stake = _asInt(bet?['stakeGNF'], _amount);
    final potential = (stake * oddsMilli) ~/ 1000;
    final jackpot = _asMap(result['jackpot']);
    final jackpotWon = jackpot?['won'] == true;
    final jackpotPrize = _asInt(jackpot?['prizeGNF'], 0);
    final jackpotContribution = _asInt(jackpot?['contributionGNF'], 0);

    return Container(
      key: const Key('virtual-result'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.green.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Pari enregistré • $label',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: AppColors.green,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '$home – $away • cote ${_formatOdds(oddsMilli)} • '
            'mise ${formatGnf(stake)} • gain potentiel ${formatGnf(potential)}',
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.muted,
              height: 1.35,
            ),
          ),
          if (jackpotWon)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '🎉 Jackpot remporté : +${formatGnf(jackpotPrize)} !',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.gold,
                ),
              ),
            )
          else if (jackpotContribution > 0)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                'Dont ${formatGnf(jackpotContribution)} versés au jackpot '
                'progressif.',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppColors.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStandings() {
    return Container(
      key: const Key('virtual-standings'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Classement',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          const Text(
            'Cumul des 30 dernières journées terminées',
            style: TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
          const SizedBox(height: 8),
          Row(
            children: const [
              SizedBox(width: 22, child: Text('#', style: _standingsHeadStyle)),
              Expanded(child: Text('Équipe', style: _standingsHeadStyle)),
              SizedBox(
                width: 26,
                child: Text(
                  'J',
                  textAlign: TextAlign.center,
                  style: _standingsHeadStyle,
                ),
              ),
              SizedBox(
                width: 32,
                child: Text(
                  'Diff',
                  textAlign: TextAlign.center,
                  style: _standingsHeadStyle,
                ),
              ),
              SizedBox(
                width: 30,
                child: Text(
                  'Pts',
                  textAlign: TextAlign.end,
                  style: _standingsHeadStyle,
                ),
              ),
            ],
          ),
          for (var index = 0; index < _standings.length; index += 1)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      '${index + 1}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${_standings[index]['team'] ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.cream,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 26,
                    child: Text(
                      '${_standings[index]['played'] ?? 0}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: Text(
                      '${_asInt(_standings[index]['goalDifference'], 0) > 0 ? '+' : ''}'
                      '${_asInt(_standings[index]['goalDifference'], 0)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 30,
                    child: Text(
                      '${_standings[index]['points'] ?? 0}',
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.gold,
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

  Widget _buildBets() {
    return Container(
      key: const Key('virtual-bets'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Mes derniers paris',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          if (_bets.isEmpty)
            const Text(
              'Aucun pari virtuel pour le moment.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            )
          else
            for (final bet in _bets) _buildBetRow(bet),
        ],
      ),
    );
  }

  Widget _buildBetRow(Map<String, dynamic> bet) {
    final status = '${bet['status'] ?? 'pending'}';
    final payout = _asInt(bet['payoutGNF'], 0);
    final selection = '${bet['selection'] ?? ''}';
    final (statusLabel, statusColor) = switch (status) {
      'won' => ('Gagné +${formatGnf(payout)}', AppColors.green),
      'lost' => ('Perdu', AppColors.red),
      'refunded' => ('Remboursé', AppColors.gold),
      _ => ('En attente', AppColors.gold),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${bet['homeTeam'] ?? ''} – ${bet['awayTeam'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.cream,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${_selectionLabels[selection] ?? selection} • cote '
                  '${_formatOdds(_asInt(bet['oddsMilli'], 0))} • '
                  '${formatGnf(_asInt(bet['stakeGNF'], 0))}',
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
            statusLabel,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: statusColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _round == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _round == null) {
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
                key: const Key('virtual-retry'),
                onPressed: _loading ? null : _load,
                child: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    final matches = _asMapList(_round?['matches']);
    final result = _result;
    return ListView(
      key: const Key('virtual-scroll'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      children: [
        _buildRoundHeader(),
        const SizedBox(height: 8),
        if (result != null) _buildBetConfirmation(result),
        for (final match in matches) _buildMatchCard(match),
        const SizedBox(height: 4),
        _buildStandings(),
        const SizedBox(height: 8),
        _buildBets(),
        const SizedBox(height: 8),
        const Text(
          'Matchs simulés par le serveur : les cotes sont fixes et le scénario '
          'des buts reste secret jusqu’à sa minute. Jouez avec modération. '
          'Interdit aux moins de 18 ans.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 10.5, height: 1.4, color: AppColors.muted),
        ),
      ],
    );
  }

  Widget _buildDock() {
    final canBet = _bettingOpen && _round != null && !_placing;
    final match = _selectedMatch();
    final phase = '${_round?['phase'] ?? 'open'}';
    final selectedOdds = match == null ? 0 : _oddsFor(match, _selection);
    final potential = selectedOdds > 0 ? (_amount * selectedOdds) ~/ 1000 : 0;
    final String summary;
    if (!_bettingOpen) {
      summary = phase == 'live'
          ? 'Paris fermés : matchs en direct.'
          : 'Journée terminée : attendez la prochaine.';
    } else if (match == null) {
      summary = 'Choisissez un match et son issue.';
    } else {
      final selectionLabel = _selectionLabels[_selection] ?? _selection;
      summary =
          '$selectionLabel • ${match['homeTeam']} – ${match['awayTeam']} • '
          'cote ${_formatOdds(selectedOdds)} • gain ${formatGnf(potential)}';
    }

    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canBet,
          maxAmount: _balance,
          keyPrefix: 'virtual',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('virtual-amount-button'),
              label: formatGnf(_amount),
              onTap: canBet ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('virtual-place-bet'),
                  onPressed: canBet ? _placeBet : null,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_placing)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.sports_soccer_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _placing
                              ? 'Envoi…'
                              : canBet
                              ? 'Parier · ${formatGnf(_amount)}'
                              : 'Paris fermés',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          summary,
          key: const Key('virtual-selected-bet'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 10.5,
            color: AppColors.muted,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ligue WinnerLife'),
        actions: [
          IconButton(
            key: const Key('virtual-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading || _refreshing
                ? null
                : () => _refresh(silent: false),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                  child: CasinoBalanceBanner(
                    balance: _balance,
                    loading: _balanceLoading,
                    onRefresh: _loadBalance,
                    compact: true,
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(child: _buildBody()),
                _buildDock(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const TextStyle _standingsHeadStyle = TextStyle(
  fontSize: 9.5,
  fontWeight: FontWeight.w800,
  color: AppColors.muted,
  letterSpacing: 0.4,
);

class _VirtualOddButton extends StatelessWidget {
  const _VirtualOddButton({
    super.key,
    required this.code,
    required this.oddsMilli,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String code;
  final int oddsMilli;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.gold.withValues(alpha: 0.20)
          : AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  code,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: enabled ? AppColors.muted : AppColors.muted.withValues(alpha: 0.5),
                  ),
                ),
                Text(
                  _formatOdds(oddsMilli),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: !enabled
                        ? AppColors.muted.withValues(alpha: 0.6)
                        : selected
                        ? AppColors.gold
                        : AppColors.cream,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
