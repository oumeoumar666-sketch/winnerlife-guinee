import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

const Map<String, String> _slotEmojis = {
  'cerise': '🍒',
  'citron': '🍋',
  'cloche': '🔔',
  'etoile': '⭐',
  'sept': '7️⃣',
  'diamant': '💎',
};

const Map<String, String> _slotLabels = {
  'cerise': 'Cerise',
  'citron': 'Citron',
  'cloche': 'Cloche',
  'etoile': 'Étoile',
  'sept': 'Sept',
  'diamant': 'Diamant',
};

const List<String> _slotCodes = [
  'cerise',
  'citron',
  'cloche',
  'etoile',
  'sept',
  'diamant',
];

const Map<String, int> _slotTripleMultipliers = {
  'cerise': 4,
  'citron': 5,
  'cloche': 8,
  'etoile': 12,
  'sept': 25,
  'diamant': 50,
};

/// Machine à sous à trois rouleaux. Le tirage et le paiement sont calculés
/// côté serveur ; l'animation ne fait que révéler le résultat.
class SlotsScreen extends StatefulWidget {
  const SlotsScreen({super.key});

  @override
  State<SlotsScreen> createState() => _SlotsScreenState();
}

class _SlotsScreenState extends State<SlotsScreen> {
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();
  final math.Random _random = math.Random();

  int? _balance;
  bool _balanceLoading = true;
  bool _spinning = false;
  int _amount = 1000;
  List<String> _reels = ['cerise', 'citron', 'cloche'];
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _loadBalance();
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _balance = balance;
      _balanceLoading = false;
    });
  }

  Future<void> _animateReels(List<String> finalReels) async {
    for (var frame = 0; frame < 12; frame++) {
      if (!mounted) return;
      setState(() {
        _reels = [
          _slotCodes[_random.nextInt(_slotCodes.length)],
          _slotCodes[_random.nextInt(_slotCodes.length)],
          _slotCodes[_random.nextInt(_slotCodes.length)],
        ];
      });
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    for (var index = 0; index < 3; index++) {
      if (!mounted) return;
      setState(() {
        final next = [..._reels];
        next[index] = finalReels[index];
        _reels = next;
      });
      await Future<void>.delayed(const Duration(milliseconds: 220));
    }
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

    final key = _guard.keyFor('slots', '$_amount');
    final response = await ApiService.spinSlots(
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
    final rawSymbols = response['symbols'];
    final finalReels = rawSymbols is List
        ? rawSymbols
              .whereType<Map>()
              .map((symbol) => '${symbol['code'] ?? 'cerise'}')
              .toList()
        : <String>['cerise', 'citron', 'cloche'];
    if (finalReels.length != 3) {
      finalReels
        ..clear()
        ..addAll(['cerise', 'citron', 'cloche']);
    }

    await _animateReels(finalReels);
    if (!mounted) return;

    final newBalance = response['newBalanceGNF'];
    setState(() {
      _spinning = false;
      _result = response;
      _reels = finalReels;
      if (newBalance is num) _balance = newBalance.toInt();
    });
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
                    key: const Key('slots-settings-sheet'),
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
                          key: const Key('slots-settings-done'),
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

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final won = result?['won'] == true;

    return Scaffold(
      appBar: AppBar(title: const Text('Casino Slots')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
                    children: [
                      CasinoBalanceBanner(
                        balance: _balance,
                        loading: _balanceLoading,
                        onRefresh: _loadBalance,
                        compact: true,
                      ),
                      const SizedBox(height: 10),
                      _buildMachine(won: won),
                      if (result != null) ...[
                        const SizedBox(height: 10),
                        CasinoResultCard(
                          won: won,
                          title: won
                              ? 'Gagné ×${result['multiplier'] ?? 1}'
                              : 'Aucun gain cette fois',
                          message:
                              '${_reels.map((code) => _slotEmojis[code] ?? '🍒').join(' ')} '
                              '• ${_reels.map((code) => _slotLabels[code] ?? code).join(', ')}',
                          payoutGNF: (result['payoutGNF'] as num?)?.toInt() ?? 0,
                          netGNF: (result['netGNF'] as num?)?.toInt() ?? 0,
                          newBalanceGNF:
                              (result['newBalanceGNF'] as num?)?.toInt(),
                        ),
                      ],
                      const SizedBox(height: 12),
                      _buildPayTableCard(),
                      const SizedBox(height: 12),
                      const Text(
                        'Tirages effectués par le serveur. Jouez avec modération. '
                        'Interdit aux moins de 18 ans.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11, color: Colors.black45),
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

  Widget _buildMachine({required bool won}) {
    return Container(
      key: const Key('slots-reels'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1A1A2E), Color(0xFF16213E)],
        ),
        border: Border.all(color: won ? Colors.amber : AppColors.muted, width: 2),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.casino, color: Colors.amber, size: 20),
              const SizedBox(width: 8),
              const Text(
                'Machine à sous',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              Text(
                _spinning ? 'Tirage…' : 'Prêt',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (var index = 0; index < 3; index++) ...[
                if (index > 0) const SizedBox(width: 8),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    height: 96,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.amber.withValues(
                          alpha: _spinning ? 0.35 : 0.7,
                        ),
                        width: _spinning ? 1.4 : 1,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        _slotEmojis[_reels[index]] ?? '🍒',
                        style: const TextStyle(fontSize: 46),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _spinning
                ? 'Les rouleaux tournent côté serveur…'
                : 'Alignez trois symboles identiques',
            style: const TextStyle(color: Colors.white54, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildPayTableCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Table des gains',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final code in _slotCodes)
                  Chip(
                    label: Text(
                      '${_slotEmojis[code]} ×${_slotTripleMultipliers[code]}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                const Chip(
                  label: Text('🍒🍒 ×2', style: TextStyle(fontSize: 12)),
                  visualDensity: VisualDensity.compact,
                ),
                const Chip(
                  label: Text(
                    'Autre paire ×1',
                    style: TextStyle(fontSize: 12),
                  ),
                  visualDensity: VisualDensity.compact,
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
          keyPrefix: 'slots',
          onSelected: (value) => setState(() => _amount = value),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('slots-amount-button'),
              label: formatGnf(_amount),
              onTap: canConfigure ? _openBetSettings : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('slots-spin'),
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
                          const Icon(Icons.play_arrow_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _spinning
                              ? 'Les rouleaux tournent…'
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
}
