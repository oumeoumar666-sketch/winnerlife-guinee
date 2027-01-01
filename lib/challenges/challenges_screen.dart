import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Défis 1v1 P2P sur échecs : les deux joueurs engagent la même mise, le
/// serveur encaisse les mises, arbitre la partie et verse la cagnotte au
/// vainqueur (moins la commission). Une nulle rembourse les deux joueurs.
class ChallengesScreen extends StatefulWidget {
  const ChallengesScreen({super.key});

  @override
  State<ChallengesScreen> createState() => _ChallengesScreenState();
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

class _ChallengesScreenState extends State<ChallengesScreen> {
  static const List<int> _stakePresets = [
    100,
    500,
    1000,
    5000,
    10000,
    25000,
    50000,
  ];
  static const List<(int, String)> _moveOptions = [
    (30000, '30 s'),
    (60000, '1 min'),
    (180000, '3 min'),
    (300000, '5 min'),
    (600000, '10 min'),
  ];

  bool _loading = true;
  String? _error;
  int? _balance;
  bool _balanceLoading = true;

  int _minStake = 100;
  int _maxStake = 500000;
  int _commissionBps = 500;
  int _defaultPerMoveMs = 60000;

  List<Map<String, dynamic>> _open = const [];
  List<Map<String, dynamic>> _mine = const [];

