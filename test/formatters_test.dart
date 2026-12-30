import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/utils/formatters.dart';

void main() {
  group('formatGnf', () {
    test('sépare les milliers', () {
      expect(formatGnf(1500000), '1 500 000 GNF');
      expect(formatGnf(10000), '10 000 GNF');
    });

    test('gère un solde indisponible', () {
      expect(formatGnf(null), '— GNF');
    });

    test('conserve le signe négatif d\'un retrait', () {
      expect(formatGnf(-10000), '-10 000 GNF');
    });
  });

  test('shortId retire le préfixe game_ et tronque', () {
    expect(shortId('game_1234567890'), '12345678');
    expect(shortId('abc'), 'abc');
    expect(shortId(null), '—');
  });

  test('perMoveLabel convertit les millisecondes', () {
    expect(perMoveLabel(60000), '1:00 par coup');
    expect(perMoveLabel(90000), '1:30 par coup');
    expect(perMoveLabel(null), '1:00 par coup');
  });

  test('les libellés de tournoi et de transaction sont traduits', () {
    expect(tournamentStatusLabel('open'), 'Inscriptions ouvertes');
    expect(tournamentStatusLabel('running'), 'En cours');
    expect(gameLabel('chess'), 'Échecs');
    expect(gameLabel('roulette'), 'Roulette');
    expect(gameLabel('slots'), 'Machine à sous');
    expect(gameLabel(null), 'Jeu');
    expect(transactionKindLabel('entry_fee'), 'Inscription tournoi');
    expect(transactionKindLabel('entry_refund'), 'Remboursement tournoi');
    expect(transactionKindLabel('tournament_prize'), 'Gain de tournoi');
    expect(transactionKindLabel('football_bet'), 'Pari football');
    expect(transactionStatusLabel('pending'), 'En attente');
  });

  test('les libellés KYC sont traduits', () {
    expect(kycStatusLabel('verified'), 'Identité vérifiée');
    expect(kycStatusLabel('pending'), 'En cours de vérification');
    expect(kycStatusLabel('rejected'), 'Dossier refusé');
    expect(kycStatusLabel(null), 'Non vérifiée');
    expect(kycIdTypeLabel('national_id'), 'Carte nationale d\'identité');
    expect(kycIdTypeLabel('passport'), 'Passeport');
  });
}
