import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../socket_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'aviator_flight_painter.dart';
import 'aviator_logic.dart';
import 'casino_common.dart';

/// Aviator : l'avion décolle, le multiplicateur monte et il faut encaisser
/// avant le crash. Le serveur décide du crash et crédite le gain ; cet écran
/// affiche l'état reçu en temps réel (Socket.IO) avec un secours HTTP, et ne
/// fait qu'interpoler le multiplicateur entre deux états serveur.
class AviatorScreen extends StatefulWidget {
  const AviatorScreen({super.key});

  @override
  State<AviatorScreen> createState() => _AviatorScreenState();
}

class _AviatorScreenState extends State<AviatorScreen>
    with SingleTickerProviderStateMixin {
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();
  final SocketService _socket = SocketService();
  static const List<String> _socketEvents = [
    'aviator_state',
    'aviator_error',
    'connect',
    'disconnect',
  ];

  Timer? _ticker;
  Timer? _pollTimer;
  bool _polling = false;
  int _pollTicks = 0;
  bool _socketConnected = false;
  bool _realtimeSubscribed = false;
  DateTime? _lastRealtimeAt;

  late final AnimationController _crashController;
  late final TextEditingController _autoController;

  Map<String, dynamic>? _state;
  Map<String, dynamic>? _result;
  int? _balance;
  int _amount = 1000;
  bool _autoEnabled = false;
  int? _autoTargetCents = 200; // 2,00× par défaut
  bool _autoBetEnabled = false;
  String _autoBetRoundId = '';
  bool _placing = false;
  bool _cashingOut = false;
  bool _loading = true;
  String? _error;
  String _lastRoundId = '';
  int _serverOffsetMs = 0;
  AviatorSessionStats _sessionStats = const AviatorSessionStats();
  final Set<String> _sessionSeenBets = <String>{};
  final Set<String> _sessionCountedBets = <String>{};
  bool _showAllHistory = false;

  @override
  void initState() {
    super.initState();
    _crashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _autoController = TextEditingController(
      text: formatAviatorAutoInput(_autoTargetCents ?? 200),
    );
    _connectRealtime();
    _refresh();
    _ticker = Timer.periodic(const Duration(milliseconds: 80), (_) {
      if (mounted) setState(() {});
    });
    // Secours HTTP : 600 ms sans temps réel, ~3 s quand le direct est actif.
    _pollTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      _pollTicks += 1;
      if (_realtimeActive && _pollTicks % 5 != 0) return;
      _refresh(silent: true);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _pollTimer?.cancel();
    if (_socketConnected || _realtimeSubscribed) {
      _socket.unsubscribeAviator();
    }
    _socket.clearHandlers(_socketEvents);
    _crashController.dispose();
    _autoController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // Temps réel (Socket.IO) et secours HTTP
  // ---------------------------------------------------------------------

  bool get _realtimeActive {
    if (!_socketConnected || !_realtimeSubscribed) return false;
    final last = _lastRealtimeAt;
    if (last == null) return false;
    return DateTime.now().difference(last) < const Duration(seconds: 12);
  }

  void _connectRealtime() {
    if (!ApiService.isAuthenticated) return;
    try {
      _socket.connect(token: ApiService.authToken);
    } catch (_) {
      return;
    }
    _socket.onConnect(() {
      if (!mounted) return;
      _socketConnected = true;
      _subscribeRealtime();
    });
    _socket.onDisconnect(() {
      if (!mounted) return;
      setState(() {
        _socketConnected = false;
        _realtimeSubscribed = false;
      });
    });
    _socket.onAviatorState((state) {
      if (!mounted) return;
      _applyState(state, fromRealtime: true);
    });
    _socket.onAviatorError((_) {
      if (!mounted) return;
      setState(() => _realtimeSubscribed = false);
    });
    if (_socket.isConnected) {
      _socketConnected = true;
      _subscribeRealtime();
    }
  }

  void _subscribeRealtime() {
    _socket.subscribeAviator(
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] == true) {
          setState(() {
            _realtimeSubscribed = true;
            _lastRealtimeAt ??= DateTime.now();
          });
        }
      },
    );
  }

  void _applyState(Map<String, dynamic> response, {bool fromRealtime = false}) {
    if (!mounted) return;
    final localNow = DateTime.now().millisecondsSinceEpoch;
    if (response['serverTime'] is num) {
      _serverOffsetMs = aviatorServerOffsetMs(response, localNow);
    }
    final roundId = response['roundId'] is String
        ? response['roundId'] as String
        : '';
    final previous = _state;
    final changedRound = _lastRoundId.isNotEmpty && roundId != _lastRoundId;
    final transition = aviatorTransition(previous, response);
    final outcome = _outcomeFor(response);
    final hadResult = _result != null;
    final newOutcome = outcome != null && _result == null;
    if (changedRound) _guard.reset();
    _lastRoundId = roundId;

    // Bilan local : chaque pari personnel vu est compté une fois (mise), puis
    // son issue définitive (gain encaissé ou mise perdue) une seule fois.
    final personalBet = aviatorMyBetOf(response);
    final personalBetId = personalBet?['id'];
    if (personalBetId is String &&
        personalBetId.isNotEmpty &&
        _sessionSeenBets.add(personalBetId)) {
      final stake = personalBet?['stakeGNF'];
      _sessionStats = _sessionStats.recordBet(stake is num ? stake.toInt() : 0);
    }
    if (newOutcome &&
        personalBetId is String &&
        _sessionCountedBets.add(personalBetId)) {
      if (outcome['won'] == true) {
        final payout = outcome['payoutGNF'];
        final multiplier = outcome['multiplier'];
        _sessionStats = _sessionStats.recordWin(
          payoutGNF: payout is num ? payout.toInt() : 0,
          multiplier: multiplier is num ? multiplier.toDouble() : null,
        );
      } else {
        _sessionStats = _sessionStats.recordLoss();
      }
    }

    setState(() {
      _state = response;
      _loading = false;
      _error = null;
      final balance = response['balanceGNF'];
      if (balance is num) _balance = balance.toInt();
      if (changedRound) _result = null;
      if (outcome != null && _result == null) _result = outcome;
      if (fromRealtime) {
        _realtimeSubscribed = true;
        _lastRealtimeAt = DateTime.now();
      }
    });
    _handleFeedback(transition, hadResult);
    _scheduleAutoBet();
  }

  void _handleFeedback(AviatorTransition transition, bool hadResult) {
    if (transition.crashed) {
      _crashController.forward(from: 0);
      HapticFeedback.heavyImpact();
    } else if (transition.betWon && !hadResult) {
      HapticFeedback.mediumImpact();
    } else if (transition.flightStarted) {
      HapticFeedback.selectionClick();
    }
  }

  Map<String, dynamic>? _outcomeFor(Map<String, dynamic> state) {
    final bet = aviatorMyBetOf(state);
    if (bet == null) return null;
    final status = bet['status'];
    final stake = bet['stakeGNF'] is num ? (bet['stakeGNF'] as num).toInt() : 0;
    final payout = bet['payoutGNF'] is num
        ? (bet['payoutGNF'] as num).toInt()
        : 0;
    if (status == 'won') {
      final multiplier = bet['cashoutMultiplier'];
      return {
        'won': true,
        'title': 'Gain encaissé',
        'message': multiplier is num
            ? 'Encaissé à ${aviatorFormatMultiplier(multiplier.toDouble())}.'
            : 'Votre gain a été crédité.',
        'payoutGNF': payout,
        'netGNF': payout - stake,
        'multiplier': multiplier is num ? multiplier.toDouble() : null,
      };
    }
    if (status == 'lost' && aviatorPhaseOf(state) == 'crashed') {
      return {
        'won': false,
        'title': 'L’avion s’est écrasé',
        'message': 'La mise a été perdue. Repartez à la manche suivante.',
        'payoutGNF': 0,
        'netGNF': -stake,
      };
    }
    return null;
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_polling) return;
    _polling = true;
    final response = await ApiService.fetchAviatorState();
    _polling = false;
    if (!mounted) return;

    if (response['success'] != true) {
      if (!silent || _state == null) {
        setState(() {
          _loading = false;
          _error = '${response['error'] ?? 'Serveur indisponible.'}';
        });
      }
      return;
    }
    _applyState(response);
  }

  // ---------------------------------------------------------------------
  // Lecture de l'état serveur
  // ---------------------------------------------------------------------

  String get _phase => aviatorPhaseOf(_state);

  String get _roundId {
    final value = _state?['roundId'];
    return value is String ? value : '';
  }

  int get _serverNowMs =>
      DateTime.now().millisecondsSinceEpoch + _serverOffsetMs;

  double get _liveMultiplier =>
      aviatorLiveMultiplier(_state, serverNowMs: _serverNowMs);

  int get _countdownMs => aviatorCountdownMs(_state, serverNowMs: _serverNowMs);

  Map<String, dynamic>? get _myBet => aviatorMyBetOf(_state);

  int? get _betStake {
    final stake = _myBet?['stakeGNF'];
    return stake is num ? stake.toInt() : null;
  }

  bool get _betPending => aviatorBetPending(_state);

  bool get _canBet =>
      !_placing &&
      !_cashingOut &&
      _state != null &&
      aviatorBettingOpen(_state, serverNowMs: _serverNowMs) &&
      (!_autoEnabled || _autoTargetCents != null);

  int get _potentialPayout => aviatorPotentialPayout(
    stakeGNF: _betStake ?? _amount,
    multiplier: _liveMultiplier,
  );

  String get _multiplierLabel => aviatorFormatMultiplier(_liveMultiplier);

  int get _playersCount {
    final raw = _state?['playersCount'];
    if (raw is num) return raw.toInt();
    return aviatorBetsOf(_state).length;
  }

  int get _totalStakedGNF {
    final raw = _state?['totalStakedGNF'];
    if (raw is num) return raw.toInt();
    return aviatorBetsOf(_state).fold<int>(
      0,
      (sum, bet) =>
          sum + (bet['stakeGNF'] is num ? (bet['stakeGNF'] as num).toInt() : 0),
    );
  }

  double get _progress {
    if (_phase == 'crashed') return 1;
    if (_phase != 'flying') return 0;
    final multiplier = _liveMultiplier;
    return ((multiplier - 1) / (multiplier + 2.5)).clamp(0.0, 0.94);
  }

  // ---------------------------------------------------------------------
  // Mise automatique et actions
  // ---------------------------------------------------------------------

  void _scheduleAutoBet() {
    if (!_autoBetEnabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tryAutoBet();
    });
  }

  void _tryAutoBet() {
    if (!mounted || !_autoBetEnabled || _placing || _cashingOut) return;
    if (!_canBet) return;
    if (_autoBetRoundId == _roundId) return;
    _placeBet();
  }

  void _onAutoBetChanged(bool value) {
    setState(() => _autoBetEnabled = value);
    HapticFeedback.selectionClick();
    if (value) _scheduleAutoBet();
  }

  void _selectAutoPreset(double target) {
    final cents = (target * 100).round();
    setState(() => _autoTargetCents = cents);
    _autoController.text = formatAviatorAutoInput(cents);
    HapticFeedback.selectionClick();
  }

  void _onAutoTargetChanged(String text) {
    setState(() => _autoTargetCents = parseAviatorAutoCashoutCents(text));
  }

  Future<void> _placeBet() async {
    if (!_canBet) return;
    if (!isValidCasinoBet(_amount)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Mise invalide : choisissez un montant entre 100 et 500 000 GNF.',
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
    if (_autoEnabled && _autoTargetCents == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Cible d’encaissement invalide : entre 1,01× et 10 000×.',
          ),
        ),
      );
      return;
    }

    final roundId = _roundId;
    final autoCents = _autoEnabled ? _autoTargetCents : null;
    _autoBetRoundId = roundId;
    setState(() {
      _placing = true;
      _result = null;
    });
    final key = _guard.keyFor(
      'aviator',
      '$roundId|$_amount|${autoCents ?? 'none'}',
    );
    final response = await ApiService.placeAviatorBet(
      amountGNF: _amount,
      autoCashout: autoCents == null ? null : autoCents / 100,
      idempotencyKey: key,
    );
    if (!mounted) return;

    if (response['success'] == true) {
      _guard.reset();
      HapticFeedback.selectionClick();
      final balance = response['newBalanceGNF'];
      final bet = response['bet'];
      setState(() {
        if (balance is num) _balance = balance.toInt();
        // Affichage immédiat du pari personnel ; le prochain état serveur
        // (temps réel ou rafraîchissement) fait foi.
        if (_state != null && bet is Map && _roundId == roundId) {
          _state = {..._state!, 'myBet': Map<String, dynamic>.from(bet)};
        }
        _result = null;
      });
      await _refresh(silent: true);
    } else {
      showCasinoError(context, response);
      if (_autoBetEnabled && response['code'] == 'insufficient_funds') {
        setState(() => _autoBetEnabled = false);
      }
      await _refresh(silent: true);
    }
    if (!mounted) return;
    setState(() => _placing = false);
    _scheduleAutoBet();
  }

  Future<void> _cashOut() async {
    if (_cashingOut || !_betPending || _phase != 'flying') return;
    setState(() => _cashingOut = true);
    final response = await ApiService.cashoutAviator();
    if (!mounted) return;

    if (response['success'] == true) {
      final balance = response['newBalanceGNF'];
      final payout = response['payoutGNF'];
      final multiplier = response['multiplier'];
      final gain = payout is num ? payout.toInt() : 0;
      final bet = _myBet;
      final stake = response['stakeGNF'] is num
          ? (response['stakeGNF'] as num).toInt()
          : _betStake ?? _amount;
      final alreadySettled = _result != null;
      final settledBetId = bet?['id'];
      if (!alreadySettled && settledBetId is String) {
        if (_sessionCountedBets.add(settledBetId)) {
          _sessionStats = _sessionStats.recordWin(
            payoutGNF: gain,
            multiplier: multiplier is num ? multiplier.toDouble() : null,
          );
        }
      }
      if (!alreadySettled) HapticFeedback.mediumImpact();
      setState(() {
        if (balance is num) _balance = balance.toInt();
        _result ??= {
          'won': true,
          'title': 'Gain encaissé',
          'message': multiplier is num
              ? 'Encaissé à ${aviatorFormatMultiplier(multiplier.toDouble())}.'
              : 'Votre gain a été crédité.',
          'payoutGNF': gain,
          'netGNF': gain - stake,
        };
        if (bet != null && _state != null) {
          _state = {
            ..._state!,
            'myBet': {
              ...bet,
              'status': 'won',
              'cashoutMultiplier': ?multiplier,
              'payoutGNF': gain,
            },
          };
        }
      });
      await _refresh(silent: true);
    } else {
      showCasinoError(context, response);
      await _refresh(silent: true);
    }
    if (mounted) setState(() => _cashingOut = false);
  }

  Future<void> _copyValue(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label copiée.'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Rendu
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final history = aviatorHistoryOf(_state);
    final bets = aviatorBetsOf(_state);
    final seedHash = _state?['seedHash'] is String
        ? _state!['seedHash'] as String
        : null;
    final seed = _state?['seed'] is String ? _state!['seed'] as String : null;
    final waitingMs = _state?['waitingMs'] is num
        ? (_state!['waitingMs'] as num).toInt()
        : 8000;

    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Aviator'),
        actions: [
          Center(child: _ConnectionBadge(realtime: _realtimeActive)),
          IconButton(
            onPressed: () => _refresh(),
            tooltip: 'Rafraîchir',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _refresh(),
              color: AppColors.gold,
              backgroundColor: AppColors.surface,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 18),
                children: [
                  CasinoBalanceBanner(
                    balance: _balance,
                    loading: _loading && _balance == null,
                    onRefresh: () => _refresh(),
                    compact: true,
                  ),
                  const SizedBox(height: 10),
                  _buildFlightCard(waitingMs),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    _ErrorBanner(message: _error!),
                  ],
                  if (_result != null) ...[
                    const SizedBox(height: 10),
                    CasinoResultCard(
                      won: _result!['won'] == true,
                      title: '${_result!['title']}',
                      message: '${_result!['message']}',
                      payoutGNF: (_result!['payoutGNF'] as num?)?.toInt() ?? 0,
                      netGNF: (_result!['netGNF'] as num?)?.toInt() ?? 0,
                      newBalanceGNF: _balance,
                      accent: AppColors.gold,
                    ),
                  ],
                  if (!_sessionStats.isEmpty) ...[
                    const SizedBox(height: 14),
                    _sessionStatsCard(),
                  ],
                  const SizedBox(height: 14),
                  _betsSection(bets),
                  const SizedBox(height: 14),
                  _historySection(history),
                  const SizedBox(height: 14),
                  _fairnessCard(seedHash: seedHash, seed: seed),
                  const SizedBox(height: 12),
                  const Text(
                    'La mise est débitée à la prise du pari. Un encaissement '
                    'automatique à une cible atteinte avant le crash est crédité à '
                    'cette cible ; sinon, encaissez avant le crash. Après le crash, '
                    'la mise est perdue. Le point de crash est calculé côté serveur.',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 11,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ),
          _actionDock(),
        ],
      ),
    );
  }

  Widget _buildFlightCard(int waitingMs) {
    return AnimatedBuilder(
      animation: _crashController,
      builder: (context, _) {
        final t = _crashController.value;
        final shaking = t > 0 && t < 1;
        final shake = shaking ? math.sin(t * math.pi * 8) * (1 - t) * 7 : 0.0;
        return Transform.translate(
          offset: Offset(shake, 0),
          child: _FlightCard(
            key: const Key('aviator-flight-card'),
            phase: _phase,
            multiplierLabel: _multiplierLabel,
            progress: _progress,
            countdownMs: _countdownMs,
            waitingMs: waitingMs,
            crashed: _phase == 'crashed',
            roundId: _roundId,
            hasBet: _myBet != null,
            potentialPayout: _betPending ? _potentialPayout : null,
            stake: _betStake,
            crashFlash: t > 0 && t < 1 ? 1 - t : 0,
            animationMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      },
    );
  }

  ({String label, VoidCallback? action, Color background, Color foreground})
  _primaryAction() {
    final waiting = _phase == 'waiting';
    final flying = _phase == 'flying';
    final myBet = _myBet;
    final pending = _betPending;

    var label = '';
    VoidCallback? action;
    var background = AppColors.gold;
    var foreground = const Color(0xFF21180A);

    if (_loading) {
      label = 'Connexion au serveur…';
    } else if (_placing) {
      label = _autoBetEnabled ? 'Mise automatique…' : 'Envoi du pari…';
    } else if (_autoEnabled &&
        _autoTargetCents == null &&
        waiting &&
        myBet == null) {
      label = 'Cible automatique invalide';
    } else if (waiting && _autoBetEnabled && myBet == null) {
      label = 'Mise automatique prête';
    } else if (waiting && _canBet) {
      label = 'Décoller · ${formatGnf(_amount)}';
      action = _placeBet;
    } else if (waiting && myBet != null) {
      label = 'Mise engagée · ${formatGnf(_betStake ?? _amount)}';
    } else if (waiting) {
      label = 'Paris fermés — décollage imminent';
    } else if (flying && pending) {
      label = _cashingOut
          ? 'Encaissement…'
          : 'Encaisser · ${formatGnf(_potentialPayout)}';
      action = _cashingOut ? null : _cashOut;
      background = AppColors.green;
      foreground = const Color(0xFF06130D);
    } else if (flying && myBet != null) {
      label = 'Gain encaissé — attendez le crash';
    } else if (flying) {
      label = 'Manche en cours — paris fermés';
    } else {
      label = 'Manche terminée — préparation du prochain vol';
    }
    return (
      label: label,
      action: action,
      background: background,
      foreground: foreground,
    );
  }

  Widget _actionDock() {
    final primary = _primaryAction();
    final canConfigure = !_placing && !_loading;
    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canConfigure,
          maxAmount: _balance,
          keyPrefix: 'aviator',
          onSelected: (value) {
            setState(() => _amount = value);
            HapticFeedback.selectionClick();
          },
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('aviator-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('aviator-takeoff'),
                  onPressed: primary.action,
                  style: FilledButton.styleFrom(
                    backgroundColor: primary.background,
                    foregroundColor: primary.foreground,
                    disabledBackgroundColor: AppColors.surfaceHigh,
                    disabledForegroundColor: AppColors.muted,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.2,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(primary.label),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openBetSettings() async {
    if (_placing || _loading) return;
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
            final canConfigure = !_placing && !_loading;
            void refresh(VoidCallback update) {
              if (mounted) setState(update);
              setSheetState(() {});
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.88,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    child: Column(
                      key: const Key('aviator-settings-sheet'),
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
                                'Réglages du vol',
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
                          enabled: canConfigure,
                          initialAmount: _amount,
                          maxAmount: _balance,
                          onAmountChanged: (value) =>
                              refresh(() => _amount = value),
                        ),
                        if (_balance != null && _amount > _balance!) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Solde insuffisant : ${formatGnf(_balance)} disponibles.',
                            style: const TextStyle(
                              color: AppColors.red,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                        const SizedBox(height: 6),
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: _autoEnabled,
                          onChanged: canConfigure
                              ? (value) {
                                  refresh(() => _autoEnabled = value);
                                  HapticFeedback.selectionClick();
                                }
                              : null,
                          activeTrackColor: AppColors.gold,
                          title: const Text(
                            'Encaissement automatique',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            _autoEnabled
                                ? _autoTargetCents != null
                                      ? 'Le serveur encaisse à ${aviatorFormatMultiplier(_autoTargetCents! / 100)}'
                                      : 'Choisissez une cible entre 1,01× et 10 000×'
                                : 'Vous encaisserez vous-même pendant le vol',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                        if (_autoEnabled) ...[
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final target in const [
                                1.5,
                                2.0,
                                3.0,
                                5.0,
                                10.0,
                              ])
                                ChoiceChip(
                                  label: Text(aviatorFormatMultiplier(target)),
                                  selected:
                                      _autoTargetCents ==
                                      (target * 100).round(),
                                  onSelected: canConfigure
                                      ? (_) {
                                          _selectAutoPreset(target);
                                          setSheetState(() {});
                                        }
                                      : null,
                                  labelStyle: const TextStyle(fontSize: 12),
                                  visualDensity: VisualDensity.compact,
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _autoController,
                            enabled: canConfigure,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(
                                RegExp(r'[0-9., ]'),
                              ),
                            ],
                            onChanged: (text) {
                              _onAutoTargetChanged(text);
                              setSheetState(() {});
                            },
                            decoration: InputDecoration(
                              labelText:
                                  'Cible personnalisée (1,01× à 10 000×)',
                              suffixText: '×',
                              errorText: _autoTargetCents == null
                                  ? 'Entrez un multiplicateur entre 1,01 et 10 000.'
                                  : null,
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          if (_autoTargetCents != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.surfaceHigh,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Gain potentiel à '
                                      '${aviatorFormatMultiplier(aviatorAutoTarget(_autoTargetCents!))}',
                                      style: const TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    formatGnf(
                                      aviatorPotentialPayout(
                                        stakeGNF: _amount,
                                        multiplier: aviatorAutoTarget(
                                          _autoTargetCents!,
                                        ),
                                      ),
                                    ),
                                    style: const TextStyle(
                                      color: AppColors.green,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                        const SizedBox(height: 8),
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: _autoBetEnabled,
                          onChanged: canConfigure
                              ? (value) {
                                  _onAutoBetChanged(value);
                                  setSheetState(() {});
                                }
                              : null,
                          activeTrackColor: AppColors.green,
                          title: const Text(
                            'Mise automatique à chaque manche',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            _autoBetEnabled
                                ? 'Chaque nouvelle manche mise ${formatGnf(_amount)} dès son ouverture.'
                                : 'Activez pour miser automatiquement à chaque manche.',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton(
                            key: const Key('aviator-settings-done'),
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Terminé'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _betsSection(List<Map<String, dynamic>> bets) {
    final myId = _myBet?['id'];
    final count = _playersCount;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Paris de la manche',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(
                    color: AppColors.gold.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  '$count joueur${count > 1 ? 's' : ''} · ${formatGnf(_totalStakedGNF)}',
                  style: const TextStyle(
                    color: AppColors.gold,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (bets.isEmpty)
            const Text(
              'Aucun pari pour l’instant. Soyez le premier à monter à bord.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            )
          else
            for (var index = 0; index < bets.length; index += 1) ...[
              if (index > 0) const Divider(height: 14),
              _BetRow(
                bet: bets[index],
                isMe: myId != null && bets[index]['id'] == myId,
              ),
            ],
        ],
      ),
    );
  }

  Widget _sessionStatsCard() {
    final stats = _sessionStats;
    final net = stats.netGNF;
    final netColor = net > 0
        ? AppColors.green
        : net < 0
        ? AppColors.red
        : AppColors.muted;
    final netLabel = '${net >= 0 ? '+' : ''}${formatGnf(net)}';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Ma session',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
              Text(
                '${stats.resolved}/${stats.bets} pari${stats.bets > 1 ? 's' : ''} réglé${stats.resolved > 1 ? 's' : ''}',
                style: const TextStyle(fontSize: 10.5, color: AppColors.muted),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _HistoryStat(label: 'Mises', value: formatGnf(stats.stakedGNF)),
              _HistoryStat(
                label: 'Gains encaissés',
                value: formatGnf(stats.payoutGNF),
              ),
              _HistoryStat(
                label: 'Bilan',
                value: netLabel,
                valueColor: netColor,
              ),
              _HistoryStat(label: 'Gagnés', value: '${stats.wins}'),
              _HistoryStat(label: 'Perdus', value: '${stats.losses}'),
              if (stats.bestMultiplier > 0)
                _HistoryStat(
                  label: 'Meilleur',
                  value: aviatorFormatMultiplier(stats.bestMultiplier),
                ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Bilan local de cet écran depuis son ouverture ; le portefeuille '
            'serveur fait foi.',
            style: TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _historySection(List<Map<String, dynamic>> history) {
    final stats = aviatorHistoryStats(history);
    final visible = _showAllHistory ? history : history.take(10).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Derniers crashes',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
              if (history.isNotEmpty)
                Text(
                  '${history.length} manche${history.length > 1 ? 's' : ''}',
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.muted,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (history.isEmpty)
            const Text(
              'Aucune manche terminée pour le moment.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            )
          else ...[
            if (stats.count > 0) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _HistoryStat(
                    label: 'Moyenne',
                    value: aviatorFormatMultiplier(stats.average),
                  ),
                  _HistoryStat(
                    label: 'Médiane',
                    value: aviatorFormatMultiplier(stats.median),
                  ),
                  _HistoryStat(
                    label: 'Max',
                    value: aviatorFormatMultiplier(stats.best),
                  ),
                  _HistoryStat(
                    label: 'Sous 2×',
                    value: aviatorPercentLabel(stats.lowShare),
                  ),
                  _HistoryStat(label: '≥ 10×', value: '${stats.highCount}'),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final entry in visible)
                  _CrashChip(
                    value: entry['crashMultiplier'] is num
                        ? (entry['crashMultiplier'] as num).toDouble()
                        : 1,
                  ),
              ],
            ),
            if (history.length > 10) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _showAllHistory = !_showAllHistory),
                  icon: Icon(
                    _showAllHistory
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _showAllHistory
                        ? 'Réduire'
                        : 'Afficher les ${history.length} manches',
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.gold,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _fairnessCard({String? seedHash, String? seed}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.verified_user_outlined,
                color: AppColors.gold,
                size: 18,
              ),
              const SizedBox(width: 8),
              const Text(
                'Équité vérifiable',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: AppColors.cream,
                ),
              ),
              const Spacer(),
              if (_state?['isDemo'] == true)
                const Text(
                  'DÉMO',
                  style: TextStyle(
                    fontSize: 9,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w900,
                    color: AppColors.muted,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Le point de crash est scellé avant le décollage. L’empreinte '
            'SHA-256 est publiée, puis la graine est révélée après le crash.',
            style: TextStyle(
              fontSize: 11.5,
              color: AppColors.muted,
              height: 1.4,
            ),
          ),
          if (seedHash != null && seedHash.isNotEmpty) ...[
            const SizedBox(height: 8),
            _SeedLine(
              label: 'Empreinte',
              value: seedHash,
              onCopy: () => _copyValue('Empreinte', seedHash),
            ),
          ],
          if (seed != null && seed.isNotEmpty) ...[
            const SizedBox(height: 4),
            _SeedLine(
              label: 'Graine',
              value: seed,
              onCopy: () => _copyValue('Graine', seed),
            ),
          ],
          const SizedBox(height: 8),
          const Text(
            'Marge maison : 3 % · Multiplicateur maximal : 10 000×',
            style: TextStyle(fontSize: 10.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Indicateur de connexion
// ---------------------------------------------------------------------------

class _ConnectionBadge extends StatelessWidget {
  const _ConnectionBadge({required this.realtime});

  final bool realtime;

  @override
  Widget build(BuildContext context) {
    final color = realtime ? AppColors.green : AppColors.gold;
    return Tooltip(
      message: realtime
          ? 'Temps réel connecté'
          : 'Temps réel indisponible — actualisation HTTP',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: color.withValues(alpha: 0.30)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(
              realtime ? 'DIRECT' : 'SECOURS',
              style: TextStyle(
                color: color,
                fontSize: 8.5,
                letterSpacing: 1,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Carte de vol
// ---------------------------------------------------------------------------

class _FlightCard extends StatelessWidget {
  const _FlightCard({
    super.key,
    required this.phase,
    required this.multiplierLabel,
    required this.progress,
    required this.countdownMs,
    required this.waitingMs,
    required this.crashed,
    required this.roundId,
    required this.hasBet,
    required this.potentialPayout,
    required this.stake,
    required this.crashFlash,
    required this.animationMs,
  });

  final String phase;
  final String multiplierLabel;
  final double progress;
  final int countdownMs;
  final int waitingMs;
  final bool crashed;
  final String roundId;
  final bool hasBet;
  final int? potentialPayout;
  final int? stake;
  final double crashFlash;
  final int animationMs;

  @override
  Widget build(BuildContext context) {
    final flying = phase == 'flying';
    final color = crashed
        ? AppColors.red
        : flying
        ? AppColors.green
        : AppColors.gold;
    final status = switch (phase) {
      'flying' => 'EN VOL',
      'crashed' => 'CRASHÉ',
      _ => 'EN ATTENTE',
    };
    final seconds = (countdownMs / 1000).ceil();
    final flash = crashFlash.clamp(0.0, 1.0);

    return Container(
      height: 300,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: color.withValues(alpha: 0.24 + 0.5 * flash)),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1B1030), Color(0xFF0C1A30), Color(0xFF0A0711)],
        ),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.10 + 0.25 * flash),
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: AviatorFlightPainter(
                  progress: progress,
                  crashed: crashed,
                  color: color,
                  active: flying,
                  animationMs: animationMs,
                ),
              ),
            ),
          ),
          Positioned(
            top: 14,
            left: 14,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: color.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: color, blurRadius: 6)],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    status,
                    style: TextStyle(
                      color: color,
                      fontSize: 9,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            top: 18,
            right: 14,
            child: Text(
              roundId.isEmpty
                  ? ''
                  : 'MANCHE ${roundId.substring(roundId.length - 6).toUpperCase()}',
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 9,
                letterSpacing: 1.1,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Align(
            alignment: const Alignment(0, -0.28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  crashed ? 'CRASH' : 'MULTIPLICATEUR',
                  style: TextStyle(
                    color: crashed
                        ? AppColors.red.withValues(alpha: 0.85)
                        : AppColors.muted,
                    fontSize: 9,
                    letterSpacing: 2,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    multiplierLabel,
                    style: TextStyle(
                      fontSize: 64,
                      height: 1,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -2,
                      color: crashed ? AppColors.red : AppColors.cream,
                      shadows: [
                        Shadow(
                          color: color.withValues(alpha: 0.55),
                          blurRadius: 22,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                if (flying && potentialPayout != null)
                  Text(
                    'Gain potentiel : ${formatGnf(potentialPayout)}',
                    style: const TextStyle(
                      color: AppColors.green,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                else if (phase == 'waiting')
                  Text(
                    seconds > 0
                        ? 'Décollage dans ${seconds}s'
                        : 'Décollage imminent…',
                    style: const TextStyle(
                      color: AppColors.gold,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                else if (crashed)
                  const Text(
                    'La manche est terminée — préparez la suivante',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  )
                else if (hasBet && stake != null)
                  Text(
                    'Mise en vol : ${formatGnf(stake)}',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
          if (phase == 'waiting' && countdownMs > 0)
            Positioned(
              left: 16,
              right: 16,
              bottom: 14,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: 1 - (countdownMs / waitingMs).clamp(0.0, 1.0),
                  minHeight: 4,
                  backgroundColor: Colors.white12,
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    AppColors.gold,
                  ),
                ),
              ),
            ),
          if (flash > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: AppColors.red.withValues(alpha: 0.28 * flash),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Ligne de pari d'un joueur
// ---------------------------------------------------------------------------

class _BetRow extends StatelessWidget {
  const _BetRow({required this.bet, required this.isMe});

  final Map<String, dynamic> bet;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    final rawName = bet['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : 'Joueur';
    final status = bet['status'] is String ? bet['status'] as String : '';
    final stake = bet['stakeGNF'] is num ? (bet['stakeGNF'] as num).toInt() : 0;
    final payout = bet['payoutGNF'] is num
        ? (bet['payoutGNF'] as num).toInt()
        : 0;
    final auto = bet['autoCashout'];
    final cashout = bet['cashoutMultiplier'];
    final color = switch (status) {
      'won' => AppColors.green,
      'lost' => AppColors.red,
      'refunded' => AppColors.muted,
      _ => AppColors.gold,
    };
    final subtitle = switch (status) {
      'won' =>
        cashout is num
            ? 'Encaissé à ${aviatorFormatMultiplier(cashout.toDouble())} · +${formatGnf(payout)}'
            : 'Gain crédité · +${formatGnf(payout)}',
      'lost' => 'Mise perdue',
      'refunded' => 'Mise remboursée · ${formatGnf(stake)}',
      'settling' => 'Encaissement en cours…',
      _ =>
        auto is num
            ? 'Auto ${aviatorFormatMultiplier(auto.toDouble())}'
            : 'En vol',
    };
    final label = aviatorBetStatusLabel(status);
    final initial = name.isEmpty ? '?' : name.substring(0, 1).toUpperCase();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: isMe
          ? BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
            )
          : null,
      child: Row(
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: color.withValues(alpha: 0.14),
            child: Text(
              initial,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.cream,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (isMe) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.gold.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'VOUS',
                          style: TextStyle(
                            color: AppColors.gold,
                            fontSize: 7.5,
                            letterSpacing: 0.8,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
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
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatGnf(stake),
                style: const TextStyle(
                  color: AppColors.cream,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  color: color,
                  fontSize: 8.5,
                  letterSpacing: 0.7,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Historique, graines et erreurs
// ---------------------------------------------------------------------------

/// Petit indicateur « libellé / valeur » utilisé par les statistiques.
class _HistoryStat extends StatelessWidget {
  const _HistoryStat({
    required this.label,
    required this.value,
    this.valueColor = AppColors.cream,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

class _CrashChip extends StatelessWidget {
  const _CrashChip({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    final color = value >= 10
        ? AppColors.green
        : value >= 2
        ? AppColors.gold
        : AppColors.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Text(
        aviatorFormatMultiplier(value),
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _SeedLine extends StatelessWidget {
  const _SeedLine({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final short = value.length > 40
        ? '${value.substring(0, 16)}…${value.substring(value.length - 8)}'
        : value;
    return Row(
      children: [
        Expanded(
          child: Text(
            '$label : $short',
            style: const TextStyle(
              fontSize: 10,
              color: AppColors.muted,
              fontFamily: 'monospace',
            ),
          ),
        ),
        IconButton(
          onPressed: onCopy,
          tooltip: 'Copier $label',
          icon: const Icon(Icons.copy_rounded, size: 15),
          color: AppColors.muted,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.red.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.red.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_rounded, color: AppColors.red, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 12, color: AppColors.red),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Décor : ciel étoilé, trajectoire et avion
