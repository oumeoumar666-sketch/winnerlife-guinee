import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

/// Limites du but dans la carte, en fractions de sa taille.
const double _goalLeft = 0.07;
const double _goalRight = 0.93;
const double _goalTop = 0.10;
const double _goalBottom = 0.74;

class _PenaltyZone {
  const _PenaltyZone({
    required this.code,
    required this.label,
    required this.multiplier,
    required this.col,
    required this.row,
  });

  final String code;
  final String label;
  final double multiplier;

  /// Colonne 0..2 (gauche → droite) et rangée 0 = haut, 1 = bas.
  final int col;
  final int row;
}

const List<_PenaltyZone> _fallbackPenaltyZones = [
  _PenaltyZone(
    code: 'leftHigh',
    label: 'Haut gauche',
    multiplier: 1.09,
    col: 0,
    row: 0,
  ),
  _PenaltyZone(
    code: 'centerHigh',
    label: 'Haut centre',
    multiplier: 1.09,
    col: 1,
    row: 0,
  ),
  _PenaltyZone(
    code: 'rightHigh',
    label: 'Haut droit',
    multiplier: 1.09,
    col: 2,
    row: 0,
  ),
  _PenaltyZone(
    code: 'leftLow',
    label: 'Bas gauche',
    multiplier: 1.2,
    col: 0,
    row: 1,
  ),
  _PenaltyZone(
    code: 'centerLow',
    label: 'Bas centre',
    multiplier: 1.26,
    col: 1,
    row: 1,
  ),
  _PenaltyZone(
    code: 'rightLow',
    label: 'Bas droit',
    multiplier: 1.2,
    col: 2,
    row: 1,
  ),
];

String _formatPenaltyMultiplier(double value) {
  final text = value.toStringAsFixed(2);
  return text
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '')
      .replaceAll('.', ',');
}

Map<String, _PenaltyZone> _zoneByCode(List<_PenaltyZone> zones) => {
  for (final zone in zones) zone.code: zone,
};

List<_PenaltyZone> _parseZones(dynamic raw) {
  if (raw is! List) return _fallbackPenaltyZones;
  final fallbackByCode = _zoneByCode(_fallbackPenaltyZones);
  final zones = <_PenaltyZone>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final code = '${item['code'] ?? ''}';
    final base = fallbackByCode[code];
    if (base == null) continue;
    final label = '${item['label'] ?? base.label}';
    final rawMultiplier = item['multiplier'];
    final multiplier = rawMultiplier is num && rawMultiplier > 0
        ? rawMultiplier.toDouble()
        : base.multiplier;
    zones.add(
      _PenaltyZone(
        code: code,
        label: label.isEmpty ? base.label : label,
        multiplier: multiplier,
        col: base.col,
        row: base.row,
      ),
    );
  }
  if (zones.length != _fallbackPenaltyZones.length) {
    return _fallbackPenaltyZones;
  }
  return zones;
}

/// Penalty Kick : six zones dans le but, gardien animé et tirage serveur.
/// Le joueur choisit sa zone, le serveur décide du plongeon du gardien.
class PenaltyScreen extends StatefulWidget {
  const PenaltyScreen({super.key});

  @override
  State<PenaltyScreen> createState() => _PenaltyScreenState();
}

