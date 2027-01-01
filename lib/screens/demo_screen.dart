import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../football/competition_identity.dart';
import '../football/football_logic.dart';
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
import 'legal_screen.dart';

/// Solde fictif affiché dans le portefeuille de démonstration.
const int _demoBalanceGNF = 100000;

/// Page démo publique : c'est le premier écran d'un visiteur qui n'est ni
/// connecté ni inscrit. Les boutons « Connexion » et « Inscription » sont en
/// haut de la page ; le visiteur découvre ensuite le portefeuille (solde
/// fictif), les matchs publics et les univers de jeu. Toute action réelle
/// (pari, jeu, dépôt, retrait) ouvre une invitation à se connecter ou à créer
/// un compte.
class DemoScreen extends StatefulWidget {
  const DemoScreen({super.key});

  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  PublicAppConfig _config = const PublicAppConfig();
  bool _loadingConfig = true;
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
    await Future.wait([_loadConfig(), _loadStats(), _loadAds()]);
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

  Future<void> _loadConfig() async {
    final response = await ApiService.fetchPublicSettings();
    if (!mounted) return;
    setState(() {
      _config = PublicAppConfig.fromResponse(response);
      _loadingConfig = false;
    });
  }

  Future<void> _loadStats() async {
    final response = await ApiService.fetchPublicStats();
    if (!mounted) return;
    setState(() {
      _stats = PublicStats.fromResponse(response);
    });
  }

  /// Charge les publicités actives ; en cas d'échec ou de liste vide, rien
  /// n'est affiché.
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

  /// Ouvre l'écran de connexion (`signUp: false`) ou d'inscription
  /// (`signUp: true`) par-dessus la page démo.
  void _openAuth({required bool signUp}) {
    Navigator.of(context).pushNamed(AppRoutes.auth, arguments: signUp);
  }

