import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:winnerlife/services/session_service.dart';

const String _secureKey = 'winnerlife.session.v2';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('enregistre la session dans le stockage sécurisé, jamais en clair', () async {
    await SessionService.save(
      const SessionData(
        token: 'jeton-secret',
        userId: 'user_1',
        displayName: 'Awa Diallo',
        phone: '620 10 00 01',
        email: 'awa@example.com',
      ),
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
    expect(prefs.getString('winnerlife.session.token'), isNull);

    const storage = FlutterSecureStorage();
    final raw = await storage.read(key: _secureKey);
    expect(raw, isNotNull);
    expect(raw, contains('user_1'));

    final restored = await SessionService.restore();
    expect(restored, isNotNull);
    expect(restored!.token, 'jeton-secret');
    expect(restored.userId, 'user_1');
    expect(restored.displayName, 'Awa Diallo');
    expect(restored.phone, '620 10 00 01');
    expect(restored.email, 'awa@example.com');
  });

  test('efface la session sécurisée et les anciennes clés en clair', () async {
    await SessionService.save(
      const SessionData(token: 'jeton-secret', userId: 'user_1'),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('winnerlife.session.token', 'ancien-jeton');
    await prefs.setString('winnerlife.session.userId', 'ancien-user');

    await SessionService.clear();

    const storage = FlutterSecureStorage();
    expect(await storage.read(key: _secureKey), isNull);
    expect(prefs.getString('winnerlife.session.token'), isNull);
    expect(prefs.getString('winnerlife.session.userId'), isNull);
    expect(await SessionService.restore(), isNull);
  });

  test('migre une session en clair des anciennes versions puis l’efface', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'winnerlife.session.token': 'jeton-ancien',
      'winnerlife.session.userId': 'user_ancien',
      'winnerlife.session.displayName': 'Mamadou Camara',
      'winnerlife.session.phone': '622 00 00 00',
      'winnerlife.session.email': 'mamadou@example.com',
    });

    final restored = await SessionService.restore();
    expect(restored, isNotNull);
    expect(restored!.token, 'jeton-ancien');
    expect(restored.userId, 'user_ancien');
    expect(restored.displayName, 'Mamadou Camara');

    // La copie en clair est supprimée une fois la migration réussie.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('winnerlife.session.token'), isNull);
    expect(prefs.getString('winnerlife.session.userId'), isNull);
    expect(prefs.getString('winnerlife.session.displayName'), isNull);
    expect(prefs.getString('winnerlife.session.phone'), isNull);
    expect(prefs.getString('winnerlife.session.email'), isNull);

    // La session suivante vient bien du stockage chiffré.
    const storage = FlutterSecureStorage();
    expect(await storage.read(key: _secureKey), contains('jeton-ancien'));
    final again = await SessionService.restore();
    expect(again!.token, 'jeton-ancien');
  });

  test('ignore un contenu sécurisé corrompu ou incomplet', () async {
    FlutterSecureStorage.setMockInitialValues(<String, String>{
      _secureKey: '{pas du json',
    });
    expect(await SessionService.restore(), isNull);

    FlutterSecureStorage.setMockInitialValues(<String, String>{
      _secureKey: '{"token":"jeton","userId":""}',
    });
    expect(await SessionService.restore(), isNull);

    FlutterSecureStorage.setMockInitialValues(<String, String>{
      _secureKey: '{"userId":"user_1"}',
    });
    expect(await SessionService.restore(), isNull);
  });
}
