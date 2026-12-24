import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/utils/payment_feedback.dart';

void main() {
  test('lit les champs du flux automatique et nettoie les instructions', () {
    final response = <String, dynamic>{
      'automatic': true,
      'paymentStatus': 'pending',
      'paymentIntentId': 'pi_123',
      'paymentReference': 'WL-DEP-1',
      'paymentUrl': 'https://orange-money.test/pay/abc',
      'paymentExpiresAt': '2026-12-22T12:30:00Z',
      'paymentInstructions': [
        '  Ouvrez la page de paiement.  ',
        '',
        'Validez dans Orange Money.',
      ],
      'paymentError': null,
    };

    expect(isAutomaticPayment(response), isTrue);
    expect(paymentStatusOf(response), 'pending');
    expect(paymentUrlOf(response), 'https://orange-money.test/pay/abc');
    expect(paymentExpiresAtOf(response), '2026-12-22T12:30:00Z');
    expect(paymentInstructionsOf(response), [
      'Ouvrez la page de paiement.',
      'Validez dans Orange Money.',
    ]);
    expect(paymentText(response['paymentError']), isNull);
  });

  test('refuse les liens de paiement non HTTP(S) ou vides', () {
    expect(paymentUrlOf({'paymentUrl': 'javascript:alert(1)'}), isNull);
    expect(paymentUrlOf({'paymentUrl': 'orange-money://pay'}), isNull);
    expect(paymentUrlOf({'paymentUrl': '   '}), isNull);
    expect(paymentUrlOf({'paymentUrl': '/pay/abc'}), isNull);
    expect(paymentUrlOf({'paymentUrl': null}), isNull);
    expect(paymentUrlOf({'paymentUrl': 'http://localhost:8020/pay'}), isNotNull);
    expect(paymentInstructionsOf({'paymentInstructions': null}), isEmpty);
    expect(paymentInstructionsOf({'paymentInstructions': 'abc'}), isEmpty);
  });

  test('statut manuel par défaut sans champ automatic', () {
    expect(isAutomaticPayment(const {}), isFalse);
    expect(paymentStatusOf(const {}), 'manual');
    expect(paymentStatusLabel('pending'), 'En attente');
    expect(paymentStatusLabel('processing'), 'En traitement');
    expect(paymentStatusLabel('succeeded'), 'Réussi');
    expect(paymentStatusLabel('manual_review'), 'Revue manuelle');
    expect(paymentStatusLabel('failed'), 'Échoué');
    expect(paymentStatusLabel('expired'), 'Échoué');
  });

  test('messages de dépôt automatique', () {
    expect(
      depositResultMessage({
        'automatic': true,
        'paymentStatus': 'pending',
        'message': 'Dépôt automatique créé',
      }),
      'Dépôt automatique créé',
    );
    expect(
      depositResultMessage({
        'automatic': true,
        'paymentStatus': 'pending',
        'message': '',
      }),
      contains('ouvrez la page de paiement'),
    );
    expect(
      depositResultMessage({'automatic': true, 'paymentStatus': 'processing'}),
      'Paiement en cours de traitement par l’opérateur.',
    );
    expect(
      depositResultMessage({'automatic': true, 'paymentStatus': 'succeeded'}),
      'Dépôt crédité automatiquement sur votre portefeuille.',
    );
    expect(
      depositResultMessage({
        'automatic': true,
        'paymentStatus': 'manual_review',
        'paymentError': 'Montant à vérifier',
      }),
      'Montant à vérifier',
    );
    expect(
      depositResultMessage({
        'automatic': false,
        'paymentStatus': 'manual',
        'message': 'Dépôt enregistré',
      }),
      'Dépôt enregistré',
    );
    expect(
      depositResultMessage({
        'automatic': false,
        'paymentStatus': 'manual',
      }),
      contains('indiquez l’identifiant de la transaction'),
    );
  });

  test('messages de retrait automatique', () {
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'processing',
        'message': 'Retrait transmis automatiquement à l’opérateur',
      }),
      'Retrait transmis automatiquement à l’opérateur',
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'processing',
      }),
      contains('traitement en cours'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'pending',
      }),
      contains('traitement en cours'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'succeeded',
      }),
      contains('Retrait payé automatiquement'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'manual_review',
        'paymentError': 'Vérification en cours',
      }),
      'Vérification en cours',
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'manual_review',
      }),
      contains('vérification manuelle'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'failed',
        'status': 'cancelled',
        'message': 'Retrait refusé par l’opérateur : le montant a été recrédité',
      }),
      contains('recrédité sur votre portefeuille'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': true,
        'paymentStatus': 'failed',
        'message': 'Retrait refusé : montant recrédité',
      }),
      contains('recrédité'),
    );
    expect(
      withdrawalResultMessage({
        'automatic': false,
        'paymentStatus': 'manual',
        'message': 'Retrait en cours de traitement',
      }),
      'Retrait en cours de traitement',
    );
  });

  test('actualisation du dépôt automatique en attente', () {
    expect(
      pendingDepositRefreshMessage('completed'),
      'Dépôt confirmé : votre portefeuille a été crédité.',
    );
    expect(
      pendingDepositRefreshMessage('cancelled'),
      'Paiement annulé ou échoué : aucun montant n’a été débité.',
    );
    expect(
      pendingDepositRefreshMessage('pending'),
      'Paiement toujours en attente de confirmation par l’opérateur.',
    );
    expect(
      pendingDepositRefreshMessage(null),
      'Paiement toujours en attente de confirmation par l’opérateur.',
    );
  });
}
