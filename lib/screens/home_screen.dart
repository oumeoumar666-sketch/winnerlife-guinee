import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../football/competition_identity.dart';
import '../football/football_combo_sheet.dart';
import '../football/football_logic.dart';
import '../football/football_match_screen.dart';
import '../football/football_style.dart';
import '../models/ad.dart';
import '../models/public_app_config.dart';
import '../models/public_stats.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/ad_banner.dart';
import '../widgets/community_proof.dart';
import '../widgets/game_art.dart';
import '../widgets/game_hero_card.dart';

/// Accueil bleu et blanc : solde réel, matchs en direct et à venir, annonce de
/// l'administration, univers de jeu et raccourcis. Les réglages publics
/// (`/settings/public`) pilotent la maintenance, le bandeau d'annonce et les
/// jeux masqués.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenCompetitions,
    required this.onOpenGames,
    this.onOpenCoupon,
  });

  /// Ouvre l'onglet Compétition de la coque principale.
  final VoidCallback onOpenCompetitions;

  /// Ouvre l'onglet Jeux de la coque principale.
  final VoidCallback onOpenGames;

  /// Ouvre l'onglet Coupon de la coque principale. Sans rappel (écran utilisé
  /// seul), le coupon s'ouvre dans la feuille modale habituelle.
  final VoidCallback? onOpenCoupon;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int? _balance;
  bool _loading = true;
  String? _error;
  PublicAppConfig _config = const PublicAppConfig();
  List<FootballMatch> _liveMatches = const [];
  List<FootballMatch> _upcomingMatches = const [];
  bool _loadingMatches = false;
  bool _matchesLoaded = false;
  String? _matchesError;
  PublicStats? _stats;
  List<Ad> _ads = const <Ad>[];

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    await Future.wait([
      _loadBalance(),
      _loadConfig(),
      _loadStats(),
      _loadAds(),
    ]);
    if (!mounted) return;
    if (_config.maintenanceEnabled) return;
    if (_config.isGameEnabled('football')) {
      await _loadMatches();
    } else if (_matchesLoaded || _matchesError != null) {
      setState(() {
        _liveMatches = const [];
        _upcomingMatches = const [];
        _matchesLoaded = false;
        _matchesError = null;
      });
    }
  }

  Future<void> _loadMatches() async {
    if (_loadingMatches) return;
    setState(() {
      _loadingMatches = true;
      _matchesError = null;
    });
    final responses = await Future.wait([
      ApiService.fetchFootballMatches(status: 'live', limit: 100),
      ApiService.fetchFootballMatches(status: 'upcoming', limit: 100),
    ]);
    if (!mounted) return;
    final liveResponse = responses[0];
    final upcomingResponse = responses[1];
    final liveOk = liveResponse['success'] == true;
    final upcomingOk = upcomingResponse['success'] == true;
    final live = liveOk
        ? footballLiveMatches(footballMatchesFromResponse(liveResponse))
        : const <FootballMatch>[];
    final upcoming = upcomingOk
        ? footballUpcomingMatches(footballMatchesFromResponse(upcomingResponse))
        : const <FootballMatch>[];
    setState(() {
      _loadingMatches = false;
      _matchesLoaded = true;
      if (liveOk) _liveMatches = live;
      if (upcomingOk) _upcomingMatches = upcoming;
      _matchesError = !liveOk && !upcomingOk
          ? '${upcomingResponse['error'] ?? liveResponse['error'] ?? 'Matchs indisponibles pour le moment.'}'
          : null;
    });
  }

  Future<void> _loadBalance() async {
    final response = await ApiService.fetchProfile();
    if (!mounted) return;
    if (response['success'] == true) {
      final value = response['balanceGNF'];
      setState(() {
        _loading = false;
        _error = null;
        _balance = value is num ? value.toInt() : int.tryParse('$value');
      });
    } else {
      setState(() {
        _loading = false;
        _error = '${response['error'] ?? 'Solde indisponible'}';
      });
    }
  }

  Future<void> _loadConfig() async {
    final response = await ApiService.fetchPublicSettings();
    if (!mounted) return;
    setState(() {
      _config = PublicAppConfig.fromResponse(response);
    });
  }

  Future<void> _loadStats() async {
    final response = await ApiService.fetchPublicStats();
    if (!mounted) return;
    setState(() {
      _stats = PublicStats.fromResponse(response);
    });
  }

  /// Charge les publicités actives ; en cas d'échec ou de liste vide, aucun
  /// bloc publicitaire n'est affiché.
  Future<void> _loadAds() async {
    Map<String, dynamic> response;
    try {
      response = await ApiService.fetchAds();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _ads = Ad.listFromResponse(response);
    });
  }

  Future<void> _openWallet([int tab = 0]) async {
    await Navigator.pushNamed(context, AppRoutes.wallet, arguments: tab);
    if (!mounted) return;
    await _loadBalance();
  }

  void _openTournaments() {
    Navigator.pushNamed(context, AppRoutes.tournaments);
  }

  void _openChessLobby() {
    Navigator.pushNamed(
      context,
      AppRoutes.gameRoom,
      arguments: const GameRoomArgs(
        gameId: 'chess_online',
        gameTitle: 'Échecs',
        gameType: 'chess',
      ),
    );
  }

  void _openRoulette() {
    Navigator.pushNamed(context, AppRoutes.roulette);
  }

  void _openSlots() {
    Navigator.pushNamed(context, AppRoutes.slots);
  }

  void _openAviator() {
    Navigator.pushNamed(context, AppRoutes.aviator);
  }

  void _openMines() {
    Navigator.pushNamed(context, AppRoutes.mines);
  }

  void _openPlinko() {
    Navigator.pushNamed(context, AppRoutes.plinko);
  }

  void _openWheel() {
    Navigator.pushNamed(context, AppRoutes.wheel);
  }

  void _openPenalty() {
    Navigator.pushNamed(context, AppRoutes.penalty);
  }

  void _openVirtual() {
    Navigator.pushNamed(context, AppRoutes.virtual);
  }

  void _openLoto() {
    Navigator.pushNamed(context, AppRoutes.loto);
  }

  void _openJackpot() {
    Navigator.pushNamed(context, AppRoutes.jackpot);
  }

  void _openChallenges() {
    Navigator.pushNamed(context, AppRoutes.challenges);
  }

  void _openPronostics() {
    Navigator.pushNamed(context, AppRoutes.pronostics);
  }

  void _openFootball() {
    Navigator.pushNamed(context, AppRoutes.football);
  }

  void _openUniverse(GameUniverse game) {
    if (!_config.isGameEnabled(game.id)) return;
    switch (game.id) {
      case 'roulette':
        _openRoulette();
      case 'chess':
        _openChessLobby();
      case 'aviator':
        _openAviator();
      case 'slots':
        _openSlots();
      case 'mines':
        _openMines();
      case 'plinko':
        _openPlinko();
      case 'wheel':
        _openWheel();
      case 'penalty':
        _openPenalty();
      case 'virtual':
        _openVirtual();
      case 'loto':
        _openLoto();
      case 'jackpot':
        _openJackpot();
      case 'challenges':
        _openChallenges();
      case 'pronostics':
        _openPronostics();
      case 'football':
        _openFootball();
    }
  }

  void _showMessage(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  /// Ajoute, remplace ou retire la sélection 1X2 touchée sur une carte match.
  void _toggleHomeOdd(FootballMatch match, FootballSelectionOption option) {
    if (!match.isBettingOpenAt(DateTime.now())) {
      _showMessage('Les paris sont fermés pour ce match.');
      return;
    }
    final cart = footballCouponCart;
    final existing = cart.selectionForMatch(match.id);
    final same =
        existing != null &&
        existing.market == option.market &&
        existing.selection == option.selection;
    if (same) {
      cart.remove(match.id);
      HapticFeedback.selectionClick();
      _showMessage('${option.label} retiré du coupon.');
      return;
    }
    if (existing == null && cart.isFull) {
      _showMessage(
        'Le coupon accepte $footballComboMaxLegs sélections maximum.',
      );
      return;
    }
    cart.add(FootballComboSelection.fromMatch(match, option));
    HapticFeedback.selectionClick();
    final replaced = existing != null;
    _showMessage(
      replaced
          ? 'Sélection remplacée dans le coupon : ${option.label}.'
          : 'Ajouté au coupon : ${option.label} · cote '
                '${formatFootballOdds(option.odds)}.',
      action: SnackBarAction(label: 'Coupon', onPressed: _openCoupon),
    );
  }

  /// Ouvre le coupon : onglet dédié quand la coque principale le fournit,
  /// sinon feuille modale habituelle.
  Future<void> _openCoupon() async {
    final handler = widget.onOpenCoupon;
    if (handler != null) {
      handler();
      return;
    }
    final cart = footballCouponCart;
    if (cart.isEmpty) return;
    final outcome = await showFootballComboSheet(
      context,
      cart: cart,
      balanceGNF: _balance,
      onBalanceChanged: (value) {
        if (mounted) setState(() => _balance = value);
      },
    );
    if (!mounted) return;
    if (outcome != null && outcome.comboPlaced) cart.clear();
    if (outcome != null && !outcome.isEmpty) await _loadBalance();
  }

  Future<void> _openHomeMatch(FootballMatch match) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            FootballMatchScreen(match: match, cart: footballCouponCart),
      ),
    );
    if (!mounted) return;
    await _loadBalance();
    if (mounted && _config.isGameEnabled('football')) {
      await _loadMatches();
    }
  }

  /// Section « Matchs en direct & à venir » : direct et coups d'envoi dans les
  /// 48 prochaines heures, avec ajout direct au coupon partagé.
  Widget _buildMatchesSection() {
    return ListenableBuilder(
      listenable: footballCouponCart,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Expanded(
                  child: _SectionTitle(
                    title: 'Matchs en direct & à venir',
                    subtitle:
                        'Direct et coups d’envoi dans les 48 prochaines heures',
                  ),
                ),
                IconButton(
                  key: const Key('home-matches-refresh'),
                  tooltip: 'Actualiser les matchs',
                  onPressed: _loadingMatches ? null : _loadMatches,
                  icon: _loadingMatches
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(
                          Icons.refresh_rounded,
                          color: AppColors.muted,
                          size: 20,
                        ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (footballCouponCart.isNotEmpty) ...[
              FootballComboCartBar(
                cart: footballCouponCart,
                onOpen: _openCoupon,
              ),
              const SizedBox(height: 10),
            ],
            ..._matchStates(),
          ],
        );
      },
    );
  }

  List<Widget> _matchStates() {
    if (!_matchesLoaded ||
        (_loadingMatches && _liveMatches.isEmpty && _upcomingMatches.isEmpty)) {
      return const [
        _MatchesNoticeCard(
          key: Key('home-matches-loading'),
          icon: Icons.sports_soccer_rounded,
          title: 'Chargement des matchs…',
        ),
      ];
    }
    if (_matchesError != null &&
        _liveMatches.isEmpty &&
        _upcomingMatches.isEmpty) {
      return [
        _MatchesNoticeCard(
          key: const Key('home-matches-error'),
          icon: Icons.cloud_off_rounded,
          title: 'Matchs indisponibles pour le moment',
          message: _matchesError!,
          actionLabel: 'Réessayer',
          onAction: _loadMatches,
        ),
      ];
    }
    if (_liveMatches.isEmpty && _upcomingMatches.isEmpty) {
      return [
        _MatchesNoticeCard(
          key: const Key('home-matches-empty'),
          icon: Icons.sports_soccer_rounded,
          title: 'Aucun match en direct ni dans les 48 prochaines heures',
          message: 'Revenez plus tard ou consultez toutes les compétitions.',
          actionLabel: 'Voir les compétitions',
          onAction: widget.onOpenCompetitions,
        ),
      ];
    }
    final live = _liveMatches.take(5).toList(growable: false);
    final upcoming = _upcomingMatches.take(6).toList(growable: false);
    final groups = footballGroupMatchesByDay(upcoming);
    return [
      if (live.isNotEmpty) ...[
        _HomeMatchGroupHeader(
          label: 'En direct',
          count: _liveMatches.length,
          color: AppColors.green,
          live: true,
        ),
        const SizedBox(height: 8),
        for (final match in live) ...[
          _HomeMatchCard(
            key: Key('home-live-match-${match.id}'),
            match: match,
            cart: footballCouponCart,
            onTap: () => _openHomeMatch(match),
            onPickOdd: (option) => _toggleHomeOdd(match, option),
          ),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 4),
      ],
      if (groups.isNotEmpty) ...[
        _HomeMatchGroupHeader(
          label: 'À venir · 48 h',
          count: _upcomingMatches.length,
          color: AppColors.gold,
        ),
        const SizedBox(height: 8),
        for (final group in groups) ...[
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Row(
              children: [
                Text(
                  group.label,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Divider(color: AppColors.border, height: 1),
                ),
              ],
            ),
          ),
          for (final match in group.matches) ...[
            _HomeMatchCard(
              key: Key('home-upcoming-match-${match.id}'),
              match: match,
              cart: footballCouponCart,
              onTap: () => _openHomeMatch(match),
              onPickOdd: (option) => _toggleHomeOdd(match, option),
            ),
            const SizedBox(height: 10),
          ],
        ],
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            key: const Key('home-matches-see-all'),
            onPressed: _openFootball,
            icon: const Icon(Icons.arrow_forward_rounded, size: 16),
            label: const Text('Tous les matchs'),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildMaintenanceChildren(String name) {
    final config = _config;
    return [
      _TopBar(name: name),
      const SizedBox(height: 36),
      _MaintenanceCard(
        message: config.displayMaintenanceMessage,
        onRetry: _loadAll,
      ),
      if (config.hasAnnouncement) ...[
        const SizedBox(height: 14),
        _AnnouncementBanner(text: config.announcement),
      ],
      const SizedBox(height: 24),
      const _TrustBanner(),
    ];
  }

  List<Widget> _buildContentChildren(String name) {
    final config = _config;
    final enabledUniverses = gameUniverses
        .where((game) => config.isGameEnabled(game.id))
        .toList(growable: false);
    final footballEnabled = config.isGameEnabled('football');
    final slotsEnabled = config.isGameEnabled('slots');
    final tournamentsEnabled = config.isGameEnabled('tournaments');
    final challengesEnabled = config.isGameEnabled('challenges');
    final pronosticsEnabled = config.isGameEnabled('pronostics');
    final showTournamentBanner = tournamentsEnabled;

    return [
      _TopBar(name: name),
      if (config.hasAnnouncement) ...[
        const SizedBox(height: 16),
        _AnnouncementBanner(text: config.announcement),
      ],
      const SizedBox(height: 20),
      _WalletCard(
        balance: _balance,
        loading: _loading,
        error: _error,
        onDeposit: () => _openWallet(0),
        onWithdraw: () => _openWallet(1),
        onRefresh: _loadBalance,
      ),
      if (_ads.isNotEmpty) ...[
        const SizedBox(height: 14),
        AdBanner(ads: _ads),
      ],
      if (_stats case final stats?
          when stats.hasActivity && config.communityEnabled) ...[
        const SizedBox(height: 22),
        CommunityHighlights(stats: stats),
        if (config.recentWinnersEnabled && stats.recentWinners.isNotEmpty) ...[
          const SizedBox(height: 12),
          WinnersFeedCard(stats: stats, maxWinners: 3),
        ],
      ],
      if (footballEnabled) ...[
        const SizedBox(height: 26),
        _buildMatchesSection(),
      ],
      const SizedBox(height: 26),
      const _SectionTitle(
        title: 'Accès rapides',
        subtitle: 'Vos opérations essentielles en un geste',
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          _QuickAction(
            icon: Icons.account_balance_wallet_outlined,
            label: 'Portefeuille',
            onTap: () => _openWallet(0),
          ),
          if (footballEnabled)
            _QuickAction(
              icon: Icons.emoji_events_outlined,
              label: 'Compétitions',
              onTap: widget.onOpenCompetitions,
            ),
          if (footballEnabled)
            _QuickAction(
              icon: Icons.playlist_add_check_rounded,
              label: 'Mon coupon',
              onTap: _openCoupon,
            ),
          _QuickAction(
            icon: Icons.history_rounded,
            label: 'Historique',
            onTap: () => Navigator.pushNamed(context, AppRoutes.history),
          ),
        ],
      ),
      const SizedBox(height: 28),
      if (enabledUniverses.isNotEmpty) ...[
        SectionHeader(
          title: 'Univers de jeu',
          actionLabel: 'Tout voir',
          onAction: widget.onOpenGames,
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 220,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: enabledUniverses.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final game = enabledUniverses[index];
              return GameHeroCard(
                game: game,
                width: 282,
                height: 220,
                onTap: () => _openUniverse(game),
              );
            },
          ),
        ),
        const SizedBox(height: 28),
      ] else ...[
        const _SectionTitle(
          title: 'Univers de jeu',
          subtitle: 'Les jeux sont momentanément désactivés',
        ),
        const SizedBox(height: 12),
        const _NoGamesCard(),
        const SizedBox(height: 28),
      ],
      if (showTournamentBanner) ...[
        _TournamentBanner(onTap: _openTournaments),
        const SizedBox(height: 14),
      ],
      if (challengesEnabled) ...[
        _QuickRow(
          icon: Icons.emoji_events_rounded,
          title: 'Défis 1v1',
          subtitle: 'Échecs avec mise : le vainqueur empoche la cagnotte',
          accent: const Color(0xFF1E88E5),
          onTap: _openChallenges,
        ),
        const SizedBox(height: 12),
      ],
      if (pronosticsEnabled) ...[
        _QuickRow(
          icon: Icons.quiz_rounded,
          title: 'Concours de pronostics',
          subtitle: 'Pronostiquez le 1/X/2 et gagnez la dotation',
          accent: const Color(0xFFD81B60),
          onTap: _openPronostics,
        ),
        const SizedBox(height: 12),
      ],
      if (footballEnabled) ...[
        _QuickRow(
          icon: Icons.sports_soccer_rounded,
          title: 'Football',
          subtitle: '1X2, double chance, plus ou moins de buts',
          accent: AppColors.green,
          onTap: _openFootball,
        ),
        const SizedBox(height: 12),
      ],
      if (slotsEnabled) ...[
        _QuickRow(
          icon: Icons.casino_rounded,
          title: 'Machine à sous',
          subtitle: 'Trois rouleaux, gains jusqu’à ×50',
          accent: AppColors.violet,
          onTap: _openSlots,
        ),
        const SizedBox(height: 12),
      ],
      const SizedBox(height: 14),
      const _TrustBanner(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final name = ApiService.displayName.trim();
    final maintenance = _config.maintenanceEnabled;
    return Scaffold(
      backgroundColor: AppColors.midnight,
      body: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: AppColors.glow),
                ),
              ),
            ),
            RefreshIndicator(
              onRefresh: _loadAll,
              color: AppColors.gold,
              backgroundColor: AppColors.surface,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 120),
                children: maintenance
                    ? _buildMaintenanceChildren(name)
                    : _buildContentChildren(name),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 19),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: const TextStyle(
            color: AppColors.muted,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _AnnouncementBanner extends StatelessWidget {
  const _AnnouncementBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.gold.withValues(alpha: 0.24), AppColors.surface],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.42)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              color: AppColors.gold,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.campaign_rounded,
              color: AppColors.onPrimary,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ANNONCE',
                  style: TextStyle(
                    color: AppColors.gold,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  text,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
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

class _MaintenanceCard extends StatelessWidget {
  const _MaintenanceCard({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
      decoration: BoxDecoration(
        gradient: AppColors.nightGradient,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.35)),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.14),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.construction_rounded,
              color: AppColors.gold,
              size: 34,
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Maintenance en cours',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 22,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 14,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Row(
              children: [
                Icon(Icons.shield_outlined, color: AppColors.gold, size: 16),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Vos soldes, paris et parties sont conservés.',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 19),
              label: const Text('Réessayer'),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoGamesCard extends StatelessWidget {
  const _NoGamesCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: const Column(
        children: [
          Icon(Icons.sports_esports_outlined, color: AppColors.muted, size: 34),
          SizedBox(height: 10),
          Text(
            'Aucun jeu disponible pour le moment',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'Les jeux seront de nouveau accessibles très bientôt.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.muted, fontSize: 12, height: 1.4),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            gradient: AppColors.goldGradient,
            borderRadius: BorderRadius.circular(15),
            boxShadow: [
              BoxShadow(
                color: AppColors.gold.withValues(alpha: 0.25),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: const Text(
            'W',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontSize: 24,
              fontWeight: FontWeight.w900,
              letterSpacing: -1,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'WINNERLIFE',
                style: TextStyle(
                  color: AppColors.cream,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                name.isEmpty ? 'GUINÉE · ARÈNE OFFICIELLE' : 'BONJOUR, $name',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.3,
                ),
              ),
            ],
          ),
        ),
        _IconButton(
          icon: Icons.settings_outlined,
          tooltip: 'Paramètres',
          onTap: () => Navigator.pushNamed(context, AppRoutes.settings),
        ),
      ],
    );
  }
}

class _IconButton extends StatelessWidget {
  const _IconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Icon(icon, color: AppColors.cream, size: 21),
          ),
        ),
      ),
    );
  }
}

