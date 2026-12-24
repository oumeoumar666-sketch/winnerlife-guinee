import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'football_logic.dart';
import 'football_style.dart';

/// Panier de sélections du coupon. Une seule sélection est gardée par match :
/// ajouter une autre cote du même match remplace la précédente. Le panier vit
/// le temps de la session de paris ; le serveur reste seul juge des cotes
/// réelles, du débit et du règlement.
class FootballComboCart extends ChangeNotifier {
  final Map<String, FootballComboSelection> _selections =
      <String, FootballComboSelection>{};

  /// Sélections dans leur ordre d'ajout.
  List<FootballComboSelection> get selections =>
      List<FootballComboSelection>.unmodifiable(_selections.values);

  int get count => _selections.length;
  bool get isEmpty => _selections.isEmpty;
  bool get isNotEmpty => _selections.isNotEmpty;
  bool get isFull => _selections.length >= footballComboMaxLegs;

  /// Cote estimée du combiné à partir des cotes affichées.
  double get odds =>
      footballComboOdds(_selections.values.map((selection) => selection.odds));

  bool get oddsTooHigh => odds > footballMaxComboOdds;

  FootballComboSelection? selectionForMatch(String matchId) =>
      _selections[matchId];

  /// Vrai si la sélection indiquée est déjà celle retenue pour ce match.
  bool selectionMatches(String matchId, String market, String selection) {
    final existing = _selections[matchId];
    return existing != null &&
        existing.market == market &&
        existing.selection == selection;
  }

  /// Ajoute la sélection ou remplace celle déjà choisie pour ce match.
  void add(FootballComboSelection selection) {
    if (!_selections.containsKey(selection.matchId) && isFull) return;
    _selections[selection.matchId] = selection;
    notifyListeners();
  }

  void remove(String matchId) {
    if (_selections.remove(matchId) != null) notifyListeners();
  }

  void clear() {
    if (_selections.isEmpty) return;
    _selections.clear();
    notifyListeners();
  }
}

/// Résultat d'une session de coupon : paris simples validés et/ou combiné.
class FootballSlipOutcome {
  const FootballSlipOutcome({
    this.singlesPlaced = 0,
    this.comboPlaced = false,
  });

  final int singlesPlaced;
  final bool comboPlaced;

  bool get isEmpty => singlesPlaced == 0 && !comboPlaced;
}

/// Bandeau récapitulatif du coupon en cours, partagé par la liste des matchs
/// et la fiche match. Toucher le bandeau ouvre la feuille « Mon combiné » /
/// « Mon coupon ».
class FootballComboCartBar extends StatelessWidget {
  const FootballComboCartBar({
    super.key,
    required this.cart,
    required this.onOpen,
  });

  final FootballComboCart cart;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final count = cart.count;
    final ready = count >= footballComboMinLegs && !cart.oddsTooHigh;
    final String hint;
    if (cart.oddsTooHigh) {
      hint =
          'Cote trop élevée (max ${formatFootballOdds(footballMaxComboOdds)}) '
          '· retirez une sélection';
    } else if (count < footballComboMinLegs) {
      final missing = footballComboMinLegs - count;
      hint =
          'Ajoutez encore $missing match${missing > 1 ? 's' : ''} pour parier';
    } else {
      hint =
          'Cote estimée ${formatFootballOdds(cart.odds)} · validez votre mise';
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('football-combo-bar'),
        borderRadius: BorderRadius.circular(18),
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.45)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.playlist_add_check_rounded,
                  color: AppColors.gold,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Combiné : $count sélection${count > 1 ? 's' : ''}',
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                ready ? 'Miser' : 'Voir',
                style: const TextStyle(
                  color: AppColors.gold,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.gold,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ouvre la feuille du coupon : chaque sélection peut être jouée en simple
/// (une mise par sélection) ou réunie en combiné (2 à 8 matchs, mise unique).
/// Renvoie `null` si le joueur ferme sans rien valider.
Future<FootballSlipOutcome?> showFootballComboSheet(
  BuildContext context, {
  required FootballComboCart cart,
  int? balanceGNF,
  ValueChanged<int>? onBalanceChanged,
}) {
  return showModalBottomSheet<FootballSlipOutcome>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _FootballComboSheet(
      cart: cart,
      balanceGNF: balanceGNF,
      onBalanceChanged: onBalanceChanged,
    ),
  );
}

class _FootballComboSheet extends StatefulWidget {
  const _FootballComboSheet({
    required this.cart,
    required this.balanceGNF,
    required this.onBalanceChanged,
  });

