import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

const int _minesGridSize = 25;
const int _minesMin = 1;
const int _minesMax = 24;
const List<int> _minesPresets = [1, 3, 5, 8, 12, 24];

String _formatMinesMultiplier(num? value) {
  final multiplier = value?.toDouble() ?? 0;
  if (multiplier == multiplier.roundToDouble()) return '${multiplier.toInt()}';
  final text = multiplier.toStringAsFixed(2);
  return text
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '')
      .replaceAll('.', ',');
}

/// Mines : grille 5×5, nombre de mines choisi par le joueur. Les positions des
/// mines sont tirées et conservées côté serveur à l'ouverture de la manche ;
/// chaque case sûre augmentée est validée par le serveur, qui seul calcule le
/// multiplicateur et crédite le gain à l'encaissement.
class MinesScreen extends StatefulWidget {
  const MinesScreen({super.key});

  @override
  State<MinesScreen> createState() => _MinesScreenState();
}

class _MinesScreenState extends State<MinesScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final Animation<double> _pulseScale;
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();

  int? _balance;
  bool _balanceLoading = true;
  bool _restoring = true;
  bool _busy = false;
  int _amount = 1000;
  int _mines = 3;
  Map<String, dynamic>? _round;
  int? _pendingCell;
  int? _lastRevealedCell;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _pulseScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1,
          end: 1.14,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 40,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.14,
          end: 1,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 60,
      ),
    ]).animate(_pulseController);
    _restore();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // État dérivé de la manche renvoyée par le serveur
  // ---------------------------------------------------------------------

  String? get _status =>
      _round == null ? null : '${_round!['status'] ?? 'active'}';

  bool get _hasActiveRound => _status == 'active';

  bool get _hasFinishedRound => _status == 'won' || _status == 'lost';

  List<int> get _pickedCells {
    final raw = _round?['pickedCells'];
    if (raw is! List) return const <int>[];
    return raw.whereType<num>().map((value) => value.toInt()).toList();
  }

  int get _roundMines {
    final raw = _round?['mines'];
    return raw is num ? raw.toInt() : _mines;
  }

  int get _stakeGNF {
    final raw = _round?['stakeGNF'];
    return raw is num ? raw.toInt() : _amount;
  }

  int get _currentPayoutGNF {
    final raw = _round?['currentPayoutGNF'];
    return raw is num ? raw.toInt() : 0;
  }

  double? get _nextMultiplier {
    final raw = _round?['nextMultiplier'];
    return raw is num ? raw.toDouble() : null;
  }

  int get _nextPayoutGNF {
    final raw = _round?['nextPayoutGNF'];
    return raw is num ? raw.toInt() : 0;
  }

  List<int> get _minePositions {
    final raw = _round?['minePositions'];
    if (raw is! List) return const <int>[];
    return raw.whereType<num>().map((value) => value.toInt()).toList();
  }

  int? get _hitCell {
    final reveal = _round?['lastReveal'];
    if (reveal is Map && reveal['hitMine'] == true && reveal['cell'] is num) {
      return (reveal['cell'] as num).toInt();
    }
    return null;
  }

  // ---------------------------------------------------------------------
  // Chargement et actions serveur
  // ---------------------------------------------------------------------

  Future<void> _restore() async {
    final response = await ApiService.fetchActiveMinesRound();
    if (!mounted) return;
    if (response['success'] == true) {
      final round = response['round'];
      final balance = response['balanceGNF'];
      setState(() {
        _restoring = false;
        _balanceLoading = false;
        if (balance is num) _balance = balance.toInt();
        if (round is Map) {
          _round = Map<String, dynamic>.from(round);
          final mines = _round!['mines'];
          if (mines is num) _mines = mines.toInt();
          final lastReveal = _round!['lastReveal'];
          if (lastReveal is Map && lastReveal['cell'] is num) {
            _lastRevealedCell = (lastReveal['cell'] as num).toInt();
          }
        } else {
          _round = null;
        }
      });
      return;
    }
    // La manche n'a pas pu être relue : on garde au moins le solde à jour.
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _restoring = false;
      _balanceLoading = false;
      if (balance != null) _balance = balance;
    });
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      if (balance != null) _balance = balance;
      _balanceLoading = false;
    });
  }

  void _applyServerRound(Map<String, dynamic> response) {
    final balance = response['newBalanceGNF'];
    _round = response;
    if (balance is num) _balance = balance.toInt();
  }

  Future<void> _start() async {
    if (_busy || _restoring || _hasActiveRound) return;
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
    if (_mines < _minesMin || _mines > _minesMax) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Choisissez entre 1 et 24 mines.'),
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

    final key = _guard.keyFor('mines-start', '$_amount|$_mines');
    setState(() {
      _busy = true;
      _pendingCell = null;
      _lastRevealedCell = null;
    });

    final response = await ApiService.startMines(
      amountGNF: _amount,
      mines: _mines,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _busy = false);
      if (response['code'] == 'active_round_exists') {
        await _restore();
      }
      if (!mounted) return;
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    setState(() {
      _busy = false;
      _applyServerRound(response);
    });
  }

  Future<void> _reveal(int cell) async {
    final round = _round;
    if (round == null || _status != 'active' || _busy) return;
    if (_pickedCells.contains(cell)) return;
    final roundId = '${round['roundId']}';
    final key = _guard.keyFor('mines-reveal', '$roundId|$cell');
    setState(() {
      _busy = true;
      _pendingCell = cell;
    });

    final response = await ApiService.revealMinesCell(
      roundId: roundId,
      cell: cell,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() {
        _busy = false;
        _pendingCell = null;
      });
      final code = '${response['code'] ?? ''}';
      if (code == 'round_not_active' ||
          code == 'round_not_found' ||
          code == 'round_lost' ||
          code == 'cell_already_picked' ||
          code == 'active_round_exists') {
        await _restore();
      }
      if (!mounted) return;
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    setState(() {
      _busy = false;
      _pendingCell = null;
      _lastRevealedCell = cell;
      _applyServerRound(response);
    });
    _pulseController.forward(from: 0);
  }

  Future<void> _cashout() async {
    final round = _round;
    if (round == null || _status != 'active' || _busy) return;
    if (_pickedCells.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Révélez au moins une case avant d’encaisser.'),
        ),
      );
      return;
    }
    final roundId = '${round['roundId']}';
    final key = _guard.keyFor('mines-cashout', roundId);
    setState(() => _busy = true);

    final response = await ApiService.cashoutMines(
      roundId: roundId,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _busy = false);
      final code = '${response['code'] ?? ''}';
      if (code == 'round_lost' ||
          code == 'round_not_active' ||
          code == 'round_not_found') {
        await _restore();
      }
      if (!mounted) return;
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    setState(() {
      _busy = false;
      _pendingCell = null;
      _applyServerRound(response);
    });
  }

  // ---------------------------------------------------------------------
  // Réglages (mise + nombre de mines)
  // ---------------------------------------------------------------------

  Future<void> _openSettings() async {
    if (_busy || _restoring || _hasActiveRound) return;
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
            final localMines = _mines.clamp(_minesMin, _minesMax);
            final safeCells = _minesGridSize - localMines;
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
                    key: const Key('mines-settings-sheet'),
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
                              'Réglages de la manche',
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
                        enabled: !_busy,
                        initialAmount: _amount,
                        maxAmount: _balance,
                        onAmountChanged: (amount) {
                          if (mounted) setState(() => _amount = amount);
                          setSheetState(() {});
                        },
                      ),
                      const SizedBox(height: 14),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Expanded(
                            child: Text(
                              'Nombre de mines',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              '$localMines mines • $safeCells cases sûres',
                              key: const Key('mines-count-value'),
                              textAlign: TextAlign.end,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.gold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        key: const Key('mines-count-slider'),
                        value: localMines.toDouble(),
                        min: _minesMin.toDouble(),
                        max: _minesMax.toDouble(),
                        divisions: _minesMax - _minesMin,
                        label: '$localMines',
                        onChanged: _busy
                            ? null
                            : (value) {
                                final next = value.round();
                                if (mounted) setState(() => _mines = next);
                                setSheetState(() {});
                              },
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in _minesPresets)
                            ChoiceChip(
                              key: Key('mines-preset-$preset'),
                              label: Text('$preset'),
                              selected: localMines == preset,
                              onSelected: _busy
                                  ? null
                                  : (_) {
                                      if (mounted) {
                                        setState(() => _mines = preset);
                                      }
                                      setSheetState(() {});
                                    },
                              labelStyle: const TextStyle(fontSize: 12),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Plus il y a de mines, plus chaque case sûre paie. '
                        'Rendement théorique ≈ 97 % par manche.',
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.35,
                          color: AppColors.muted,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: FilledButton(
                          key: const Key('mines-settings-done'),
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

  // ---------------------------------------------------------------------
  // Grille et tuiles
  // ---------------------------------------------------------------------

  Widget _buildTile(int index) {
    final status = _status;
    final picked = _pickedCells.contains(index);
    final mines = _minePositions;
    final isMine = (status == 'lost') && mines.contains(index);
    final isHit = isMine && _hitCell == index;
    final pending = _pendingCell == index;
    final canTap = status == 'active' && !_busy && !picked;

    Color top;
    Color bottom;
    Color border;
    Widget child;

    if (picked) {
      top = const Color(0xFF1B6B63);
      bottom = const Color(0xFF0E403C);
      border = const Color(0xFF4DD0C1);
      child = const Icon(
        Icons.diamond,
        color: Color(0xFF6EF3E2),
        size: 24,
        semanticLabel: 'Case sûre',
      );
    } else if (isMine) {
      top = isHit ? const Color(0xFFB3261E) : const Color(0xFF4A1A22);
      bottom = isHit ? const Color(0xFF7F1D1D) : const Color(0xFF2B1016);
      border = isHit ? const Color(0xFFFFB4AB) : const Color(0xFFFF6B81);
      child = _MineGlyph(
        color: isHit ? const Color(0xFFFFE29A) : const Color(0xFFFF9AA8),
        spark: isHit,
      );
    } else if (pending) {
      top = const Color(0xFF2A2140);
      bottom = const Color(0xFF1B142C);
      border = AppColors.gold;
      child = const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else {
      top = const Color(0xFF2B2242);
      bottom = const Color(0xFF1A1329);
      border = Colors.white.withValues(alpha: 0.10);
      child = Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xFFE85D75).withValues(alpha: 0.55),
        ),
      );
    }

    final disabled = !canTap;
    Widget tile = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [top, bottom],
        ),
        border: Border.all(color: border, width: isHit || picked ? 1.6 : 1),
        boxShadow: picked || isHit
            ? [
                BoxShadow(
                  color: border.withValues(alpha: 0.28),
                  blurRadius: 8,
                  spreadRadius: 0.5,
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: Key('mines-cell-$index'),
          onTap: canTap ? () => _reveal(index) : null,
          borderRadius: BorderRadius.circular(12),
          child: Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: KeyedSubtree(
                key: ValueKey('tile-$index-$picked-$isMine-$pending'),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );

    if (index == _lastRevealedCell && (picked || isHit)) {
      tile = ScaleTransition(scale: _pulseScale, child: tile);
    }

    return Semantics(
      button: canTap,
      enabled: !disabled,
      label: 'Case ${index + 1}',
      child: tile,
    );
  }

  Widget _buildBoard() {
    final boardHeight = math.min(
      352.0,
      MediaQuery.sizeOf(context).width * 0.9,
    );
    final status = _status;
    final pickedCount = _pickedCells.length;
    final String statusLabel;
    if (status == 'active') {
      statusLabel =
          '×${_formatMinesMultiplier(_round?['multiplier'])} • $pickedCount '
          'case${pickedCount == 1 ? '' : 's'}';
    } else if (status == 'won') {
      statusLabel = 'Gain encaissé';
    } else if (status == 'lost') {
      statusLabel = 'Mine touchée';
    } else {
      statusLabel = '5×5 • $_mines mine${_mines > 1 ? 's' : ''}';
    }

    return Container(
      key: const Key('mines-board'),
      height: boardHeight,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1E1230), Color(0xFF2A1026), Color(0xFF0D0A18)],
        ),
        border: Border.all(color: const Color(0x33E85D75)),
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
              const Icon(
                Icons.grid_view_rounded,
                size: 18,
                color: Color(0xFFE85D75),
              ),
              const SizedBox(width: 7),
              const Text(
                'Mines',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                ),
              ),
              const Spacer(),
              Text(
                statusLabel,
                key: const Key('mines-board-status'),
                style: const TextStyle(color: Colors.white60, fontSize: 11.5),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final side = math.min(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                return Center(
                  child: SizedBox(
                    width: side,
                    height: side,
                    child: GridView.builder(
                      padding: EdgeInsets.zero,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 5,
                            mainAxisSpacing: 5,
                            crossAxisSpacing: 5,
                          ),
                      itemCount: _minesGridSize,
                      itemBuilder: (context, index) => _buildTile(index),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Cartes d'information (zone défilable)
  // ---------------------------------------------------------------------

  Widget _buildResultCard(Map<String, dynamic> round) {
    final won = round['status'] == 'won';
    final mines = _roundMines;
    final picks = _pickedCells.length;
    final safeTotal = _minesGridSize - mines;
    final hit = _hitCell;
    final multiplier = (round['multiplier'] as num?)?.toDouble() ?? 0;
    final String title;
    final String message;
    if (won) {
      title = picks >= safeTotal
          ? 'Grille terminée ! Gain ×${_formatMinesMultiplier(multiplier)}'
          : 'Gain encaissé ×${_formatMinesMultiplier(multiplier)}';
      message =
          '$picks case${picks > 1 ? 's' : ''} sûre${picks > 1 ? 's' : ''} '
          'révélée${picks > 1 ? 's' : ''} sur $safeTotal.';
    } else {
      title = 'Mine touchée !';
      message = hit == null
          ? 'La mise est perdue. Les $mines mines sont maintenant visibles.'
          : 'La case ${hit + 1} cachait une mine. Les $mines mines sont '
                'maintenant visibles.';
    }
    return CasinoResultCard(
      key: const Key('mines-result'),
      won: won,
      title: title,
      message: message,
      payoutGNF: (round['payoutGNF'] as num?)?.toInt() ?? 0,
      netGNF: (round['netGNF'] as num?)?.toInt() ?? 0,
      newBalanceGNF: (round['newBalanceGNF'] as num?)?.toInt(),
      accent: const Color(0xFFE85D75),
    );
  }

  Widget _buildProgressCard() {
    final multiplier = (_round?['multiplier'] as num?)?.toDouble() ?? 1;
    final next = _nextMultiplier;
    final picks = _pickedCells.length;
    final safeTotal = _minesGridSize - _roundMines;
    return Container(
      key: const Key('mines-progress'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: AppColors.surfaceHigh,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.trending_up_rounded,
                size: 16,
                color: AppColors.green,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Multiplicateur actuel ×${_formatMinesMultiplier(multiplier)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                '$picks / $safeTotal cases sûres',
                style: const TextStyle(fontSize: 11, color: AppColors.muted),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            next == null
                ? 'Toutes les cases sûres sont révélées : encaissez votre gain.'
                : 'Prochaine case sûre : ×${_formatMinesMultiplier(next)} '
                      'pour ${formatGnf(_nextPayoutGNF)}. Une mine et la mise '
                      'est perdue.',
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHelpCard() {
    return Card(
      key: const Key('mines-help'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: AppColors.gold),
                SizedBox(width: 6),
                Text(
                  'Comment jouer',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Choisissez votre mise et le nombre de mines '
              '($_minesPresetsLabel), puis lancez une manche. Les mines sont '
              'placées côté serveur. Chaque case sûre augmente le '
              'multiplicateur ; encaissez à tout moment après au moins une '
              'case. Si vous touchez une mine, la mise est perdue.',
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const String _minesPresetsLabel = '1 à 24';

  // ---------------------------------------------------------------------
  // Dock bas
  // ---------------------------------------------------------------------

  Widget _buildActiveDock() {
    final picks = _pickedCells.length;
    final canCashout = !_busy && picks > 0;
    final roundMines = _roundMines;
    return CasinoDock(
      children: [
        Row(
          children: [
            Expanded(
              flex: 5,
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: AppColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'MISE',
                      style: TextStyle(
                        fontSize: 8.5,
                        letterSpacing: 0.8,
                        color: AppColors.muted,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${formatGnf(_stakeGNF)} • $roundMines mine'
                        '${roundMines > 1 ? 's' : ''}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppColors.cream,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 7,
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('mines-cashout'),
                  onPressed: canCashout ? _cashout : null,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_busy)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            picks > 0
                                ? Icons.payments_rounded
                                : Icons.touch_app_rounded,
                            size: 20,
                          ),
                        const SizedBox(width: 6),
                        Text(
                          _busy
                              ? 'Encaissement…'
                              : picks > 0
                              ? 'Encaisser · +${formatGnf(_currentPayoutGNF)}'
                              : 'Choisissez une case',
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
        const Text(
          'Touchez une case pour la révéler — le serveur décide de son contenu.',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 10.5,
            color: AppColors.muted,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildIdleDock() {
    final canConfigure = !_busy && !_restoring;
    return CasinoDock(
      children: [
        CasinoQuickStakeBar(
          amount: _amount,
          enabled: canConfigure,
          maxAmount: _balance,
          keyPrefix: 'mines',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('mines-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('mines-start'),
                  onPressed: canConfigure ? _start : null,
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
                        if (_busy)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.play_arrow_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _busy
                              ? 'Ouverture…'
                              : 'Jouer · ${formatGnf(_amount)}',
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

  // ---------------------------------------------------------------------
  // Construction de l'écran
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final round = _round;

    return Scaffold(
      appBar: AppBar(title: const Text('Mines')),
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
                  child: _buildBoard(),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    key: const Key('mines-scroll'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    children: [
                      if (round != null && _hasFinishedRound) ...[
                        _buildResultCard(round),
                        const SizedBox(height: 8),
                      ] else if (_hasActiveRound) ...[
                        _buildProgressCard(),
                        const SizedBox(height: 8),
                      ] else ...[
                        _buildHelpCard(),
                        const SizedBox(height: 8),
                      ],
                      const Text(
                        'Les mines sont placées au hasard (RNG cryptographique) '
                        'à l’ouverture de la manche et ne quittent jamais le '
                        'serveur tant que vous jouez. Les multiplicateurs '
                        'incluent la mise. Jouez avec modération. Interdit aux '
                        'moins de 18 ans.',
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
                if (_hasActiveRound) _buildActiveDock() else _buildIdleDock(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Petite mine dessinée (pas d'emoji dans les icônes Material) : sphère sombre
/// et pointes dorées, avec une étincelle quand c'est la case qui explose.
class _MineGlyph extends StatelessWidget {
  const _MineGlyph({required this.color, this.spark = false});

  final Color color;
  final bool spark;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size.square(28),
      painter: _MineGlyphPainter(color: color, spark: spark),
    );
  }
}

class _MineGlyphPainter extends CustomPainter {
  const _MineGlyphPainter({required this.color, required this.spark});

  final Color color;
  final bool spark;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.26;
    final spike = Paint()
      ..color = color
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    for (var k = 0; k < 8; k += 1) {
      final angle = k * math.pi / 4;
      final direction = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        center + direction * radius * 0.8,
        center + direction * radius * 1.55,
        spike,
      );
    }
    canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF241820));
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = color,
    );
    canvas.drawCircle(
      center - Offset(radius * 0.32, radius * 0.32),
      radius * 0.28,
      Paint()..color = Colors.white.withValues(alpha: 0.7),
    );
    if (spark) {
      final sparkPaint = Paint()
        ..color = const Color(0xFFFFE29A)
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        center + Offset(radius * 1.25, -radius * 1.7),
        center + Offset(radius * 1.7, -radius * 2.15),
        sparkPaint,
      );
      canvas.drawLine(
        center + Offset(-radius * 1.25, -radius * 1.7),
        center + Offset(-radius * 1.7, -radius * 2.15),
        sparkPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MineGlyphPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.spark != spark;
  }
}
