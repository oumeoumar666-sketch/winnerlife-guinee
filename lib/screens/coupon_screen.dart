import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../casino/casino_common.dart';
import '../football/football_combo_sheet.dart';
import '../football/football_screen.dart';
import '../theme/app_theme.dart';

/// Onglet Coupon : vue complète du panier de sélections partagé avec
/// l'accueil, la liste des matchs et les fiches match.
///
/// Le joueur y règle chaque pari simple ou valide un combiné (2 à 8 matchs).
/// Le serveur reste seul juge de l'ouverture des paris, de la cote figée, du
/// débit de la mise et du règlement.
class CouponScreen extends StatefulWidget {
  const CouponScreen({super.key, this.onBrowseMatches, this.onOpenMyBets});

  /// Ouvre la liste des matchs (par défaut l'écran Football).
  final VoidCallback? onBrowseMatches;

  /// Ouvre « Mes paris » (par défaut l'écran Football, onglet dédié).
  final VoidCallback? onOpenMyBets;

  @override
  State<CouponScreen> createState() => _CouponScreenState();
}

class _CouponScreenState extends State<CouponScreen> {
  int? _balance;
  bool _loadingBalance = true;

  @override
  void initState() {
    super.initState();
    _loadBalance();
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      if (balance != null) _balance = balance;
      _loadingBalance = false;
    });
  }

  Future<void> _refreshBalance() async {
    if (mounted) setState(() => _loadingBalance = true);
    await _loadBalance();
  }

  Future<void> _openFootball({int tab = 0}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => FootballScreen(initialTab: tab)),
    );
    if (!mounted) return;
    await _loadBalance();
  }

  void _browseMatches() {
    final callback = widget.onBrowseMatches;
    if (callback != null) {
      callback();
      return;
    }
    _openFootball();
  }

  void _openMyBets() {
    final callback = widget.onOpenMyBets;
    if (callback != null) {
      callback();
      return;
    }
    _openFootball(tab: 1);
  }

  void _handleOutcome(FootballSlipOutcome outcome) {
    if (outcome.comboPlaced) footballCouponCart.clear();
    HapticFeedback.lightImpact();
    final String message;
    if (outcome.comboPlaced && outcome.singlesPlaced == 0) {
      message = 'Combiné enregistré. Retrouvez-le dans « Mes paris ».';
    } else if (outcome.comboPlaced) {
      message =
          'Combiné et ${outcome.singlesPlaced} pari'
          '${outcome.singlesPlaced > 1 ? 's' : ''} simple'
          '${outcome.singlesPlaced > 1 ? 's' : ''} enregistrés. '
          'Retrouvez-les dans « Mes paris ».';
    } else {
      final plural = outcome.singlesPlaced > 1;
      message =
          '${outcome.singlesPlaced} pari${plural ? 's' : ''} simple'
          '${plural ? 's' : ''} enregistré${plural ? 's' : ''}. '
          'Retrouvez-${plural ? 'les' : 'le'} dans « Mes paris ».';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(label: 'Mes paris', onPressed: _openMyBets),
        ),
      );
    _loadBalance();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Coupon'),
        actions: [
          IconButton(
            tooltip: 'Actualiser le solde',
            onPressed: _loadingBalance ? null : _refreshBalance,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadBalance,
        color: AppColors.gold,
        backgroundColor: AppColors.surface,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 120),
          children: [
            CasinoBalanceBanner(
              balance: _balance,
              loading: _loadingBalance && _balance == null,
              onRefresh: _loadBalance,
            ),
            const SizedBox(height: 14),
            ListenableBuilder(
              listenable: footballCouponCart,
              builder: (context, _) {
                final empty = footballCouponCart.isEmpty;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FootballSlipPanel(
                      key: const Key('football-coupon-panel'),
                      cart: footballCouponCart,
                      balanceGNF: _balance,
                      onBalanceChanged: (value) {
                        if (mounted) setState(() => _balance = value);
                      },
                      onOutcome: _handleOutcome,
                      embedded: true,
                    ),
                    const SizedBox(height: 14),
                    if (empty) ...[
                      FilledButton.icon(
                        key: const Key('football-coupon-browse'),
                        onPressed: _browseMatches,
                        icon: const Icon(Icons.sports_soccer_rounded, size: 19),
                        label: const Text('Choisir des matchs'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        key: const Key('football-coupon-my-bets'),
                        onPressed: _openMyBets,
                        icon: const Icon(Icons.receipt_long_rounded, size: 18),
                        label: const Text('Voir mes paris'),
                      ),
                    ] else ...[
                      OutlinedButton.icon(
                        key: const Key('football-coupon-browse'),
                        onPressed: _browseMatches,
                        icon: const Icon(Icons.add_rounded, size: 19),
                        label: const Text('Ajouter des matchs'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        key: const Key('football-coupon-my-bets'),
                        onPressed: _openMyBets,
                        icon: const Icon(Icons.receipt_long_rounded, size: 18),
                        label: const Text('Voir mes paris'),
                      ),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: 18),
            const _CouponInfoCard(),
          ],
        ),
      ),
    );
  }
}

class _CouponInfoCard extends StatelessWidget {
  const _CouponInfoCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.22)),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_outlined, color: AppColors.gold, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Un coupon contrôlé par le serveur',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Une seule sélection par match. En simple, chaque pari est '
                  'validé séparément avec sa propre mise ; en combiné, toutes '
                  'les sélections doivent gagner (2 à 8 matchs). Le serveur '
                  'fige la cote réelle, débite la mise et crédite le gain au '
                  'règlement.',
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