class _WalletCard extends StatelessWidget {
  const _WalletCard({
    required this.balance,
    required this.loading,
    required this.error,
    required this.onDeposit,
    required this.onWithdraw,
    required this.onRefresh,
  });

  final int? balance;
  final bool loading;
  final String? error;
  final VoidCallback onDeposit;
  final VoidCallback onWithdraw;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final compactFilled = FilledButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: AppColors.goldDeep,
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    final compactOutlined = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: BorderSide(color: Colors.white.withValues(alpha: 0.55)),
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    return Container(
      key: const Key('home-wallet-card'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.24),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(21),
        child: Stack(
          children: [
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: AppColors.heroGradient),
              ),
            ),
            Positioned(
              right: -28,
              top: -24,
              bottom: -24,
              width: 150,
              child: Opacity(
                opacity: 0.22,
                child: Image.asset(
                  'assets/games/roulette.jpg',
                  fit: BoxFit.cover,
                  alignment: Alignment.center,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0xFF1040CC),
                      Color(0xE61040CC),
                      Color(0x261040CC),
                    ],
                    stops: [0, 0.6, 1],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: AppColors.gold,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'SOLDE DISPONIBLE',
                          style: TextStyle(
                            color: AppColors.heroMuted,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 28,
                        height: 28,
                        child: IconButton(
                          onPressed: onRefresh,
                          tooltip: 'Rafraîchir le solde',
                          padding: EdgeInsets.zero,
                          iconSize: 17,
                          icon: const Icon(
                            Icons.refresh_rounded,
                            color: AppColors.heroMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (loading && balance == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 5),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: Text(
                            formatAmount(balance ?? 0),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -1,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'GNF',
                          style: TextStyle(
                            color: AppColors.heroMuted,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1,
                          ),
                        ),
                      ],
                    ),
                  if (error != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Text(
                        'Solde indisponible pour le moment',
                        style: TextStyle(color: Color(0xFFFFD5D5), fontSize: 11),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: onDeposit,
                          style: compactFilled,
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('Déposer'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onWithdraw,
                          style: compactOutlined,
                          icon: const Icon(
                            Icons.arrow_upward_rounded,
                            size: 15,
                          ),
                          label: const Text('Retirer'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(18),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.border),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    AppColors.gold.withValues(alpha: 0.10),
                    AppColors.surface,
                  ],
                ),
              ),
              child: Column(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, color: AppColors.gold, size: 20),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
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

class _TournamentBanner extends StatelessWidget {
  const _TournamentBanner({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            gradient: AppColors.goldGradient,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: const Icon(
                    Icons.emoji_events_rounded,
                    color: AppColors.onPrimary,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tournois WinnerLife',
                        style: TextStyle(
                          color: AppColors.onPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Échecs, roulette et machines à sous : inscriptions et '
                        'cagnotte en GNF.',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(
                  Icons.arrow_forward_rounded,
                  color: AppColors.onPrimary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickRow extends StatelessWidget {
  const _QuickRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: accent, size: 23),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.muted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrustBanner extends StatelessWidget {
  const _TrustBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.18)),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_outlined, color: AppColors.gold, size: 21),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Un jeu arbitré côté serveur',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Coups, horloge, soldes et résultats sont validés par le '
                  'serveur. Aucun montant n’est décidé par le téléphone.',
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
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

/// État chargement / vide / erreur de la section matchs de l'accueil.
class _MatchesNoticeCard extends StatelessWidget {
  const _MatchesNoticeCard({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final detail = message;
    final label = actionLabel;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(icon, color: AppColors.gold, size: 19),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.cream,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        height: 1.3,
                      ),
                    ),
                    if (detail != null && detail.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (label != null && onAction != null) ...[
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.gold,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(label),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HomeMatchGroupHeader extends StatelessWidget {
  const _HomeMatchGroupHeader({
    required this.label,
    required this.count,
    required this.color,
    this.live = false,
  });

  final String label;
  final int count;
  final Color color;
  final bool live;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 12.5,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        if (live) ...[
          const SizedBox(width: 6),
          const Text(
            'En cours',
            style: TextStyle(color: AppColors.muted, fontSize: 10.5),
          ),
        ],
      ],
    );
  }
}

class _HomeStatusPill extends StatelessWidget {
  const _HomeStatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _HomeOddTile extends StatelessWidget {
  const _HomeOddTile({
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
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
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
                const SizedBox(width: 5),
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

/// Carte match compacte de l'accueil : statut, score ou VS, équipes avec
/// logos, horaire / compte à rebours et cotes 1X2 rapides quand les paris
/// sont ouverts.
class _HomeMatchCard extends StatelessWidget {
  const _HomeMatchCard({
    super.key,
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
    final date = formatDateTime(match.startsAt?.toIso8601String());
    if (match.isLive) {
      return [
        footballLiveLabel(match.live),
        if (date.isNotEmpty) date,
      ].join(' · ');
    }
    final countdown = footballCountdownLabel(match.startsAt);
    return [
      if (date.isNotEmpty) date else 'Date à confirmer',
      if (countdown.isNotEmpty) countdown,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final open = match.isBettingOpenAt(DateTime.now());
    final accent = footballMatchStatusColor(match);
    final score = match.displayScore;
    final List<({String code, FootballSelectionOption option})> quickOdds = open
        ? footballQuick1x2(match)
        : const [];
    final competition = match.competition?.trim();
    final competitionInfo = competitionIdentityFor(competition);
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: open
                  ? AppColors.gold.withValues(alpha: 0.36)
                  : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (match.sport != 'football') ...[
                    Icon(
                      footballSportIcon(match.sport),
                      size: 13,
                      color: AppColors.gold,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      match.sportLabel,
                      style: const TextStyle(
                        color: AppColors.gold,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (competitionInfo != null) ...[
                    CompetitionEmblem(
                      key: Key('home-competition-emblem-${match.id}'),
                      identity: competitionInfo,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      competition == null || competition.isEmpty
                          ? 'Match'
                          : competition,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _HomeStatusPill(
                    label: footballMatchStatusLabel(match),
                    color: accent,
                  ),
                ],
              ),
              const SizedBox(height: 10),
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
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 7),
                        FootballTeamLogo(
                          key: Key('home-match-home-logo-${match.id}'),
                          url: match.homeTeamLogo,
                          sport: match.sport,
                          size: 26,
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Text(
                        score == null
                            ? 'VS'
                            : '${score.homeGoals} – ${score.awayGoals}',
                        style: TextStyle(
                          color: score == null
                              ? AppColors.muted
                              : AppColors.cream,
                          fontSize: score == null ? 10.5 : 14,
                          fontWeight: FontWeight.w900,
                          letterSpacing: score == null ? 1 : 0,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Row(
                      children: [
                        FootballTeamLogo(
                          key: Key('home-match-away-logo-${match.id}'),
                          url: match.awayTeamLogo,
                          sport: match.sport,
                          size: 26,
                        ),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            match.awayTeam,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.cream,
                              fontSize: 13.5,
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
              const SizedBox(height: 9),
              Row(
                children: [
                  const Icon(
                    Icons.schedule_rounded,
                    size: 13,
                    color: AppColors.muted,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      _scheduleLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  if (open) ...[
                    const SizedBox(width: 6),
                    const Text(
                      'Cotes',
                      style: TextStyle(
                        color: AppColors.gold,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.gold,
                      size: 17,
                    ),
                  ],
                ],
              ),
              if (quickOdds.isNotEmpty) ...[
                const SizedBox(height: 9),
                Row(
                  children: [
                    for (var i = 0; i < quickOdds.length; i++) ...[
                      if (i > 0) const SizedBox(width: 7),
                      Expanded(
                        child: _HomeOddTile(
                          key: Key(
                            'home-quick-odd-${match.id}-'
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
