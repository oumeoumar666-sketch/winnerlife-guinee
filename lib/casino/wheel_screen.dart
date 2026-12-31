import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

/// Même table que le serveur (`WHEEL_SEGMENTS` dans `backend/src/casino.js`).
const List<double> _fallbackWheelSegments = [
  0,
  1.1,
  0,
  1.5,
  0,
  2,
  0,
  1.1,
  0,
  5,
  0,
  1.1,
  0,
  1.5,
  1.1,
  3,
  0,
  1.1,
  0,
  2,
  0,
  1.5,
  0,
  1.1,
];

String _formatWheelMultiplier(double value) {
  if (value == value.roundToDouble()) return '${value.toInt()}';
  final text = value.toStringAsFixed(2);
  return text
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '')
      .replaceAll('.', ',');
}

Color _wheelSegmentColor(double multiplier) {
  if (multiplier <= 0) return const Color(0xFF2C2344);
  if (multiplier >= 5) return const Color(0xFFFFC857);
  if (multiplier >= 3) return const Color(0xFFE8792E);
  if (multiplier >= 2) return const Color(0xFF8E4FD8);
  if (multiplier >= 1.5) return const Color(0xFF3D6FD6);
  return const Color(0xFF1F8A8A);
}

/// Roue de la fortune à 24 segments. Le serveur tire l'index gagnant et calcule
/// le gain ; l'écran fait tourner la roue jusqu'à ce segment.
class WheelScreen extends StatefulWidget {
  const WheelScreen({super.key});

  @override
  State<WheelScreen> createState() => _WheelScreenState();
}

