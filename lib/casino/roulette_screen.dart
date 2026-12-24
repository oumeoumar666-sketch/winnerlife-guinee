import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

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

/// Roulette européenne : le numéro sorti et le gain sont décidés par le
/// serveur ; l'écran ne fait qu'animer la roue et afficher le résultat.
class RouletteScreen extends StatefulWidget {
  const RouletteScreen({super.key});

  @override
  State<RouletteScreen> createState() => _RouletteScreenState();
}

class _RouletteScreenState extends State<RouletteScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wheelController;
  Animation<double>? _rotationAnimation;

  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  int? _balance;
  bool _balanceLoading = true;
  bool _spinning = false;
  int _amount = 1000;
  String _betType = 'red';
  int? _betValue;
  Map<String, dynamic>? _result;
  double _rotation = 0;

  @override
  void initState() {
    super.initState();
    _wheelController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    );
    _loadBalance();
  }

  @override
  void dispose() {
    _wheelController.dispose();
    super.dispose();
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _balance = balance;
      _balanceLoading = false;
    });
  }

  String get _betLabel {
    switch (_betType) {
      case 'red':
        return 'Rouge';
      case 'black':
        return 'Noir';
      case 'even':
        return 'Pair';
      case 'odd':
        return 'Impair';
      case 'low':
        return 'Bas (1 à 18)';
      case 'high':
        return 'Haut (19 à 36)';
      case 'dozen':
        return 'Douzaine ${_betValue ?? 1}';
      case 'column':
        return 'Colonne ${_betValue ?? 1}';
      case 'number':
        return 'Numéro ${_betValue ?? 0}';
      default:
        return _betType;
    }
  }

  Future<void> _animateTo(int number) async {
    const sector = 2 * math.pi / 37;
    // La case 0 commence en haut ; on amène le centre de la case gagnante
    // sous le pointeur fixe.
    final targetMod = -((number + 0.5) * sector);
    final current = _rotation % (2 * math.pi);
    var delta = (targetMod - current) % (2 * math.pi);
    if (delta < 0) delta += 2 * math.pi;
    final target = _rotation + 5 * 2 * math.pi + delta;

    _rotationAnimation = Tween<double>(begin: _rotation, end: target).animate(
      CurvedAnimation(parent: _wheelController, curve: Curves.easeOutCubic),
    );
    _wheelController.reset();
    await _wheelController.forward();
    _rotation = target % (2 * math.pi);
    _rotationAnimation = null;
  }

  Future<void> _spin() async {
    if (_spinning) return;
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

    setState(() {
      _spinning = true;
      _result = null;
    });

    final key = _guard.keyFor('roulette', '$_betType|$_betValue|$_amount');
    final response = await ApiService.playRoulette(
      betType: _betType,
      betValue: _betValue,
      amountGNF: _amount,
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

    final newBalance = response['newBalanceGNF'];
    setState(() {
      _spinning = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
    });
  }

  Widget _outsideChip(String type, String label, {int? value, Color? dot}) {
    final selected = _betType == type && (value == null || _betValue == value);
    return ChoiceChip(
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot != null) ...[
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ],
          Text(label),
        ],
      ),
      selected: selected,
      onSelected: _spinning
          ? null
          : (_) => setState(() {
              _betType = type;
              _betValue = value;
            }),
      labelStyle: const TextStyle(fontSize: 12),
      visualDensity: VisualDensity.compact,
    );
  }

  @override
  Widget build(BuildContext context) {
    final wheelSize = math.min(300.0, MediaQuery.sizeOf(context).width - 72);
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('Roulette')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          CasinoBalanceBanner(
            balance: _balance,
            loading: _balanceLoading,
            onRefresh: _loadBalance,
          ),
          const SizedBox(height: 16),
          Center(
            child: SizedBox(
              width: wheelSize + 16,
              height: wheelSize + 16,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  AnimatedBuilder(
                    animation: _wheelController,
                    builder: (context, child) {
                      final angle = _rotationAnimation?.value ?? _rotation;
                      return Transform.rotate(angle: angle, child: child);
                    },
                    child: CustomPaint(
                      size: Size.square(wheelSize),
                      painter: const _RouletteWheelPainter(),
                    ),
                  ),
                  Positioned(
                    top: -2,
                    child: Icon(
                      Icons.arrow_drop_down,
                      size: 42,
                      color: Colors.amber.shade700,
                    ),
                  ),
                  if (_spinning)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'Tirage du serveur…',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (result != null) ...[
            CasinoResultCard(
              won: result['won'] == true,
              title: result['won'] == true
                  ? 'Numéro ${result['number']} — gagné'
                  : 'Numéro ${result['number']} — perdu',
              message:
                  'Votre pari : $_betLabel • '
                  '${_colorLabel(result['color'])}',
              payoutGNF: (result['payoutGNF'] as num?)?.toInt() ?? 0,
              netGNF: (result['netGNF'] as num?)?.toInt() ?? 0,
              newBalanceGNF: (result['newBalanceGNF'] as num?)?.toInt(),
            ),
            const SizedBox(height: 12),
          ],
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Pari sélectionné : $_betLabel',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _outsideChip(
                        'red',
                        'Rouge',
                        dot: const Color(0xFFC62828),
                      ),
                      _outsideChip(
                        'black',
                        'Noir',
                        dot: const Color(0xFF212121),
                      ),
                      _outsideChip('even', 'Pair'),
                      _outsideChip('odd', 'Impair'),
                      _outsideChip('low', 'Bas 1-18'),
                      _outsideChip('high', 'Haut 19-36'),
                      for (var dozen = 1; dozen <= 3; dozen++)
                        _outsideChip('dozen', 'Douzaine $dozen', value: dozen),
                      for (var column = 1; column <= 3; column++)
                        _outsideChip(
                          'column',
                          'Colonne $column',
                          value: column,
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Ou un numéro plein (paiement 36×)',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  const SizedBox(height: 8),
                  GridView.count(
                    crossAxisCount: 7,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 4,
                    crossAxisSpacing: 4,
                    childAspectRatio: 1.05,
                    children: [
                      for (var number = 0; number <= 36; number++)
                        _RouletteNumberButton(
                          number: number,
                          selected: _betType == 'number' && _betValue == number,
                          enabled: !_spinning,
                          onTap: () => setState(() {
                            _betType = 'number';
                            _betValue = number;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  CasinoBetPicker(
                    initialAmount: _amount,
                    enabled: !_spinning,
                    maxAmount: _balance,
                    onAmountChanged: (amount) => _amount = amount,
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton.icon(
                      onPressed: _spinning ? null : _spin,
                      icon: _spinning
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.casino),
                      label: Text(
                        _spinning ? 'La roue tourne…' : 'Lancer la roue',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Tirages effectués par le serveur. Jouez avec modération. '
            'Interdit aux moins de 18 ans.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: Colors.black45),
          ),
        ],
      ),
    );
  }

  String _colorLabel(dynamic color) {
    return switch (color) {
      'red' => 'rouge',
      'black' => 'noir',
      'green' => 'vert (zéro)',
      _ => '—',
    };
  }
}

class _RouletteNumberButton extends StatelessWidget {
  const _RouletteNumberButton({
    required this.number,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final int number;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final background = number == 0
        ? const Color(0xFF2E7D32)
        : _rouletteRedNumbers.contains(number)
        ? const Color(0xFFC62828)
        : const Color(0xFF212121);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: selected ? Colors.amber : Colors.transparent,
          width: 3,
        ),
      ),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: enabled ? onTap : null,
          child: Center(
            child: Text(
              '$number',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RouletteWheelPainter extends CustomPainter {
  const _RouletteWheelPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const sector = 2 * math.pi / 37;
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final wheelRadius = radius * 0.9;

    canvas.drawCircle(center, radius, Paint()..color = const Color(0xFFFFC107));
    canvas.drawCircle(
      center,
      radius * 0.97,
      Paint()..color = const Color(0xFF3E2723),
    );

    for (var number = 0; number <= 36; number++) {
      final start = -math.pi / 2 + number * sector;
      final color = number == 0
          ? const Color(0xFF2E7D32)
          : _rouletteRedNumbers.contains(number)
          ? const Color(0xFFC62828)
          : const Color(0xFF212121);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: wheelRadius),
        start,
        sector,
        true,
        Paint()..color = color,
      );

      final divider =
          center + Offset(math.cos(start), math.sin(start)) * wheelRadius;
      canvas.drawLine(
        center,
        divider,
        Paint()
          ..color = Colors.white24
          ..strokeWidth = 1,
      );

      final textAngle = start + sector / 2;
      final textPosition =
          center +
          Offset(math.cos(textAngle), math.sin(textAngle)) * wheelRadius * 0.78;
      final textPainter = TextPainter(
        text: TextSpan(
          text: '$number',
          style: TextStyle(
            color: Colors.white,
            fontSize: radius * 0.085,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(textPosition.dx, textPosition.dy);
      canvas.rotate(textAngle + math.pi / 2);
      textPainter.paint(
        canvas,
        Offset(-textPainter.width / 2, -textPainter.height / 2),
      );
      canvas.restore();
    }

    canvas.drawCircle(
      center,
      wheelRadius * 0.28,
      Paint()..color = const Color(0xFF4A148C),
    );
    canvas.drawCircle(
      center,
      wheelRadius * 0.22,
      Paint()..color = const Color(0xFFFFC107),
    );
    final logo = TextPainter(
      text: TextSpan(
        text: 'WL',
        style: TextStyle(
          color: const Color(0xFF4A148C),
          fontSize: radius * 0.13,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    logo.paint(canvas, center - Offset(logo.width / 2, logo.height / 2));
  }

  @override
  bool shouldRepaint(covariant _RouletteWheelPainter oldDelegate) => false;
}