  /// Explique qu'un compte est nécessaire puis laisse choisir entre
  /// inscription et connexion.
  Future<void> _promptAccount({String? reason}) async {
    HapticFeedback.selectionClick();
    final signUp = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _DemoAccountSheet(reason: reason),
    );
    if (!mounted || signUp == null) return;
    _openAuth(signUp: signUp);
  }

  void _promptBet(FootballMatch match) {
    _promptAccount(
      reason:
          'Crée un compte ou connecte-toi pour parier sur '
          '${match.homeTeam} – ${match.awayTeam}.',
    );
  }

  Widget _buildMatchesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: _DemoSectionTitle(
                title: 'Matchs en direct & à venir',
                subtitle: 'Cotes réelles affichées en aperçu — inscription requise pour parier',
              ),
            ),
            IconButton(
              key: const Key('demo-matches-refresh'),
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
        ..._matchStates(),
      ],
    );
  }

  List<Widget> _matchStates() {
    if (!_matchesLoaded ||
        (_loadingMatches && _liveMatches.isEmpty && _upcomingMatches.isEmpty)) {
      return const [
        _DemoNoticeCard(
          key: Key('demo-matches-loading'),
          icon: Icons.sports_soccer_rounded,
          title: 'Chargement des matchs…',
        ),
      ];
    }
    if (_matchesError != null &&
        _liveMatches.isEmpty &&
        _upcomingMatches.isEmpty) {
      return [
        _DemoNoticeCard(
          key: const Key('demo-matches-error'),
          icon: Icons.cloud_off_rounded,
          title: 'Matchs indisponibles pour le moment',
          message: _matchesError!,
          actionLabel: 'Réessayer',
          onAction: _loadMatches,
        ),
      ];
    }
    if (_liveMatches.isEmpty && _upcomingMatches.isEmpty) {
      return const [
        _DemoNoticeCard(
          key: Key('demo-matches-empty'),
          icon: Icons.sports_soccer_rounded,
          title: 'Aucun match en direct ni dans les 48 prochaines heures',
          message: 'Crée ton compte pour être prévenu des prochains matchs.',
        ),
      ];
    }
    final live = _liveMatches.take(3).toList(growable: false);
    final upcoming = _upcomingMatches.take(4).toList(growable: false);
    return [
      if (live.isNotEmpty) ...[
        _DemoGroupHeader(
          label: 'En direct',
          count: _liveMatches.length,
          color: AppColors.green,
          live: true,
        ),
        const SizedBox(height: 8),
        for (final match in live) ...[
          _DemoMatchCard(
            key: Key('demo-match-${match.id}'),
            match: match,
            onTap: () => _promptBet(match),
            onPickOdd: (_) => _promptBet(match),
          ),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 4),
      ],
      if (upcoming.isNotEmpty) ...[
        _DemoGroupHeader(
          label: 'À venir · 48 h',
          count: _upcomingMatches.length,
          color: AppColors.gold,
        ),
        const SizedBox(height: 8),
        for (final match in upcoming) ...[
          _DemoMatchCard(
            key: Key('demo-match-${match.id}'),
            match: match,
            onTap: () => _promptBet(match),
            onPickOdd: (_) => _promptBet(match),
          ),
          const SizedBox(height: 10),
        ],
      ],
    ];
  }

  List<Widget> _buildMaintenanceChildren() {
    return [
      _DemoMaintenanceCard(
        message: _config.displayMaintenanceMessage,
        onRetry: _loadAll,
      ),
      const SizedBox(height: 16),
      const _DemoTrustNote(),
    ];
  }

  List<Widget> _buildContentChildren() {
    final enabledUniverses = gameUniverses
        .where((game) => _config.isGameEnabled(game.id))
        .toList(growable: false);
    final footballEnabled = _config.isGameEnabled('football');
    return [
      _DemoHero(onSignUp: () => _openAuth(signUp: true)),
      if (_stats case final stats?
          when stats.hasCommunity && _config.communityEnabled) ...[
        const SizedBox(height: 14),
        CommunityHighlights(stats: stats),
        if (_config.recentWinnersEnabled && stats.recentWinners.isNotEmpty) ...[
          const SizedBox(height: 12),
          WinnersFeedCard(stats: stats, maxWinners: 3),
        ],
      ],
      const SizedBox(height: 14),
      _DemoWalletCard(
        onDeposit: () => _promptAccount(
          reason:
              'Crée un compte pour déposer de l’argent Mobile Money sur ton '
              'portefeuille.',
        ),
        onWithdraw: () => _promptAccount(
          reason:
              'Crée un compte pour retirer tes gains vers Orange Money ou '
              'MTN MoMo.',
        ),
      ),
      if (_ads.isNotEmpty) ...[
        const SizedBox(height: 14),
        AdBanner(ads: _ads),
      ],
      if (footballEnabled) ...[
        const SizedBox(height: 22),
        _buildMatchesSection(),
      ],
      const SizedBox(height: 22),
      const SectionHeader(title: 'Univers de jeu'),
      const SizedBox(height: 10),
      if (enabledUniverses.isNotEmpty)
        SizedBox(
          height: 200,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: enabledUniverses.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final game = enabledUniverses[index];
              return GameHeroCard(
                key: Key('demo-game-${game.id}'),
                game: game,
                width: 250,
                height: 200,
                onTap: () => _promptAccount(
                  reason:
                      'Crée un compte pour jouer à ${game.title} en mode réel.',
                ),
              );
            },
          ),
        )
      else
        const _DemoNoticeCard(
          key: Key('demo-games-empty'),
          icon: Icons.sports_esports_rounded,
          title: 'Les jeux sont momentanément désactivés',
          message: 'Reviens un peu plus tard pour découvrir l’arène.',
        ),
      const SizedBox(height: 22),
      const SectionHeader(title: 'Pourquoi créer un compte ?'),
      const SizedBox(height: 10),
      const _DemoBenefits(),
      const SizedBox(height: 20),
      _DemoCta(
        onSignIn: () => _openAuth(signUp: false),
        onSignUp: () => _openAuth(signUp: true),
      ),
      const SizedBox(height: 16),
      const _DemoTrustNote(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    // Tant que la configuration publique n'est pas arrivée, on évite
    // d'afficher un contenu qui pourrait contredire la maintenance.
    final waiting = _loadingConfig;
    return Scaffold(
      key: const Key('demo-screen'),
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
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 36),
                children: [
                  _DemoHeader(
                    onSignIn: () => _openAuth(signUp: false),
                    onSignUp: () => _openAuth(signUp: true),
                  ),
                  const SizedBox(height: 16),
                  if (_config.hasAnnouncement) ...[
                    _DemoAnnouncement(text: _config.announcement),
                    const SizedBox(height: 14),
                  ],
                  if (waiting)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  else if (_config.maintenanceEnabled)
                    ..._buildMaintenanceChildren()
                  else
                    ..._buildContentChildren(),
                  const SizedBox(height: 22),
                  const _DemoLegalFooter(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// En-tête : marque + boutons Inscription / Connexion en haut de la page
// ---------------------------------------------------------------------------

class _DemoHeader extends StatelessWidget {
  const _DemoHeader({required this.onSignIn, required this.onSignUp});

  final VoidCallback onSignIn;
  final VoidCallback onSignUp;

  @override
  Widget build(BuildContext context) {
    const brand = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _BrandMark(size: 36),
        SizedBox(width: 9),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'WINNERLIFE',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 14,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.5,
              ),
            ),
            SizedBox(height: 1),
            Text(
              'MODE DÉMO · GUINÉE',
              style: TextStyle(
                color: AppColors.muted,
                fontSize: 8.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
              ),
            ),
          ],
        ),
      ],
    );
    final buttons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _HeaderAuthButton(
          key: const Key('demo-signin-button'),
          label: 'Connexion',
          filled: false,
          onTap: onSignIn,
        ),
        const SizedBox(width: 6),
        _HeaderAuthButton(
          key: const Key('demo-signup-button'),
          label: 'Inscription',
          filled: true,
          onTap: onSignUp,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Écrans très étroits : la marque passe au-dessus des deux boutons
        // pour qu'ils restent lisibles et faciles à toucher.
        if (constraints.maxWidth < 330) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: brand,
                ),
              ),
              const SizedBox(height: 10),
              buttons,
            ],
          );
        }
        return Row(
          children: [
            const Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: brand,
                ),
              ),
            ),
            const SizedBox(width: 8),
            buttons,
          ],
        );
      },
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: AppColors.goldGradient,
        borderRadius: BorderRadius.circular(size * 0.32),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.25),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        'W',
        style: TextStyle(
          color: AppColors.onPrimary,
          fontSize: size * 0.58,
          fontWeight: FontWeight.w900,
          letterSpacing: -1,
        ),
      ),
    );
  }
}

