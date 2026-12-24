import 'package:flutter/material.dart';

import '../api_service.dart';
import '../models/public_app_config.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/game_art.dart';
import '../widgets/game_hero_card.dart';

/// Accueil « Nuit d'Or » : solde réel, annonce de l'administration, univers de
/// jeu et raccourcis. Les réglages publics (`/settings/public`) pilotent la
/// maintenance, le bandeau d'annonce et les jeux masqués.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenCompetitions,
    required this.onOpenGames,
  });

  /// Ouvre l'onglet Compétition de la coque principale.
  final VoidCallback onOpenCompetitions;

  /// Ouvre l'onglet Jeux de la coque principale.
  final VoidCallback onOpenGames;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int? _balance;
  bool _loading = true;
  String? _error;
  PublicAppConfig _config = const PublicAppConfig();

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    await Future.wait([_loadBalance(), _loadConfig()]);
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

  Future<void> _openWallet([int tab = 0]) async {
    await Navigator.pushNamed(context, AppRoutes.wallet, arguments: tab);
    if (!mounted) return;
    await _loadBalance();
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
      case 'football':
        _openFootball();
    }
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
    final chessEnabled = config.isGameEnabled('chess');
    final tournamentsEnabled = config.isGameEnabled('tournaments');
    final showTournamentBanner = chessEnabled && tournamentsEnabled;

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
          _QuickAction(
            icon: Icons.history_rounded,
            label: 'Historique',
            onTap: () => Navigator.pushNamed(context, AppRoutes.history),
          ),
          _QuickAction(
            icon: Icons.leaderboard_outlined,
            label: 'Classement',
            onTap: () => Navigator.pushNamed(context, AppRoutes.leaderboard),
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
        _TournamentBanner(onTap: _openChessLobby),
        const SizedBox(height: 14),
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
              color: Color(0xFF21180A),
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
            color: Colors.black.withValues(alpha: 0.35),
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
              color: Color(0xFF21180A),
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
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(27),
        child: Stack(
          children: [
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: AppColors.nightGradient),
              ),
            ),
            Positioned(
              right: -36,
              top: -30,
              bottom: -30,
              width: 210,
              child: Opacity(
                opacity: 0.2,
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
                      Color(0xFF171021),
                      Color(0xE6171021),
                      Color(0x33171021),
                    ],
                    stops: [0, 0.55, 1],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: AppColors.gold,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'SOLDE DISPONIBLE',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.4,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: onRefresh,
                        tooltip: 'Rafraîchir le solde',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.refresh_rounded,
                          color: AppColors.muted,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  if (loading && balance == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: SizedBox(
                        width: 26,
                        height: 26,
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
                              color: AppColors.cream,
                              fontSize: 38,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -1.6,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'GNF',
                          style: TextStyle(
                            color: AppColors.gold,
                            fontSize: 13,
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
                        style: TextStyle(color: AppColors.red, fontSize: 11),
                      ),
                    ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: onDeposit,
                          icon: const Icon(Icons.add_rounded, size: 19),
                          label: const Text('Déposer'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onWithdraw,
                          icon: const Icon(
                            Icons.arrow_upward_rounded,
                            size: 18,
                          ),
                          label: const Text('Retirer'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Row(
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        color: AppColors.muted,
                        size: 14,
                      ),
                      SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Dépôts et retraits Mobile Money validés par un opérateur.',
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 10.5,
                            height: 1.3,
                          ),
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
                    color: const Color(0xFF21180A).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: const Icon(
                    Icons.emoji_events_rounded,
                    color: Color(0xFF21180A),
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tournois d’échecs',
                        style: TextStyle(
                          color: Color(0xFF21180A),
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Dans le salon Échecs : inscriptions et cagnotte en GNF.',
                        style: TextStyle(
                          color: Color(0xB321180A),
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
                  color: Color(0xFF21180A),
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
