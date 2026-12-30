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
import 'football_match_screen.dart';
import 'football_results.dart';
import 'football_style.dart';

/// Football — paris sportifs : liste des matchs saisis par l'administration
/// et suivi des paris du joueur. Toutes les cotes, débits et gains viennent
/// du serveur ; cet écran ne fait qu'afficher et transmettre les mises.
class FootballScreen extends StatefulWidget {
  const FootballScreen({
    super.key,
    this.initialCompetition,
    this.initialSport,
    this.initialTab = 0,
  });

  /// Compétition à filtrer à l'ouverture (depuis l'onglet Compétitions).
  final String? initialCompetition;

  /// Sport à filtrer à l'ouverture (`football`, `basketball`,
  /// `american_football`), ou `null`/`all` pour tous les sports.
  final String? initialSport;

  /// 0 = matchs, 1 = mes paris.
  final int initialTab;

  @override
  State<FootballScreen> createState() => _FootballScreenState();
}

class _FootballScreenState extends State<FootballScreen>
    with WidgetsBindingObserver {
  /// Intervalle de rafraîchissement silencieux : un match qui se ferme au coup
  /// d'envoi ou un pari réglé par l'administration apparaît sans action.
  static const Duration autoRefreshInterval = Duration(seconds: 30);

  int? _balance;
  bool _loadingBalance = true;
  int _tab = 0;
  String _filter = 'upcoming';
  String _sportFilter = 'all';
  bool _todayOnly = false;
  String? _competitionFilter;
  List<FootballMatch> _matches = const [];
  bool _loadingMatches = true;
  String? _matchesError;
  List<FootballBet> _myBets = const [];
  bool _loadingBets = true;
  String? _betsError;
  String _betFilter = 'all';
  Set<String> _seenResults = <String>{};
  bool _seenLoaded = false;
  Timer? _autoRefresh;
  bool _silentRefreshing = false;
  DateTime? _lastUpdated;
  String? _openingBetId;

  /// Pari en cours d'encaissement (cashout) : un seul à la fois.
  String? _cashingOutBetId;

  /// Clé d'idempotence par pari, conservée tant que la requête n'a pas
  /// abouti : un renvoi après coupure réseau ne peut pas créditer deux fois.
  final Map<String, String> _cashoutKeys = {};

  /// Panier de sélections du coupon partagé avec l'accueil, l'onglet Coupon
  /// et les fiches match : une sélection ajoutée ici se retrouve partout.
  final FootballComboCart _cart = footballCouponCart;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab == 1 ? 1 : 0;
    final competition = widget.initialCompetition?.trim();
    _competitionFilter = competition == null || competition.isEmpty
        ? null
        : competition;
    final sport = widget.initialSport?.trim().toLowerCase();
    _sportFilter = sport != null && footballSports.contains(sport)
        ? sport
        : 'all';
    WidgetsBinding.instance.addObserver(this);
    _loadBalance();
    _loadMatches();
    _loadBets();
    _autoRefresh = Timer.periodic(autoRefreshInterval, (_) => _silentRefresh());
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    // Le panier est partagé par toute la session : il appartient à l'app.
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _silentRefresh();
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

  Future<void> _ensureSeenLoaded() async {
    if (_seenLoaded) return;
    final stored = await FootballResultsStore.load(ApiService.userId);
    _seenResults = {...stored, ..._seenResults};
    _seenLoaded = true;
    if (mounted) setState(() {});
  }

  Future<void> _loadMatches({bool silent = false}) async {
    final filter = _filter;
    if (!silent) {
      setState(() {
        _loadingMatches = true;
        _matchesError = null;
      });
    }
    final response = await ApiService.fetchFootballMatches(status: filter);
    if (!mounted || filter != _filter) return;
    if (response['success'] == true) {
      setState(() {
        _matches = footballMatchesFromResponse(response);
        _loadingMatches = false;
        _matchesError = null;
        _lastUpdated = DateTime.now();
      });
    } else {
      setState(() {
        _loadingMatches = false;
        _matchesError =
            '${response['error'] ?? 'Chargement des matchs impossible.'}';
      });
    }
  }

  Future<void> _loadBets({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loadingBets = true;
        _betsError = null;
      });
    }
    // La lecture du stockage local (résultats déjà consultés) ne doit ni
    // retarder ni empêcher le chargement des paris depuis le serveur.
    unawaited(_ensureSeenLoaded());
    final response = await ApiService.fetchMyFootballBets();
    if (!mounted) return;
    if (response['success'] == true) {
      final balance = response['balanceGNF'];
      setState(() {
        _myBets = footballBetsFromResponse(response);
        _loadingBets = false;
        _betsError = null;
        _lastUpdated = DateTime.now();
        if (balance is num) _balance = balance.toInt();
      });
      if (_tab == 1) {
        unawaited(_markResultsSeen());
      }
    } else {
      setState(() {
        _loadingBets = false;
        _betsError =
            '${response['error'] ?? 'Chargement de vos paris impossible.'}';
      });
    }
  }

  int get _newResultsCount => footballNewResults(_myBets, _seenResults).length;

  Future<void> _markResultsSeen() async {
    final unseen = footballResultIds(_myBets).difference(_seenResults);
    if (unseen.isEmpty) return;
    if (mounted) {
      setState(() => _seenResults = {..._seenResults, ...unseen});
    }
    final stored = await FootballResultsStore.markSeen(
      ApiService.userId,
      unseen,
    );
    if (!mounted) return;
    setState(() => _seenResults = {..._seenResults, ...stored});
  }

  Future<void> _silentRefresh() async {
    if (_silentRefreshing || !mounted) return;
    _silentRefreshing = true;
    try {
      await Future.wait([_loadMatches(silent: true), _loadBets(silent: true)]);
      if (mounted) setState(() => _lastUpdated = DateTime.now());
    } finally {
      _silentRefreshing = false;
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _loadBalance(),
      _loadMatches(silent: true),
      _loadBets(silent: true),
    ]);
    if (mounted) setState(() => _lastUpdated = DateTime.now());
  }

  Future<void> _openMatch(FootballMatch match) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FootballMatchScreen(match: match, cart: _cart),
      ),
    );
    if (!mounted) return;
    _silentRefresh();
  }

  void _showMessage(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  /// Ajoute, remplace ou retire la sélection 1X2 touchée sur une carte match.
  void _toggleQuickOdd(FootballMatch match, FootballSelectionOption option) {
    if (!match.isBettingOpenAt(DateTime.now())) {
      _showMessage('Les paris sont fermés pour ce match.');
      return;
    }
    final existing = _cart.selectionForMatch(match.id);
    final same =
        existing != null &&
        existing.market == option.market &&
        existing.selection == option.selection;
    if (same) {
      _cart.remove(match.id);
      HapticFeedback.selectionClick();
      _showMessage('${option.label} retiré du coupon.');
      return;
    }
    if (existing == null && _cart.isFull) {
      _showMessage(
        'Le coupon accepte $footballComboMaxLegs sélections maximum.',
      );
      return;
    }
    _cart.add(FootballComboSelection.fromMatch(match, option));
    HapticFeedback.selectionClick();
    final replaced = existing != null;
    _showMessage(
      replaced
          ? 'Sélection remplacée dans le coupon : ${option.label}.'
          : 'Ajouté au coupon : ${option.label} · cote '
                '${formatFootballOdds(option.odds)}.',
      action: SnackBarAction(label: 'Coupon', onPressed: _openComboSheet),
    );
  }

  /// Ouvre la feuille du coupon (paris simples et/ou combiné).
  Future<void> _openComboSheet() async {
    if (_cart.isEmpty) return;
    final outcome = await showFootballComboSheet(
      context,
      cart: _cart,
      balanceGNF: _balance,
      onBalanceChanged: (value) {
        if (mounted) setState(() => _balance = value);
      },
    );
    if (!mounted || outcome == null || outcome.isEmpty) return;
    if (outcome.comboPlaced) _cart.clear();
    HapticFeedback.lightImpact();
    final String message;
    if (outcome.comboPlaced && outcome.singlesPlaced == 0) {
      message = 'Combiné enregistré. Retrouvez-le dans l’onglet « Mes paris ».';
    } else if (outcome.comboPlaced) {
      message =
          'Combiné et ${outcome.singlesPlaced} pari'
          '${outcome.singlesPlaced > 1 ? 's' : ''} simple'
          '${outcome.singlesPlaced > 1 ? 's' : ''} enregistrés. Retrouvez-les '
          'dans « Mes paris ».';
    } else {
      final plural = outcome.singlesPlaced > 1;
      message =
          '${outcome.singlesPlaced} pari${plural ? 's' : ''} simple'
          '${plural ? 's' : ''} enregistré${plural ? 's' : ''}. '
          'Retrouvez-${plural ? 'les' : 'le'} dans « Mes paris ».';
    }
    _showMessage(message);
    await _silentRefresh();
  }

  /// Encaisse un pari en attente au montant calculé par le serveur.
  ///
  /// L'offre affichée peut avoir changé (score en direct) : le montant qui fait
  /// foi est toujours celui renvoyé par le serveur. Un rejeu sur un pari déjà
  /// encaissé ne crédite jamais deux fois.
  Future<void> _cashoutBet(FootballBet bet) async {
    if (_cashingOutBetId != null || !bet.canCashout) return;
    final offer = bet.cashoutOfferGNF ?? 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Encaisser ce pari ?'),
        content: Text(
          'Vous recevez ${formatGnf(offer)} tout de suite et le pari est '
          'clôturé : le résultat du match ne compte plus pour lui.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            key: const Key('football-cashout-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Encaisser'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cashingOutBetId = bet.id);
    final key = _cashoutKeys.putIfAbsent(
      bet.id,
      () => ApiService.newIdempotencyKey('cashout'),
    );
    Map<String, dynamic> response;
    try {
      response = await ApiService.cashoutFootballBet(
        bet.id,
        idempotencyKey: key,
      );
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    if (response['success'] == true) {
      _cashoutKeys.remove(bet.id);
      final rawAmount = response['amountGNF'];
      final credited = rawAmount is num ? rawAmount.toInt() : offer;
      final updated = FootballBet.fromJson(response['bet']);
      final rawBalance = response['newBalanceGNF'];
      setState(() {
        _cashingOutBetId = null;
        if (rawBalance is num) _balance = rawBalance.toInt();
        if (updated != null) {
          _myBets = [
            for (final item in _myBets)
              if (item.id == bet.id) updated else item,
          ];
        }
      });
      HapticFeedback.lightImpact();
      _showMessage('Cashout effectué : +${formatGnf(credited)} crédités.');
      await _silentRefresh();
      return;
    }
    setState(() => _cashingOutBetId = null);
    final code = response['code'];
    if (code == 'cashout_unavailable' ||
        code == 'bet_not_cashable' ||
        code == 'bet_not_found') {
      // Offre périmée ou pari déjà réglé : on rafraîchit l'offre réelle.
      _cashoutKeys.remove(bet.id);
      _showMessage('${response['error'] ?? 'Cashout indisponible pour ce pari.'}');
      await _silentRefresh();
      return;
    }
    _showMessage('${response['error'] ?? 'Cashout impossible. Réessayez.'}');
  }

  /// Ouvre la fiche d'un match depuis un pari de l'onglet « Mes paris ».
  Future<void> _openBetMatch(FootballBet bet) async {
    if (_openingBetId != null) return;
    setState(() => _openingBetId = bet.id);
    final response = await ApiService.fetchFootballMatch(bet.matchId);
    if (!mounted) return;
    setState(() => _openingBetId = null);
    final match = response['success'] == true
        ? footballMatchFromResponse(response)
        : null;
    if (match != null) {
      await _openMatch(match);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${response['error'] ?? 'Match indisponible pour le moment.'}',
        ),
      ),
    );
  }

  String get _autoRefreshLabel {
    final updated = _lastUpdated;
    if (updated == null) {
      return 'Actualisation automatique toutes les 30 s';
    }
    final time =
        '${updated.hour.toString().padLeft(2, '0')}:'
        '${updated.minute.toString().padLeft(2, '0')}';
    return 'Actualisation auto · à jour à $time';
  }

  void _selectFilter(String value, {bool today = false}) {
    final nextToday = value == 'upcoming' && today;
    if (_filter == value && _todayOnly == nextToday) return;
    final changedStatus = _filter != value;
    setState(() {
      _filter = value;
      _todayOnly = nextToday;
      if (changedStatus) {
        _matches = const [];
        _matchesError = null;
      }
    });
    if (changedStatus) _loadMatches();
  }

  /// Clé de comparaison tolérante : casse, accents et ponctuation ignorés.
  static String _competitionKey(String? value) {
    final lower = (value ?? '').toLowerCase();
    return lower.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  /// Matchs correspondant au filtre de compétition et au périmètre du jour.
  List<FootballMatch> get _visibleMatches {
    Iterable<FootballMatch> visible = _matches;
    final competition = _competitionFilter;
    final target = _competitionKey(competition);
    if (competition != null && target.isNotEmpty) {
      visible = visible.where((match) {
        final actual = _competitionKey(match.competition);
        return actual.isNotEmpty &&
            (actual == target ||
                actual.contains(target) ||
                target.contains(actual));
      });
    }
    if (_sportFilter != 'all') {
      visible = filterFootballMatchesBySport(visible, _sportFilter);
    }
    if (_filter == 'upcoming' && _todayOnly) {
      final today = DateTime.now();
      visible = visible.where(
        (match) =>
            match.startsAt != null && isSameFootballDay(match.startsAt!, today),
      );
    }
    return visible.toList(growable: false);
  }

  /// Sports présents dans les matchs chargés : le filtre par sport n'apparaît
  /// que lorsqu'il y a au moins deux sports à distinguer.
  List<String> get _availableSports {
    final present = <String>{};
    for (final match in _matches) {
      present.add(normalizeFootballSport(match.sport));
    }
    return [
      for (final sport in footballSports)
        if (present.contains(sport)) sport,
    ];
  }

  String _emptyMatchesMessage(String? competition) {
    final sport = _sportFilter == 'all'
        ? ''
        : ' (${footballSportLabel(_sportFilter).toLowerCase()})';
    if (_filter == 'upcoming' && _todayOnly) {
      return competition == null
          ? 'Aucun match à venir aujourd’hui$sport.'
          : 'Aucun match à venir aujourd’hui pour $competition.';
    }
    return competition == null
        ? switch (_filter) {
            'live' => 'Aucun match en direct pour le moment$sport.',
            'settled' => 'Aucun match terminé pour le moment$sport.',
            'cancelled' => 'Aucun match annulé$sport.',
            _ => 'Aucun match ouvert aux paris pour le moment$sport.',
          }
        : switch (_filter) {
            'live' => 'Aucun match en direct pour $competition.',
            'settled' => 'Aucun match terminé pour $competition.',
            'cancelled' => 'Aucun match annulé pour $competition.',
            _ => 'Aucun match à venir pour $competition.',
          };
  }

  String _emptyBetsMessage() {
    return switch (_betFilter) {
      'pending' => 'Aucun pari en attente.',
      'won' => 'Aucun pari gagné pour l’instant.',
      'lost' => 'Aucun pari perdu pour l’instant.',
      'refunded' => 'Aucun pari remboursé pour l’instant.',
      _ => 'Aucun pari football pour l’instant.',
    };
  }

  void _clearCompetitionFilter() {
    if (_competitionFilter == null && _sportFilter == 'all') return;
    setState(() {
      _competitionFilter = null;
      _sportFilter = 'all';
    });
  }

  String get _screenTitle {
    if (_sportFilter != 'all') return footballSportLabel(_sportFilter);
    if (_competitionFilter != null) return _competitionFilter!;
    return _availableSports.length > 1 ? 'Sports' : 'Football';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _cart,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: AppColors.midnight,
          appBar: AppBar(
            title: Text(_screenTitle),
            actions: [
              IconButton(
                onPressed: _refreshAll,
                tooltip: 'Rafraîchir',
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          bottomNavigationBar: _cart.isEmpty
              ? null
              : SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                  child: FootballComboCartBar(
                    cart: _cart,
                    onOpen: _openComboSheet,
                  ),
                ),
          body: RefreshIndicator(
            onRefresh: _refreshAll,
            color: AppColors.gold,
            backgroundColor: AppColors.surface,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 32),
              children: [
                CasinoBalanceBanner(
                  balance: _balance,
                  loading: _loadingBalance && _balance == null,
                  onRefresh: _refreshAll,
                ),
                const SizedBox(height: 16),
                if (_tab == 0) ...[
                  const _FootballHero(),
                  const SizedBox(height: 16),
                ],
                Row(
                  children: [
                    Expanded(
                      child: _TabButton(
                        label: 'Matchs',
                        icon: Icons.sports_soccer_rounded,
                        selected: _tab == 0,
                        onTap: () => setState(() => _tab = 0),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _TabButton(
                        label: 'Mes paris',
                        icon: Icons.receipt_long_rounded,
                        selected: _tab == 1,
                        badge: _tab == 0 ? _newResultsCount : 0,
                        onTap: () {
                          setState(() => _tab = 1);
                          _loadBets(silent: true);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Icon(
                      Icons.sync_rounded,
                      size: 13,
                      color: AppColors.muted,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        _autoRefreshLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_tab == 0) ..._matchesTab() else ..._betsTab(),
                const SizedBox(height: 16),
                const Text(
                  'Les matchs, cotes et résultats sont saisis et contrôlés par '
                  'le serveur. La mise est débitée à la validation du pari et '
                  'le gain est crédité au règlement du match ; un match annulé '
                  'rembourse les mises en attente. Handicap ou total sur la '
                  'ligne : remboursé (cote 1,00). Un combiné est gagné si '
                  'toutes ses sélections actives gagnent ; une sélection '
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
      },
    );
  }

  List<Widget> _matchesTab() {
    final visible = _visibleMatches;
    final competition = _competitionFilter;
    final competitionInfo = competitionIdentityFor(competition);
    return [
      if (competition != null) ...[
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              if (competitionInfo == null)
                const Icon(
                  Icons.emoji_events_outlined,
                  color: AppColors.gold,
                  size: 18,
                )
              else
                CompetitionEmblem(
                  key: const Key('football-competition-emblem'),
                  identity: competitionInfo,
                  size: 30,
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  competition,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: _clearCompetitionFilter,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Tout afficher'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
      if (_availableSports.length > 1) ...[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final sport in ['all', ..._availableSports])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _FilterPill(
                    key: Key('football-sport-filter-$sport'),
                    label: footballSportFilterLabel(sport),
                    icon: sport == 'all'
                        ? Icons.sports_rounded
                        : footballSportIcon(sport),
                    selected: _sportFilter == sport,
                    onTap: () => setState(() => _sportFilter = sport),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _FilterPill(
            key: const Key('football-filter-today'),
            label: 'Aujourd’hui',
            icon: Icons.today_rounded,
            selected: _filter == 'upcoming' && _todayOnly,
            onTap: () => _selectFilter('upcoming', today: true),
          ),
          _FilterPill(
            key: const Key('football-filter-upcoming'),
            label: 'Prochains',
            icon: Icons.event_available_rounded,
            selected: _filter == 'upcoming' && !_todayOnly,
            onTap: () => _selectFilter('upcoming'),
          ),
          _FilterPill(
            key: const Key('football-filter-live'),
            label: 'En direct',
            icon: Icons.sensors_rounded,
            selected: _filter == 'live',
            onTap: () => _selectFilter('live'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          const Text(
            'Résultats',
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            key: const Key('football-filter-settled'),
            label: 'Terminés',
            selected: _filter == 'settled',
            onTap: () => _selectFilter('settled'),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            key: const Key('football-filter-cancelled'),
            label: 'Annulés',
            selected: _filter == 'cancelled',
            onTap: () => _selectFilter('cancelled'),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (_loadingMatches && _matches.isEmpty)
        const _LoadingCard(message: 'Chargement des matchs…')
      else if (_matchesError != null && _matches.isEmpty)
        _ErrorCard(
          message: _matchesError!,
          onRetry: () => _loadMatches(silent: true),
        )
      else ...[
        if (_matchesError != null) ...[
          _ErrorCard(
            message: _matchesError!,
            onRetry: () => _loadMatches(silent: true),
          ),
          const SizedBox(height: 12),
        ],
        if (visible.isEmpty)
          _EmptyCard(
            icon: Icons.event_busy_rounded,
            message: _emptyMatchesMessage(competition),
          )
        else if (_filter == 'upcoming')
          for (final group in footballGroupMatchesByDay(visible)) ...[
            _DayGroupHeader(group: group),
            for (final match in group.matches)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _FootballMatchCard(
                  match: match,
                  cart: _cart,
                  onTap: () => _openMatch(match),
                  onPickOdd: (option) => _toggleQuickOdd(match, option),
                ),
              ),
          ]
        else
          for (final match in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _FootballMatchCard(
                match: match,
                cart: _cart,
                onTap: () => _openMatch(match),
                onPickOdd: (option) => _toggleQuickOdd(match, option),
              ),
            ),
      ],
    ];
  }

  List<Widget> _betsTab() {
    final counts = footballBetStatusCounts(_myBets);
    final filtered = filterFootballBets(_myBets, _betFilter);
    return [
      if (_loadingBets && _myBets.isEmpty)
        const _LoadingCard(message: 'Chargement de vos paris…')
      else if (_betsError != null && _myBets.isEmpty)
        _ErrorCard(message: _betsError!, onRetry: () => _loadBets(silent: true))
      else if (_myBets.isEmpty)
        const _EmptyCard(
          icon: Icons.receipt_long_rounded,
          message: 'Aucun pari football pour l’instant.',
        )
      else ...[
        if (_betsError != null) ...[
          _ErrorCard(
            message: _betsError!,
            onRetry: () => _loadBets(silent: true),
          ),
          const SizedBox(height: 12),
        ],
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final filter in footballBetStatusFilters)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _FilterPill(
                    key: Key('football-bets-filter-$filter'),
                    label:
                        '${footballBetFilterLabel(filter)} '
                        '(${counts[filter] ?? 0})',
                    selected: _betFilter == filter,
                    onTap: () => setState(() => _betFilter = filter),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          _EmptyCard(
            icon: Icons.filter_alt_off_rounded,
            message: _emptyBetsMessage(),
          )
        else
          for (final bet in filtered)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _FootballBetCard(
                bet: bet,
                opening: _openingBetId == bet.id,
                onOpenMatch: _openingBetId == null
                    ? () => _openBetMatch(bet)
                    : null,
                cashingOut: _cashingOutBetId == bet.id,
                onCashout: _cashingOutBetId == null && bet.canCashout
                    ? () => _cashoutBet(bet)
                    : null,
              ),
            ),
      ],
    ];
  }
}

class _FootballHero extends StatelessWidget {
  const _FootballHero();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: AppColors.nightGradient,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(
              Icons.sports_soccer_rounded,
              color: AppColors.green,
              size: 28,
            ),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Paris sportifs',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'Football · Basket · NFL',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  '1X2 · Handicap · Totaux · Nul remboursé · Combinés',
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                    height: 1.3,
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

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.badge = 0,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  /// Nombre de nouveaux résultats à signaler sur cet onglet (0 = aucun).
  final int badge;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.gold : AppColors.muted;
    return Material(
      color: selected
          ? AppColors.gold.withValues(alpha: 0.12)
          : AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? AppColors.gold.withValues(alpha: 0.55)
                  : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (badge > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.green,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    badge > 9 ? '9+' : '$badge',
                    style: const TextStyle(
                      color: AppColors.midnight,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.gold : AppColors.muted;
    return Material(
      color: selected
          ? AppColors.gold.withValues(alpha: 0.14)
          : AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected
                  ? AppColors.gold.withValues(alpha: 0.55)
                  : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DayGroupHeader extends StatelessWidget {
  const _DayGroupHeader({required this.group});

  final FootballDayGroup group;

  @override
  Widget build(BuildContext context) {
    final count = group.matches.length;
    return Padding(
      key: Key('football-day-${group.key}'),
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: AppColors.gold,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${group.label} · $count match${count > 1 ? 's' : ''}',
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(width: 10),
          const Expanded(child: Divider(color: AppColors.border, height: 1)),
        ],
      ),
    );
  }
}

class _QuickOddTile extends StatelessWidget {
  const _QuickOddTile({
    super.key,
    required this.code,
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final String code;
  final FootballSelectionOption option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '${option.label} · cote ${formatFootballOdds(option.odds)}',
      child: Material(
        color: selected
            ? AppColors.gold.withValues(alpha: 0.16)
            : AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? AppColors.gold : AppColors.border,
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  code,
                  style: TextStyle(
                    color: selected ? AppColors.gold : AppColors.muted,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    formatFootballOdds(option.odds),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                    ),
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

class _FootballMatchCard extends StatelessWidget {
  const _FootballMatchCard({
    required this.match,
    required this.cart,
    required this.onTap,
    required this.onPickOdd,
  });

  final FootballMatch match;
  final FootballComboCart cart;
  final VoidCallback onTap;
  final ValueChanged<FootballSelectionOption> onPickOdd;

  String get _scheduleLine {
    final iso = match.startsAt?.toIso8601String();
    final date = formatDateTime(iso);
    if (match.isLive) {
      return [
        footballLiveLabel(match.live),
        if (date.isNotEmpty) date,
      ].join(' · ');
    }
    final parts = <String>[
      if (date.isNotEmpty) date else 'Date à confirmer',
      if (match.isBettingOpenAt(DateTime.now()))
        footballCountdownLabel(match.startsAt),
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final open = match.isBettingOpenAt(DateTime.now());
    final accent = footballMatchStatusColor(match);
    final score = match.displayScore;
    final List<({String code, FootballSelectionOption option})> quickOdds = open
        ? footballQuick1x2(match)
        : const [];
    final competitionInfo = competitionIdentityFor(match.competition);
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: open
                  ? AppColors.gold.withValues(alpha: 0.38)
                  : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        if (match.sport != 'football') ...[
                          Icon(
                            footballSportIcon(match.sport),
                            size: 13,
                            color: AppColors.gold,
                          ),
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 96),
                            child: Text(
                              match.sportLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.gold,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (competitionInfo != null) ...[
                          CompetitionEmblem(
                            key: Key(
                              'football-card-competition-emblem-${match.id}',
                            ),
                            identity: competitionInfo,
                            size: 20,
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
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusPill(
                    label: footballMatchStatusLabel(match),
                    color: accent,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Flexible(
                          child: Text(
                            match.homeTeam,
                            textAlign: TextAlign.end,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.cream,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FootballTeamLogo(
                          key: Key('football-card-home-logo-${match.id}'),
                          url: match.homeTeamLogo,
                          sport: match.sport,
                          size: 28,
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: _ScoreBadge(score: score),
                  ),
                  Expanded(
                    child: Row(
                      children: [
                        FootballTeamLogo(
                          key: Key('football-card-away-logo-${match.id}'),
                          url: match.awayTeamLogo,
                          sport: match.sport,
                          size: 28,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            match.awayTeam,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.cream,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (match.isSettled && match.outcome != null) ...[
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    footballOutcomeLabel(match.outcome),
                    style: const TextStyle(
                      color: AppColors.gold,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              if (match.isCancelled) ...[
                const SizedBox(height: 8),
                Text(
                  match.cancelReason == null
                      ? 'Match annulé — mises remboursées.'
                      : 'Match annulé (${match.cancelReason}) — mises '
                            'remboursées.',
                  style: const TextStyle(
                    color: AppColors.red,
                    fontSize: 11.5,
                    height: 1.3,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(
                    Icons.schedule_rounded,
                    size: 14,
                    color: AppColors.muted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _scheduleLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  if (open) ...[
                    const SizedBox(width: 8),
                    const Text(
                      'Voir les cotes',
                      style: TextStyle(
                        color: AppColors.gold,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.gold,
                      size: 18,
                    ),
                  ],
                ],
              ),
              if (quickOdds.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < quickOdds.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: _QuickOddTile(
                          key: Key(
                            'football-quick-odd-${match.id}-'
                            '${quickOdds[i].option.selection}',
                          ),
                          code: quickOdds[i].code,
                          option: quickOdds[i].option,
                          selected: cart.selectionMatches(
                            match.id,
                            quickOdds[i].option.market,
                            quickOdds[i].option.selection,
                          ),
                          onTap: () => onPickOdd(quickOdds[i].option),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ScoreBadge extends StatelessWidget {
  const _ScoreBadge({required this.score});

  final FootballScore? score;

  @override
  Widget build(BuildContext context) {
    final value = score;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        value == null ? 'VS' : '${value.homeGoals} – ${value.awayGoals}',
        style: TextStyle(
          color: value == null ? AppColors.muted : AppColors.cream,
          fontSize: value == null ? 11 : 15,
          fontWeight: FontWeight.w900,
          letterSpacing: value == null ? 1 : 0,
        ),
      ),
    );
  }
}

class _FootballBetCard extends StatelessWidget {
  const _FootballBetCard({
    required this.bet,
    required this.opening,
    required this.onOpenMatch,
    required this.cashingOut,
    required this.onCashout,
  });

  final FootballBet bet;
  final bool opening;
  final bool cashingOut;
  final VoidCallback? onOpenMatch;
  final VoidCallback? onCashout;

  @override
  Widget build(BuildContext context) {
    final color = footballBetStatusColor(bet.status);
    final detail = switch (bet.status) {
      'won' => 'Gain crédité : +${formatGnf(bet.payoutGNF)}',
      'lost' => 'Mise perdue : ${formatGnf(bet.netGNF)}',
      'refunded' => 'Mise remboursée : ${formatGnf(bet.payoutGNF)}',
      'cashed_out' => 'Encaissé via cashout : +${formatGnf(bet.payoutGNF)}',
      _ => 'Gain potentiel : ${formatGnf(bet.potentialPayoutGNF)}',
    };
    final combo = bet.isCombo;
    final match = bet.match;
    final score = match?.score;
    final created = formatDateTime(bet.createdAt?.toIso8601String());
    final competition = match?.competition ?? '';
    final meta = [
      if (competition.isNotEmpty) competition,
      if (created.isNotEmpty) created,
      if (bet.isLive) 'Pari en direct',
    ].join(' · ');
    final comboMeta = bet.isLive
        ? (created.isEmpty ? 'Pari en direct' : '$created · Pari en direct')
        : created;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: combo
              ? AppColors.gold.withValues(alpha: 0.32)
              : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (combo) ...[
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.playlist_add_check_rounded,
                    color: AppColors.gold,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  bet.selectionLabel,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _StatusPill(
                label: footballBetStatusLabel(bet.status),
                color: color,
              ),
            ],
          ),
          if (!combo && match != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                FootballTeamLogo(
                  key: Key('football-bet-home-logo-${bet.id}'),
                  url: match.homeTeamLogo,
                  sport: match.sport,
                  size: 20,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${match.homeTeam} – ${match.awayTeam}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                FootballTeamLogo(
                  key: Key('football-bet-away-logo-${bet.id}'),
                  url: match.awayTeamLogo,
                  sport: match.sport,
                  size: 20,
                ),
              ],
            ),
          ],
          if (combo ? comboMeta.isNotEmpty : meta.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              combo ? comboMeta : meta,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
          ],
          if (!combo && score != null) ...[
            const SizedBox(height: 4),
            Text(
              'Score final : ${score.homeGoals} – ${score.awayGoals}',
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (combo) ...[
            const SizedBox(height: 10),
            for (final leg in bet.legs) _ComboLegRow(leg: leg),
            if (bet.legs.any((leg) => leg.status == 'void'))
              const Padding(
                padding: EdgeInsets.only(top: 2, bottom: 2),
                child: Text(
                  'Sélection annulée : cote 1,00 pour ce match.',
                  style: TextStyle(color: AppColors.muted, fontSize: 10.5),
                ),
              ),
          ],
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Mise ${formatGnf(bet.stakeGNF)}',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                    Text(
                      'Cote ${formatFootballOdds(bet.odds)}',
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  detail,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          if (bet.canCashout) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: Key('football-cashout-${bet.id}'),
                onPressed: cashingOut ? null : onCashout,
                icon: cashingOut
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.payments_rounded, size: 18),
                label: Text(
                  'Cashout · ${formatGnf(bet.cashoutOfferGNF ?? 0)}',
                ),
              ),
            ),
          ],
          if (!combo && bet.matchId.isNotEmpty) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: opening ? null : onOpenMatch,
                icon: opening
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Voir le match'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Ligne d'une sélection de combiné dans « Mes paris » : match, libellé figé,
/// cote, score éventuel et statut de la jambe (en attente, gagnée, perdue ou
/// annulée).
class _ComboLegRow extends StatelessWidget {
  const _ComboLegRow({required this.leg});

  final FootballBetLeg leg;

  @override
  Widget build(BuildContext context) {
    final color = footballBetStatusColor(leg.status);
    final match = leg.match;
    final score = match?.score;
    final matchTitle = match == null
        ? 'Match'
        : '${match.homeTeam} – ${match.awayTeam}';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 8,
            height: 8,
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (match != null) ...[
                      FootballTeamLogo(
                        key: Key('football-leg-home-logo-${leg.matchId}'),
                        url: match.homeTeamLogo,
                        sport: match.sport,
                        size: 18,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        matchTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.cream,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          height: 1.25,
                        ),
                      ),
                    ),
                    if (match != null) ...[
                      const SizedBox(width: 5),
                      FootballTeamLogo(
                        key: Key('football-leg-away-logo-${leg.matchId}'),
                        url: match.awayTeamLogo,
                        sport: match.sport,
                        size: 18,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${leg.selectionLabel} · cote '
                  '${formatFootballOdds(leg.odds)}',
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11,
                    height: 1.3,
                  ),
                ),
                if (score != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Score final : ${score.homeGoals} – ${score.awayGoals}',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            footballLegStatusLabel(leg.status),
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Icon(icon, color: AppColors.muted, size: 28),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});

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
