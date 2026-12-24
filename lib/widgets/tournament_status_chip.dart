import 'package:flutter/material.dart';

import '../utils/formatters.dart';

/// Badge coloré du statut d'un tournoi.
class TournamentStatusChip extends StatelessWidget {
  const TournamentStatusChip({super.key, required this.status});

  final String? status;

  MaterialColor get _color {
    return switch (status) {
      'open' => Colors.green,
      'running' => Colors.orange,
      'finished' => Colors.blueGrey,
      'cancelled' => Colors.red,
      _ => Colors.blueGrey,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: _color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        tournamentStatusLabel(status),
        style: TextStyle(
          fontSize: 11,
          color: _color.shade300,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
