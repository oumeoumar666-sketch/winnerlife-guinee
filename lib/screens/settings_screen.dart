import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/server_dialog.dart';
import 'legal_screen.dart';

/// Paramètres et informations techniques de l'application.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _profile;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final response = await ApiService.fetchProfile();
    if (!mounted || response['success'] != true) return;
    setState(() => _profile = response);
  }

  /// Change l'adresse du serveur. Le jeton de session appartient à l'ancien
  /// serveur : on se déconnecte pour ne pas l'envoyer à un autre backend.
  Future<void> _editServer() async {
    final before = ApiService.baseUrl;
    final changed = await showServerDialog(context);
    if (!changed || !mounted) return;
    setState(() {});
    if (ApiService.baseUrl == before) return;
    await ApiService.logout();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil(AppRoutes.demo, (_) => false);
  }

  String get _phone {
    final value = _profile?['phone'];
    final raw = value is String && value.isNotEmpty ? value : ApiService.phone;
    if (raw.isEmpty) return 'Non renseigné';
    return raw.startsWith('+') ? raw : '+224 $raw';
  }

  String get _email {
    final value = _profile?['email'];
    final raw = value is String && value.isNotEmpty ? value : ApiService.email;
    return raw.isEmpty ? 'Non renseigné' : raw;
  }

  String get _userId {
    final value = _profile?['userId'];
    final raw = value is String && value.isNotEmpty ? value : ApiService.userId;
    return shortId(raw, length: 16);
  }

  Widget _legalTile(
    BuildContext context, {
    required String keyName,
    required IconData icon,
    required LegalDocument document,
  }) {
    return ListTile(
      key: Key(keyName),
      leading: Icon(icon, color: AppColors.gold),
      title: Text(document.title),
      subtitle: Text(document.subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () =>
          Navigator.of(context).pushNamed(AppRoutes.legal, arguments: document),
    );
  }

  String get _kycStatus {
    final value = _profile?['kycStatus'];
    return value is String && value.isNotEmpty ? value : 'not_submitted';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Paramètres'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Compte',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.alternate_email),
                  title: const Text('Adresse e-mail'),
                  subtitle: Text(_email),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.phone_android),
                  title: const Text('Téléphone Mobile Money'),
                  subtitle: Text(_phone),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.badge_outlined),
                  title: const Text('Identifiant joueur'),
                  subtitle: Text(_userId),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(
                    _kycStatus == 'verified'
                        ? Icons.verified
                        : Icons.verified_user_outlined,
                    color: _kycStatus == 'verified'
                        ? AppColors.green
                        : AppColors.gold,
                  ),
                  title: const Text('Statut KYC'),
                  subtitle: Text(kycStatusLabel(_kycStatus)),
                  trailing: Chip(
                    label: Text(switch (_kycStatus) {
                      'verified' => 'Vérifié',
                      'pending' => 'En attente',
                      'rejected' => 'À refaire',
                      _ => 'À compléter',
                    }),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Application',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('Version'),
                  subtitle: Text('1.2.0 (build 3)'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: const Text('Serveur API'),
                  subtitle: SelectableText(
                    ApiService.baseUrl,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: _editServer,
                ),
                const Divider(height: 1),
                const ListTile(
                  leading: Icon(Icons.lock_outline),
                  title: Text('Session'),
                  subtitle: Text(
                    'Le jeton de connexion est conservé sur cet appareil pour '
                    'vous éviter une nouvelle connexion à chaque lancement.',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Informations légales',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                _legalTile(
                  context,
                  keyName: 'settings-legal-mentions',
                  icon: Icons.gavel_rounded,
                  document: LegalDocument.mentions,
                ),
                const Divider(height: 1),
                _legalTile(
                  context,
                  keyName: 'settings-legal-terms',
                  icon: Icons.description_outlined,
                  document: LegalDocument.terms,
                ),
                const Divider(height: 1),
                _legalTile(
                  context,
                  keyName: 'settings-legal-privacy',
                  icon: Icons.privacy_tip_outlined,
                  document: LegalDocument.privacy,
                ),
                const Divider(height: 1),
                _legalTile(
                  context,
                  keyName: 'settings-legal-gaming',
                  icon: Icons.health_and_safety_outlined,
                  document: LegalDocument.responsibleGaming,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Card(
            color: AppColors.surface,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'WinnerLife Guinée\n'
                'Jeux multijoueur et tournois en francs guinéens.\n\n'
                'Les soldes, les coups et les résultats sont validés par le '
                'serveur. Les retraits sont soumis à la vérification '
                'd\'identité (KYC).',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: AppColors.muted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
