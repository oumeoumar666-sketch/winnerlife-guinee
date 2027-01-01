/// Formatage des montants, dates et libellés partagés par les écrans.
library;

/// `1500000` → `1 500 000 GNF`.
String formatGnf(num? value) {
  if (value == null) return '— GNF';
  return '${formatAmount(value)} GNF';
}

/// `1500000` → `1 500 000`.
String formatAmount(num value) {
  final rounded = value.round();
  final digits = rounded.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(' ');
    buffer.write(digits[i]);
  }
  return '${rounded < 0 ? '-' : ''}$buffer';
}

/// Identifiant court et lisible pour l'interface.
String shortId(String? id, {int length = 8}) {
  if (id == null || id.isEmpty) return '—';
  final raw = (id.startsWith('game_') || id.startsWith('user_'))
      ? id.substring(5)
      : id;
  return raw.length <= length ? raw : raw.substring(0, length);
}

/// `2026-12-04T14:32:00.000Z` → `04/12/2026 à 14:32` (heure locale).
String formatDateTime(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  final local = parsed.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.day)}/${two(local.month)}/${local.year} '
      'à ${two(local.hour)}:${two(local.minute)}';
}

/// Libellé français d'un code de jeu renvoyé par le serveur.
String gameLabel(String? code) {
  return switch (code) {
    'chess' => 'Échecs',
    'roulette' => 'Roulette',
    'slots' => 'Machine à sous',
    'aviator' => 'Aviator',
    'mines' => 'Mines',
    'plinko' => 'Plinko',
    'wheel' => 'Roue de la fortune',
    'penalty' => 'Penalty Kick',
    'virtual' => 'Ligue WinnerLife',
    'loto' => 'Loto / Tombola',
    'jackpot' => 'Jackpot progressif',
    'football' => 'Football',
    'tournaments' => 'Tournois',
    'challenges' => 'Défis 1v1',
    'pronostics' => 'Concours de pronostics',
    null || '' => 'Jeu',
    _ => code,
  };
}

String tournamentStatusLabel(String? status) {
  return switch (status) {
    'open' => 'Inscriptions ouvertes',
    'running' => 'En cours',
    'finished' => 'Terminé',
    'cancelled' => 'Annulé',
    _ => 'Statut inconnu',
  };
}

String transactionKindLabel(String? kind) {
  return switch (kind) {
    'deposit' => 'Dépôt Mobile Money',
    'withdrawal' => 'Retrait',
    'entry_fee' => 'Inscription tournoi',
    'entry_refund' => 'Remboursement tournoi',
    'prize' => 'Gain de tournoi',
    'tournament_prize' => 'Gain de tournoi',
    'casino_bet' => 'Pari casino',
    'jackpot' => 'Gain jackpot',
    'football_bet' => 'Pari football',
    'football_cashout' => 'Cashout football',
    'challenge_escrow' => 'Mise de défi',
    'challenge_payout' => 'Gain de défi',
    'challenge_refund' => 'Remboursement de défi',
    'pronostic_entry' => 'Engagement pronostics',
    'pronostic_prize' => 'Gain de pronostics',
    'pronostic_refund' => 'Remboursement pronostics',
    'signup_bonus' => 'Bonus d’inscription',
    'promo_code' => 'Code promo',
    _ => 'Opération',
  };
}

String challengeStatusLabel(String? status) {
  return switch (status) {
    'open' => 'En attente d’un adversaire',
    'playing' => 'Partie en cours',
    'finished' => 'Terminé',
    'cancelled' => 'Annulé',
    'expired' => 'Expiré',
    _ => 'Statut inconnu',
  };
}

String challengeResultLabel(String? result) {
  return switch (result) {
    'creator_win' => 'Victoire du créateur',
    'opponent_win' => 'Victoire de l’adversaire',
    'draw' => 'Match nul',
    'cancelled' => 'Annulé',
    'expired' => 'Expiré',
    null || '' => '',
    _ => result,
  };
}

String pronosticStatusLabel(String? status) {
  return switch (status) {
    'open' => 'Pronostics ouverts',
    'closed' => 'Clôturé',
    'settled' => 'Réglé',
    'cancelled' => 'Annulé',
    _ => 'Statut inconnu',
  };
}

/// Libellé 1/X/2 d'un pronostic (`home`, `draw`, `away`).
String pronosticSelectionLabel(String? selection) {
  return switch (selection) {
    'home' => '1 · Domicile',
    'draw' => 'X · Nul',
    'away' => '2 · Extérieur',
    _ => '—',
  };
}

/// Version courte d'un pronostic : `1`, `X` ou `2`.
String pronosticSelectionShort(String? selection) {
  return switch (selection) {
    'home' => '1',
    'draw' => 'X',
    'away' => '2',
    _ => '—',
  };
}

String transactionStatusLabel(String? status) {
  return switch (status) {
    'pending' => 'En attente',
    'completed' => 'Validé',
    'cancelled' => 'Annulé',
    _ => status ?? '—',
  };
}

/// `60000` → `1:00 par coup`.
String perMoveLabel(dynamic perMoveMs) {
  final milliseconds = perMoveMs is num ? perMoveMs.toInt() : 60000;
  final seconds = (milliseconds / 1000).round();
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')} '
      'par coup';
}

String tournamentFormatLabel(String? format) {
  return switch (format) {
    'swiss' => 'Système suisse',
    'knockout' => 'Élimination directe',
    null || '' => '—',
    _ => format,
  };
}

/// Libellé du statut de vérification d'identité.
String kycStatusLabel(String? status) {
  return switch (status) {
    'verified' => 'Identité vérifiée',
    'pending' => 'En cours de vérification',
    'rejected' => 'Dossier refusé',
    _ => 'Non vérifiée',
  };
}

/// Libellé d'un type de pièce d'identité accepté par le serveur.
String kycIdTypeLabel(String? type) {
  return switch (type) {
    'national_id' => 'Carte nationale d\'identité',
    'passport' => 'Passeport',
    'driving_license' => 'Permis de conduire',
    'consular_card' => 'Carte consulaire',
    null || '' => '—',
    _ => type,
  };
}
