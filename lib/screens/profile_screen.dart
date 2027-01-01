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

  Future<void> _openLinkEmail() async {
    if (_linkedEmail.isNotEmpty) return;
    final linked = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: const _LinkEmailSheet(),
      ),
    );
    if (!mounted || linked != true) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Adresse e-mail liée à votre compte.')),
      );
    await _load();
  }

  Future<void> _openLinkPhone() async {
    if (_linkedPhoneRaw.isNotEmpty) return;
    final raw = _profile?['phone'];
    final initialPhone = raw is String ? raw : '';
    final linked = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: _LinkPhoneSheet(initialPhone: initialPhone),
      ),
    );
    if (!mounted || linked != true) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Numéro de téléphone lié à votre compte.')),
      );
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
          'Vous pourrez vous reconnecter avec votre téléphone (code SMS) ou '
          'votre adresse e-mail.',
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
    // Après déconnexion, le visiteur retrouve la page démo publique.
    Navigator.pushNamedAndRemoveUntil(
      context,
      AppRoutes.demo,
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

  /// Adresse e-mail réellement liée au compte (source : le serveur).
  String get _linkedEmail {
    final value = _profile?['email'];
    return value is String ? value : '';
  }

  /// Numéro de téléphone lié au compte, distinct du téléphone KYC.
  String get _linkedPhoneRaw {
    final profile = _profile;
    if (profile != null && profile.containsKey('linkedPhone')) {
      final value = profile['linkedPhone'];
      return value is String ? value : '';
    }
    // Ancienne réponse sans champ linkedPhone : le numéro affiché provenait
    // du compte lié.
    final value = profile?['phone'];
    if (value is String && value.isNotEmpty) return value;
    return '';
  }

  String _prettyPhone(String raw) {
    if (raw.isEmpty) return '';
    return raw.startsWith('+') ? raw : '+224 $raw';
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
              if (_profile != null) ...[
                const SizedBox(height: 16),
                _identifiersCard(),
              ],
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

  Widget _identifiersCard() {
    final email = _linkedEmail;
    final phone = _linkedPhoneRaw;
    final hasEmail = email.isNotEmpty;
    final hasPhone = phone.isNotEmpty;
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
            'Identifiants de connexion',
            style: TextStyle(
              color: AppColors.cream,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Liez votre e-mail et votre téléphone pour vous connecter avec '
            'l’un ou l’autre.',
            style: TextStyle(color: AppColors.muted, fontSize: 11),
          ),
          const SizedBox(height: 14),
          _IdentifierRow(
            icon: Icons.mail_outline_rounded,
            label: 'E-mail',
            value: hasEmail ? email : 'Aucune adresse liée',
            linked: hasEmail,
          ),
          if (!hasEmail) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('link-email-button'),
              onPressed: _openLinkEmail,
              icon: const Icon(Icons.add_link_rounded, size: 18),
              label: const Text('Lier mon e-mail'),
            ),
          ],
          const Divider(height: 26),
          _IdentifierRow(
            icon: Icons.phone_iphone_rounded,
            label: 'Téléphone',
            value: hasPhone ? _prettyPhone(phone) : 'Aucun numéro lié',
            linked: hasPhone,
          ),
          if (!hasPhone) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('link-phone-button'),
              onPressed: _openLinkPhone,
              icon: const Icon(Icons.add_link_rounded, size: 18),
              label: const Text('Lier mon téléphone'),
            ),
          ],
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
            color: AppColors.gold.withValues(alpha: 0.14),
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