class _PenaltyScreenState extends State<PenaltyScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _kickDuration = Duration(milliseconds: 850);

  late final AnimationController _kickController;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  List<_PenaltyZone> _zones = _fallbackPenaltyZones;
  int? _balance;
  bool _balanceLoading = true;
  bool _kicking = false;
  int _amount = 1000;
  String _selectedZone = 'centerLow';
  String? _activeTarget;
  String? _activeKeeper;
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _kickController = AnimationController(vsync: this, duration: _kickDuration);
    _loadBalance();
    _loadConfig();
  }

  @override
  void dispose() {
    _kickController.dispose();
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
    final penaltyConfig = response['penalty'];
    final raw = penaltyConfig is Map ? penaltyConfig['zones'] : null;
    final zones = _parseZones(raw);
    if (!mounted) return;
    setState(() {
      _zones = zones;
      if (!zones.any((zone) => zone.code == _selectedZone)) {
        _selectedZone = zones.first.code;
      }
    });
  }

  _PenaltyZone get _zone =>
      _zoneByCode(_zones)[_selectedZone] ?? _fallbackPenaltyZones[4];

  void _selectZone(String code) {
    if (_kicking || code == _selectedZone) return;
    _kickController.value = 0;
    setState(() {
      _selectedZone = code;
      _activeTarget = code;
      _activeKeeper = null;
      _result = null;
    });
  }

  Future<void> _openBetSettings() async {
    if (_kicking) return;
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
                    key: const Key('penalty-settings-sheet'),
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
                        enabled: !_kicking,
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
                          key: const Key('penalty-settings-done'),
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

  Future<void> _kick() async {
    if (_kicking) return;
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

    final zone = _zone;
    final key = _guard.keyFor('penalty', '$_amount|${zone.code}');
    _kickController.value = 0;
    setState(() {
      _kicking = true;
      _result = null;
      _activeTarget = zone.code;
      _activeKeeper = null;
    });

    final response = await ApiService.kickPenalty(
      amountGNF: _amount,
      zone: zone.code,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _kicking = false);
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    final target = '${response['zone'] ?? zone.code}';
    final keeper = '${response['keeperZone'] ?? target}';
    setState(() {
      _activeTarget = target;
      _activeKeeper = keeper;
    });
    _kickController.value = 0;
    await _kickController.forward();
    if (!mounted) return;

    final newBalance = response['newBalanceGNF'];
    setState(() {
      _kicking = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
    });
  }

  _PenaltyZone _zoneFor(String? code) {
    return _zoneByCode(_zones)[code] ??
        _zoneByCode(_fallbackPenaltyZones)[code] ??
        _fallbackPenaltyZones[4];
  }

  Widget _buildGoalCard() {
    final cardHeight = math.min(
      258.0,
      MediaQuery.sizeOf(context).width * 0.68,
    );
    final result = _result;
    final showResult = result != null && !_kicking;
    final goal = result?['goal'] == true;
    final zonesByCode = _zoneByCode(_zones);
    final targetCode = _activeTarget ?? _selectedZone;
    final keeperCode = _activeKeeper;

    return Container(
      key: const Key('penalty-goal'),
      height: cardHeight,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x3366BB6A)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Stack(
        children: [
          // 1. Terrain, filet et cadre du but (fond).
          const Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                key: Key('penalty-field'),
                painter: _PenaltyFieldPainter(),
                child: SizedBox.expand(),
              ),
            ),
          ),
          // 2. Zones cliquables au-dessus du terrain.
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                final goalX = _goalLeft * w;
                final goalY = _goalTop * h;
                final goalW = (_goalRight - _goalLeft) * w;
                final goalH = (_goalBottom - _goalTop) * h;
                final cellW = goalW / 3;
                final cellH = goalH / 2;
                return Stack(
                  children: [
                    for (final zone in _zones)
                      Positioned(
                        left: goalX + zone.col * cellW,
                        top: goalY + zone.row * cellH,
                        width: cellW,
                        height: cellH,
                        child: _PenaltyZoneButton(
                          key: Key('penalty-zone-${zone.code}'),
                          label: zone.label,
                          multiplier: zone.multiplier,
                          selected: _selectedZone == zone.code,
                          enabled: !_kicking,
                          onTap: () => _selectZone(zone.code),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          // 3. Gardien et ballon animés au-dessus des zones.
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _kickController,
                builder: (context, _) {
                  final t = _kickController.value;
                  return CustomPaint(
                    key: const Key('penalty-painter'),
                    painter: _PenaltyActionPainter(
                      targetZone: zonesByCode[targetCode],
                      keeperZone: keeperCode == null
                          ? null
                          : (zonesByCode[keeperCode] ??
                                _zoneByCode(_fallbackPenaltyZones)[keeperCode]),
                      ballProgress: Curves.easeOutCubic.transform(
                        (t / 0.62).clamp(0.0, 1.0),
                      ),
                      keeperProgress: Curves.easeOutCubic.transform(
                        (t / 0.58).clamp(0.0, 1.0),
                      ),
                      saved: showResult && result['saved'] == true,
                      showTrail: t > 0.02,
                    ),
                    child: const SizedBox.expand(),
                  );
                },
              ),
            ),
          ),
          if (showResult)
            Positioned(
              top: 4,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  key: const Key('penalty-badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    color: (goal ? AppColors.green : AppColors.red).withValues(
                      alpha: 0.92,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black45,
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Text(
                    goal ? 'BUT !' : 'ARRÊT !',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildResultCard(Map<String, dynamic> result) {
    final goal = result['goal'] == true;
    final multiplier = (result['multiplier'] as num?)?.toDouble() ?? 0;
    final zoneLabel = '${result['zoneLabel'] ?? _zoneFor('${result['zone']}').label}';
    final keeperLabel =
        '${result['keeperLabel'] ?? _zoneFor('${result['keeperZone']}').label}';
    return CasinoResultCard(
      key: const Key('penalty-result'),
      won: goal,
      title: goal
          ? 'But ! Gain ×${_formatPenaltyMultiplier(multiplier)}'
          : 'Arrêt du gardien',
      message: goal
          ? 'Tir ${zoneLabel.toLowerCase()} • le gardien a plongé '
                '${keeperLabel.toLowerCase()}.'
          : 'Le gardien a détourné ton tir ${zoneLabel.toLowerCase()}.',
      payoutGNF: (result['payoutGNF'] as num?)?.toInt() ?? 0,
      netGNF: (result['netGNF'] as num?)?.toInt() ?? 0,
      newBalanceGNF: (result['newBalanceGNF'] as num?)?.toInt(),
      accent: AppColors.green,
    );
  }

  Widget _buildMultiplierTable() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Zones et multiplicateurs',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final zone in _zones)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: AppColors.green.withValues(alpha: 0.10),
                      border: Border.all(
                        color: AppColors.green.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      '${zone.label} ×${_formatPenaltyMultiplier(zone.multiplier)}',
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
    final canConfigure = !_kicking;
    final zone = _zone;
    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canConfigure,
          maxAmount: _balance,
          keyPrefix: 'penalty',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('penalty-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('penalty-kick'),
                  onPressed: _kicking ? null : _kick,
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
                        if (_kicking)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.sports_soccer_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _kicking
                              ? 'Tir en cours…'
                              : 'Tirer · ${formatGnf(_amount)}',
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
          'Zone : ${zone.label} • gain ×${_formatPenaltyMultiplier(zone.multiplier)}',
          key: const Key('penalty-selected-zone'),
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
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('Penalty Kick')),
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
                  child: _buildGoalCard(),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    key: const Key('penalty-scroll'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      if (result != null) ...[
                        _buildResultCard(result),
                        const SizedBox(height: 8),
                      ],
                      _buildMultiplierTable(),
                      const SizedBox(height: 10),
                      const Text(
                        'Choisissez une zone dans le but puis tirez : le serveur '
                        'tire le plongeon du gardien. Un tir dans une autre zone '
                        'est un but. Jouez avec modération. Interdit aux moins de '
                        '18 ans.',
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

class _PenaltyZoneButton extends StatelessWidget {
  const _PenaltyZoneButton({
    super.key,
    required this.label,
    required this.multiplier,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final double multiplier;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(3),
      child: Material(
        color: selected
            ? const Color(0xFFFFD166).withValues(alpha: 0.2)
            : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? const Color(0xFFFFD166)
                    : Colors.white.withValues(alpha: 0.2),
                width: selected ? 1.8 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: selected ? Colors.white : Colors.white70,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '×${_formatPenaltyMultiplier(multiplier)}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    color: selected
                        ? const Color(0xFFFFD166)
                        : Colors.white54,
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

Offset _zoneCenterFor(_PenaltyZone zone, Size size) {
  final goalX = _goalLeft * size.width;
  final goalY = _goalTop * size.height;
  final goalW = (_goalRight - _goalLeft) * size.width;
  final goalH = (_goalBottom - _goalTop) * size.height;
  return Offset(
    goalX + (zone.col + 0.5) * goalW / 3,
    goalY + (zone.row + 0.5) * goalH / 2,
  );
}

/// Fond du but : pelouse, projecteurs, filet et cadre blanc.
class _PenaltyFieldPainter extends CustomPainter {
  const _PenaltyFieldPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final goal = Rect.fromLTRB(
      _goalLeft * w,
      _goalTop * h,
      _goalRight * w,
      _goalBottom * h,
    );

    // Pelouse du stade.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF071B14), Color(0xFF0F4A2B), Color(0xFF082D1B)],
          stops: [0, 0.62, 1],
        ).createShader(rect),
    );
    // Bandes de tonte.
    for (var i = 0; i < 5; i += 1) {
      if (i.isOdd) continue;
      canvas.drawRect(
        Rect.fromLTWH(0, h * (0.62 + i * 0.08), w, h * 0.08),
        Paint()..color = Colors.white.withValues(alpha: 0.025),
      );
    }
    // Projecteurs.
    final light = Offset(w * 0.5, 0);
    canvas.drawCircle(
      light,
      h * 0.85,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x2E9CFFC0), Color(0x009CFFC0)],
        ).createShader(Rect.fromCircle(center: light, radius: h * 0.85)),
    );

    // Filet.
    final netPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.17)
      ..strokeWidth = 1;
    for (var i = 1; i < 12; i += 1) {
      final x = goal.left + goal.width * i / 12;
      canvas.drawLine(Offset(x, goal.top), Offset(x, goal.bottom), netPaint);
    }
    for (var i = 1; i < 6; i += 1) {
      final y = goal.top + goal.height * i / 6;
      canvas.drawLine(Offset(goal.left, y), Offset(goal.right, y), netPaint);
    }
    // Léger fond sombre derrière le filet.
    canvas.drawRect(
      goal,
      Paint()..color = Colors.black.withValues(alpha: 0.14),
    );

    // Ligne de but et surface.
    canvas.drawLine(
      Offset(0, goal.bottom),
      Offset(w, goal.bottom),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.6)
        ..strokeWidth = 2.2,
    );
    final spot = Offset(w * 0.5, h * 0.88);
    canvas.drawCircle(
      spot,
      h * 0.014,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );

    // Poteaux et barre transversale.
    final frame = Paint()
      ..color = Colors.white
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(goal.topLeft, goal.topRight, frame);
    canvas.drawLine(goal.topLeft, goal.bottomLeft, frame);
    canvas.drawLine(goal.topRight, goal.bottomRight, frame);
  }

  @override
  bool shouldRepaint(covariant _PenaltyFieldPainter oldDelegate) => false;
}

/// Gardien plongeant et ballon animé vers la zone choisie.
class _PenaltyActionPainter extends CustomPainter {
  const _PenaltyActionPainter({
    required this.targetZone,
    required this.keeperZone,
    required this.ballProgress,
    required this.keeperProgress,
    required this.saved,
    required this.showTrail,
  });

  final _PenaltyZone? targetZone;
  final _PenaltyZone? keeperZone;
  final double ballProgress;
  final double keeperProgress;
  final bool saved;
  final bool showTrail;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final goal = Rect.fromLTRB(
      _goalLeft * w,
      _goalTop * h,
      _goalRight * w,
      _goalBottom * h,
    );
    final spot = Offset(w * 0.5, h * 0.88);

    // Gardien.
    final home = Offset(w * 0.5, goal.bottom - goal.height * 0.24);
    final keeperTarget = keeperZone == null
        ? home
        : _zoneCenterFor(keeperZone!, size);
    final keeperPos = Offset.lerp(home, keeperTarget, keeperProgress)!;
    final diving = keeperProgress > 0.05 && keeperZone != null;
    _paintKeeper(
      canvas,
      keeperPos,
      goal.height,
      diving ? (keeperTarget.dx - home.dx) : 0,
      diving,
    );

    // Ballon.
    final target = targetZone == null
        ? Offset(w * 0.5, goal.top + goal.height * 0.55)
        : _zoneCenterFor(targetZone!, size);
    var ballPos = Offset.lerp(spot, target, ballProgress)!;
    // Petit arc de trajectoire.
    ballPos = ballPos.translate(0, -math.sin(ballProgress * math.pi) * h * 0.03);
    if (saved && ballProgress >= 1) {
      ballPos = ballPos.translate(-w * 0.035, h * 0.055);
    }
    if (showTrail && ballProgress > 0.03) {
      final trail = Path()
        ..moveTo(spot.dx, spot.dy)
        ..quadraticBezierTo(
          (spot.dx + ballPos.dx) / 2,
          math.min(spot.dy, ballPos.dy) - h * 0.06,
          ballPos.dx,
          ballPos.dy,
        );
      canvas.drawPath(
        trail,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..color = Colors.white.withValues(alpha: 0.38),
      );
    }
    final ballRadius = math.max(6.5, h * 0.033);
    canvas.drawCircle(
      ballPos.translate(1, 2),
      ballRadius + 1.5,
      Paint()..color = Colors.black.withValues(alpha: 0.35),
    );
    canvas.drawCircle(ballPos, ballRadius, Paint()..color = Colors.white);
    canvas.drawCircle(
      ballPos,
      ballRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x33000000),
    );
    canvas.drawCircle(
      ballPos,
      ballRadius * 0.34,
      Paint()..color = const Color(0xFF1B1B1B),
    );
    for (var k = 0; k < 5; k += 1) {
      final angle = -math.pi / 2 + k * 2 * math.pi / 5;
      canvas.drawCircle(
        ballPos + Offset(math.cos(angle), math.sin(angle)) * ballRadius * 0.6,
        ballRadius * 0.14,
        Paint()..color = const Color(0xFF1B1B1B),
      );
    }
  }

  void _paintKeeper(
    Canvas canvas,
    Offset feetCenter,
    double goalHeight,
    double diveDx,
    bool diving,
  ) {
    final scale = (goalHeight / 150).clamp(0.8, 1.3);
    final lean = diving ? (diveDx >= 0 ? -0.38 : 0.38) : 0.0;
    canvas.save();
    canvas.translate(feetCenter.dx, feetCenter.dy);
    canvas.rotate(lean);
    canvas.scale(scale);

    final jersey = Paint()..color = const Color(0xFFFFD166);
    final shorts = Paint()..color = const Color(0xFF143B2A);
    final skin = Paint()..color = const Color(0xFF8D5524);
    final line = Paint()
      ..color = const Color(0xFFFFD166)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;

    // Jambes et chaussures.
    canvas.drawLine(const Offset(-6, 16), const Offset(-8, 31), line);
    canvas.drawLine(const Offset(6, 16), const Offset(8, 31), line);
    canvas.drawCircle(const Offset(-8, 32), 3.2, Paint()..color = const Color(0xFF10261A));
    canvas.drawCircle(const Offset(8, 32), 3.2, Paint()..color = const Color(0xFF10261A));
    // Short.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: const Offset(0, 13), width: 20, height: 14),
        const Radius.circular(4),
      ),
      shorts,
    );
    // Torse.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: const Offset(0, -3), width: 24, height: 26),
        const Radius.circular(7),
      ),
      jersey,
    );
    // Numéro dans le dos.
    canvas.drawCircle(const Offset(0, -3), 4, Paint()..color = const Color(0xFF143B2A));
    // Bras levés et gants.
    final spread = diving ? 15.0 : 19.0;
    canvas.drawLine(Offset(-10, -10), Offset(-spread, -24), line);
    canvas.drawLine(Offset(10, -10), Offset(spread, -24), line);
    canvas.drawCircle(Offset(-spread, -25), 4.6, Paint()..color = const Color(0xFFF5F5F5));
    canvas.drawCircle(Offset(spread, -25), 4.6, Paint()..color = const Color(0xFFF5F5F5));
    // Tête.
    canvas.drawCircle(const Offset(0, -21), 7, skin);
    canvas.drawArc(
      Rect.fromCircle(center: const Offset(0, -22), radius: 7),
      math.pi,
      math.pi,
      true,
      Paint()..color = const Color(0xFF1B1B1B),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PenaltyActionPainter oldDelegate) {
    return oldDelegate.targetZone?.code != targetZone?.code ||
        oldDelegate.keeperZone?.code != keeperZone?.code ||
        oldDelegate.ballProgress != ballProgress ||
        oldDelegate.keeperProgress != keeperProgress ||
        oldDelegate.saved != saved ||
        oldDelegate.showTrail != showTrail;
  }
}