class _WheelScreenState extends State<WheelScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _spinDuration = Duration(milliseconds: 3800);
  static const double _twoPi = 2 * math.pi;

  late final AnimationController _wheelController;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  List<double> _segments = _fallbackWheelSegments;
  int? _balance;
  bool _balanceLoading = true;
  bool _spinning = false;
  int _amount = 1000;
  double _rotation = 0;
  double _startRotation = 0;
  double _endRotation = 0;
  Map<String, dynamic>? _result;
  final List<Map<String, dynamic>> _history = <Map<String, dynamic>>[];

  @override
  void initState() {
    super.initState();
    _wheelController = AnimationController(
      vsync: this,
      duration: _spinDuration,
    );
    _loadBalance();
    _loadConfig();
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

  Future<void> _loadConfig() async {
    final response = await ApiService.fetchCasinoConfig();
    if (!mounted) return;
    final wheelConfig = response['wheel'];
    final raw = wheelConfig is Map ? wheelConfig['segments'] : null;
    if (raw is List && raw.isNotEmpty) {
      final segments = raw
          .whereType<num>()
          .map((value) => value.toDouble())
          .toList();
      if (segments.length == raw.length) {
        setState(() => _segments = segments);
      }
    }
  }

  double get _sector => _twoPi / _segments.length;

  double get _currentAngle {
    if (!_spinning) return _rotation;
    final t = Curves.easeOutQuart.transform(_wheelController.value);
    return _startRotation + (_endRotation - _startRotation) * t;
  }

  Future<void> _openBetSettings() async {
    if (_spinning) return;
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
                    key: const Key('wheel-settings-sheet'),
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
                        enabled: !_spinning,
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
                          key: const Key('wheel-settings-done'),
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

    final key = _guard.keyFor('wheel', '$_amount');
    setState(() {
      _spinning = true;
      _result = null;
    });

    final response = await ApiService.spinWheel(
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
    final segmentCount = _segments.length;
    final rawIndex = (response['index'] as num?)?.toInt() ?? 0;
    final index = rawIndex.clamp(0, segmentCount - 1);
    final target = -(index + 0.5) * _sector;
    final current = _rotation % _twoPi;
    final delta = (target - current) % _twoPi;

    _startRotation = _rotation;
    _endRotation = _rotation + _twoPi * 6 + delta;
    _wheelController.value = 0;
    await _wheelController.forward();
    if (!mounted) return;

    final multiplier = (response['multiplier'] as num?)?.toDouble() ?? 0;
    final newBalance = response['newBalanceGNF'];
    setState(() {
      _rotation = _endRotation % _twoPi;
      _spinning = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
      _history.insert(0, {
        'multiplier': multiplier,
        'won': response['won'] == true,
      });
      if (_history.length > 12) _history.removeRange(12, _history.length);
    });
  }

  Widget _buildWheelCard(double wheelSize) {
    final result = _result;
    final multiplier = (result?['multiplier'] as num?)?.toDouble();
    final hasResult = result != null && !_spinning;

    return Container(
      key: const Key('wheel-board'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const RadialGradient(
          center: Alignment(0, -0.45),
          radius: 1.2,
          colors: [Color(0xFF2D1652), Color(0xFF170B2E), Color(0xFF0C0718)],
          stops: [0.0, 0.62, 1.0],
        ),
        border: Border.all(color: const Color(0x33FFB74D)),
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
            width: wheelSize + 12,
            height: wheelSize + 16,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: AnimatedBuilder(
                    animation: _wheelController,
                    builder: (context, _) {
                      return CustomPaint(
                        key: const Key('wheel-painter'),
                        size: Size.square(wheelSize),
                        painter: _FortuneWheelPainter(
                          segments: _segments,
                          rotation: _currentAngle,
                        ),
                      );
                    },
                  ),
                ),
                Positioned(
                  top: 0,
                  child: CustomPaint(
                    size: const Size(20, 24),
                    painter: _WheelPointerPainter(),
                  ),
                ),
                // Moyeu central : dernier gain ou logo.
                Container(
                  width: wheelSize * 0.25,
                  height: wheelSize * 0.25,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF1B102E),
                    border: Border.all(color: const Color(0xFFFFD166), width: 2),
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
                        hasResult && multiplier != null
                            ? '×${_formatWheelMultiplier(multiplier)}'
                            : 'WL',
                        key: const Key('wheel-center-label'),
                        style: TextStyle(
                          color: hasResult && multiplier != null && multiplier > 0
                              ? const Color(0xFFFFD166)
                              : Colors.white70,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _spinning
                ? 'La roue tourne côté serveur…'
                : result != null
                ? 'Segment ${((result['index'] as num?)?.toInt() ?? 0) + 1}'
                      ' sur ${_segments.length} • '
                      '×${_formatWheelMultiplier(multiplier ?? 0)}'
                : 'Touchez Tourner pour lancer la roue',
            style: const TextStyle(color: Colors.white60, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildResultCard(Map<String, dynamic> result) {
    final won = result['won'] == true;
    final multiplier = (result['multiplier'] as num?)?.toDouble() ?? 0;
    final index = (result['index'] as num?)?.toInt() ?? 0;
    return CasinoResultCard(
      key: const Key('wheel-result'),
      won: won,
      title: won
          ? 'Gain ×${_formatWheelMultiplier(multiplier)}'
          : 'Perdu — segment ×0',
      message:
          'La roue s’est arrêtée sur le segment ${index + 1} sur '
          '${_segments.length}.',
      payoutGNF: (result['payoutGNF'] as num?)?.toInt() ?? 0,
      netGNF: (result['netGNF'] as num?)?.toInt() ?? 0,
      newBalanceGNF: (result['newBalanceGNF'] as num?)?.toInt(),
      accent: const Color(0xFFFFB74D),
    );
  }

  Widget _buildHistoryStrip() {
    return Row(
      children: [
        const Icon(Icons.history_rounded, size: 16, color: AppColors.muted),
        const SizedBox(width: 6),
        const Text(
          'Derniers tours',
          style: TextStyle(fontSize: 11, color: AppColors.muted),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 28,
            child: ListView.separated(
              key: const Key('wheel-history'),
              scrollDirection: Axis.horizontal,
              itemCount: _history.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final entry = _history[index];
                final won = entry['won'] == true;
                final multiplier = (entry['multiplier'] as num?)?.toDouble() ?? 0;
                return Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: (won ? AppColors.green : AppColors.red).withValues(
                      alpha: 0.14,
                    ),
                    border: Border.all(
                      color: (won ? AppColors.green : AppColors.red).withValues(
                        alpha: 0.4,
                      ),
                    ),
                  ),
                  child: Text(
                    '×${_formatWheelMultiplier(multiplier)}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: won ? AppColors.green : AppColors.red,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPayTable() {
    final counts = <double, int>{};
    for (final multiplier in _segments) {
      counts[multiplier] = (counts[multiplier] ?? 0) + 1;
    }
    final order = counts.keys.toList()..sort();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Segments de la roue',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final multiplier in order)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: _wheelSegmentColor(
                        multiplier,
                      ).withValues(alpha: 0.18),
                      border: Border.all(
                        color: _wheelSegmentColor(
                          multiplier,
                        ).withValues(alpha: 0.6),
                      ),
                    ),
                    child: Text(
                      multiplier <= 0
                          ? '×0 • ${counts[multiplier]} segments'
                          : '×${_formatWheelMultiplier(multiplier)} • '
                                '${counts[multiplier]}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.cream,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDock() {
    final canConfigure = !_spinning;
    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canConfigure,
          maxAmount: _balance,
          keyPrefix: 'wheel',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('wheel-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('wheel-spin'),
                  onPressed: _spinning ? null : _spin,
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
                        if (_spinning)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.refresh_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _spinning
                              ? 'La roue tourne…'
                              : 'Tourner · ${formatGnf(_amount)}',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final wheelSize = math.min(228.0, screenWidth - 118).clamp(168.0, 228.0);
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('Roue de la fortune')),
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
                    key: const Key('wheel-scroll'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      if (result != null) ...[
                        _buildResultCard(result),
                        const SizedBox(height: 8),
                      ],
                      if (_history.isNotEmpty) ...[
                        _buildHistoryStrip(),
                        const SizedBox(height: 8),
                      ],
                      _buildPayTable(),
                      const SizedBox(height: 10),
                      const Text(
                        'Un seul tirage par tour, effectué par le serveur. Les '
                        'multiplicateurs incluent la mise. Jouez avec modération. '
                        'Interdit aux moins de 18 ans.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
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
}

/// Roue de la fortune : 24 quartiers colorés selon le multiplicateur.
class _FortuneWheelPainter extends CustomPainter {
  const _FortuneWheelPainter({
    required this.segments,
    required this.rotation,
  });

  final List<double> segments;
  final double rotation;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.47;
    final count = segments.length;
    final sector = 2 * math.pi / count;

    // Halo extérieur.
    canvas.drawCircle(
      center,
      radius * 1.16,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFB74D).withValues(alpha: 0.22),
            const Color(0x00FFB74D),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 1.16)),
    );

    // Quartiers.
    final wheelRect = Rect.fromCircle(center: center, radius: radius);
    for (var index = 0; index < count; index += 1) {
      final start = -math.pi / 2 + rotation + index * sector;
      final multiplier = segments[index];
      canvas.drawArc(
        wheelRect,
        start,
        sector + 0.012,
        true,
        Paint()..color = _wheelSegmentColor(multiplier),
      );
    }

    // Séparateurs.
    final divider = Paint()
      ..color = Colors.black.withValues(alpha: 0.28)
      ..strokeWidth = 1.1;
    for (var index = 0; index < count; index += 1) {
      final angle = -math.pi / 2 + rotation + index * sector;
      canvas.drawLine(
        center + Offset(math.cos(angle), math.sin(angle)) * radius * 0.26,
        center + Offset(math.cos(angle), math.sin(angle)) * radius,
        divider,
      );
    }

    // Étiquettes tangentielles près de la jante.
    for (var index = 0; index < count; index += 1) {
      final multiplier = segments[index];
      final angle = -math.pi / 2 + rotation + (index + 0.5) * sector;
      final label = multiplier <= 0
          ? '×0'
          : '×${_formatWheelMultiplier(multiplier)}';
      final textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: multiplier >= 5
                ? const Color(0xFF3B2600)
                : Colors.white,
            fontSize: 8.6,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angle);
      canvas.translate(radius * 0.76, 0);
      canvas.rotate(math.pi / 2);
      textPainter.paint(
        canvas,
        Offset(-textPainter.width / 2, -textPainter.height / 2),
      );
      canvas.restore();
    }

    // Jante dorée et petites lumières.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..color = const Color(0xFFFFD166),
    );
    canvas.drawCircle(
      center,
      radius - 4,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.25),
    );
    for (var index = 0; index < count; index += 1) {
      final angle = -math.pi / 2 + rotation + index * sector;
      final point =
          center + Offset(math.cos(angle), math.sin(angle)) * radius;
      canvas.drawCircle(
        point,
        index.isEven ? 2.5 : 1.8,
        Paint()..color = index.isEven ? Colors.white : const Color(0xFFFFF3C4),
      );
    }

    // Ombre intérieure du moyeu.
    canvas.drawCircle(
      center,
      radius * 0.28,
      Paint()..color = const Color(0x33000000),
    );
  }

  @override
  bool shouldRepaint(covariant _FortuneWheelPainter oldDelegate) {
    return oldDelegate.rotation != rotation ||
        oldDelegate.segments != segments;
  }
}

class _WheelPointerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2, size.height)
      ..lineTo(0, 2)
      ..quadraticBezierTo(size.width / 2, -2, size.width, 2)
      ..close();
    canvas.drawShadow(path, Colors.black, 4, true);
    canvas.drawPath(path, Paint()..color = const Color(0xFFFFD166));
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFFFFF3C4),
    );
  }

  @override
  bool shouldRepaint(covariant _WheelPointerPainter oldDelegate) => false;
}