class _HeaderAuthButton extends StatelessWidget {
  const _HeaderAuthButton({
    super.key,
    required this.label,
    required this.filled,
    required this.onTap,
  });

  final String label;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    return Material(
      color: filled ? AppColors.gold : AppColors.surface,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: filled ? AppColors.gold : AppColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: filled ? AppColors.onPrimary : AppColors.cream,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              height: 1.1,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Blocs de contenu de la page démo
// ---------------------------------------------------------------------------

class _DemoHero extends StatelessWidget {
  const _DemoHero({required this.onSignUp});

  final VoidCallback onSignUp;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(
        gradient: AppColors.nightGradient,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.visibility_rounded, size: 12, color: AppColors.gold),
                SizedBox(width: 5),
                Text(
                  'MODE DÉMO · SANS COMPTE',
                  style: TextStyle(
                    color: AppColors.gold,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Découvre l’arène WinnerLife',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 21,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Matchs en direct, cotes, casino et échecs : explore la plateforme '
            'librement. Crée ton compte pour parier, jouer et retirer tes gains.',
            style: TextStyle(color: AppColors.muted, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('demo-hero-signup'),
            onPressed: onSignUp,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 42),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
            ),
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
            label: const Text('Créer mon compte gratuitement'),
          ),
          const SizedBox(height: 12),
          const TrustChipsRow(),
        ],
      ),
    );
  }
}

/// Portefeuille de démonstration compact : solde fictif et deux boutons qui
/// invitent à créer un compte (aucun mouvement d'argent réel).
class _DemoWalletCard extends StatelessWidget {
  const _DemoWalletCard({required this.onDeposit, required this.onWithdraw});

