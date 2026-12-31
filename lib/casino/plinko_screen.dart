import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

const int _plinkoRows = 12;
const int _plinkoBuckets = 13;

const Map<String, List<double>> _fallbackPlinkoMultipliers = {
  'low': [3.0, 2.0, 1.5, 1.3, 1.0, 0.9, 0.8, 0.9, 1.0, 1.3, 1.5, 2.0, 3.0],
  'medium': [25, 10, 4, 2, 1.2, 0.5, 0.33, 0.5, 1.2, 2, 4, 10, 25],
  'high': [160, 22, 8, 2, 0.7, 0.2, 0.2, 0.2, 0.7, 2, 8, 22, 160],
};

const Map<String, String> _riskLabels = {
  'low': 'Faible',
  'medium': 'Modéré',
  'high': 'Élevé',
};

const List<Color> _bucketColors = [
  Color(0xFFE85D75),
  Color(0xFFF28C5B),
  Color(0xFFF2C14E),
  Color(0xFF7BD389),
  Color(0xFF4DD0E1),
  Color(0xFF7C9CFF),
  Color(0xFFFFD166),
  Color(0xFF7C9CFF),
  Color(0xFF4DD0E1),
  Color(0xFF7BD389),
  Color(0xFFF2C14E),
  Color(0xFFF28C5B),
  Color(0xFFE85D75),
];

List<double> _validMultipliers(dynamic raw, List<double> fallback) {
  if (raw is List && raw.length == _plinkoBuckets) {
    final values = raw.whereType<num>().map((value) => value.toDouble()).toList();
    if (values.length == _plinkoBuckets) return values;
  }
  return fallback;
}

String _formatMultiplier(double value) {
  if (value == value.roundToDouble()) return '${value.toInt()}';
  final text = value.toStringAsFixed(2);
  return text
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '')
      .replaceAll('.', ',');
}

/// Plinko : la bille traverse 12 rangées de picots avant de tomber dans une
/// des 13 cases. Le chemin et le gain sont tirés côté serveur ; l'écran anime
/// simplement la chute du chemin renvoyé.
class PlinkoScreen extends StatefulWidget {
  const PlinkoScreen({super.key});

  @override
  State<PlinkoScreen> createState() => _PlinkoScreenState();
}

