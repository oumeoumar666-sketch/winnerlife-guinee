/// Lecture des réponses dépôt/retrait du backend, y compris le flux
/// automatique de l'agrégateur de paiements, et messages destinés au joueur.
library;

/// Chaîne nettoyée ou `null` si la valeur est absente/vide.
String? paymentText(dynamic value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Le backend a-t-il traité la demande via l'agrégateur de paiements ?
bool isAutomaticPayment(Map<String, dynamic> response) =>
    response['automatic'] == true;

/// Statut de paiement renvoyé par le backend (`pending`, `processing`,
/// `succeeded`, `manual_review`, `failed`, `expired`, ou `manual` pour le
/// flux Mobile Money historique).
String paymentStatusOf(Map<String, dynamic> response) {
  final status = paymentText(response['paymentStatus']);
  if (status != null) return status;
  return isAutomaticPayment(response) ? 'pending' : 'manual';
}

/// Lien de paiement de l'opérateur, uniquement s'il s'agit d'une URL HTTP(S).
String? paymentUrlOf(Map<String, dynamic> response) {
  final url = paymentText(response['paymentUrl']);
  if (url == null) return null;
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) {
    return null;
  }
  return url;
}

/// Date d'expiration du lien de paiement (ISO 8601) si fournie.
String? paymentExpiresAtOf(Map<String, dynamic> response) =>
    paymentText(response['paymentExpiresAt']);

/// Instructions de paiement automatiques renvoyées par le backend.
List<String> paymentInstructionsOf(Map<String, dynamic> response) {
  final raw = response['paymentInstructions'];
  if (raw is! List) return const [];
  return raw
      .map((item) => '$item'.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

/// Libellé court d'un statut de paiement automatique.
String paymentStatusLabel(String status) {
  return switch (status) {
    'pending' => 'En attente',
    'processing' => 'En traitement',
    'succeeded' => 'Réussi',
    'manual_review' => 'Revue manuelle',
    'failed' || 'expired' => 'Échoué',
    'manual' => 'Paiement manuel',
    _ => status,
  };
}

/// Message affiché après la création d'un dépôt (automatique ou repli manuel).
String depositResultMessage(Map<String, dynamic> response) {
  final status = paymentStatusOf(response);
  final message = paymentText(response['message']);
  final error = paymentText(response['paymentError']);
  if (!isAutomaticPayment(response)) {
    return message ??
        'Dépôt enregistré : effectuez le transfert Mobile Money puis '
            'indiquez l’identifiant de la transaction.';
  }
  return switch (status) {
    'succeeded' =>
      message ?? 'Dépôt crédité automatiquement sur votre portefeuille.',
    'processing' =>
      message ?? 'Paiement en cours de traitement par l’opérateur.',
    'pending' =>
      message ??
          'Dépôt créé : ouvrez la page de paiement pour confirmer le débit '
              'Mobile Money.',
    'manual_review' =>
      error ?? message ?? 'Paiement en cours de vérification manuelle.',
    _ =>
      error ??
          message ??
          'Paiement automatique indisponible : dépôt enregistré.',
  };
}

/// Message affiché après la création d'un retrait (automatique ou manuel).
String withdrawalResultMessage(Map<String, dynamic> response) {
  final status = paymentStatusOf(response);
  final message = paymentText(response['message']);
  final error = paymentText(response['paymentError']);
  if (!isAutomaticPayment(response)) {
    return message ?? 'Retrait en cours de traitement';
  }
  switch (status) {
    case 'succeeded':
      return message ??
          'Retrait payé automatiquement par l’opérateur : le montant a été '
              'envoyé sur votre compte Mobile Money.';
    case 'processing':
    case 'pending':
      return message ??
          'Retrait transmis automatiquement à l’opérateur : traitement en '
              'cours. Le montant retenu sera versé sous peu.';
    case 'manual_review':
      return error ??
          message ??
          'Retrait en cours de vérification manuelle : le montant reste '
              'retenu jusqu’à confirmation.';
    default:
      final refunded =
          response['status'] == 'cancelled' ||
          (message ?? '').toLowerCase().contains('recrédité');
      if (refunded) {
        return 'Retrait refusé par l’opérateur : le montant a été recrédité '
            'sur votre portefeuille.';
      }
      return error ?? message ?? 'Retrait refusé par l’opérateur.';
  }
}

/// Message après actualisation d'un dépôt automatique en attente.
String pendingDepositRefreshMessage(String? transactionStatus) {
  return switch (transactionStatus) {
    'completed' => 'Dépôt confirmé : votre portefeuille a été crédité.',
    'cancelled' =>
      'Paiement annulé ou échoué : aucun montant n’a été débité.',
    _ => 'Paiement toujours en attente de confirmation par l’opérateur.',
  };
}