class _IdentifierRow extends StatelessWidget {
  const _IdentifierRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.linked,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool linked;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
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
                style: TextStyle(
                  color: linked ? AppColors.cream : AppColors.muted,
                  fontWeight: linked ? FontWeight.w600 : FontWeight.w500,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: linked
                ? AppColors.green.withValues(alpha: 0.14)
                : AppColors.gold.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: linked
                  ? AppColors.green.withValues(alpha: 0.35)
                  : AppColors.gold.withValues(alpha: 0.28),
            ),
          ),
          child: Text(
            linked ? 'Lié' : 'Non lié',
            style: TextStyle(
              color: linked ? AppColors.green : AppColors.gold,
              fontSize: 10,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}

const TextStyle _linkLabelStyle = TextStyle(
  color: AppColors.cream,
  fontSize: 12,
  fontWeight: FontWeight.w800,
  letterSpacing: 0.3,
);

const TextStyle _linkInputStyle = TextStyle(
  color: AppColors.cream,
  fontSize: 16,
  fontWeight: FontWeight.w700,
);

const TextStyle _linkCodeStyle = TextStyle(
  color: AppColors.cream,
  fontSize: 18,
  fontWeight: FontWeight.w800,
  letterSpacing: 4,
);

const TextStyle _linkErrorStyle = TextStyle(
  color: AppColors.red,
  fontSize: 12.5,
  fontWeight: FontWeight.w600,
);

String _formatLinkApiError(Map<String, dynamic> response, String fallback) {
  final raw = response['error'];
  var message = raw is String && raw.trim().isNotEmpty ? raw.trim() : fallback;
  final attempts = response['attemptsLeft'];
  if (response['code'] == 'invalid_code' && attempts is num) {
    message = '$message Essais restants : ${attempts.toInt()}.';
  }
  final retry = response['retryAfter'];
  final seconds = retry is num
      ? retry.toInt()
      : int.tryParse('${retry ?? ''}');
  if (seconds != null && seconds > 0) {
    final wait = seconds >= 60 ? '${(seconds / 60).ceil()} min' : '$seconds s';
    message = '$message (nouvelle tentative dans $wait)';
  }
  return message;
}

class _LinkSheetHeader extends StatelessWidget {
  const _LinkSheetHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.muted.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  color: AppColors.cream,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.4,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Fermer',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded, color: AppColors.muted),
            ),
          ],
        ),
        Text(
          subtitle,
          style: const TextStyle(
            color: AppColors.muted,
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}

class _LinkSheetNotice extends StatelessWidget {
  const _LinkSheetNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: AppColors.gold, size: 18),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: AppColors.cream,
                fontSize: 12,
                height: 1.4,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkSpinner extends StatelessWidget {
  const _LinkSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 18,
      width: 18,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: AppColors.onPrimary,
      ),
    );
  }
}

class _LinkEmailSheet extends StatefulWidget {
  const _LinkEmailSheet();

  @override
  State<_LinkEmailSheet> createState() => _LinkEmailSheetState();
}