  int _stake = 1000;
  int _perMoveMs = 60000;
  final TextEditingController _stakeController = TextEditingController(
    text: '1000',
  );
  final CasinoIdempotencyGuard _createGuard = CasinoIdempotencyGuard();
  final CasinoIdempotencyGuard _acceptGuard = CasinoIdempotencyGuard();
  bool _creating = false;
  String? _acceptingId;
  String? _cancelingId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _stakeController.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _applyBalance(dynamic value) {
    if (value is num) {
      _balance = value.toInt();
      _balanceLoading = false;
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!ApiService.isAuthenticated) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _balance = null;
        _balanceLoading = false;
      });
      return;
    }
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final response = await ApiService.fetchChallenges();
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() {
        _loading = false;
        _error =
            '${response['error'] ?? 'Les défis sont momentanément indisponibles.'}';
      });
      return;
    }
    final config = _asMap(response['config']);
    final open = _asMapList(response['open']);
    final mine = _asMapList(response['mine']);
    setState(() {
      _loading = false;
      _error = null;
      _open = open;
      _mine = mine;
      _applyBalance(response['balanceGNF']);
      if (config != null) {
        _minStake = _asInt(config['minStakeGNF'], _minStake);
        _maxStake = _asInt(config['maxStakeGNF'], _maxStake);
        _commissionBps = _asInt(config['commissionBps'], _commissionBps);
        _defaultPerMoveMs = _asInt(
          config['defaultPerMoveMs'],
          _defaultPerMoveMs,
        );
        if (_stake < _minStake || _stake > _maxStake) {
          _stake = _minStake;
          _stakeController.text = '$_minStake';
        }
        if (!_moveOptions.any((option) => option.$1 == _perMoveMs)) {
          _perMoveMs = _defaultPerMoveMs;
        }
      }
    });
  }

  Future<void> _openAuth() async {
    await Navigator.pushNamed(context, AppRoutes.auth);
    if (!mounted) return;
    await _load();
  }

  void _selectStake(int value) {
    if (_creating) return;
    HapticFeedback.selectionClick();
    setState(() => _stake = value);
    _stakeController.text = '$value';
  }

  void _onStakeTextChanged(String text) {
    final value = int.tryParse(text) ?? 0;
    setState(() => _stake = value);
  }

  int get _potGNF => _stake > 0 ? _stake * 2 : 0;

  int get _commissionGNF => (_potGNF * _commissionBps) ~/ 10000;

  int get _winnerPayoutGNF => _potGNF - _commissionGNF;

  Future<void> _createChallenge() async {
    if (_creating) return;
    if (!ApiService.isAuthenticated) {
      await _openAuth();
      return;
    }
    if (_stake < _minStake || _stake > _maxStake) {
      _toast(
        'Mise invalide : entre ${formatGnf(_minStake)} et '
        '${formatGnf(_maxStake)}.',
      );
      return;
    }
    final balance = _balance;
    if (balance != null && _stake > balance) {
      _toast(
        'Solde insuffisant : ${formatGnf(balance)} disponibles pour une mise '
        'de ${formatGnf(_stake)}.',
      );
      return;
    }
    final key = _createGuard.keyFor('challenge', '$_stake|$_perMoveMs');
    setState(() => _creating = true);
    final response = await ApiService.createChallenge(
      stakeGNF: _stake,
      perMoveMs: _perMoveMs,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _creating = false);
      showCasinoError(context, response);
      return;
    }
    _createGuard.reset();
    HapticFeedback.selectionClick();
    setState(() {
      _creating = false;
      _applyBalance(response['newBalanceGNF'] ?? response['balanceGNF']);
    });
    _toast('${response['message'] ?? 'Défi créé : en attente d’un adversaire'}');
    await _load(silent: true);
  }

  Future<void> _acceptChallenge(String challengeId) async {
    if (_acceptingId != null) return;
    final key = _acceptGuard.keyFor('accept', challengeId);
    setState(() => _acceptingId = challengeId);
    final response = await ApiService.acceptChallenge(
      challengeId,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _acceptingId = null);
      showCasinoError(context, response);
      return;
    }
    _acceptGuard.reset();
    HapticFeedback.selectionClick();
    final challenge = _asMap(response['challenge']);
    final gameId = response['gameId'] ?? challenge?['gameId'];
    setState(() {
      _acceptingId = null;
      _applyBalance(response['newBalanceGNF'] ?? response['balanceGNF']);
    });
    _toast('${response['message'] ?? 'Défi accepté : la partie commence'}');
    await _load(silent: true);
    if (!mounted) return;
    if (gameId is String && gameId.isNotEmpty) {
      await _playChallenge(gameId);
    }
  }

  Future<void> _cancelChallenge(String challengeId) async {
    if (_cancelingId != null) return;
    setState(() => _cancelingId = challengeId);
    final response = await ApiService.cancelChallenge(challengeId);
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _cancelingId = null);
      showCasinoError(context, response);
      return;
    }
    setState(() {
      _cancelingId = null;
      _applyBalance(response['newBalanceGNF'] ?? response['balanceGNF']);
    });
    _toast('${response['message'] ?? 'Défi annulé et mise remboursée'}');
    await _load(silent: true);
  }

  Future<void> _playChallenge(String gameId) async {
    await Navigator.pushNamed(
      context,
      AppRoutes.onlineChess,
      arguments: OnlineChessArgs(gameId: gameId),
    );
    if (mounted) await _load(silent: true);
  }

  Widget _buildLoggedOut() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: const Color(0xFF64B5F6).withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.emoji_events_rounded,
                color: Color(0xFF64B5F6),
                size: 36,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Défiez un adversaire aux échecs',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 19,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Connectez-vous pour créer un défi, miser votre mise et '
              'recevoir la cagnotte en cas de victoire.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.muted, fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              key: const Key('challenges-login'),
              onPressed: _openAuth,
              icon: const Icon(Icons.login_rounded),
              label: const Text('Se connecter'),
            ),
          ],
        ),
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
              _error ?? 'Défis indisponibles pour le moment.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('challenges-retry'),
              onPressed: _load,
              child: const Text('Réessayer'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreateCard() {
    final presets = _stakePresets
        .where((value) => value >= _minStake && value <= _maxStake)
        .toList(growable: false);
    final tasks = _moveOptions
        .where((option) => option.$1 >= 30000)
        .toList(growable: false);
    return Container(
      key: const Key('challenges-create-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1E2A45), Color(0xFF171120)],
        ),
        border: Border.all(color: const Color(0xFF64B5F6).withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: const Color(0xFF64B5F6).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.emoji_events_rounded,
                  color: Color(0xFF64B5F6),
                  size: 20,
                ),
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Créer un défi',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: AppColors.cream,
                      ),
                    ),
                    Text(
                      'Le vainqueur reçoit la cagnotte moins la commission',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Text(
                'Votre mise',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${formatGnf(_minStake)} – ${formatGnf(_maxStake)}',
                  textAlign: TextAlign.end,
                  style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final value in presets)
                ChoiceChip(
                  key: Key('challenge-stake-$value'),
                  label: Text(formatAmount(value)),
                  selected: _stake == value,
                  onSelected: _creating ? null : (_) => _selectStake(value),
                  labelStyle: const TextStyle(fontSize: 11.5),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('challenges-stake-custom'),
            controller: _stakeController,
            enabled: !_creating,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: _onStakeTextChanged,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              labelText: 'Montant personnalisé',
              suffixText: 'GNF',
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text(
                'Temps par coup',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              Text(
                perMoveLabel(_perMoveMs),
                style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final option in tasks)
                ChoiceChip(
                  key: Key('challenge-time-${option.$1}'),
                  label: Text(option.$2),
                  selected: _perMoveMs == option.$1,
                  onSelected: _creating
                      ? null
                      : (_) => setState(() => _perMoveMs = option.$1),
                  labelStyle: const TextStyle(fontSize: 11.5),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            key: const Key('challenges-payout-preview'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: AppColors.border),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Cagnotte ${formatGnf(_potGNF)}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.cream,
                  ),
                ),
                Text(
                  'Vainqueur +${formatGnf(_winnerPayoutGNF)}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: AppColors.green,
                  ),
                ),
                Text(
                  'Commission ${(_commissionBps / 100).toStringAsFixed(0)} %',
                  style: const TextStyle(fontSize: 10, color: AppColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(String? status) {
    final (Color color, String label) = switch (status) {
      'open' => (AppColors.gold, challengeStatusLabel(status)),
      'playing' => (AppColors.green, challengeStatusLabel(status)),
      'finished' => (AppColors.violet, challengeStatusLabel(status)),
      'cancelled' || 'expired' => (AppColors.red, challengeStatusLabel(status)),
      _ => (AppColors.muted, challengeStatusLabel(status)),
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

  Widget _challengeCard(Map<String, dynamic> challenge, {required bool mine}) {
    final id = '${challenge['id'] ?? ''}';
    final status = '${challenge['status'] ?? ''}';
    final stake = _asInt(challenge['stakeGNF'], 0);
    final pot = _asInt(challenge['potGNF'], stake * 2);
    final payout = _asInt(challenge['winnerPayoutGNF'], pot);
    final perMove = challenge['perMoveMs'];
    final creatorName = '${challenge['creatorName'] ?? 'Joueur'}';
    final gameId = challenge['gameId'] as String?;
    final result = challenge['result'] as String?;
    final winnerName = challenge['winnerName'] as String?;
    final payoutGNF = _asInt(challenge['payoutGNF'], 0);
    final expiresAt = challenge['expiresAt'] == null
        ? ''
        : formatDateTime('${challenge['expiresAt']}');
    final isBusy =
        _creating ||
        (_acceptingId != null && _acceptingId == id) ||
        (_cancelingId != null && _cancelingId == id);

    final String detailLine;
    if (result == 'draw') {
      detailLine = 'Match nul : les mises sont remboursées.';
    } else if (result == 'cancelled' || result == 'expired') {
      detailLine = 'Mise remboursée au créateur.';
    } else if (result == 'creator_win' || result == 'opponent_win') {
      detailLine =
          '${winnerName ?? 'Vainqueur'} remporte ${formatGnf(payoutGNF)}.';
    } else if (status == 'playing') {
      detailLine = 'Partie en cours · gain vainqueur ${formatGnf(payout)}.';
    } else {
      detailLine = 'Gain vainqueur : +${formatGnf(payout)}.';
    }

    return Container(
      key: Key('${mine ? 'challenge-mine' : 'challenge-open'}-$id'),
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.grid_on_rounded,
                  color: AppColors.gold,
                  size: 19,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      mine ? creatorName : 'Défi de $creatorName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Mise ${formatGnf(stake)} · cagnotte ${formatGnf(pot)} · '
                      '${perMoveLabel(perMove)}',
                      maxLines: 2,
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
              const SizedBox(width: 6),
              _statusChip(status),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            detailLine,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: result == 'creator_win' || result == 'opponent_win'
                  ? AppColors.green
                  : AppColors.muted,
            ),
          ),
          if (status == 'open' && !mine && expiresAt.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              'Expire le $expiresAt',
              style: const TextStyle(fontSize: 9.5, color: AppColors.muted),
            ),
          ],
          if (!mine && status == 'open') ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: Key('challenge-accept-$id'),
                onPressed: isBusy ? null : () => _acceptChallenge(id),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  visualDensity: VisualDensity.compact,
                ),
                icon: _acceptingId == id
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sports_kabaddi_rounded, size: 17),
                label: Text(
                  _acceptingId == id
                      ? 'Acceptation…'
                      : 'Accepter · ${formatGnf(stake)}',
                ),
              ),
            ),
          ],
          if (mine) ...[
            if (status == 'playing' && gameId != null && gameId.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: Key('challenge-play-$id'),
                  onPressed: isBusy ? null : () => _playChallenge(gameId),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Ouvrir la partie'),
                ),
              ),
            ],
            if (status == 'open') ...[
              if (expiresAt.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  'Expire le $expiresAt',
                  style: const TextStyle(fontSize: 9.5, color: AppColors.muted),
                ),
              ],
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: Key('challenge-cancel-$id'),
                  onPressed: isBusy ? null : () => _cancelChallenge(id),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: _cancelingId == id
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.close_rounded, size: 17),
                  label: Text(
                    _cancelingId == id
                        ? 'Annulation…'
                        : 'Annuler et rembourser ${formatGnf(stake)}',
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionTitle(String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 14.5,
              fontWeight: FontWeight.w900,
            ),
          ),
          Text(
            subtitle,
            style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String keyName, String message) {
    return Container(
      key: Key(keyName),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        message,
        style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
      ),
    );
  }

  Widget _buildList() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) return _buildError();
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      color: AppColors.gold,
      backgroundColor: AppColors.surface,
      child: ListView(
        key: const Key('challenges-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 14),
        children: [
          _buildCreateCard(),
          _sectionTitle(
            'Défis ouverts',
            'Rejoignez un défi avec la même mise : le premier à accepter affronte le créateur.',
          ),
          if (_open.isEmpty)
            _emptyCard(
              'challenges-open-empty',
              'Aucun défi ouvert pour le moment : créez le vôtre et attendez un adversaire.',
            )
          else
            for (final challenge in _open)
              _challengeCard(challenge, mine: false),
          _sectionTitle(
            'Mes défis',
            'Vos défis ouverts, en cours et terminés.',
          ),
          if (_mine.isEmpty)
            _emptyCard(
              'challenges-mine-empty',
              'Vous n’avez encore créé aucun défi.',
            )
          else
            for (final challenge in _mine)
              _challengeCard(challenge, mine: true),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authenticated = ApiService.isAuthenticated;
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Défis 1v1'),
        actions: [
          IconButton(
            key: const Key('challenges-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: !authenticated
          ? _buildLoggedOut()
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  child: CasinoBalanceBanner(
                    key: const Key('challenges-balance'),
                    balance: _balance,
                    loading: _balanceLoading,
                    compact: true,
                    onRefresh: () => _load(silent: true),
                  ),
                ),
                Expanded(child: _buildList()),
              ],
            ),
      bottomNavigationBar: authenticated
          ? CasinoDock(
              children: [
                FilledButton.icon(
                  key: const Key('challenges-create'),
                  onPressed: _creating ? null : _createChallenge,
                  icon: _creating
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt_rounded, size: 19),
                  label: Text(
                    _creating
                        ? 'Création du défi…'
                        : 'Créer le défi · ${formatGnf(_stake)}',
                  ),
                ),
              ],
            )
          : null,
    );
  }
}
