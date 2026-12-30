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

  test('refuse le HTTP en clair vers un serveur public', () {
    expect(ServerSettings.parse('http://api.winnerlife.gn'), isNull);
    expect(ServerSettings.parse('api.winnerlife.gn:3000'), isNull);
    expect(ServerSettings.parse('http://203.0.113.10:3000'), isNull);
    expect(ServerSettings.parse('http://172.32.0.1:3000'), isNull);
    // Le HTTPS reste toujours accepté vers un hôte public.
    expect(ServerSettings.parse('https://api.winnerlife.gn'), isNotNull);
    // IPv6 publique en HTTP refusée.
    expect(ServerSettings.parse('http://[2001:db8::1]:3000'), isNull);
  });

  test('autorise le HTTP local pour les tests sur le réseau local', () {
    expect(ServerSettings.parse('http://localhost:3000'), isNotNull);
    expect(ServerSettings.parse('http://127.0.0.1:3000'), isNotNull);
    expect(ServerSettings.parse('http://[::1]:3000'), isNotNull);
    expect(ServerSettings.parse('http://192.168.1.20:3000'), isNotNull);
    expect(ServerSettings.parse('http://172.16.0.5:3000'), isNotNull);
    expect(ServerSettings.parse('http://mypc:3000'), isNotNull);
  });

  test('refuse les identifiants dans l’adresse', () {
    expect(
      ServerSettings.parse('https://joueur:secret@api.winnerlife.gn'),
      isNull,
    );
  });

  test('une adresse HTTP publique enregistrée est ignorée au démarrage', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'winnerlife.server.apiBaseUrl': 'http://api.winnerlife.gn/api',
      'winnerlife.server.socketUrl': 'http://api.winnerlife.gn',
    });
    ServerSettings.forgetForTest();
    await ServerSettings.load();
    expect(ServerSettings.apiBaseUrl, ServerSettings.defaultApiBaseUrl);
    expect(ServerSettings.isCustom, isFalse);
  });
}