  final VoidCallback onDeposit;
  final VoidCallback onWithdraw;

  @override
  Widget build(BuildContext context) {
    final compactFilled = FilledButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: AppColors.goldDeep,
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
    );
    final compactOutlined = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: BorderSide(color: Colors.white.withValues(alpha: 0.55)),
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
    );
    return Container(
      key: const Key('demo-wallet-card'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        gradient: AppColors.heroGradient,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold.withValues(alpha: 0.24),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.account_balance_wallet_outlined,
                color: AppColors.heroMuted,
                size: 15,
              ),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'PORTEFEUILLE DÉMO',
                  style: TextStyle(
                    color: AppColors.heroMuted,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              Text(
                'SOLDE FICTIF',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  formatAmount(_demoBalanceGNF),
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
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const Key('demo-deposit-button'),
                  onPressed: onDeposit,
                  style: compactFilled,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Déposer'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('demo-withdraw-button'),
                  onPressed: onWithdraw,
                  style: compactOutlined,
                  icon: const Icon(Icons.arrow_upward_rounded, size: 15),
                  label: const Text('Retirer'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DemoAccountSheet extends StatelessWidget {
  const _DemoAccountSheet({this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    final detail = reason?.trim();
    return SafeArea(
      top: false,
      child: Container(
        key: const Key('demo-account-sheet'),
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 30,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: AppColors.gold.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.emoji_events_rounded,
                    color: AppColors.gold,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Crée ton compte pour continuer',
                    style: TextStyle(
                      color: AppColors.cream,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              detail != null && detail.isNotEmpty
                  ? detail
                  : 'Cette action est réservée aux joueurs inscrits sur '
                        'WinnerLife.',
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('demo-sheet-signup'),
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 46),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              child: const Text('Créer mon compte'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('demo-sheet-signin'),
              onPressed: () => Navigator.of(context).pop(false),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                textStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: const Text('J’ai déjà un compte — Se connecter'),
            ),
            const SizedBox(height: 2),
            TextButton(
              key: const Key('demo-sheet-dismiss'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Continuer la visite'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DemoCta extends StatelessWidget {
  const _DemoCta({required this.onSignIn, required this.onSignUp});

  final VoidCallback onSignIn;
  final VoidCallback onSignUp;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Prêt à entrer dans l’arène ?',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 16,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Inscription gratuite : parie, joue et retire tes gains en GNF.',
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 11.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const Key('demo-cta-signin'),
                  onPressed: onSignIn,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Se connecter'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  key: const Key('demo-cta-signup'),
                  onPressed: onSignUp,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text('Créer mon compte'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DemoBenefits extends StatelessWidget {
  const _DemoBenefits();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: const Column(
        children: [
          _DemoBenefitRow(
            icon: Icons.account_balance_wallet_outlined,
            title: 'Portefeuille Mobile Money',
            subtitle: 'Dépôts et retraits Orange Money / MTN MoMo validés côté serveur.',
          ),
          Divider(height: 1, color: AppColors.border),
          _DemoBenefitRow(
            icon: Icons.sports_soccer_rounded,
            title: 'Paris & jeux variés',
            subtitle:
                'Football, casino, aviator, machine à sous et échecs en ligne.',
          ),
          Divider(height: 1, color: AppColors.border),
          _DemoBenefitRow(
            icon: Icons.verified_user_outlined,
            title: 'Compte sécurisé',
            subtitle:
                'Connexion par téléphone (code SMS) ou e-mail, transactions '
                'protégées.',
          ),
        ],
      ),
    );
  }
}

class _DemoBenefitRow extends StatelessWidget {
  const _DemoBenefitRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(11),
            ),
            alignment: Alignment.center,
            child: Icon(icon, color: AppColors.gold, size: 17),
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
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11,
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

class _DemoTrustNote extends StatelessWidget {
  const _DemoTrustNote();

  @override
  Widget build(BuildContext context) {
    return const Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.shield_outlined, color: AppColors.muted, size: 14),
        SizedBox(width: 6),
        Flexible(
          child: Text(
            'Solde fictif de démonstration · soldes et résultats validés par le '
            'serveur · réservé aux +18 ans.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 10,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}

/// Liens légaux toujours visibles sur la page publique (avant connexion).
/// Ils ouvrent les documents intégrés à l'application, sans appel réseau.
class _DemoLegalFooter extends StatelessWidget {
  const _DemoLegalFooter();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 28),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 2,
          runSpacing: 2,
          children: [
            _legalLink(
              context,
              keyName: 'demo-legal-mentions',
              label: 'Mentions légales',
              document: LegalDocument.mentions,
            ),
            _legalLink(
              context,
              keyName: 'demo-legal-terms',
              label: 'Conditions d’utilisation',
              document: LegalDocument.terms,
            ),
            _legalLink(
              context,
              keyName: 'demo-legal-privacy',
              label: 'Confidentialité',
              document: LegalDocument.privacy,
            ),
            _legalLink(
              context,
              keyName: 'demo-legal-gaming',
              label: 'Jeu responsable',
              document: LegalDocument.responsibleGaming,
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'WinnerLife · Réservé aux +18 ans · Jouer comporte des risques : '
          'endettement, isolement, dépendance.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.muted, fontSize: 10, height: 1.35),
        ),
      ],
    );
  }

  Widget _legalLink(
    BuildContext context, {
    required String keyName,
    required String label,
    required LegalDocument document,
  }) {
    return TextButton(
      key: Key(keyName),
      onPressed: () =>
          Navigator.of(context).pushNamed(AppRoutes.legal, arguments: document),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.muted,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        minimumSize: const Size(0, 34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          decoration: TextDecoration.underline,
          decorationColor: AppColors.muted,
        ),
      ),
      child: Text(label),
    );
  }
}

class _DemoAnnouncement extends StatelessWidget {
  const _DemoAnnouncement({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.campaign_outlined, color: AppColors.gold, size: 19),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ANNONCE',
                  style: TextStyle(
                    color: AppColors.gold,
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.4,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  text,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 12,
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

class _DemoMaintenanceCard extends StatelessWidget {
  const _DemoMaintenanceCard({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('demo-maintenance'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.construction_rounded,
            color: AppColors.gold,
            size: 26,
          ),
          const SizedBox(height: 10),
          const Text(
            'Maintenance en cours',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 17,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('Réessayer'),
            ),
          ),
        ],
      ),
    );
  }
}

class _DemoSectionTitle extends StatelessWidget {
  const _DemoSectionTitle({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: AppColors.cream,
            fontSize: 17,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: const TextStyle(
            color: AppColors.muted,
            fontSize: 11.5,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

class _DemoNoticeCard extends StatelessWidget {
  const _DemoNoticeCard({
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

class _DemoGroupHeader extends StatelessWidget {
  const _DemoGroupHeader({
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

class _DemoStatusPill extends StatelessWidget {
  const _DemoStatusPill({required this.label, required this.color});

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

class _DemoOddTile extends StatelessWidget {
  const _DemoOddTile({
    super.key,
    required this.code,
    required this.option,
    required this.onTap,
  });

  final String code;
  final FootballSelectionOption option;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '${option.label} · cote ${formatFootballOdds(option.odds)}',
      child: Material(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  code,
                  style: const TextStyle(
                    color: AppColors.muted,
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

/// Carte match compacte de la page démo : identique à l'accueil mais chaque
/// interaction invite à créer un compte ou se connecter.
class _DemoMatchCard extends StatelessWidget {
  const _DemoMatchCard({
    super.key,
    required this.match,
    required this.onTap,
    required this.onPickOdd,
  });

  final FootballMatch match;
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
                      key: Key('demo-competition-emblem-${match.id}'),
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
                  _DemoStatusPill(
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
                    const Icon(
                      Icons.lock_outline_rounded,
                      color: AppColors.gold,
                      size: 13,
                    ),
                    const SizedBox(width: 3),
                    const Text(
                      'Cotes',
                      style: TextStyle(
                        color: AppColors.gold,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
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
                        child: _DemoOddTile(
                          key: Key(
                            'demo-quick-odd-${match.id}-'
                            '${quickOdds[i].option.selection}',
                          ),
                          code: quickOdds[i].code,
                          option: quickOdds[i].option,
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
