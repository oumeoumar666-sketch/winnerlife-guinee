import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

/// Ordre des cases sur une roue européenne (un seul zéro).
const List<int> _europeanWheelOrder = [
  0,
  32,
  15,
  19,
  4,
  21,
  2,
  25,
  17,
  34,
  6,
  27,
  13,
  36,
  11,
  30,
  8,
  23,
  10,
  5,
  24,
  16,
  33,
  1,
  20,
  14,
  31,
  9,
  22,
  18,
  29,
  7,
  28,
  12,
  35,
  3,
  26,
];

const Set<int> _rouletteRedNumbers = {
  1,
  3,
  5,
  7,
  9,
  12,
  14,
  16,
  18,
  19,
  21,
  23,
  25,
  27,
  30,
  32,
  34,
  36,
};

/// Jetons proposés sur le tapis (GNF).
const List<int> _rouletteChips = [100, 500, 1000, 2000, 5000, 10000, 25000];

/// Même borne que le serveur (`MAX_ROULETTE_BETS` dans `backend/src/casino.js`).
const int _maxSpotsPerRound = 49;

const Color _feltTop = Color(0xFF11714A);
const Color _feltMid = Color(0xFF0B5738);
const Color _feltBottom = Color(0xFF08432C);
const Color _feltCell = Color(0xFF0D6140);
const Color _wheelGold = Color(0xFFE3BD63);

Color _rouletteNumberColor(int number) {
  if (number == 0) return const Color(0xFF1E8E4E);
  if (_rouletteRedNumbers.contains(number)) return const Color(0xFFD32F2F);
  return const Color(0xFF1B1B1B);
}

Color _chipColor(int value) {
  return switch (value) {
    100 => const Color(0xFFECEFF1),
    500 => const Color(0xFFC62828),
    1000 => const Color(0xFF1565C0),
    2000 => const Color(0xFF2E7D32),
    5000 => const Color(0xFF6A1B9A),
    10000 => const Color(0xFFEF6C00),
    25000 => const Color(0xFF212121),
    _ => const Color(0xFF455A64),
  };
}

Color _chipTextColorFor(int value) =>
    value == 100 ? const Color(0xFF1B1B1B) : Colors.white;

Color _chipTextColorForColor(Color color) =>
    color == const Color(0xFFECEFF1) ? const Color(0xFF1B1B1B) : Colors.white;

/// Libellé court d'un jeton ou d'une pile de jetons : `1 000` → `1k`.
String _compactChipLabel(int value) {
  String trim(double number) {
    final fixed = number.toStringAsFixed(1);
    return fixed.endsWith('.0')
        ? fixed.substring(0, fixed.length - 2)
        : fixed.replaceAll('.', ',');
  }

  if (value >= 1000000) return '${trim(value / 1000000)}M';
  if (value >= 1000) return '${trim(value / 1000)}k';
  return '$value';
}

String _spotIdFor(String betType, int? betValue) =>
    betValue == null ? betType : '$betType:$betValue';

({String betType, int? betValue}) _betFromSpotId(String spotId) {
  final separator = spotId.indexOf(':');
  if (separator < 0) return (betType: spotId, betValue: null);
  return (
    betType: spotId.substring(0, separator),
    betValue: int.tryParse(spotId.substring(separator + 1)),
  );
}

String _betLabelFor(String betType, int? betValue) {
  return switch (betType) {
    'number' => 'Numéro ${betValue ?? '?'}',
    'red' => 'Rouge',
    'black' => 'Noir',
    'even' => 'Pair',
    'odd' => 'Impair',
    'low' => '1-18',
    'high' => '19-36',
    'dozen' => 'Douzaine ${betValue ?? '?'}',
    'column' => 'Colonne ${betValue ?? '?'}',
    'multiple' => 'Plusieurs paris',
    _ => 'Pari',
  };
}

String _colorLabel(String color) {
  return switch (color) {
    'red' => 'rouge',
    'black' => 'noir',
    'green' => 'vert (zéro)',
    _ => '—',
  };
}

/// Roulette européenne complète façon table de casino en ligne : roue animée
/// avec bille, tapis 0–36, chances simples, douzaines, colonnes et jetons.
///
/// Le joueur pose un ou plusieurs jetons sur le tapis ; chaque appui ajoute
/// le jeton sélectionné sur la case (appui long pour retirer une case). Le
/// serveur tire un seul numéro et règle tous les paris du tour ; l'écran ne
/// fait qu'envoyer les mises et animer le résultat.
class RouletteScreen extends StatefulWidget {
  const RouletteScreen({super.key});

