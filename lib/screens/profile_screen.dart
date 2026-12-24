import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../football/football_logic.dart';
import '../football/football_screen.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Profil réel du joueur connecté, activité football et accès au portefeuille.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic>? _profile;
  int? _balance;
  bool _loading = true;
  String? _error;
  List<FootballBet> _bets = const [];
  bool _activityLoading = true;
  String? _activityError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await Future.wait([_loadProfile(), _loadActivity()]);
  }

  Future<void> _loadProfile() async {
    final response = await ApiService.fetchProfile();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (response['success'] == true) {
        _profile = response;
        final value = response['balanceGNF'];
        _balance = value is num ? value.toInt() : int.tryParse('$value');
        _error = null;
      } else {
        _error = '${response['error'] ?? 'Profil indisponible'}';
      }
    });
  }

  Future<void> _loadActivity() async {
    if (!ApiService.isAuthenticated) {
      if (mounted) {
        setState(() {
          _activityLoading = false;
          _activityError = null;
          _bets = const [];
        });
      }
      return;
    }
    final response = await ApiService.fetchMyFootballBets();
    if (!mounted) return;
    setState(() {
      _activityLoading = false;
      if (response['success'] == true) {
        _bets = footballBetsFromResponse(response);
        _activityError = null;
      } else {
        _activityError = '${response['error'] ?? 'Activité indisponible'}';
      }
    });
  }

  Future<void> _openWallet(int tab) async {
    await Navigator.pushNamed(context, AppRoutes.wallet, arguments: tab);
    if (!mounted) return;
    await _load();
  }

  Future<void> _openKyc() async {
    await Navigator.pushNamed(context, AppRoutes.kyc, arguments: false);
    if (!mounted) return;
    await _load();
  }

  Future<void> _openFootball([int tab = 0]) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => FootballScreen(initialTab: tab)),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _copy(String label, String value) async {
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      copied = false;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            copied
                ? '$label copié.'
                : 'Copie impossible sur cet appareil : $label.',
          ),
        ),
      );
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text(
          'Vous devrez recevoir un nouveau code par e-mail pour vous reconnecter.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Se déconnecter'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ApiService.logout();
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
      context,
      AppRoutes.auth,
      (route) => false,
    );
  }

  String get _name {
    final name = _profile?['displayName'];
    if (name is String && name.isNotEmpty) return name;
    if (ApiService.displayName.isNotEmpty) return ApiService.displayName;
    return 'Joueur WinnerLife';
  }

  String get _rawPhone {
    final value = _profile?['phone'];
    final raw = value is String && value.isNotEmpty ? value : ApiService.phone;
    return raw;
  }

  String get _phone {
    final raw = _rawPhone;
    if (raw.isEmpty) return 'Numéro non renseigné';
    return raw.startsWith('+') ? raw : '+224 $raw';
  }

  String get _email {
    final value = _profile?['email'];
    final raw = value is String && value.isNotEmpty ? value : ApiService.email;
    return raw.isEmpty ? 'E-mail non renseigné' : raw;
  }

  String get _rawUserId {
    final value = _profile?['userId'];
    return value is String && value.isNotEmpty
        ? value
        : (ApiService.userId ?? '');
  }

  String get _userId => shortId(_rawUserId, length: 12);

  String get _kycStatus {
    final value = _profile?['kycStatus'];
    return value is String && value.isNotEmpty ? value : 'not_submitted';
  }

  String get _kycShortLabel {
    return switch (_kycStatus) {
      'verified' => 'Identité vérifiée',
      'pending' => 'Vérification en attente',
      'rejected' => 'Vérification à refaire',
      _ => 'Identité à vérifier',
    };
  }

  Color get _kycColor {
    return switch (_kycStatus) {
      'verified' => AppColors.green,
      'pending' => Colors.orange,
      'rejected' => AppColors.red,
      _ => AppColors.gold,
    };
  }

  String get _initials {
    final parts = _name
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'WL';
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first.substring(0, 1)}${parts.last.substring(0, 1)}'
        .toUpperCase();
  }

  int get _pendingCount => _bets.where((bet) => bet.isPending).length;
  int get _wonCount => _bets.where((bet) => bet.isWon).length;
  int get _lostCount => _bets.where((bet) => bet.isLost).length;
  int get _stakedGNF => _bets.fold<int>(0, (sum, bet) => sum + bet.stakeGNF);
  int get _netGNF => _bets.fold<int>(0, (sum, bet) => sum + bet.netGNF);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      appBar: AppBar(
        title: const Text('Mon profil'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: AppColors.gold,
        backgroundColor: AppColors.surface,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 118),
          children: [
            if (_loading && _profile == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 64),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.orange.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.cloud_off, color: Colors.orange),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Profil hors ligne',
                              style: TextStyle(
                                color: AppColors.cream,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              _error!,
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: _load,
                        child: const Text('Réessayer'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Center(
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: AppColors.goldGradient,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.gold.withValues(alpha: 0.3),
                        blurRadius: 26,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: CircleAvatar(
                    radius: 44,
                    backgroundColor: AppColors.night,
                    child: Text(
                      _initials,
                      style: const TextStyle(
                        fontSize: 29,
                        fontWeight: FontWeight.w900,
                        color: AppColors.gold,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Center(
                child: Text(
                  _name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.6,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Center(
                child: Text(
                  'Compte WinnerLife',
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _kycColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _kycColor.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _kycStatus == 'verified'
                              ? Icons.verified_rounded
                              : Icons.verified_user_outlined,
                          color: _kycColor,
                          size: 13,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _kycShortLabel,
                          style: TextStyle(
                            color: _kycColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: AppColors.gold.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Text(
                      'JOUEUR · $_userId',
                      style: const TextStyle(
                        color: AppColors.gold,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              if (_kycStatus != 'verified') ...[
                _KycBanner(status: _kycStatus, onTap: _openKyc),
                const SizedBox(height: 16),
              ],
              _personalInfoCard(),
              const SizedBox(height: 16),
              _balanceCard(),
              const SizedBox(height: 16),
              _activityCard(),
              const SizedBox(height: 24),
              const Text(
                'Mon compte',
                style: TextStyle(
                  color: AppColors.cream,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 10),
              Material(
                color: AppColors.surface,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                  side: const BorderSide(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    _MenuTile(
                      icon: Icons.sports_soccer_rounded,
                      title: 'Paris football',
                      subtitle: 'Mes paris et résultats',
                      onTap: () => _openFootball(1),
                    ),
                    const Divider(height: 1),
                    _MenuTile(
                      icon: Icons.receipt_long_outlined,
                      title: 'Portefeuille & transactions',
                      subtitle: formatGnf(_balance),
                      onTap: () => _openWallet(2),
                    ),
                    const Divider(height: 1),
                    _MenuTile(
                      icon: Icons.verified_user_outlined,
                      title: 'Vérification KYC',
                      subtitle: kycStatusLabel(_kycStatus),
                      onTap: _openKyc,
                    ),
                    const Divider(height: 1),
                    _MenuTile(
                      icon: Icons.history_rounded,
                      title: 'Historique des parties',
                      subtitle: 'Résultats et statistiques',
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.history),
                    ),
                    const Divider(height: 1),
                    _MenuTile(
                      icon: Icons.leaderboard_outlined,
                      title: 'Classement',
                      subtitle: 'Les meilleurs joueurs',
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.leaderboard),
                    ),
                    const Divider(height: 1),
                    _MenuTile(
                      icon: Icons.settings_outlined,
                      title: 'Paramètres',
                      subtitle: 'Serveur, thème et sécurité',
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.settings),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Material(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  onTap: _logout,
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: AppColors.red.withValues(alpha: 0.3),
                      ),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.logout_rounded,
                          color: AppColors.red,
                          size: 21,
                        ),
                        SizedBox(width: 12),
                        Text(
                          'Déconnexion',
                          style: TextStyle(
                            color: AppColors.red,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _personalInfoCard() {
    final email = _email;
    final phone = _phone;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Informations personnelles',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Touchez l’icône pour copier une information.',
            style: TextStyle(color: AppColors.muted, fontSize: 11),
          ),
          const SizedBox(height: 8),
          _ProfileInfoRow(
            icon: Icons.mail_outline_rounded,
            label: 'E-mail',
            value: email,
            onCopy: email == 'E-mail non renseigné'
                ? null
                : () => _copy('E-mail', email),
          ),
          const Divider(height: 20),
          _ProfileInfoRow(
            icon: Icons.phone_outlined,
            label: 'Téléphone',
            value: phone,
            onCopy: _rawPhone.isEmpty ? null : () => _copy('Numéro', phone),
          ),
          const Divider(height: 20),
          _ProfileInfoRow(
            icon: Icons.badge_outlined,
            label: 'Identifiant joueur',
            value: _userId,
            onCopy: _rawUserId.isEmpty
                ? null
                : () => _copy('Identifiant', _rawUserId),
          ),
          const Divider(height: 20),
          _ProfileInfoRow(
            icon: Icons.verified_user_outlined,
            label: 'Vérification',
            value: kycStatusLabel(_kycStatus),
          ),
        ],
      ),
    );
  }

  Widget _balanceCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: AppColors.nightGradient,
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 24,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'SOLDE DU PORTEFEUILLE',
            style: TextStyle(
              color: AppColors.muted,
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.3,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            formatGnf(_balance),
            style: const TextStyle(
              color: AppColors.cream,
              fontSize: 30,
              fontWeight: FontWeight.w900,
              letterSpacing: -1.2,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _openWallet(0),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Déposer'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _openWallet(1),
                  icon: const Icon(Icons.arrow_upward_rounded, size: 17),
                  label: const Text('Retirer'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _openWallet(2),
              icon: const Icon(Icons.receipt_long_outlined, size: 16),
              label: const Text('Historique des transactions'),
              style: TextButton.styleFrom(foregroundColor: AppColors.gold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _activityCard() {
    final net = _netGNF;
    final netColor = net > 0
        ? AppColors.green
        : net < 0
        ? AppColors.red
        : AppColors.cream;
    final netLabel = '${net >= 0 ? '+' : ''}${formatGnf(net)}';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.sports_soccer_rounded,
                color: AppColors.green,
                size: 20,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Activité football',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Actualiser l’activité',
                onPressed: () {
                  setState(() {
                    _activityLoading = true;
                    _activityError = null;
                  });
                  _loadActivity();
                },
                icon: const Icon(Icons.refresh_rounded, size: 19),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if (_activityLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            )
          else if (_activityError != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _activityError!,
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _activityLoading = true;
                      _activityError = null;
                    });
                    _loadActivity();
                  },
                  child: const Text('Réessayer'),
                ),
              ],
            )
          else if (_bets.isEmpty) ...[
            const Text(
              'Aucun pari football pour l’instant. Les matchs à venir et les '
              'cotes sont dans l’onglet Compétitions.',
              style: TextStyle(
                color: AppColors.muted,
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _openFootball(0),
              icon: const Icon(Icons.sports_soccer_rounded, size: 17),
              label: const Text('Voir les matchs'),
            ),
          ] else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ProfileStat(label: 'Paris', value: '${_bets.length}'),
                _ProfileStat(label: 'En attente', value: '$_pendingCount'),
                _ProfileStat(label: 'Gagnés', value: '$_wonCount'),
                _ProfileStat(label: 'Perdus', value: '$_lostCount'),
                _ProfileStat(label: 'Mises', value: formatGnf(_stakedGNF)),
                _ProfileStat(
                  label: 'Bilan',
                  value: netLabel,
                  valueColor: netColor,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => _openFootball(1),
                  icon: const Icon(Icons.receipt_long_rounded, size: 17),
                  label: const Text('Voir mes paris'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => _openFootball(0),
                  icon: const Icon(Icons.list_alt_rounded, size: 17),
                  label: const Text('Matchs à venir'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _KycBanner extends StatelessWidget {
  const _KycBanner({required this.status, required this.onTap});

  final String status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pending = status == 'pending';
    final rejected = status == 'rejected';
    final color = pending
        ? Colors.orange
        : rejected
        ? AppColors.red
        : AppColors.gold;
    final title = pending
        ? 'Vérification en cours'
        : rejected
        ? 'Dossier d’identité à refaire'
        : 'Complétez votre vérification d’identité';
    final message = pending
        ? 'Votre dossier est en cours d’examen. Vous serez notifié dès la '
              'décision de l’équipe.'
        : rejected
        ? 'Votre précédent dossier a été refusé. Transmettez une pièce '
              'd’identité valide pour débloquer les retraits.'
        : 'Une identité vérifiée est nécessaire pour retirer vos gains en '
              'Mobile Money.';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                pending
                    ? Icons.hourglass_top_rounded
                    : rejected
                    ? Icons.report_gmailerrorred_rounded
                    : Icons.verified_user_outlined,
                color: color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            message,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: onTap,
              style: TextButton.styleFrom(foregroundColor: color),
              child: Text(
                pending
                    ? 'Suivre mon dossier'
                    : rejected
                    ? 'Refaire mon dossier'
                    : 'Vérifier mon identité',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileStat extends StatelessWidget {
  const _ProfileStat({
    required this.label,
    required this.value,
    this.valueColor = AppColors.cream,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileInfoRow extends StatelessWidget {
  const _ProfileInfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onCopy,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.gold, size: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(color: AppColors.muted, fontSize: 12),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: const TextStyle(
                  color: AppColors.cream,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (onCopy != null)
          IconButton(
            tooltip: 'Copier $label',
            onPressed: onCopy,
            icon: const Icon(Icons.copy_rounded, size: 17),
            color: AppColors.muted,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
      ],
    );
  }
}

class _MenuTile extends StatelessWidget {
  const _MenuTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: AppColors.gold.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: AppColors.gold, size: 20),
      ),
      title: Text(
        title,
        style: const TextStyle(
          color: AppColors.cream,
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(color: AppColors.muted, fontSize: 11.5),
      ),
      trailing: const Icon(
        Icons.chevron_right_rounded,
        color: AppColors.muted,
        size: 20,
      ),
      onTap: onTap,
    );
  }
}