class _LinkEmailSheetState extends State<_LinkEmailSheet> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  bool _busy = false;
  String _sentEmail = '';
  String? _error;
  String? _message;

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    final address = _emailController.text.trim();
    if (address.isEmpty) {
      setState(() {
        _error = 'Veuillez entrer votre adresse e-mail';
        _message = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    Map<String, dynamic> response;
    try {
      response = await ApiService.requestEmailLinkCode(address);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (response['success'] == true) {
        final sent = response['email'];
        _sentEmail = sent is String && sent.isNotEmpty ? sent : address;
        _codeController.clear();
        _message =
            'Code envoyé à $_sentEmail. Vérifiez votre boîte de réception.';
      } else {
        _error = _formatLinkApiError(
          response,
          'Impossible d’envoyer le code par e-mail.',
        );
      }
    });
  }

  Future<void> _verify() async {
    if (_busy || _sentEmail.isEmpty) return;
    final code = _codeController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() {
        _error = 'Saisissez le code à 6 chiffres reçu par e-mail.';
        _message = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    Map<String, dynamic> response;
    try {
      response = await ApiService.verifyEmailLinkCode(_sentEmail, code);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    if (response['success'] == true) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = _formatLinkApiError(response, 'Code incorrect ou expiré.');
    });
  }

  void _reset() {
    setState(() {
      _sentEmail = '';
      _codeController.clear();
      _error = null;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasCode = _sentEmail.isNotEmpty;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _LinkSheetHeader(
              title: 'Lier mon e-mail',
              subtitle:
                  'Cette adresse servira à vous connecter et à recevoir les '
                  'notifications de votre compte.',
            ),
            const SizedBox(height: 16),
            const Text('Adresse e-mail', style: _linkLabelStyle),
            const SizedBox(height: 8),
            TextField(
              key: const Key('link-email-field'),
              controller: _emailController,
              enabled: !hasCode && !_busy,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) {
                if (!hasCode && !_busy) _send();
              },
              style: _linkInputStyle,
              decoration: const InputDecoration(
                hintText: 'ton.nom@gmail.com',
                prefixIcon: Icon(
                  Icons.alternate_email,
                  color: AppColors.gold,
                  size: 20,
                ),
              ),
            ),
            if (!hasCode) ...[
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('link-email-send-button'),
                onPressed: _busy ? null : _send,
                child: _busy
                    ? const _LinkSpinner()
                    : const Text('Envoyer le code par e-mail'),
              ),
            ] else ...[
              if (_message != null) ...[
                const SizedBox(height: 14),
                _LinkSheetNotice(message: _message!),
              ],
              const SizedBox(height: 14),
              const Text('Code reçu par e-mail', style: _linkLabelStyle),
              const SizedBox(height: 8),
              TextField(
                key: const Key('link-email-code-field'),
                controller: _codeController,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                onSubmitted: (_) {
                  if (!_busy) _verify();
                },
                style: _linkCodeStyle,
                decoration: const InputDecoration(
                  hintText: '••••••',
                  counterText: '',
                  prefixIcon: Icon(
                    Icons.mark_email_read_outlined,
                    color: AppColors.gold,
                    size: 20,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('link-email-verify-button'),
                onPressed: _busy ? null : _verify,
                child: _busy
                    ? const _LinkSpinner()
                    : const Text('Valider et lier'),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 4,
                children: [
                  TextButton(
                    key: const Key('link-email-resend-button'),
                    onPressed: _busy ? null : _send,
                    child: const Text('Renvoyer le code'),
                  ),
                  TextButton(
                    key: const Key('link-email-change-button'),
                    onPressed: _busy ? null : _reset,
                    child: const Text('Changer d’adresse'),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                key: const Key('link-email-error'),
                textAlign: TextAlign.center,
                style: _linkErrorStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LinkPhoneSheet extends StatefulWidget {
  const _LinkPhoneSheet({this.initialPhone = ''});

  final String initialPhone;

  @override
  State<_LinkPhoneSheet> createState() => _LinkPhoneSheetState();
}

class _LinkPhoneSheetState extends State<_LinkPhoneSheet> {
  late final TextEditingController _phoneController;
  final TextEditingController _codeController = TextEditingController();
  bool _busy = false;
  int _codeLength = 6;
  String? _challengeId;
  String _sentPhone = '';
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    _phoneController = TextEditingController(text: widget.initialPhone);
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    if (_busy) return;
    final input = _phoneController.text.trim();
    if (input.isEmpty) {
      setState(() {
        _error = 'Veuillez entrer votre numéro de téléphone';
        _message = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    Map<String, dynamic> response;
    try {
      response = await ApiService.requestPhoneLinkCode(input);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      final challengeId = response['challengeId'];
      if (response['success'] == true &&
          challengeId is String &&
          challengeId.isNotEmpty) {
        _challengeId = challengeId;
        final sentPhone = response['phone'];
        _sentPhone = sentPhone is String && sentPhone.isNotEmpty
            ? sentPhone
            : input;
        final rawLength = response['codeLength'];
        if (rawLength is num && rawLength >= 4 && rawLength <= 8) {
          _codeLength = rawLength.toInt();
        }
        _codeController.clear();
        _message =
            'Code envoyé par SMS au $_sentPhone. Saisissez-le ci-dessous.';
      } else if (response['success'] == true) {
        _error = 'Réponse inattendue du serveur. Réessayez.';
      } else {
        _error = _formatLinkApiError(
          response,
          'Impossible d’envoyer le code SMS. Réessayez.',
        );
      }
    });
  }

  Future<void> _verify() async {
    if (_busy) return;
    final challengeId = _challengeId;
    if (challengeId == null) return;
    final code = _codeController.text.trim();
    if (!RegExp('^\\d{$_codeLength}\$').hasMatch(code)) {
      setState(() {
        _error = 'Saisissez le code à $_codeLength chiffres reçu par SMS.';
        _message = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    Map<String, dynamic> response;
    try {
      response = await ApiService.verifyPhoneLinkCode(challengeId, code);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    if (response['success'] == true) {
      Navigator.pop(context, true);
      return;
    }
    final codeError = response['code'];
    setState(() {
      _busy = false;
      _error = _formatLinkApiError(
        response,
        'Code incorrect. Réessayez ou demandez un nouveau code.',
      );
      if (codeError == 'code_expired' ||
          codeError == 'code_already_used' ||
          codeError == 'too_many_attempts' ||
          codeError == 'challenge_not_found') {
        _challengeId = null;
        _message = null;
        _codeController.clear();
      }
    });
  }

  void _reset() {
    setState(() {
      _challengeId = null;
      _codeController.clear();
      _error = null;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasChallenge = _challengeId != null;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _LinkSheetHeader(
              title: 'Lier mon téléphone',
              subtitle:
                  'Ce numéro servira à vous connecter par code SMS et à '
                  'sécuriser votre compte.',
            ),
            const SizedBox(height: 16),
            const Text('Numéro de téléphone', style: _linkLabelStyle),
            const SizedBox(height: 8),
            TextField(
              key: const Key('link-phone-field'),
              controller: _phoneController,
              enabled: !hasChallenge && !_busy,
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s]')),
                LengthLimitingTextInputFormatter(20),
              ],
              onSubmitted: (_) {
                if (!hasChallenge && !_busy) _request();
              },
              style: _linkInputStyle,
              decoration: const InputDecoration(
                hintText: '620 00 00 00',
                prefixIcon: Icon(
                  Icons.phone_iphone_rounded,
                  color: AppColors.gold,
                  size: 20,
                ),
                helperText: 'Guinée (+224)',
                helperStyle: TextStyle(color: AppColors.muted, fontSize: 10.5),
              ),
            ),
            if (!hasChallenge) ...[
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('link-phone-send-button'),
                onPressed: _busy ? null : _request,
                child: _busy
                    ? const _LinkSpinner()
                    : const Text('Recevoir le code par SMS'),
              ),
            ] else ...[
              if (_message != null) ...[
                const SizedBox(height: 14),
                _LinkSheetNotice(message: _message!),
              ],
              const SizedBox(height: 14),
              const Text('Code reçu par SMS', style: _linkLabelStyle),
              const SizedBox(height: 8),
              TextField(
                key: const Key('link-phone-code-field'),
                controller: _codeController,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(_codeLength),
                ],
                onSubmitted: (_) {
                  if (!_busy) _verify();
                },
                style: _linkCodeStyle,
                decoration: InputDecoration(
                  hintText: '•' * _codeLength,
                  counterText: '',
                  prefixIcon: const Icon(
                    Icons.sms_outlined,
                    color: AppColors.gold,
                    size: 20,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('link-phone-verify-button'),
                onPressed: _busy ? null : _verify,
                child: _busy
                    ? const _LinkSpinner()
                    : const Text('Valider et lier'),
              ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 4,
                children: [
                  TextButton(
                    key: const Key('link-phone-resend-button'),
                    onPressed: _busy ? null : _request,
                    child: const Text('Renvoyer le code'),
                  ),
                  TextButton(
                    key: const Key('link-phone-change-button'),
                    onPressed: _busy ? null : _reset,
                    child: const Text('Changer de numéro'),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                key: const Key('link-phone-error'),
                textAlign: TextAlign.center,
                style: _linkErrorStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
