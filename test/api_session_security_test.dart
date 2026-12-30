import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/services/server_settings.dart';
import 'package:winnerlife/services/session_service.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void _clearSessionMemory() {
  ApiService.authToken = null;
  ApiService.userId = null;
  ApiService.displayName = '';
  ApiService.phone = '';
  ApiService.email = '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await ServerSettings.reset();
    _clearSessionMemory();
  });

  tearDown(() async {
    _clearSessionMemory();
    await ServerSettings.reset();
  });

  test('logout révoque le jeton côté serveur et efface la session locale', () async {
    await SessionService.save(
      const SessionData(
        token: 'jeton-test',
        userId: 'user_1',
        displayName: 'Awa',
      ),
    );
    await ApiService.restoreSession();
    expect(ApiService.isAuthenticated, isTrue);

    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/api/auth/logout') {
        return _json({'success': true, 'revoked': true});
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await ApiService.logout();
    }, () => client);

    expect(requests, hasLength(1));
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/api/auth/logout');
    expect(requests.single.headers['authorization'], 'Bearer jeton-test');

    expect(ApiService.authToken, isNull);
    expect(ApiService.userId, isNull);
    expect(ApiService.displayName, '');
    expect(await SessionService.restore(), isNull);
  });

  test('logout efface la session même si le serveur est injoignable', () async {
    await SessionService.save(
      const SessionData(token: 'jeton-test', userId: 'user_1'),
    );
    await ApiService.restoreSession();
    final client = MockClient((request) async {
      throw http.ClientException('hors ligne');
    });

    await http.runWithClient(() async {
      await ApiService.logout();
    }, () => client);

    expect(ApiService.authToken, isNull);
    expect(ApiService.userId, isNull);
    expect(await SessionService.restore(), isNull);
  });

  test('une réponse 401 sur un GET purge la session expirée', () async {
    await SessionService.save(
      const SessionData(token: 'jeton-expire', userId: 'user_1'),
    );
    await ApiService.restoreSession();
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer jeton-expire');
      return _json(
        {
          'success': false,
          'error': 'Authentification requise',
          'code': 'unauthorized',
        },
        status: 401,
      );
    });

    final result = await http.runWithClient(
      () => ApiService.fetchProfile(),
      () => client,
    );

    expect(result['success'], isFalse);
    expect(result['code'], 'unauthorized');
    expect(ApiService.authToken, isNull);
    expect(ApiService.userId, isNull);
    expect(await SessionService.restore(), isNull);
  });

  test('une réponse 401 sur un POST purge aussi la session expirée', () async {
    await SessionService.save(
      const SessionData(token: 'jeton-expire', userId: 'user_1'),
    );
    await ApiService.restoreSession();
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer jeton-expire');
      return _json(
        {
          'success': false,
          'error': 'Authentification requise',
          'code': 'unauthorized',
        },
        status: 401,
      );
    });

    final result = await http.runWithClient(
      () => ApiService.requestEmailLinkCode('awa@example.com'),
      () => client,
    );

    expect(result['success'], isFalse);
    expect(result['code'], 'unauthorized');
    expect(ApiService.authToken, isNull);
    expect(ApiService.userId, isNull);
    expect(await SessionService.restore(), isNull);
  });

  test('une erreur 401 sans jeton envoyé ne touche pas à la session', () async {
    final client = MockClient((request) async {
      expect(request.headers['authorization'], isNull);
      return _json(
        {
          'success': false,
          'error': 'Code incorrect ou expiré',
          'code': 'invalid_code',
        },
        status: 401,
      );
    });

    final result = await http.runWithClient(
      () => ApiService.requestEmailCode('awa@example.com'),
      () => client,
    );

    expect(result['code'], 'invalid_code');
    expect(ApiService.authToken, isNull);
  });
}