  @override
  State<RouletteScreen> createState() => _RouletteScreenState();
}

class _RouletteScreenState extends State<RouletteScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _spinDuration = Duration(milliseconds: 4200);
  static const double _twoPi = 2 * math.pi;

  late final AnimationController _wheelController;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  int? _balance;
  bool _balanceLoading = true;
  bool _spinning = false;
  bool _wheelAnimating = false;
  int _chip = 1000;

  /// Mises du tour en cours : identifiant de case → montant total (GNF).
  final Map<String, int> _bets = <String, int>{};

  /// Dernier jeton posé sur chaque case (couleur de la pile affichée).
  final Map<String, int> _topChips = <String, int>{};

  /// Derniers numéros sortis, du plus récent au plus ancien.
  final List<int> _history = <int>[];

  Map<String, dynamic>? _result;
  Set<String> _winningSpots = <String>{};
  int? _winningNumber;

  double _rotation = 0;
  double _startRotation = 0;
  double _endRotation = 0;
  double _ballSweep = 0;
  double _ballEndAngle = -math.pi / 2;

  @override
  void initState() {
    super.initState();
    _wheelController = AnimationController(
      vsync: this,
      duration: _spinDuration,
    );
    _loadBalance();
  }

  @override
  void dispose() {
    _wheelController.dispose();
    super.dispose();
  }

  int get _totalBet => _bets.values.fold(0, (sum, amount) => sum + amount);

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _balance = balance;
      _balanceLoading = false;
    });
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _placeBet(String spotId) {
    if (_spinning) return;
    final currentTotal = _totalBet;
    final nextTotal = currentTotal + _chip;
    if (nextTotal > casinoMaxBetGNF) {
      _snack(
        'Mise maximale atteinte : ${formatGnf(casinoMaxBetGNF)} par tour.',
      );
      return;
    }
    if (!_bets.containsKey(spotId) && _bets.length >= _maxSpotsPerRound) {
      _snack('$_maxSpotsPerRound emplacements maximum par tour.');
      return;
    }
    final balance = _balance;
    if (balance != null && nextTotal > balance) {
      _snack(
        'Solde insuffisant : ${formatGnf(balance)} disponibles pour une mise '
        'de ${formatGnf(nextTotal)}.',
      );
      return;
    }
    setState(() {
      _bets[spotId] = (_bets[spotId] ?? 0) + _chip;
      _topChips[spotId] = _chip;
    });
  }

  void _removeBet(String spotId) {
    if (_spinning || !_bets.containsKey(spotId)) return;
    setState(() {
      _bets.remove(spotId);
      _topChips.remove(spotId);
    });
  }

  void _clearBets() {
    if (_spinning || _bets.isEmpty) return;
    setState(() {
      _bets.clear();
      _topChips.clear();
    });
  }

  Future<void> _animateTo(int number) async {
    const sector = _twoPi / 37;
    final pocketIndex = _europeanWheelOrder.indexOf(number);
    // La case gagnante doit s'arrêter sous le pointeur fixe (en haut).
    final target = (-(pocketIndex + 0.5) * sector) % _twoPi;
    final current = _rotation % _twoPi;
    final delta = (target - current) % _twoPi;

    _startRotation = _rotation;
    _endRotation = _rotation + _twoPi * 6 + delta;
    _ballSweep = _twoPi * 9 + 1.2;
    _ballEndAngle = -math.pi / 2;

    _wheelController.value = 0;
    setState(() => _wheelAnimating = true);
    await _wheelController.forward();
    if (!mounted) return;
    setState(() {
      _rotation = _endRotation % _twoPi;
      _wheelAnimating = false;
    });
  }

  Future<void> _spin() async {
    if (_spinning) return;
    if (_bets.isEmpty) {
      _snack('Placez au moins un jeton sur le tapis.');
      return;
    }
    final total = _totalBet;
    if (!isValidCasinoBet(total)) {
      _snack(
        'Mise invalide : choisissez un montant entre '
        '${formatGnf(casinoMinBetGNF)} et ${formatGnf(casinoMaxBetGNF)}.',
      );
      return;
    }
    final balance = _balance;
    if (balance != null && total > balance) {
      _snack(
        'Solde insuffisant : ${formatGnf(balance)} disponibles pour une mise '
        'de ${formatGnf(total)}.',
      );
      return;
    }

    final entries = _bets.entries.where((entry) => entry.value > 0).toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final betsPayload = <Map<String, dynamic>>[];
    final fingerprintParts = <String>[];
    for (final entry in entries) {
      final spot = _betFromSpotId(entry.key);
      betsPayload.add({
        'betType': spot.betType,
        'betValue': ?spot.betValue,
        'amountGNF': entry.value,
      });
      fingerprintParts.add('${entry.key}=${entry.value}');
    }

    final key = _guard.keyFor('roulette', fingerprintParts.join('|'));
    setState(() {
      _spinning = true;
      _result = null;
      _winningNumber = null;
      _winningSpots = <String>{};
    });

    final response = await ApiService.playRoulette(
      bets: betsPayload,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _spinning = false);
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    final number = (response['number'] as num?)?.toInt() ?? 0;
    await _animateTo(number);
    if (!mounted) return;

    final winningSpots = <String>{};
    final rawBets = response['bets'];
    if (rawBets is List) {
      for (final raw in rawBets) {
        if (raw is! Map) continue;
        final payout = (raw['payoutGNF'] as num?)?.toInt() ?? 0;
        if (payout <= 0) continue;
        final type = '${raw['betType'] ?? ''}';
        final value = raw['betValue'];
        winningSpots.add(_spotIdFor(type, value is num ? value.toInt() : null));
      }
    }

    final newBalance = response['newBalanceGNF'];
    setState(() {
      _spinning = false;
      _result = response;
      _winningNumber = number;
      _winningSpots = winningSpots;
      _bets.clear();
      _topChips.clear();
      _history.insert(0, number);
      if (_history.length > 12) _history.removeRange(12, _history.length);
      if (newBalance is num) _balance = newBalance.toInt();
    });
  }

  double _currentWheelAngle() {
    if (!_wheelAnimating) return _rotation;
    final t = Curves.easeOutQuart.transform(_wheelController.value);
    return _startRotation + (_endRotation - _startRotation) * t;
  }

  double _currentBallAngle() {
    if (!_wheelAnimating) return -math.pi / 2;
    final t = Curves.easeOutCubic.transform(_wheelController.value);
    return _ballEndAngle + (1 - t) * _ballSweep;
  }

  double _currentBallRadiusFactor() {
    const track = 0.875;
    const pocket = 0.725;
    if (!_wheelAnimating) return pocket;
    final t = _wheelController.value;
    if (t <= 0.55) return track;
    if (t >= 0.94) return pocket;
    final local = Curves.easeInOutCubic.transform((t - 0.55) / 0.39);
    return track + (pocket - track) * local;
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final wheelSize = math.min(176.0, screenWidth - 140).clamp(132.0, 176.0);
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('Roulette européenne')),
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: _buildWheelCard(wheelSize),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    key: const Key('roulette-table-area'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      if (result != null) ...[
                        _buildResultCard(result),
                        const SizedBox(height: 10),
                      ],
                      _RouletteTable(
                        key: const Key('roulette-table'),
                        bets: _bets,
                        topChips: _topChips,
                        enabled: !_spinning,
                        winningNumber: _winningNumber,
                        winningSpots: _winningSpots,
                        onPlace: _placeBet,
                        onRemove: _removeBet,
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Roulette européenne • un seul zéro (vert)\n'
                        'Numéro plein ×36 • Douzaine ou colonne ×3 • Rouge, Noir, '
                        'Pair, Impair, 1-18, 19-36 ×2\n'
                        'Le 0 fait perdre les paris extérieurs. Tirage effectué '
                        'par le serveur.\nJouez avec modération. Interdit aux '
                        'moins de 18 ans.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.45,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildDock(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDock() {
    final total = _totalBet;
    return CasinoDock(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Jeton sélectionné : ${formatGnf(_chip)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              key: const Key('roulette-clear'),
              onPressed: (!_spinning && _bets.isNotEmpty) ? _clearBets : null,
              icon: const Icon(Icons.delete_sweep_outlined, size: 17),
              label: const Text('Effacer'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            for (final value in _rouletteChips)
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _ChipButton(
                      value: value,
                      selected: _chip == value,
                      enabled: !_spinning,
                      onTap: () => setState(() => _chip = value),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Mise totale du tour',
                  style: TextStyle(fontSize: 10, color: AppColors.muted),
                ),
                Text(
                  formatGnf(total),
                  key: const Key('roulette-total-bet'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: AppColors.gold,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 10),
            Expanded(child: _buildSpinButton()),
          ],
        ),
      ],
    );
  }

  Widget _buildWheelCard(double wheelSize) {
    final number = _winningNumber;
    final badgeSize = wheelSize * 0.32;
    return Container(
      key: const Key('roulette-wheel'),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const RadialGradient(
          center: Alignment(0, -0.35),
          radius: 1.15,
          colors: [Color(0xFF1D4A36), Color(0xFF0D2119), Color(0xFF0A1410)],
          stops: [0.0, 0.65, 1.0],
        ),
        border: Border.all(color: const Color(0x33E9C46A)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          SizedBox(
            width: wheelSize + 10,
            height: wheelSize + 10,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedBuilder(
                  animation: _wheelController,
                  builder: (context, _) {
                    return CustomPaint(
                      size: Size.square(wheelSize),
                      painter: _RouletteWheelPainter(
                        wheelRotation: _currentWheelAngle(),
                        ballAngle: _currentBallAngle(),
                        ballRadiusFactor: _currentBallRadiusFactor(),
                        winningNumber: number,
                      ),
                    );
                  },
                ),
                Positioned(
                  top: 0,
                  child: CustomPaint(
                    size: const Size(18, 22),
                    painter: _PointerPainter(),
                  ),
                ),
                if (number != null && !_spinning)
                  Container(
                    key: const Key('roulette-winning-badge'),
                    width: badgeSize,
                    height: badgeSize,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _rouletteNumberColor(number),
                      border: Border.all(color: AppColors.gold, width: 2.2),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black54,
                          blurRadius: 8,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text(
                          '$number',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          _buildHistoryStrip(),
        ],
      ),
    );
  }

  Widget _buildHistoryStrip() {
    return Row(
      children: [
        const Icon(Icons.history_rounded, size: 16, color: AppColors.muted),
        const SizedBox(width: 6),
        const Text(
          'Derniers tirages',
          style: TextStyle(fontSize: 11, color: AppColors.muted),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 28,
            child: _history.isEmpty
                ? const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Aucun tirage pour le moment',
                      style: TextStyle(fontSize: 11, color: AppColors.muted),
                    ),
                  )
                : ListView.separated(
                    key: const Key('roulette-history'),
                    scrollDirection: Axis.horizontal,
                    itemCount: _history.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, index) => _HistoryBall(
                      key: Key('roulette-history-item-$index'),
                      number: _history[index],
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildResultCard(Map<String, dynamic> result) {
    final number = (result['number'] as num?)?.toInt() ?? 0;
    final payout = (result['payoutGNF'] as num?)?.toInt() ?? 0;
    final stake = (result['stakeGNF'] as num?)?.toInt() ?? 0;
    final net = (result['netGNF'] as num?)?.toInt() ?? (payout - stake);
    final outcome = net > 0
        ? 'gagné'
        : (net == 0 && payout > 0 ? 'remboursé' : 'perdu');
    return CasinoResultCard(
      key: const Key('roulette-result'),
      won: net >= 0 && payout > 0,
      title: 'Numéro $number — $outcome',
      message: _resultMessage(result),
      payoutGNF: payout,
      netGNF: net,
      newBalanceGNF: (result['newBalanceGNF'] as num?)?.toInt(),
    );
  }

  String _resultMessage(Map<String, dynamic> result) {
    final parts = <String>[];
    void addPart(String type, int? value, int stake, int payout) {
      final label = _betLabelFor(type, value);
      parts.add('$label ${formatGnf(stake)}${payout > 0 ? ' (gagné)' : ''}');
    }

    final rawBets = result['bets'];
    if (rawBets is List && rawBets.isNotEmpty) {
      for (final raw in rawBets) {
        if (raw is! Map) continue;
        final rawValue = raw['betValue'];
        addPart(
          '${raw['betType'] ?? ''}',
          rawValue is num ? rawValue.toInt() : null,
          (raw['stakeGNF'] as num?)?.toInt() ?? 0,
          (raw['payoutGNF'] as num?)?.toInt() ?? 0,
        );
      }
    }
    if (parts.isEmpty) {
      // Compatibilité avec une réponse mono-pari.
      final rawValue = result['betValue'];
      addPart(
        '${result['betType'] ?? ''}',
        rawValue is num ? rawValue.toInt() : null,
        (result['stakeGNF'] as num?)?.toInt() ?? 0,
        (result['payoutGNF'] as num?)?.toInt() ?? 0,
      );
    }
    final number = (result['number'] as num?)?.toInt() ?? 0;
    final color = _colorLabel('${result['color'] ?? ''}');
    final prefix = parts.length > 1 ? 'Vos paris' : 'Votre pari';
    return '$prefix : ${parts.join(' · ')} • Numéro $number ($color)';
  }

  Widget _buildSpinButton() {
    return SizedBox(
      height: 52,
      child: FilledButton.icon(
        key: const Key('roulette-spin'),
        onPressed: _spinning ? null : _spin,
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFF1E8E4E),
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFF1E8E4E)
              .withValues(alpha: 0.45),
          disabledForegroundColor: Colors.white70,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.2,
          ),
        ),
        icon: _spinning
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.rotate_right_rounded),
        label: Text(_spinning ? 'La roue tourne…' : 'Lancer la roue'),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tapis de mise
// ---------------------------------------------------------------------------

class _RouletteTable extends StatelessWidget {
  const _RouletteTable({
    super.key,
    required this.bets,
    required this.topChips,
    required this.enabled,
    required this.winningNumber,
    required this.winningSpots,
    required this.onPlace,
    required this.onRemove,
  });

  final Map<String, int> bets;
  final Map<String, int> topChips;
  final bool enabled;
  final int? winningNumber;
  final Set<String> winningSpots;
  final ValueChanged<String> onPlace;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_feltTop, _feltMid, _feltBottom],
        ),
        border: Border.all(color: const Color(0xFFC9A227), width: 2.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          // Le zéro est placé en tête, puis les 36 numéros en 12 rangées de 3
          // (colonne 1 : 1,4,7… ; colonne 2 : 2,5,8… ; colonne 3 : 3,6,9…).
          _cell(
            spotId: 'number:0',
            keyName: 'roulette-number-0',
            label: '0',
            background: _rouletteNumberColor(0),
            fontSize: 15,
            highlighted: winningNumber == 0,
          ),
          for (var row = 0; row < 12; row++)
            Row(
              children: [
                for (var column = 0; column < 3; column++)
                  Expanded(child: _numberCell(row * 3 + column + 1)),
              ],
            ),
          Row(
            children: [
              for (var column = 1; column <= 3; column++)
                Expanded(
                  child: _cell(
                    spotId: 'column:$column',
                    keyName: 'roulette-bet-column-$column',
                    label: '2:1',
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: _cell(
                  spotId: 'dozen:1',
                  keyName: 'roulette-bet-dozen-1',
                  label: '1-12',
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'dozen:2',
                  keyName: 'roulette-bet-dozen-2',
                  label: '13-24',
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'dozen:3',
                  keyName: 'roulette-bet-dozen-3',
                  label: '25-36',
                ),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: _cell(
                  spotId: 'low',
                  keyName: 'roulette-bet-low',
                  label: '1-18',
                  fontSize: 10,
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'even',
                  keyName: 'roulette-bet-even',
                  label: 'PAIR',
                  fontSize: 10,
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'red',
                  keyName: 'roulette-bet-red',
                  label: 'ROUGE',
                  background: _rouletteNumberColor(1),
                  fontSize: 10,
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'black',
                  keyName: 'roulette-bet-black',
                  label: 'NOIR',
                  background: _rouletteNumberColor(2),
                  fontSize: 10,
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'odd',
                  keyName: 'roulette-bet-odd',
                  label: 'IMPAIR',
                  fontSize: 10,
                ),
              ),
              Expanded(
                child: _cell(
                  spotId: 'high',
                  keyName: 'roulette-bet-high',
                  label: '19-36',
                  fontSize: 10,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _numberCell(int number) {
    return _cell(
      spotId: 'number:$number',
      keyName: 'roulette-number-$number',
      label: '$number',
      background: _rouletteNumberColor(number),
      highlighted: winningNumber == number,
    );
  }

  Widget _cell({
    required String spotId,
    required String keyName,
    required String label,
    Color? background,
    double height = 33,
    double fontSize = 13,
    FontWeight fontWeight = FontWeight.w800,
    bool highlighted = false,
  }) {
    return _SpotCell(
      spotId: spotId,
      keyName: keyName,
      label: label,
      bets: bets,
      topChips: topChips,
      enabled: enabled,
      highlighted: highlighted,
      winningSpot: winningSpots.contains(spotId),
      onPlace: onPlace,
      onRemove: onRemove,
      background: background ?? _feltCell,
      height: height,
      fontSize: fontSize,
      fontWeight: fontWeight,
    );
  }
}

class _SpotCell extends StatelessWidget {
  const _SpotCell({
    required this.spotId,
    required this.keyName,
    required this.label,
    required this.bets,
    required this.topChips,
    required this.enabled,
    required this.highlighted,
    required this.winningSpot,
    required this.onPlace,
    required this.onRemove,
    required this.background,
    required this.height,
    required this.fontSize,
    required this.fontWeight,
  });

  final String spotId;
  final String keyName;
  final String label;
  final Map<String, int> bets;
  final Map<String, int> topChips;
  final bool enabled;
  final bool highlighted;
  final bool winningSpot;
  final ValueChanged<String> onPlace;
  final ValueChanged<String> onRemove;
  final Color background;
  final double height;
  final double fontSize;
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    final amount = bets[spotId] ?? 0;
    final emphasis = highlighted || winningSpot;
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.all(1.1),
        child: Container(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: emphasis
                  ? AppColors.gold
                  : Colors.white.withValues(alpha: 0.16),
              width: emphasis ? 2.2 : 1,
            ),
            boxShadow: emphasis
                ? [
                    BoxShadow(
                      color: AppColors.gold.withValues(alpha: 0.55),
                      blurRadius: 9,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(4),
            child: InkWell(
              key: Key(keyName),
              borderRadius: BorderRadius.circular(4),
              onTap: enabled ? () => onPlace(spotId) : null,
              onLongPress: enabled && amount > 0
                  ? () => onRemove(spotId)
                  : null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: Padding(
                      padding: EdgeInsets.only(right: amount > 0 ? 15 : 0),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: fontSize,
                            fontWeight: fontWeight,
                            letterSpacing: 0.2,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (amount > 0)
                    Positioned(
                      right: 1,
                      bottom: 1,
                      child: _StackChip(
                        spotId: spotId,
                        amount: amount,
                        color: _chipColor(topChips[spotId] ?? amount),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StackChip extends StatelessWidget {
  const _StackChip({
    required this.spotId,
    required this.amount,
    required this.color,
  });

  final String spotId;
  final int amount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: Key('roulette-stack-$spotId'),
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white, width: 1.5),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Text(
            _compactChipLabel(amount),
            style: TextStyle(
              color: _chipTextColorForColor(color),
              fontSize: 8,
              fontWeight: FontWeight.w900,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Jetons, historique et roue
// ---------------------------------------------------------------------------

class _HistoryBall extends StatelessWidget {
  const _HistoryBall({super.key, required this.number});

  final int number;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _rouletteNumberColor(number),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white24, width: 1),
      ),
      child: Text(
        '$number',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w900,
          height: 1.0,
        ),
      ),
    );
  }
}

class _ChipButton extends StatelessWidget {
  const _ChipButton({
    required this.value,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final int value;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = _chipTextColorFor(value);
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: 'Jeton ${formatGnf(value)}',
      child: Opacity(
        opacity: enabled ? 1 : 0.55,
        child: GestureDetector(
          key: Key('roulette-chip-$value'),
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 42,
            height: 42,
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: selected
                  ? AppColors.gold.withValues(alpha: 0.20)
                  : Colors.transparent,
              border: Border.all(
                color: selected ? AppColors.gold : Colors.transparent,
                width: 2,
              ),
            ),
            child: CustomPaint(
              painter: _ChipPainter(color: _chipColor(value)),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Text(
                      _compactChipLabel(value),
                      style: TextStyle(
                        color: foreground,
                        fontSize: value >= 10000 ? 8.5 : 9.5,
                        fontWeight: FontWeight.w900,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChipPainter extends CustomPainter {
  const _ChipPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    if (radius <= 0) return;

    canvas.drawCircle(center, radius, Paint()..color = color);
    final isLight = color == const Color(0xFFECEFF1);
    final dashPaint = Paint()
      ..color = isLight ? const Color(0xFFC62828) : Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * 0.16
      ..strokeCap = StrokeCap.round;
    const dashes = 12;
    final ring = Rect.fromCircle(center: center, radius: radius * 0.78);
    for (var i = 0; i < dashes; i++) {
      final start = i * 2 * math.pi / dashes + 0.10;
      canvas.drawArc(ring, start, 0.34, false, dashPaint);
    }
    canvas.drawCircle(
      center,
      radius * 0.60,
      Paint()..color = Colors.black.withValues(alpha: 0.10),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.black.withValues(alpha: 0.35),
    );
  }

  @override
  bool shouldRepaint(covariant _ChipPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _PointerPainter extends CustomPainter {
  const _PointerPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width * 0.5, size.height)
      ..lineTo(size.width * 0.08, size.height * 0.30)
      ..quadraticBezierTo(
        size.width * 0.5,
        -size.height * 0.05,
        size.width * 0.92,
        size.height * 0.30,
      )
      ..close();
    canvas.drawShadow(path, Colors.black, 3, true);
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF3C4), Color(0xFFE9C46A), Color(0xFFB8860B)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFF7A5510),
    );
  }

  @override
  bool shouldRepaint(covariant _PointerPainter oldDelegate) => false;
}

class _RouletteWheelPainter extends CustomPainter {
  const _RouletteWheelPainter({
    required this.wheelRotation,
    required this.ballAngle,
    required this.ballRadiusFactor,
    this.winningNumber,
  });

  final double wheelRotation;
  final double ballAngle;
  final double ballRadiusFactor;
  final int? winningNumber;

  @override
  void paint(Canvas canvas, Size size) {
    const sector = 2 * math.pi / 37;
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    if (radius <= 0) return;

    // Couronne en bois et liserés dorés.
    final rimRect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = const RadialGradient(
          colors: [
            Color(0xFF4A2C17),
            Color(0xFF6B4226),
            Color(0xFF3A1F0E),
            Color(0xFF1F0F07),
          ],
          stops: [0.82, 0.90, 0.96, 1.0],
        ).createShader(rimRect),
    );
    canvas.drawCircle(
      center,
      radius * 0.985,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.2, radius * 0.014)
        ..color = _wheelGold,
    );
    canvas.drawCircle(
      center,
      radius * 0.905,
      Paint()..color = const Color(0xFF170E09),
    );

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(wheelRotation);

    final pocketInner = radius * 0.60;
    final pocketOuter = radius * 0.855;
    final outerRect = Rect.fromCircle(center: Offset.zero, radius: pocketOuter);
    final innerRect = Rect.fromCircle(center: Offset.zero, radius: pocketInner);
    final fretPaint = Paint()
      ..color = const Color(0x88E3BD63)
      ..strokeWidth = math.max(0.8, radius * 0.008);
    final highlightPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.6, radius * 0.022)
      ..color = const Color(0xFFFFE082);

    for (var index = 0; index < _europeanWheelOrder.length; index++) {
      final number = _europeanWheelOrder[index];
      final mid = -math.pi / 2 + (index + 0.5) * sector;
      final start = mid - sector / 2;
      final end = mid + sector / 2;
      final sectorPath = Path()
        ..moveTo(math.cos(start) * pocketInner, math.sin(start) * pocketInner)
        ..lineTo(math.cos(start) * pocketOuter, math.sin(start) * pocketOuter)
        ..arcTo(outerRect, start, sector, false)
        ..lineTo(math.cos(end) * pocketInner, math.sin(end) * pocketInner)
        ..arcTo(innerRect, end, -sector, false)
        ..close();
      canvas.drawPath(
        sectorPath,
        Paint()..color = _rouletteNumberColor(number),
      );
      if (number == winningNumber) {
        canvas.drawPath(sectorPath, highlightPaint);
      }
      canvas.drawLine(
        Offset(math.cos(start) * pocketInner, math.sin(start) * pocketInner),
        Offset(math.cos(start) * pocketOuter, math.sin(start) * pocketOuter),
        fretPaint,
      );

      final textPainter = TextPainter(
        text: TextSpan(
          text: '$number',
          style: TextStyle(
            color: Colors.white,
            fontSize: radius * 0.082,
            fontWeight: FontWeight.w800,
            height: 1.0,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final textRadius = (pocketInner + pocketOuter) / 2;
      canvas.save();
      canvas.translate(math.cos(mid) * textRadius, math.sin(mid) * textRadius);
      canvas.rotate(mid + math.pi / 2);
      textPainter.paint(
        canvas,
        Offset(-textPainter.width / 2, -textPainter.height / 2),
      );
      canvas.restore();
    }

    canvas.drawCircle(
      Offset.zero,
      pocketOuter,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, radius * 0.012)
        ..color = const Color(0xFFD9B25A),
    );
    canvas.drawCircle(
      Offset.zero,
      pocketInner,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, radius * 0.012)
        ..color = const Color(0xFFD9B25A),
    );

    // Cône central bronze / or et diamants décoratifs.
    final coneRadius = pocketInner + radius * 0.006;
    canvas.drawCircle(
      Offset.zero,
      coneRadius,
      Paint()
        ..shader =
            const RadialGradient(
              colors: [
                Color(0xFF2B1A0F),
                Color(0xFF5B3A20),
                Color(0xFF9A733A),
                Color(0xFFD9B25A),
                Color(0xFF6E4A20),
              ],
              stops: [0.0, 0.42, 0.74, 0.90, 1.0],
            ).createShader(
              Rect.fromCircle(center: Offset.zero, radius: coneRadius),
            ),
    );
    canvas.drawCircle(
      Offset.zero,
      coneRadius * 0.93,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, radius * 0.008)
        ..color = const Color(0x66FFE9A8),
    );

    for (var k = 0; k < 8; k++) {
      final angle = k * math.pi / 4;
      final diamondCenter =
          Offset(math.cos(angle), math.sin(angle)) * (radius * 0.45);
      final d = radius * 0.05;
      final diamond = Path()
        ..moveTo(diamondCenter.dx + d, diamondCenter.dy)
        ..lineTo(diamondCenter.dx, diamondCenter.dy + d * 1.5)
        ..lineTo(diamondCenter.dx - d, diamondCenter.dy)
        ..lineTo(diamondCenter.dx, diamondCenter.dy - d * 1.5)
        ..close();
      canvas.drawPath(
        diamond,
        Paint()..color = const Color(0xFFF3D27A).withValues(alpha: 0.85),
      );
      final innerDiamond = Path()
        ..moveTo(diamondCenter.dx + d * 0.45, diamondCenter.dy)
        ..lineTo(diamondCenter.dx, diamondCenter.dy + d * 0.7)
        ..lineTo(diamondCenter.dx - d * 0.45, diamondCenter.dy)
        ..lineTo(diamondCenter.dx, diamondCenter.dy - d * 0.7)
        ..close();
      canvas.drawPath(innerDiamond, Paint()..color = const Color(0xFF3B2413));
    }

    // Moyeu central avec le monogramme.
    final hubRadius = radius * 0.26;
    canvas.drawCircle(
      Offset.zero,
      hubRadius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF1E5A3F), Color(0xFF0E3222), Color(0xFF071B12)],
          stops: [0.0, 0.72, 1.0],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: hubRadius)),
    );
    canvas.drawCircle(
      Offset.zero,
      hubRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.4, radius * 0.02)
        ..color = _wheelGold,
    );
    canvas.drawCircle(
      Offset.zero,
      hubRadius * 0.84,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, radius * 0.007)
        ..color = const Color(0x88E3BD63),
    );

    final logo = TextPainter(
      text: TextSpan(
        text: 'WL',
        style: TextStyle(
          color: const Color(0xFFF0D48A),
          fontSize: radius * 0.15,
          fontWeight: FontWeight.w900,
          letterSpacing: radius * 0.012,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    logo.paint(canvas, Offset(-logo.width / 2, -logo.height / 2));

    canvas.restore();

    // Bille : coordonnées écran, elle ralentit puis tombe dans la case.
    final ballCenter =
        center +
        Offset(math.cos(ballAngle), math.sin(ballAngle)) *
            (radius * ballRadiusFactor);
    final ballRadius = math.max(2.5, radius * 0.036);
    canvas.drawCircle(
      ballCenter + Offset(ballRadius * 0.35, ballRadius * 0.5),
      ballRadius * 1.05,
      Paint()..color = const Color(0x66000000),
    );
    canvas.drawCircle(
      ballCenter,
      ballRadius,
      Paint()
        ..shader =
            const RadialGradient(
              colors: [Color(0xFFFFFFFF), Color(0xFFF1EEE4), Color(0xFFBDB8A8)],
              stops: [0.0, 0.55, 1.0],
            ).createShader(
              Rect.fromCircle(
                center: ballCenter - Offset(ballRadius * 1.2, ballRadius * 1.2),
                radius: ballRadius * 3.2,
              ),
            ),
    );
    canvas.drawCircle(
      ballCenter + Offset(-ballRadius * 0.35, -ballRadius * 0.35),
      ballRadius * 0.3,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _RouletteWheelPainter oldDelegate) {
    return oldDelegate.wheelRotation != wheelRotation ||
        oldDelegate.ballAngle != ballAngle ||
        oldDelegate.ballRadiusFactor != ballRadiusFactor ||
        oldDelegate.winningNumber != winningNumber;
  }
}
