import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Compétitions d'échecs affichées dans le salon du jeu.
class ChessCompetitions extends StatefulWidget {
  const ChessCompetitions({super.key});

  @override
  State<ChessCompetitions> createState() => _ChessCompetitionsState();
}

class _ChessCompetitionsState extends State<ChessCompetitions> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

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
    try {
      final response = await ApiService.fetchTournaments();
      if (!mounted) return;
      final raw = response['tournaments'];
      setState(() {
        _loading = false;
        if (response['success'] != true) {
          _error = 'Impossible de charger les compétitions.';
          return;
        }
        _items = raw is List
            ? raw
                  .whereType<Map>()
                  .map((item) => Map<String, dynamic>.from(item))
                  .where((item) => item['game'] == 'chess')
                  .toList()
            : const [];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Impossible de charger les compétitions.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Compétitions d’échecs',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            IconButton(
              tooltip: 'Actualiser les compétitions',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Card(
            child: ListTile(
              title: Text(_error!),
              trailing: TextButton(
                onPressed: _load,
                child: const Text('Réessayer'),
              ),
            ),
          )
        else if (_items.isEmpty)
          const Card(
            child: ListTile(
              title: Text('Aucune compétition d’échecs pour le moment.'),
            ),
          )
        else
          for (final item in _items)
            Card(
              child: ListTile(
                leading: const Icon(
                  Icons.emoji_events_outlined,
                  color: AppColors.gold,
                ),
                title: Text('${item['name'] ?? 'Tournoi d’échecs'}'),
                subtitle: Text(
                  '${tournamentStatusLabel('${item['status'] ?? ''}')} · '
                  '${item['players'] ?? 0}/${item['maxPlayers'] ?? '—'} joueurs',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  final id = '${item['id'] ?? ''}';
                  if (id.isEmpty) return;
                  Navigator.of(context)
                      .pushNamed(AppRoutes.tournament, arguments: id);
                },
              ),
            ),
      ],
    );
  }
}
