import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'competition_identity.dart';
import 'football_combo_sheet.dart';
import 'football_logic.dart';
import 'football_style.dart';

/// Fiche d'un match de football : cotes proposées par le serveur, coupon de
/// mise et résultat. Le joueur ne choisit que le marché, la sélection et la
/// mise ; le serveur fige la cote, débite et règle les gains.
///
/// Quand un panier de combiné est fourni, chaque cote choisie peut aussi être
/// ajoutée au combiné en cours (une seule sélection par match).
class FootballMatchScreen extends StatefulWidget {
  const FootballMatchScreen({super.key, required this.match, this.cart});

  /// Match déjà chargé par la liste ; la fiche le rafraîchit dès l'ouverture.
  final FootballMatch match;

  /// Panier de combiné partagé avec la liste des matchs (optionnel).
  final FootballComboCart? cart;

  @override
  State<FootballMatchScreen> createState() => _FootballMatchScreenState();
}

class _FootballMatchScreenState extends State<FootballMatchScreen>
    with WidgetsBindingObserver {
  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();
  final ScrollController _scrollController = ScrollController();

  /// Rafraîchissement silencieux de la fiche : le serveur ferme les paris au
  /// coup d'envoi et crédite le gain au règlement, sans action du joueur.
  static const Duration refreshInterval = Duration(seconds: 20);

  late FootballMatch _match;
  Timer? _ticker;
  Timer? _refreshTimer;
  bool _refreshing = false;
  bool _wasBettingOpen = false;
  int? _balance;
  bool _loadingBalance = true;
  String? _error;
  String? _selectedMarket;
  String? _selectedSelection;
  int _amount = 1000;
  bool _placing = false;
  FootballBet? _placedBet;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _match = widget.match;
    _wasBettingOpen = _match.isBettingOpenAt(DateTime.now());
    _loadBalance();
    _refreshMatch();
    // Le compte à rebours et la fermeture des paris dépendent de l'heure :
    // un rafraîchissement régulier de l'affichage suffit, sans appel réseau.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      final openNow = _match.isBettingOpenAt(now);
      if (_wasBettingOpen && !openNow) {
        // Le coup d'envoi vient d'être atteint : on demande l'état serveur.
        _wasBettingOpen = false;
        _refreshMatch(silent: true);
      } else if (openNow) {
        _wasBettingOpen = true;
      }
      if (_match.isOpen || _match.isClosed) setState(() {});
    });
    _refreshTimer = Timer.periodic(
      refreshInterval,
      (_) => _refreshMatch(silent: true),
    );
    widget.cart?.addListener(_onCartChanged);
  }

  /// Le panier de combiné peut changer depuis la feuille « Mon combiné » ou la
  /// fiche elle-même : le bouton « Ajouter / Retirer du combiné » se met à jour.
  void _onCartChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.cart?.removeListener(_onCartChanged);
    _scrollController.dispose();
    _ticker?.cancel();
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshAll();
    }
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      if (balance != null) _balance = balance;
      _loadingBalance = false;
    });
  }

  Future<void> _refreshMatch({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final response = await ApiService.fetchFootballMatch(_match.id);
      if (!mounted) return;
      if (response['success'] == true) {
        final updated = footballMatchFromResponse(response);
        if (updated != null) {
          setState(() {
            _match = updated;
            if (!silent || _error != null) _error = null;
          });
        }
        return;
      }
      // Un rafraîchissement silencieux ne masque pas une fiche déjà affichée.
      if (silent && _error == null) return;
      setState(() {
        _error = '${response['error'] ?? 'Match introuvable.'}';
      });
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([_loadBalance(), _refreshMatch()]);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Ajoute la cote choisie au combiné en cours (ou remplace la sélection déjà
  /// retenue pour ce match : une seule sélection par match).
  void _addToCombo(FootballSelectionOption option) {
    final cart = widget.cart;
    if (cart == null) return;
    final existing = cart.selectionForMatch(_match.id);
    if (existing == null && cart.isFull) {
      _showMessage(
        'Un combiné accepte $footballComboMaxLegs sélections maximum.',
      );
      return;
    }
    if (!_match.isBettingOpenAt(DateTime.now())) {
      _showMessage('Les paris sont fermés pour ce match.');
      return;
    }
    cart.add(FootballComboSelection.fromMatch(_match, option));
    HapticFeedback.selectionClick();
    final count = cart.count;
    final ready = count >= footballComboMinLegs && !cart.oddsTooHigh;
    final String message;
    if (cart.oddsTooHigh) {
      message =
          'Sélection ajoutée : cote combinée trop élevée '
          '(maximum ${formatFootballOdds(footballMaxComboOdds)}).';
    } else if (!ready) {
      final missing = footballComboMinLegs - count;
      message =
          'Sélection ajoutée au combiné ($count). Ajoutez encore $missing '
          'match${missing > 1 ? 's' : ''}.';
    } else {
      message =
          'Sélection ajoutée au combiné ($count) · cote estimée '
          '${formatFootballOdds(cart.odds)}.';
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(label: 'Voir', onPressed: _openComboSheet),
        ),
      );
  }

  void _removeFromCombo() {
    final cart = widget.cart;
    if (cart == null) return;
    cart.remove(_match.id);
    HapticFeedback.selectionClick();
    _showMessage('Sélection retirée du combiné.');
  }

  Future<void> _openComboSheet() async {
    final cart = widget.cart;
    if (cart == null || cart.isEmpty) return;
    final outcome = await showFootballComboSheet(
      context,
      cart: cart,
      balanceGNF: _balance,
      onBalanceChanged: (value) {
        if (mounted) setState(() => _balance = value);
      },
    );
    if (!mounted || outcome == null || outcome.isEmpty) return;
    if (outcome.comboPlaced) cart.clear();
    HapticFeedback.lightImpact();
    final String message;
    if (outcome.comboPlaced && outcome.singlesPlaced == 0) {
      message = 'Combiné enregistré. Retrouvez-le dans « Mes paris ».';
    } else if (outcome.comboPlaced) {
      final plural = outcome.singlesPlaced > 1;
      message =
          'Combiné et ${outcome.singlesPlaced} pari'
          '${plural ? 's' : ''} simple${plural ? 's' : ''} enregistrés. '
          'Retrouvez-les dans « Mes paris ».';
    } else {
      final plural = outcome.singlesPlaced > 1;
      message =
          '${outcome.singlesPlaced} pari${plural ? 's' : ''} simple'
          '${plural ? 's' : ''} enregistré${plural ? 's' : ''}. '
          'Retrouvez-${plural ? 'les' : 'le'} dans « Mes paris ».';
    }
    _showMessage(message);
    _refreshMatch(silent: true);
  }

  /// Renseigne la mise maximale possible avec le solde connu et les plafonds.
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

  Future<void> _placeBet(FootballSelectionOption? option) async {
    if (_placing) return;
    if (option == null) {
      _showMessage('Choisissez d’abord une cote pour votre pari.');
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
    if (!ApiService.isAuthenticated) {
      _showMessage('Connectez-vous pour parier.');
      return;
    }
    if (!_match.isBettingOpenAt(DateTime.now())) {
      _showMessage('Les paris sont fermés pour ce match.');
      await _refreshMatch();
      return;
    }

    final market = option.market;
    final selection = option.selection;
    final key = _guard.keyFor(
      'football',
      '${_match.id}|$market|$selection|$_amount',
    );
    setState(() {
      _placing = true;
      _error = null;
    });

    final response = await ApiService.placeFootballBet(
      matchId: _match.id,
      market: market,
      selection: selection,
      amountGNF: _amount,
      idempotencyKey: key,
    );
    if (!mounted) return;

    if (response['success'] != true) {
      setState(() => _placing = false);
      showCasinoError(context, response);
      final code = response['code'];
      if (code == 'betting_closed' ||
          code == 'match_not_found' ||
          code == 'market_disabled' ||
          code == 'invalid_state') {
        await _refreshMatch();
      }
      return;
    }

    _guard.reset();
    HapticFeedback.lightImpact();
    final updatedMatch = footballMatchFromResponse(response);
    final placed = FootballBet.fromJson(response['bet']);
    final newBalance = response['newBalanceGNF'];
    setState(() {
      _placing = false;
      if (placed != null) _placedBet = placed;
      if (updatedMatch != null) _match = updatedMatch;
      if (newBalance is num) _balance = newBalance.toInt();
      _selectedMarket = null;
      _selectedSelection = null;
      _error = null;
    });
    // La confirmation « Pari enregistré » s'affiche en haut de la fiche : on y
    // revient pour qu'elle soit visible sans avoir à remonter la liste.
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = footballMarketSections(_match);
    FootballSelectionOption? selectedOption;
    String? selectedMarket;
    for (final section in sections) {
      if (section.market != _selectedMarket) continue;
      for (final option in section.options) {
        if (option.selection == _selectedSelection) {
          selectedOption = option;
          selectedMarket = section.market;
          break;
        }
      }
    }
    final option = selectedOption;
    final market = selectedMarket;
    final bettingOpen = _match.isBettingOpenAt(DateTime.now());
    final placed = _placedBet;
    final cart = widget.cart;

    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Match'),
        actions: [
          if (cart != null)
            ListenableBuilder(
              listenable: cart,
              builder: (context, _) {
                final count = cart.count;
                return IconButton(
                  key: const Key('football-combo-open'),
                  tooltip: 'Mon combiné ($count)',
                  onPressed: count == 0 ? null : _openComboSheet,
                  icon: Badge(
                    isLabelVisible: count > 0,
                    label: Text('$count'),
                    backgroundColor: AppColors.gold,
                    textColor: AppColors.midnight,
                    child: Icon(
                      Icons.playlist_add_check_rounded,
                      color: count == 0 ? AppColors.muted : AppColors.gold,
                    ),
                  ),
                );
              },
            ),
          IconButton(
            onPressed: () {
              setState(() => _error = null);
              _refreshAll();
            },
            tooltip: 'Rafraîchir',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      // Le bandeau du combiné reste visible en bas de la fiche, même quand la
      // liste des marchés est défilée.
      bottomNavigationBar: cart == null
          ? null
          : ListenableBuilder(
              listenable: cart,
              builder: (context, _) {
                if (cart.isEmpty) return const SizedBox.shrink();
                return SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                    child: FootballComboCartBar(
                      cart: cart,
                      onOpen: _openComboSheet,
                    ),
                  ),
                );
              },
            ),
      body: RefreshIndicator(
        onRefresh: _refreshAll,
        color: AppColors.gold,
        backgroundColor: AppColors.surface,
        child: ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 32),
          children: [
            CasinoBalanceBanner(
              balance: _balance,
              loading: _loadingBalance && _balance == null,
              onRefresh: _refreshAll,
            ),
            const SizedBox(height: 16),
            _MatchHeader(match: _match),
            if (_error != null) ...[
              const SizedBox(height: 12),
              _InlineError(
                message: _error!,
                onRetry: () {
                  setState(() => _error = null);
                  _refreshMatch();
                },
              ),
            ],
            if (placed != null) ...[
              const SizedBox(height: 14),
              _BetPlacedCard(bet: placed, balanceGNF: _balance),
            ],
            const SizedBox(height: 16),
            if (bettingOpen)
              ..._bettingPanel(
                sections: sections,
                market: market,
                option: option,
              )
            else
              _ClosedPanel(match: _match),
            const SizedBox(height: 14),
            const Text(
              'La cote est figée sur votre pari au moment de la validation. '
              'La mise est débitée immédiatement ; le gain (mise comprise) est '
              'crédité par le serveur au règlement du match. Si le match est '
              'annulé, les mises en attente sont remboursées. Handicap ou '
              'total sur la ligne : remboursé (cote 1,00). Pour un combiné, '
              'toutes les sélections actives doivent gagner ; une sélection '
              'annulée ou remboursée compte à la cote 1,00.',
              style: TextStyle(
                color: AppColors.muted,
                fontSize: 11,
                height: 1.45,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _bettingPanel({
    required List<FootballMarketSection> sections,
    required String? market,
    required FootballSelectionOption? option,
  }) {
    final amountValid = isValidFootballStake(_amount);
    final balance = _balance;
    final insufficient = balance != null && _amount > balance;
    final potential = option == null || !amountValid
        ? 0
        : footballPotentialPayoutGNF(_amount, option.odds);
    final canSubmit =
        option != null && amountValid && !insufficient && !_placing;
    final cart = widget.cart;
    final existingLeg = cart?.selectionForMatch(_match.id);
    final sameAsExisting =
        existingLeg != null &&
        option != null &&
        existingLeg.market == option.market &&
        existingLeg.selection == option.selection;
    final comboFull = cart != null && existingLeg == null && cart.isFull;
    final canAddToCombo =
        cart != null && option != null && !_placing && !comboFull;

    return [
      const Row(
        children: [
          Expanded(
            child: Text(
              'Choisissez votre pari',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 17,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.3,
              ),
            ),
          ),
          Text(
            'Cotes serveur',
            style: TextStyle(color: AppColors.muted, fontSize: 11),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (sections.isEmpty)
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: const Text(
            'Aucun marché n’est ouvert pour ce match.',
            style: TextStyle(color: AppColors.muted, fontSize: 12.5),
          ),
        )
      else
        for (final section in sections) ...[
          _MarketSectionCard(
            section: section,
            selectedMarket: market,
            selectedSelection: option?.selection,
            enabled: !_placing,
            onSelect: (selection) {
              setState(() {
                _selectedMarket = section.market;
                _selectedSelection = selection;
              });
            },
          ),
          const SizedBox(height: 12),
        ],
      const SizedBox(height: 4),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: option == null
                ? AppColors.border
                : AppColors.gold.withValues(alpha: 0.4),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Votre pari',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.surfaceHigh,
                borderRadius: BorderRadius.circular(12),
              ),
              child: option == null
                  ? const Text(
                      'Touchez une cote ci-dessus pour sélectionner votre '
                      'pari.',
                      style: TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    )
                  : Row(
                      children: [
                        Expanded(
                          child: Text(
                            option.label,
                            style: const TextStyle(
                              color: AppColors.cream,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              height: 1.25,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          formatFootballOdds(option.odds),
                          style: const TextStyle(
                            color: AppColors.gold,
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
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
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                if (balance != null && balance >= footballMinStakeGNF)
                  TextButton.icon(
                    onPressed: _placing ? null : _useMaxBalance,
                    icon: const Icon(
                      Icons.account_balance_wallet_outlined,
                      size: 15,
                    ),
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
              enabled: !_placing,
              maxAmount: balance,
              onAmountChanged: (value) => setState(() => _amount = value),
            ),
            if (!amountValid) ...[
              const SizedBox(height: 6),
              Text(
                'Mise invalide : ${formatGnf(footballMinStakeGNF)} à '
                '${formatGnf(footballMaxStakeGNF)}.',
                style: const TextStyle(color: AppColors.red, fontSize: 11.5),
              ),
            ] else if (insufficient) ...[
              const SizedBox(height: 6),
              Text(
                'Solde insuffisant : ${formatGnf(balance)} disponibles.',
                style: const TextStyle(color: AppColors.red, fontSize: 11.5),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.surfaceHigh,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Gain potentiel',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          option == null || !amountValid
                              ? '—'
                              : formatGnf(potential),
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
              onPressed: canSubmit ? () => _placeBet(option) : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
              child: _placing
                  ? const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.onPrimary,
                          ),
                        ),
                        SizedBox(width: 10),
                        Text('Envoi du pari…'),
                      ],
                    )
                  : Text(
                      option == null
                          ? 'Choisissez une cote'
                          : 'Valider le pari · ${formatGnf(_amount)}',
                    ),
            ),
            if (cart != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('football-combo-add'),
                onPressed: canAddToCombo
                    ? (sameAsExisting
                          ? _removeFromCombo
                          : () => _addToCombo(option))
                    : null,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  foregroundColor: AppColors.gold,
                  side: BorderSide(
                    color: sameAsExisting
                        ? AppColors.border
                        : AppColors.gold.withValues(alpha: 0.55),
                  ),
                ),
                icon: Icon(
                  sameAsExisting
                      ? Icons.playlist_remove_rounded
                      : Icons.playlist_add_rounded,
                  size: 20,
                ),
                label: Text(
                  comboFull
                      ? 'Combiné complet ($footballComboMaxLegs matchs)'
                      : existingLeg == null
                      ? 'Ajouter au combiné'
                      : sameAsExisting
                      ? 'Retirer du combiné'
                      : 'Remplacer dans le combiné',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (option != null && !sameAsExisting && !comboFull) ...[
                const SizedBox(height: 6),
                Text(
                  existingLeg == null
                      ? 'Une seule sélection par match. Le combiné se valide '
                            'depuis « Mon combiné » (2 à $footballComboMaxLegs '
                            'matchs).'
                      : 'La sélection de ce match dans le combiné sera '
                            'remplacée par celle-ci.',
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 10.5,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    ];
  }
}

class _MatchHeader extends StatelessWidget {
  const _MatchHeader({required this.match});

  final FootballMatch match;

  @override
  Widget build(BuildContext context) {
    final score = match.displayScore;
    final accent = footballMatchStatusColor(match);
    final competitionInfo = competitionIdentityFor(match.competition);
    final iso = match.startsAt?.toIso8601String();
    final date = formatDateTime(iso);
    final countdown = footballCountdownLabel(match.startsAt);
    String schedule;
    if (match.isCancelled) {
      schedule = 'Match annulé';
    } else if (match.isSettled) {
      schedule = date.isEmpty ? 'Match terminé' : 'Terminé · $date';
    } else if (match.isLive) {
      final liveLabel = footballLiveLabel(match.live);
      schedule = date.isEmpty ? liveLabel : '$liveLabel · $date';
    } else if (match.isClosed) {
      schedule = date.isEmpty
          ? 'Paris fermés · en attente du résultat'
          : 'Paris fermés · $date';
    } else if (match.isBettingOpenAt(DateTime.now())) {
      schedule = date.isEmpty ? countdown : '$date · $countdown';
    } else {
      schedule = date.isEmpty
          ? 'En cours · en attente du résultat'
          : 'En cours · $date';
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: AppColors.nightGradient,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Row(
            children: [
              if (match.sport != 'football') ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.gold.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.gold.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    match.sportLabel,
                    style: const TextStyle(
                      color: AppColors.gold,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (competitionInfo != null) ...[
                CompetitionEmblem(
                  key: const Key('football-match-competition-emblem'),
                  identity: competitionInfo,
                  size: 22,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  match.competition ?? match.sportLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: accent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  footballMatchStatusLabel(match),
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  children: [
                    FootballTeamLogo(
                      key: const Key('football-match-home-logo'),
                      url: match.homeTeamLogo,
                      sport: match.sport,
                      size: 46,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      match.homeTeam,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Text(
                    score == null
                        ? 'VS'
                        : '${score.homeGoals} – ${score.awayGoals}',
                    style: TextStyle(
                      color: score == null ? AppColors.muted : AppColors.cream,
                      fontSize: score == null ? 14 : 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: score == null ? 1.2 : 0,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    FootballTeamLogo(
                      key: const Key('football-match-away-logo'),
                      url: match.awayTeamLogo,
                      sport: match.sport,
                      size: 46,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      match.awayTeam,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (match.isSettled && match.outcome != null) ...[
            const SizedBox(height: 12),
            Text(
              footballOutcomeLabel(match.outcome),
              style: const TextStyle(
                color: AppColors.gold,
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
          if (match.isSettled && match.halfTimeScore != null) ...[
            const SizedBox(height: 4),
            Text(
              'Mi-temps : ${match.halfTimeScore!.homeGoals} – '
              '${match.halfTimeScore!.awayGoals}',
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (match.isCancelled) ...[
            const SizedBox(height: 12),
            Text(
              match.cancelReason == null
                  ? 'Les mises en attente sont remboursées.'
                  : 'Motif : ${match.cancelReason}. Les mises en attente sont '
                        'remboursées.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.red,
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.schedule_rounded,
                size: 14,
                color: AppColors.muted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  schedule,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MarketSectionCard extends StatelessWidget {
  const _MarketSectionCard({
    required this.section,
    required this.selectedMarket,
    required this.selectedSelection,
    required this.enabled,
    required this.onSelect,
  });

  final FootballMarketSection section;
  final String? selectedMarket;
  final String? selectedSelection;
  final bool enabled;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            section.title,
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = (constraints.maxWidth - 10) / 2;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final option in section.options)
                    SizedBox(
                      width: width,
                      child: _OddsTile(
                        option: option,
                        selected:
                            selectedMarket == section.market &&
                            selectedSelection == option.selection,
                        enabled: enabled,
                        onTap: () => onSelect(option.selection),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _OddsTile extends StatelessWidget {
  const _OddsTile({
    required this.option,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final FootballSelectionOption option;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.gold.withValues(alpha: 0.14)
          : AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 30,
                child: Text(
                  option.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? AppColors.cream : AppColors.muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                formatFootballOdds(option.odds),
                style: const TextStyle(
                  color: AppColors.gold,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BetPlacedCard extends StatelessWidget {
  const _BetPlacedCard({required this.bet, required this.balanceGNF});

  final FootballBet bet;
  final int? balanceGNF;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.green.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_rounded, color: AppColors.green),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Pari enregistré',
                  style: TextStyle(
                    color: AppColors.green,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${bet.selectionLabel} · cote '
                  '${formatFootballOdds(bet.odds)}',
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Mise ${formatGnf(bet.stakeGNF)} · Gain potentiel '
                  '${formatGnf(bet.potentialPayoutGNF)}'
                  '${balanceGNF == null ? '' : ' · Solde ${formatGnf(balanceGNF)}'}',
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ClosedPanel extends StatelessWidget {
  const _ClosedPanel({required this.match});

  final FootballMatch match;

  @override
  Widget build(BuildContext context) {
    final cancelled = match.isCancelled;
    final settled = match.isSettled;
    final icon = cancelled
        ? Icons.undo_rounded
        : settled
        ? Icons.verified_rounded
        : Icons.lock_clock_rounded;
    final color = cancelled
        ? AppColors.red
        : settled
        ? AppColors.violet
        : AppColors.muted;
    final liveSuspended =
        !cancelled && !settled && match.isLive && !match.isLiveBettingOpen;
    final title = cancelled
        ? 'Match annulé'
        : settled
        ? 'Match terminé'
        : liveSuspended
        ? 'Paris en direct suspendus'
        : 'Paris fermés';
    final message = cancelled
        ? 'Le match a été annulé : les mises des paris en attente ont été '
              'remboursées par le serveur.'
        : settled
        ? 'Le score final est enregistré : les paris gagnants ont été '
              'crédités, les autres perdus, et les paris remboursés (push) '
              'recrédités.'
        : liveSuspended
        ? 'Les paris en direct sont suspendus pour ce match (changement de '
              'score ou décision de l’administration). Le résultat final sera '
              'saisi par l’administration puis crédité automatiquement.'
        : 'Les paris ne sont plus acceptés pour ce match. Le résultat sera '
              'saisi par l’administration puis crédité automatiquement.';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  message,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.red.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: AppColors.red),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: AppColors.cream, fontSize: 12),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Réessayer')),
        ],
      ),
    );
  }
}
