import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:winnerlife/services/server_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ServerSettings.reset();
  });

  tearDown(() async {
    await ServerSettings.reset();
  });

  test('ajoute http et le suffixe /api à une adresse simple', () {
    final parsed = ServerSettings.parse('10.79.128.89:3000');
    expect(parsed, isNotNull);
    expect(parsed!.api, 'http://10.79.128.89:3000/api');
    expect(parsed.socket, 'http://10.79.128.89:3000');
  });

  test('conserve https et ignore un chemin déjà saisi', () {
    final parsed = ServerSettings.parse('https://api.winnerlife.gn/api/');
    expect(parsed, isNotNull);
    expect(parsed!.api, 'https://api.winnerlife.gn/api');
    expect(parsed.socket, 'https://api.winnerlife.gn');
  });

  test('refuse une adresse vide ou sans hôte', () {
    expect(ServerSettings.parse(''), isNull);
    expect(ServerSettings.parse('   '), isNull);
    expect(ServerSettings.parse('ftp://exemple.gn'), isNull);
  });

  test('enregistre l’adresse et la restaure au lancement suivant', () async {
    expect(ServerSettings.isCustom, isFalse);
    expect(ServerSettings.apiBaseUrl, ServerSettings.defaultApiBaseUrl);

    await ServerSettings.save('192.168.1.50:3000');
    expect(ServerSettings.apiBaseUrl, 'http://192.168.1.50:3000/api');
    expect(ServerSettings.isCustom, isTrue);

    // Simule un redémarrage : les valeurs mémoire sont perdues, les
    // préférences restent.
    ServerSettings.forgetForTest();
    expect(ServerSettings.isCustom, isFalse);

    await ServerSettings.load();
    expect(ServerSettings.apiBaseUrl, 'http://192.168.1.50:3000/api');
  });

  test('revient à l’adresse compilée', () async {
    await ServerSettings.save('http://10.0.0.2:3000');
    await ServerSettings.reset();
    expect(ServerSettings.apiBaseUrl, ServerSettings.defaultApiBaseUrl);
    expect(ServerSettings.socketUrl, ServerSettings.defaultSocketUrl);
  });
}
