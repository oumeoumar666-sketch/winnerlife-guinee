import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/tournament_status_chip.dart';

/// Détail d'un tournoi et inscription (débit validé par le serveur).
class TournamentDetailScreen extends StatefulWidget {
  const TournamentDetailScreen({super.key, required this.tournamentId});

  final String tournamentId;

  @override
  State<TournamentDetailScreen> createState() => _TournamentDetailScreenState();
}

class _TournamentDetailScreenState extends State<TournamentDetailScreen> {
  Map<String, dynamic>? _tournament;
  bool _loading = true;
  bool _joining = false;
  bool _joined = false;
  String? _error;
  String? _joinKey;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final response = await ApiService.fetchTournament(widget.tournamentId);
    if (!mounted) return;
    final tournament = response['tournament'];
    setState(() {
      _loading = false;
      if (response['success'] == true && tournament is Map) {
        _tournament = Map<String, dynamic>.from(tournament);
        _error = null;
      } else {
        _error = '${response['error'] ?? 'Tournoi introuvable'}';
      }
    });
  }

  int get _players => (_tournament?['players'] as num?)?.toInt() ?? 0;
  int get _maxPlayers => (_tournament?['maxPlayers'] as num?)?.toInt() ?? 0;
  int get _entryFee => (_tournament?['entryFeeGNF'] as num?)?.toInt() ?? 0;
  int get _prizePool => (_tournament?['prizePoolGNF'] as num?)?.toInt() ?? 0;
  String get _status => '${_tournament?['status'] ?? 'open'}';
  bool get _full => _maxPlayers > 0 && _players >= _maxPlayers;

  bool get _canJoin =>
      _tournament != null &&
      _status == 'open' &&
      !_full &&
      !_joining &&
      !_joined;

  String get _buttonLabel {
    if (_joining) return 'Inscription en cours…';
    if (_joined) return 'Inscription enregistrée';
    if (_tournament == null) return 'Inscription indisponible';
    if (_status == 'finished') return 'Tournoi terminé';
    if (_status != 'open') return 'Inscriptions fermées';
    if (_full) return 'Complet';
    return 'S\'inscrire — ${formatGnf(_entryFee)}';
  }

  Future<void> _confirmJoin() async {
    if (!ApiService.isAuthenticated) {
      Navigator.pushNamed(context, AppRoutes.auth);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirmer l\'inscription'),
        content: Text(
          'Les frais d\'inscription de ${formatGnf(_entryFee)} seront '
          'débités de votre portefeuille par le serveur.\n\n'
          'Cette action est définitive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('S\'inscrire'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _join();
  }

  Future<void> _join() async {
    _joinKey ??= ApiService.newIdempotencyKey(
      'inscription-${widget.tournamentId}',
    );
    setState(() => _joining = true);
    final response = await ApiService.joinTournament(
      widget.tournamentId,
      idempotencyKey: _joinKey,
    );
    if (!mounted) return;
    setState(() => _joining = false);
    if (response['success'] == true) {
      final updated = response['tournament'];
      setState(() {
        _joined = true;
        if (updated is Map) {
          _tournament = Map<String, dynamic>.from(updated);
        }
      });
      final message = '${response['message'] ?? 'Inscription validée'}';
      final balance = response['newBalanceGNF'];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            balance is num
                ? '$message — solde : ${formatGnf(balance)}'
                : message,
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${response['error'] ?? 'Inscription impossible'}'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Détails du tournoi'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
      bottomNavigationBar: _tournament == null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _canJoin ? _confirmJoin : null,
                  icon: _joining
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.how_to_reg),
                  label: Text(
                    _buttonLabel,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 48, color: Colors.orange),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    final tournament = _tournament;
    if (tournament == null) return const SizedBox.shrink();

    final progress = _maxPlayers > 0
        ? (_players / _maxPlayers).clamp(0.0, 1.0)
        : 0.0;
    final startsAt = tournament['startsAt'];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: AppColors.nightGradient,
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.24)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      gameLabel('${tournament['game'] ?? ''}'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: TournamentStatusChip(status: _status),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '${tournament['name'] ?? 'Tournoi'}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  const Icon(Icons.group, color: Colors.white70, size: 18),
                  const SizedBox(width: 6),
                  Text(
                    '$_players / $_maxPlayers joueurs inscrits',
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  backgroundColor: Colors.white24,
                  valueColor: const AlwaysStoppedAnimation(Colors.white),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                _InfoRow(
                  icon: Icons.confirmation_number_outlined,
                  label: 'Frais d\'inscription',
                  value: formatGnf(_entryFee),
                ),
                const Divider(height: 1),
                _InfoRow(
                  icon: Icons.savings_outlined,
                  label: 'Cagnotte',
                  value: _prizePool > 0
                      ? formatGnf(_prizePool)
                      : 'À constituer',
                ),
                const Divider(height: 1),
                _InfoRow(
                  icon: Icons.format_list_numbered,
                  label: 'Format',
                  value: tournamentFormatLabel('${tournament['format'] ?? ''}'),
                ),
                const Divider(height: 1),
                _InfoRow(
                  icon: Icons.repeat,
                  label: 'Manches',
                  value: '${tournament['rounds'] ?? '—'}',
                ),
                const Divider(height: 1),
                _InfoRow(
                  icon: Icons.timer_outlined,
                  label: 'Cadence',
                  value: perMoveLabel(tournament['moveTimeMs']),
                ),
                const Divider(height: 1),
                _InfoRow(
                  icon: Icons.event,
                  label: 'Début',
                  value: startsAt is String && startsAt.isNotEmpty
                      ? formatDateTime(startsAt)
                      : 'À planifier',
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surfaceHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline, size: 20, color: AppColors.gold),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Le serveur vérifie la place disponible et débite les frais '
                  'dans la même transaction. Un double clic ne peut pas créer '
                  'deux inscriptions.',
                  style: TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.gold),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, color: AppColors.muted),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