class _PlinkoScreenState extends State<PlinkoScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _dropDuration = Duration(milliseconds: 1500);

  late final AnimationController _dropController;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  Map<String, List<double>> _tables = _fallbackPlinkoMultipliers;
  int? _balance;
  bool _balanceLoading = true;
  bool _dropping = false;
  int _amount = 1000;
  String _risk = 'medium';
  List<int> _activePath = const <int>[];
  Map<String, dynamic>? _result;
  final List<Map<String, dynamic>> _history = <Map<String, dynamic>>[];

  @override
  void initState() {
    super.initState();
    _dropController = AnimationController(vsync: this, duration: _dropDuration);
    _loadBalance();
    _loadConfig();
  }

  @override
  void dispose() {
    _dropController.dispose();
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
    final plinkoConfig = response['plinko'];
    final risks = plinkoConfig is Map ? plinkoConfig['risks'] : null;
    if (risks is! Map) return;
    setState(() {
      _tables = {
        for (final entry in _fallbackPlinkoMultipliers.entries)
          entry.key: _validMultipliers(risks[entry.key], entry.value),
      };
    });
  }

  List<double> get _multipliers =>
      _tables[_risk] ?? _fallbackPlinkoMultipliers['medium']!;

  void _selectRisk(String risk) {
    if (_dropping || risk == _risk) return;
    _dropController.reset();
    setState(() {
      _risk = risk;
      _result = null;
      _activePath = const <int>[];
    });
  }

  Future<void> _openBetSettings() async {
    if (_dropping) return;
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
                    key: const Key('plinko-settings-sheet'),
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
                              'Réglages du lancer',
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
                        enabled: !_dropping,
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
                          key: const Key('plinko-settings-done'),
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

  List<int> _parsePath(dynamic raw) {
    if (raw is List && raw.length == _plinkoRows) {
      final path = raw
          .whereType<num>()
          .map((step) => step.toInt() == 1 ? 1 : 0)
          .toList();
      if (path.length == _plinkoRows) return path;
    }
    return List<int>.filled(_plinkoRows, 0);
  }

  Future<void> _drop() async {
    if (_dropping) return;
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

    final key = _guard.keyFor('plinko', '$_amount|$_risk');
    setState(() {
      _dropping = true;
      _result = null;
    });

    final response = await ApiService.dropPlinko(
      amountGNF: _amount,
      risk: _risk,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _dropping = false);
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    final path = _parsePath(response['path']);
    _activePath = path;
    _dropController.value = 0;
    await _dropController.forward();
    if (!mounted) return;

    final newBalance = response['newBalanceGNF'];
    final multiplier = (response['multiplier'] as num?)?.toDouble() ?? 0;
    setState(() {
      _dropping = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
      _history.insert(0, {
        'multiplier': multiplier,
        'won': response['won'] == true,
      });
      if (_history.length > 10) _history.removeRange(10, _history.length);
    });
  }

  Widget _buildBoardCard(List<double> multipliers) {
    final boardHeight = math.min(
      352.0,
      MediaQuery.sizeOf(context).width * 0.9,
    );
    return Container(
      key: const Key('plinko-board'),
      height: boardHeight,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF082732), Color(0xFF0B3B46), Color(0xFF07131C)],
        ),
        border: Border.all(color: const Color(0x334DD0E1)),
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
          Row(
            children: [
              const Icon(Icons.account_tree_rounded, size: 18, color: Color(0xFF4DD0E1)),
              const SizedBox(width: 7),
              const Text(
                'Plinko',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                ),
              ),
              const Spacer(),
              Text(
                _dropping
                    ? 'Bille en chute…'
                    : 'Risque ${_riskLabels[_risk] ?? _risk}',
                style: const TextStyle(color: Colors.white60, fontSize: 11.5),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Expanded(
            child: AnimatedBuilder(
              animation: _dropController,
              builder: (context, _) {
                return CustomPaint(
                  key: const Key('plinko-painter'),
                  painter: _PlinkoBoardPainter(
                    multipliers: multipliers,
                    path: _activePath,
                    progress: _dropController.value,
                    landed: _result != null && !_dropping,
                  ),
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRiskSelector() {
    return Row(
      children: [
        const Text(
          'Risque',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(width: 8),
        for (final entry in _riskLabels.entries) ...[
          if (entry.key != 'low') const SizedBox(width: 6),
          Expanded(
            child: _PlinkoRiskButton(
              key: Key('plinko-risk-${entry.key}'),
              label: entry.value,
              selected: _risk == entry.key,
              enabled: !_dropping,
              onTap: () => _selectRisk(entry.key),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildResultCard(Map<String, dynamic> result) {
    final won = result['won'] == true;
    final bucket = (result['bucketIndex'] as num?)?.toInt() ?? 0;
    final multiplier = (result['multiplier'] as num?)?.toDouble() ?? 0;
    final risk = '${result['risk'] ?? _risk}';
    return CasinoResultCard(
      key: const Key('plinko-result'),
      won: won,
      title: won
          ? 'Gain ×${_formatMultiplier(multiplier)}'
          : 'Case ${bucket + 1} — perdu',
      message:
          'Bille tombée dans la case ${bucket + 1} sur 13 • '
          'risque ${_riskLabels[risk] ?? risk}',
      payoutGNF: (result['payoutGNF'] as num?)?.toInt() ?? 0,
      netGNF: (result['netGNF'] as num?)?.toInt() ?? 0,
      newBalanceGNF: (result['newBalanceGNF'] as num?)?.toInt(),
    );
  }

  Widget _buildHistoryStrip() {
    return Row(
      children: [
        const Icon(Icons.history_rounded, size: 16, color: AppColors.muted),
        const SizedBox(width: 6),
        const Text(
          'Derniers lancers',
          style: TextStyle(fontSize: 11, color: AppColors.muted),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 28,
            child: ListView.separated(
              key: const Key('plinko-history'),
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
                    '×${_formatMultiplier(multiplier)}',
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

  Widget _buildPayTable(List<double> multipliers) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Expanded(
                  child: Text(
                    'Table des gains',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '12 rangées • 13 cases',
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.muted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var index = 0; index < multipliers.length; index++)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: _bucketColors[index % _bucketColors.length]
                          .withValues(alpha: 0.14),
                      border: Border.all(
                        color: _bucketColors[index % _bucketColors.length]
                            .withValues(alpha: 0.55),
                      ),
                    ),
                    child: Text(
                      '×${_formatMultiplier(multipliers[index])}',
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
    final canConfigure = !_dropping;
    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canConfigure,
          maxAmount: _balance,
          keyPrefix: 'plinko',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('plinko-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('plinko-drop'),
                  onPressed: _dropping ? null : _drop,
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
                        if (_dropping)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.south_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _dropping
                              ? 'Bille en chute…'
                              : 'Lancer · ${formatGnf(_amount)}',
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
    final result = _result;
    final multipliers = _multipliers;

    return Scaffold(
      appBar: AppBar(title: const Text('Plinko')),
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
                  child: _buildBoardCard(multipliers),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    key: const Key('plinko-scroll'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      _buildRiskSelector(),
                      const SizedBox(height: 8),
                      if (result != null) ...[
                        _buildResultCard(result),
                        const SizedBox(height: 8),
                      ],
                      if (_history.isNotEmpty) ...[
                        _buildHistoryStrip(),
                        const SizedBox(height: 8),
                      ],
                      _buildPayTable(multipliers),
                      const SizedBox(height: 10),
                      const Text(
                        'Chaque bille suit un chemin tiré par le serveur '
                        '(12 déviations). Les multiplicateurs incluent la mise. '
                        'Jouez avec modération. Interdit aux moins de 18 ans.',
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

class _PlinkoRiskButton extends StatelessWidget {
  const _PlinkoRiskButton({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: selected
                ? const Color(0xFF4DD0E1).withValues(alpha: 0.16)
                : AppColors.surfaceHigh,
            border: Border.all(
              color: selected ? const Color(0xFF4DD0E1) : AppColors.border,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: enabled
                  ? (selected ? AppColors.cream : AppColors.cream.withValues(alpha: 0.8))
                  : AppColors.muted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Planche de Plinko dessinée : picots en triangle, 13 cases colorées avec
/// leur multiplicateur et bille animée le long du chemin renvoyé par le serveur.
class _PlinkoBoardPainter extends CustomPainter {
  const _PlinkoBoardPainter({
    required this.multipliers,
    required this.path,
    required this.progress,
    required this.landed,
  });

  final List<double> multipliers;
  final List<int> path;
  final double progress;
  final bool landed;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    const sidePad = 3.0;
    final bucketGap = 2.0;
    final bucketWidth = (w - sidePad * 2) / _plinkoBuckets;
    final bucketHeight = h * 0.13;
    final bucketTop = h - bucketHeight - 1;
    final fieldTop = h * 0.035;
    final fieldBottom = bucketTop - h * 0.035;

    double xFor(double u) => sidePad + u * bucketWidth;
    double rowY(int row) =>
        fieldTop + (fieldBottom - fieldTop) * (row / _plinkoRows);

    // Petites lumières d'ambiance derrière la grille.
    for (var i = 0; i < 5; i += 1) {
      final center = Offset(w * (0.12 + i * 0.19), h * (0.16 + (i % 2) * 0.24));
      canvas.drawCircle(
        center,
        h * 0.16,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF4DD0E1).withValues(alpha: 0.08),
              const Color(0x004DD0E1),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: h * 0.16)),
      );
    }

    // Picots : la rangée r contient r + 3 picots.
    final pegPaint = Paint()..color = const Color(0xFFBFF6FF);
    final pegGlow = Paint()..color = const Color(0x4466F0FF);
    for (var row = 0; row < _plinkoRows; row += 1) {
      final y = rowY(row);
      for (var m = 0; m <= row + 2; m += 1) {
        final u = 5.5 - row / 2 + m;
        final center = Offset(xFor(u), y);
        canvas.drawCircle(center, 3.6, pegGlow);
        canvas.drawCircle(center, 1.75, pegPaint);
      }
    }

    // Cases de score.
    for (var index = 0; index < _plinkoBuckets; index += 1) {
      final rect = Rect.fromLTWH(
        sidePad + index * bucketWidth + bucketGap / 2,
        bucketTop,
        bucketWidth - bucketGap,
        bucketHeight,
      );
      final rrect = RRect.fromRectAndCorners(
        rect,
        topLeft: const Radius.circular(4),
        topRight: const Radius.circular(4),
        bottomLeft: const Radius.circular(9),
        bottomRight: const Radius.circular(9),
      );
      final color = _bucketColors[index % _bucketColors.length];
      final isLanded =
          landed && path.length == _plinkoRows && _bucketIndex(path) == index;
      if (isLanded) {
        canvas.drawRRect(
          rrect.inflate(2),
          Paint()
            ..color = color
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
      canvas.drawRRect(
        rrect,
        Paint()..color = color.withValues(alpha: isLanded ? 1.0 : 0.82),
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isLanded ? 1.8 : 1
          ..color = Colors.white.withValues(alpha: isLanded ? 0.95 : 0.3),
      );

      final label = '×${_formatMultiplier(multipliers[index])}';
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 8,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: rect.width - 1);
      painter.paint(
        canvas,
        Offset(
          rect.center.dx - painter.width / 2,
          rect.center.dy - painter.height / 2,
        ),
      );
    }

    // Bille.
    final hasPath = path.length == _plinkoRows;
    Offset ball;
    if (hasPath && (progress > 0 || landed)) {
      final stageFloat = progress.clamp(0.0, 1.0) * _plinkoRows;
      final stage = stageFloat.floor().clamp(0, _plinkoRows - 1);
      final fraction = Curves.easeInOut.transform(stageFloat - stage);
      final start = _stagePosition(
        path,
        stage,
        fieldTop,
        fieldBottom,
        bucketTop,
        bucketHeight,
        rowY,
        xFor,
      );
      final end = _stagePosition(
        path,
        stage + 1,
        fieldTop,
        fieldBottom,
        bucketTop,
        bucketHeight,
        rowY,
        xFor,
      );
      ball = Offset.lerp(start, end, fraction)!;
    } else {
      ball = Offset(xFor(6.5), fieldTop - h * 0.024);
    }

    if (hasPath && (progress > 0 || landed)) {
      // Traînée courte derrière la bille.
      canvas.drawLine(
        ball.translate(0, -h * 0.018),
        ball,
        Paint()
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..color = const Color(0x55FFD166),
      );
      canvas.drawCircle(
        ball,
        11,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0x88FFD166),
              const Color(0x00FFD166),
            ],
          ).createShader(Rect.fromCircle(center: ball, radius: 11)),
      );
    }
    canvas.drawCircle(ball, 6.4, Paint()..color = const Color(0xFFFFD166));
    canvas.drawCircle(ball, 6.4, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.2..color = const Color(0xFFFFF3C4));
    canvas.drawCircle(
      ball - const Offset(1.8, 1.8),
      2.2,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );
  }

  static int _bucketIndex(List<int> path) =>
      path.fold(0, (sum, step) => sum + step);

  /// Position de la bille après `stage` déviations (0 à 12).
  Offset _stagePosition(
    List<int> path,
    int stage,
    double fieldTop,
    double fieldBottom,
    double bucketTop,
    double bucketHeight,
    double Function(int row) rowY,
    double Function(double u) xFor,
  ) {
    final clamped = stage.clamp(0, _plinkoRows);
    var rightMoves = 0;
    for (var index = 0; index < clamped && index < path.length; index += 1) {
      rightMoves += path[index];
    }
    final u = rightMoves + (_plinkoRows - clamped) / 2 + 0.5;
    final double y;
    if (clamped < _plinkoRows) {
      y = rowY(clamped);
    } else {
      y = bucketTop + bucketHeight * 0.34;
    }
    return Offset(xFor(u), y);
  }

  @override
  bool shouldRepaint(covariant _PlinkoBoardPainter oldDelegate) {
    return oldDelegate.multipliers != multipliers ||
        oldDelegate.path != path ||
        oldDelegate.progress != progress ||
        oldDelegate.landed != landed;
  }
}