  final FootballComboCart cart;
  final int? balanceGNF;
  final ValueChanged<int>? onBalanceChanged;

  @override
  State<_FootballComboSheet> createState() => _FootballComboSheetState();
}

class _FootballComboSheetState extends State<_FootballComboSheet> {
  final CasinoIdempotencyGuard _comboGuard = CasinoIdempotencyGuard();
  final Map<String, CasinoIdempotencyGuard> _singleGuards = {};

  int _amount = 1000;
  String _mode = 'single';
  int? _balance;
  bool _placingCombo = false;
  String? _placingSingleId;
  int _singlesPlaced = 0;

  FootballComboCart get _cart => widget.cart;

  bool get _busy => _placingCombo || _placingSingleId != null;

  @override
  void initState() {
    super.initState();
    _balance = widget.balanceGNF;
    _mode = _cart.count >= footballComboMinLegs ? 'combo' : 'single';
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _close() {
    final outcome = _singlesPlaced > 0
        ? FootballSlipOutcome(singlesPlaced: _singlesPlaced)
        : null;
    Navigator.of(context).pop(outcome);
  }

  void _setBalance(int value) {
    _balance = value;
    widget.onBalanceChanged?.call(value);
  }

  void _useMaxBalance() {
    final balance = _balance;
    if (balance == null) return;
    final capped = balance > footballMaxStakeGNF
        ? footballMaxStakeGNF
        : balance;
    if (capped < footballMinStakeGNF) {
      _showMessage(
        'Solde insuffisant : mise minimale ${formatGnf(footballMinStakeGNF)}.',
      );
      return;
    }
    setState(() => _amount = capped);
  }

  Future<void> _placeCombo() async {
    if (_busy) return;
    final legs = _cart.selections;
    if (legs.length < footballComboMinLegs) {
      _showMessage(
        'Sélectionnez au moins $footballComboMinLegs matchs pour valider un '
        'combiné.',
      );
      return;
    }
    if (legs.length > footballComboMaxLegs) {
      _showMessage(
        'Un combiné accepte $footballComboMaxLegs sélections maximum.',
      );
      return;
    }
    if (!isValidFootballStake(_amount)) {
      _showMessage(
        'Mise invalide : choisissez un montant entre '
        '${formatGnf(footballMinStakeGNF)} et ${formatGnf(footballMaxStakeGNF)}.',
      );
      return;
    }
    final balance = _balance;
    if (balance != null && _amount > balance) {
      _showMessage(
        'Solde insuffisant : ${formatGnf(balance)} disponibles pour une mise '
        'de ${formatGnf(_amount)}.',
      );
      return;
    }
    if (footballComboOdds(legs.map((leg) => leg.odds)) > footballMaxComboOdds) {
      _showMessage(
        'Cote combinée trop élevée (maximum '
        '${formatFootballOdds(footballMaxComboOdds)}). Retirez une sélection.',
      );
      return;
    }
    if (!ApiService.isAuthenticated) {
      _showMessage('Connectez-vous pour parier.');
      return;
    }

    final fingerprint =
        'combo|${legs.map((leg) => '${leg.matchId}:${leg.market}:${leg.selection}').join(',')}|$_amount';
    final key = _comboGuard.keyFor('football', fingerprint);
    setState(() => _placingCombo = true);

    final response = await ApiService.placeFootballCombo(
      selections: legs
          .map((leg) => leg.toApiSelection())
          .toList(growable: false),
      amountGNF: _amount,
      idempotencyKey: key,
    );
    if (!mounted) return;

    if (response['success'] != true) {
      setState(() => _placingCombo = false);
      showCasinoError(context, response);
      return;
    }

    _comboGuard.reset();
    HapticFeedback.mediumImpact();
    final newBalance = response['newBalanceGNF'];
    if (newBalance is num) _setBalance(newBalance.toInt());
    Navigator.of(context).pop(
      FootballSlipOutcome(singlesPlaced: _singlesPlaced, comboPlaced: true),
    );
  }

  Future<void> _placeSingle(FootballComboSelection leg, int amount) async {
    if (_busy) return;
    if (!isValidFootballStake(amount)) {
      _showMessage(
        'Mise invalide : choisissez un montant entre '
        '${formatGnf(footballMinStakeGNF)} et ${formatGnf(footballMaxStakeGNF)}.',
      );
      return;
    }
    final balance = _balance;
    if (balance != null && amount > balance) {
      _showMessage(
        'Solde insuffisant : ${formatGnf(balance)} disponibles pour une mise '
        'de ${formatGnf(amount)}.',
      );
      return;
    }
    if (!ApiService.isAuthenticated) {
      _showMessage('Connectez-vous pour parier.');
      return;
    }

    final guard = _singleGuards.putIfAbsent(
      leg.matchId,
      CasinoIdempotencyGuard.new,
    );
    final key = guard.keyFor(
      'football',
      '${leg.matchId}|${leg.market}|${leg.selection}|$amount',
    );
    setState(() => _placingSingleId = leg.matchId);

    final response = await ApiService.placeFootballBet(
      matchId: leg.matchId,
      market: leg.market,
      selection: leg.selection,
      amountGNF: amount,
      idempotencyKey: key,
    );
    if (!mounted) return;

    if (response['success'] != true) {
      setState(() => _placingSingleId = null);
      showCasinoError(context, response);
      return;
    }

    guard.reset();
    _singleGuards.remove(leg.matchId);
    HapticFeedback.mediumImpact();
    final newBalance = response['newBalanceGNF'];
    if (newBalance is num) _setBalance(newBalance.toInt());
    _singlesPlaced += 1;
    _cart.remove(leg.matchId);
    if (!mounted) return;
    setState(() => _placingSingleId = null);
    if (_cart.isEmpty) {
      Navigator.of(context).pop(
        FootballSlipOutcome(singlesPlaced: _singlesPlaced),
      );
      return;
    }
    _showMessage(
      'Pari simple enregistré : ${leg.label} · ${formatGnf(amount)}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.88;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            color: AppColors.midnight,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: AppColors.border),
              left: BorderSide(color: AppColors.border),
              right: BorderSide(color: AppColors.border),
            ),
          ),
          child: SafeArea(
            top: false,
            child: ListenableBuilder(
              listenable: _cart,
              builder: (context, _) {
                final legs = _cart.selections;
                final comboMode = _mode == 'combo';
                final title = comboMode ? 'Mon combiné' : 'Mon coupon';
                final subtitle = legs.isEmpty
                    ? 'Aucune sélection'
                    : comboMode
                    ? '${legs.length} sélection'
                          '${legs.length > 1 ? 's' : ''} · une seule mise'
                    : '${legs.length} sélection'
                          '${legs.length > 1 ? 's' : ''} · une mise par pari';
                return Column(
                  key: const Key('football-combo-sheet'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 44,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.border,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 8, 4),
                      child: Row(
                        children: [
                          Icon(
                            comboMode
                                ? Icons.playlist_add_check_circle_rounded
                                : Icons.receipt_long_rounded,
                            color: AppColors.gold,
                            size: 24,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: const TextStyle(
                                    color: AppColors.cream,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                Text(
                                  subtitle,
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: const Key('football-combo-close'),
                            tooltip: 'Fermer',
                            onPressed: _busy ? null : _close,
                            icon: const Icon(
                              Icons.close_rounded,
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _modeSelector(),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                        children: [
                          if (legs.isEmpty)
                            const _EmptyCombo()
                          else if (comboMode) ...[
                            for (final leg in legs)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: _ComboLegCard(
                                  leg: leg,
                                  enabled: !_busy,
                                  onRemove: () => _cart.remove(leg.matchId),
                                ),
                              ),
                            ..._comboPanel(legs),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(
                                _balance == null
                                    ? 'Choisissez une mise pour chaque pari simple.'
                                    : 'Solde disponible : ${formatGnf(_balance)} · une mise par pari simple.',
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            for (final leg in legs)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _SingleCouponCard(
                                  leg: leg,
                                  balanceGNF: _balance,
                                  enabled: !_busy,
                                  placing: _placingSingleId == leg.matchId,
                                  onRemove: () => _cart.remove(leg.matchId),
                                  onPlace: (amount) => _placeSingle(leg, amount),
                                ),
                              ),
                            const Text(
                              'Chaque sélection est validée séparément comme '
                              'pari simple. Le serveur fige la cote et débite '
                              'la mise au moment de la validation ; le gain '
                              'est crédité au règlement du match.',
                              style: TextStyle(
                                color: AppColors.muted,
                                fontSize: 11,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _modeSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: _ModeButton(
                key: const Key('football-slip-mode-single'),
                label: 'Simple',
                icon: Icons.receipt_long_rounded,
                selected: _mode == 'single',
                onTap: _busy
                    ? null
                    : () => setState(() => _mode = 'single'),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _ModeButton(
                key: const Key('football-slip-mode-combo'),
                label: 'Combiné',
                icon: Icons.playlist_add_check_rounded,
                selected: _mode == 'combo',
                onTap: _busy
                    ? null
                    : () => setState(() => _mode = 'combo'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _comboPanel(List<FootballComboSelection> legs) {
    final amountValid = isValidFootballStake(_amount);
    final balance = _balance;
    final insufficient = balance != null && _amount > balance;
    final tooFew = legs.length < footballComboMinLegs;
    final odds = footballComboOdds(legs.map((leg) => leg.odds));
    final oddsTooHigh = odds > footballMaxComboOdds;
    final potential = amountValid && !tooFew && !oddsTooHigh
        ? footballPotentialPayoutGNF(_amount, odds)
        : 0;
    final canSubmit =
        !_busy && !tooFew && !oddsTooHigh && amountValid && !insufficient;

    String? blockingMessage;
    if (tooFew) {
      blockingMessage =
          'Ajoutez encore ${footballComboMinLegs - legs.length} sélection'
          '${footballComboMinLegs - legs.length > 1 ? 's' : ''} pour valider '
          'le combiné.';
    } else if (oddsTooHigh) {
      blockingMessage =
          'Cote combinée trop élevée (maximum '
          '${formatFootballOdds(footballMaxComboOdds)}). Retirez une sélection.';
    } else if (!amountValid) {
      blockingMessage =
          'Mise invalide : ${formatGnf(footballMinStakeGNF)} à '
          '${formatGnf(footballMaxStakeGNF)}.';
    } else if (insufficient) {
      blockingMessage =
          'Solde insuffisant : ${formatGnf(balance)} disponibles.';
    }

    return [
      const SizedBox(height: 4),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cote combinée estimée',
                    style: TextStyle(
                      color: AppColors.cream,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Le serveur fige la cote réelle à la validation.',
                    style: TextStyle(color: AppColors.muted, fontSize: 10.5),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              formatFootballOdds(odds),
              style: const TextStyle(
                color: AppColors.gold,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      const Text(
        'Toutes les sélections doivent gagner. Une sélection sur un match '
        'annulé compte à la cote 1,00 ; si toutes les sélections sont '
        'annulées, la mise est remboursée.',
        style: TextStyle(color: AppColors.muted, fontSize: 11, height: 1.4),
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(
            child: Text(
              balance == null
                  ? 'Choisissez une mise'
                  : 'Solde disponible : ${formatGnf(balance)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 11.5),
            ),
          ),
          if (balance != null && balance >= footballMinStakeGNF)
            TextButton.icon(
              onPressed: _busy ? null : _useMaxBalance,
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 15),
              label: const Text('Solde max'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.gold,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
        ],
      ),
      const SizedBox(height: 6),
      CasinoBetPicker(
        initialAmount: _amount,
        enabled: !_busy,
        maxAmount: balance,
        onAmountChanged: (value) => setState(() => _amount = value),
      ),
      if (blockingMessage != null) ...[
        const SizedBox(height: 8),
        Text(
          blockingMessage,
          style: const TextStyle(color: AppColors.red, fontSize: 11.5),
        ),
      ],
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Gain potentiel',
                    style: TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    canSubmit || (amountValid && !tooFew && !oddsTooHigh)
                        ? formatGnf(potential)
                        : '—',
                    style: const TextStyle(
                      color: AppColors.gold,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
            const Text(
              'mise comprise',
              style: TextStyle(color: AppColors.muted, fontSize: 10.5),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: canSubmit ? _placeCombo : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        child: _placingCombo
            ? const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFF21180A),
                    ),
                  ),
                  SizedBox(width: 10),
                  Text('Envoi du combiné…'),
                ],
              )
            : Text('Valider le combiné · ${formatGnf(_amount)}'),
      ),
    ];
  }
}

class _ModeButton extends StatelessWidget {
  const _ModeButton({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.gold : AppColors.muted;
    return Material(
      color: selected
          ? AppColors.gold.withValues(alpha: 0.14)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          height: 40,
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComboLegCard extends StatelessWidget {
  const _ComboLegCard({
    required this.leg,
    required this.enabled,
    required this.onRemove,
  });

  final FootballComboSelection leg;
  final bool enabled;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    FootballTeamLogo(
                      key: Key('football-combo-home-logo-${leg.matchId}'),
                      url: leg.homeTeamLogo,
                      sport: leg.sport,
                      size: 18,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        leg.matchTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    FootballTeamLogo(
                      key: Key('football-combo-away-logo-${leg.matchId}'),
                      url: leg.awayTeamLogo,
                      sport: leg.sport,
                      size: 18,
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  leg.label,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${footballMarketLabel(leg.market, sport: leg.sport)} · Cote '
                  '${formatFootballOdds(leg.odds)}',
                  style: const TextStyle(color: AppColors.muted, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            key: Key('football-combo-remove-${leg.matchId}'),
            tooltip: 'Retirer du combiné',
            onPressed: enabled
                ? () {
                    HapticFeedback.selectionClick();
                    onRemove();
                  }
                : null,
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

class _SingleCouponCard extends StatefulWidget {
  const _SingleCouponCard({
    required this.leg,
    required this.balanceGNF,
    required this.enabled,
    required this.placing,
    required this.onRemove,
    required this.onPlace,
  });

  final FootballComboSelection leg;
  final int? balanceGNF;
  final bool enabled;
  final bool placing;
  final VoidCallback onRemove;
  final ValueChanged<int> onPlace;

  @override
  State<_SingleCouponCard> createState() => _SingleCouponCardState();
}

class _SingleCouponCardState extends State<_SingleCouponCard> {
  late final TextEditingController _controller;
  int _amount = 1000;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '$_amount');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
    setState(() => _amount = int.tryParse(digits) ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final leg = widget.leg;
    final valid = isValidFootballStake(_amount);
    final balance = widget.balanceGNF;
    final insufficient = balance != null && _amount > balance;
    final potential = valid
        ? footballPotentialPayoutGNF(_amount, leg.odds)
        : 0;
    final canSubmit = valid && !insufficient && widget.enabled && !widget.placing;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: widget.placing
              ? AppColors.gold
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        FootballTeamLogo(
                          key: Key('football-single-home-logo-${leg.matchId}'),
                          url: leg.homeTeamLogo,
                          sport: leg.sport,
                          size: 18,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            leg.matchTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        FootballTeamLogo(
                          key: Key('football-single-away-logo-${leg.matchId}'),
                          url: leg.awayTeamLogo,
                          sport: leg.sport,
                          size: 18,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      leg.label,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${footballMarketLabel(leg.market, sport: leg.sport)} · Cote '
                      '${formatFootballOdds(leg.odds)}',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                key: Key('football-combo-remove-${leg.matchId}'),
                tooltip: 'Retirer du coupon',
                onPressed: widget.enabled
                    ? () {
                        HapticFeedback.selectionClick();
                        widget.onRemove();
                      }
                    : null,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: Key('football-single-amount-${leg.matchId}'),
                  controller: _controller,
                  enabled: widget.enabled && !widget.placing,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: _onChanged,
                  decoration: const InputDecoration(
                    labelText: 'Mise simple',
                    suffixText: 'GNF',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text(
                      'Gain potentiel',
                      style: TextStyle(color: AppColors.muted, fontSize: 10.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      valid ? formatGnf(potential) : '—',
                      style: const TextStyle(
                        color: AppColors.gold,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (!valid || insufficient) ...[
            const SizedBox(height: 6),
            Text(
              !valid
                  ? 'Mise invalide : ${formatGnf(footballMinStakeGNF)} à '
                        '${formatGnf(footballMaxStakeGNF)}.'
                  : 'Solde insuffisant : ${formatGnf(balance)} disponibles.',
              style: const TextStyle(color: AppColors.red, fontSize: 11),
            ),
          ],
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: Key('football-single-submit-${leg.matchId}'),
              onPressed: canSubmit ? () => widget.onPlace(_amount) : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(42),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              child: widget.placing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFF21180A),
                      ),
                    )
                  : Text('Valider le pari simple · ${formatGnf(_amount)}'),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyCombo extends StatelessWidget {
  const _EmptyCombo();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: const Column(
        children: [
          Icon(Icons.playlist_add_rounded, color: AppColors.muted, size: 28),
          SizedBox(height: 10),
          Text(
            'Votre coupon est vide. Touchez une cote (1, N ou 2) sur la liste '
            'des matchs pour l’ajouter, puis validez-le en simple ou en '
            'combiné (2 à 8 matchs).',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.muted, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}
