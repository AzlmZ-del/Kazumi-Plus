import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/plugins/api_auth_config.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';
import 'package:kazumi/services/plugin/rule_engine.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.basePath);

  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
  @override
  Future<String?> getTemporaryPath() async => basePath;
}

/// Records every request the production executor sends and answers from a
/// scripted queue, so the login chain is exercised for real.
class _ScriptedSender {
  _ScriptedSender(this.responses);

  final List<Object> responses;
  final List<({PreparedRuleRequest request, Map<String, dynamic> headers})>
  sent = [];

  Future<String> call(
    PreparedRuleRequest request,
    Map<String, dynamic> headers,
    dynamic cancelToken, [
    dynamic config,
  ]) async {
    sent.add((request: request, headers: headers));
    final response = responses.removeAt(0);
    if (response is Exception) throw response;
    return response as String;
  }

  int get loginCalls => sent
      .where((entry) => entry.request.url.endsWith('/api/auth/login'))
      .length;
}

RuleExecutionConfig _config({ApiAuthConfig? auth, ApiPlayConfig? play}) {
  return RuleExecutionConfig(
    pluginName: 'test-rule',
    baseUrl: 'https://example.org',
    usePost: false,
    searchMode: RuleMode.api,
    chapterMode: RuleMode.api,
    searchUrl: '',
    searchList: r'$.data[*]',
    searchName: r'$.name',
    searchResult: r'$.url',
    chapterRoads: '',
    chapterResult: '',
    searchApiConfig: ApiSearchConfig(request: ApiRequestConfig()),
    chapterApiConfig: ApiChapterConfig(),
    antiCrawlerConfig: AntiCrawlerConfig.empty(),
    auth: auth,
    play: play,
  );
}

PreparedRuleRequest _request(String url) {
  return PreparedRuleRequest(method: 'GET', url: url);
}

Future<void> _saveCredentials({
  String username = 'user',
  String password = 'pass',
}) {
  return PluginCredentialsStore.instance.saveCredentials(
    'test-rule',
    username: username,
    password: password,
  );
}

String _jwt(DateTime expiry, {String marker = 'access', String extra = ''}) {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${encode({'alg': 'ES256', 'typ': 'JWT'})}.'
      '${encode({'sub': 'synthetic', 'marker': marker, 'exp': expiry.millisecondsSinceEpoch ~/ 1000})}.'
      '$extra-signature';
}

ApiAuthConfig _refreshAuth() => ApiAuthConfig(
  login: ApiRequestConfig(
    method: 'POST',
    url: 'https://example.org/api/auth/login',
    bodyType: ApiBodyType.json,
    body: {'username': '@username', 'password': '@password'},
  ),
  refresh: ApiRequestConfig(
    method: 'POST',
    url: 'https://example.org/auth/refresh',
    headers: {'apikey': 'public-key', 'Authorization': 'Bearer public-key'},
    bodyType: ApiBodyType.json,
    body: {'refresh_token': '@refreshToken'},
  ),
  tokenPath: r'$.access_token',
  refreshTokenPath: r'$.refresh_token',
  headerName: 'Authorization',
  tokenPrefix: 'Bearer ',
);

NetworkException _rateLimited({String? retryAfter}) {
  final options = RequestOptions(path: 'https://example.org/auth/refresh');
  return NetworkException(
    type: NetworkExceptionType.badResponse,
    message: 'rate limited',
    statusCode: 429,
    rawError: DioException(
      requestOptions: options,
      response: Response(
        requestOptions: options,
        statusCode: 429,
        headers: retryAfter == null
            ? Headers()
            : Headers.fromMap({
                'retry-after': [retryAfter],
              }),
      ),
      type: DioExceptionType.badResponse,
    ),
  );
}

int _refreshCalls(_ScriptedSender sender) => sender.sent
    .where((entry) => entry.request.url.endsWith('/auth/refresh'))
    .length;
void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('rule_engine_auth_test');
    PathProviderPlatform.instance = _TestPaths(tempDir.path);
    Hive.init(tempDir.path);
  });

  setUp(() async {
    await Hive.deleteBoxFromDisk('pluginCredentials');
    PluginCredentialsStore.instance = PluginCredentialsStore.fresh();
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  final login = ApiAuthConfig(
    login: ApiRequestConfig(
      method: 'POST',
      url: 'https://example.org/api/auth/login',
      bodyType: ApiBodyType.json,
      body: '{"username":"@username","password":"@password"}',
    ),
  );

  test('a rule without auth never touches the credentials store', () async {
    final sender = _ScriptedSender(['{"ok":true}']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    final output = await executor.execute(
      _request('https://example.org/api/x'),
      _config(),
    );
    expect(output, '{"ok":true}');
    expect(sender.sent.single.request.url, 'https://example.org/api/x');
    expect(sender.sent.single.headers.containsKey('authorization'), isFalse);
  });

  test('missing credentials fail before any request is sent', () async {
    final sender = _ScriptedSender(['{}']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await expectLater(
      executor.execute(
        _request('https://example.org/api/x'),
        _config(auth: login),
      ),
      throwsA(isA<RuleAuthRequiredException>()),
    );
    expect(sender.sent, isEmpty);
  });

  test('the first request logs in and carries the token', () async {
    await _saveCredentials();
    final sender = _ScriptedSender([
      '{"data":{"token":"tok-1"}}',
      '{"data":[{"name":"a"}]}',
    ]);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    final output = await executor.execute(
      _request('https://example.org/api/search'),
      _config(auth: login),
    );

    expect(output, '{"data":[{"name":"a"}]}');
    expect(sender.loginCalls, 1);
    final loginSent = sender.sent.first;
    expect(loginSent.request.method, 'POST');
    expect(loginSent.request.body, '{"username":"user","password":"pass"}');
    expect(loginSent.headers['content-type'], 'application/json');
    // The login request must not carry the token it is about to obtain.
    expect(loginSent.headers.containsKey('authorization'), isFalse);
    expect(sender.sent.last.headers['authorization'], 'tok-1');
    expect(PluginCredentialsStore.instance.tokenFor('test-rule'), 'tok-1');
  });

  test('a rejected cached token does not trigger another login', () async {
    await _saveCredentials();
    await PluginCredentialsStore.instance.saveToken('test-rule', 'persistent');
    final sender = _ScriptedSender([
      NetworkException(
        type: NetworkExceptionType.badResponse,
        message: '401',
        statusCode: 401,
      ),
    ]);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);

    await expectLater(
      executor.execute(
        _request('https://example.org/api/search'),
        _config(auth: login),
      ),
      throwsA(isA<NetworkException>()),
    );

    expect(sender.sent, hasLength(1));
    expect(sender.sent.single.headers['authorization'], 'persistent');
    expect(sender.loginCalls, 0);
    expect(PluginCredentialsStore.instance.tokenFor('test-rule'), 'persistent');
  });

  group('playback cached-token recovery', () {
    const endpoint = 'https://example.org/api/play?episode=1';
    const media = 'https://example.org/video.m3u8';
    const success = '{"data":{"url":"$media"}}';
    final unauthorized = NetworkException(
      type: NetworkExceptionType.badResponse,
      message: 'unauthorized',
      statusCode: 401,
    );

    test(
      'refreshes once and replays the exact request with the new token',
      () async {
        await _saveCredentials();
        await PluginCredentialsStore.instance.saveToken('test-rule', 'old');
        final sender = _ScriptedSender([
          unauthorized,
          '{"data":{"token":"new"}}',
          success,
        ]);
        final engine = RuleEngine(
          logFailures: false,
          requestExecutor: DefaultRuleRequestExecutor(textSender: sender.call),
        );
        final play = ApiPlayConfig(
          request: ApiRequestConfig(
            method: 'POST',
            url: endpoint,
            bodyType: ApiBodyType.json,
            body: {'episode': '@episodeUrl'},
            headers: {'X-Client': 'test'},
          ),
        );
        expect(
          await engine.resolvePlayUrl(
            _config(auth: login, play: play),
            'episode-one',
          ),
          media,
        );
        expect(sender.loginCalls, 1);
        expect(sender.sent.first.headers['authorization'], 'old');
        expect(sender.sent.last.headers['authorization'], 'new');
        expect(sender.sent.last.request.url, sender.sent.first.request.url);
        expect(sender.sent.last.request.method, 'POST');
        expect(sender.sent.last.request.body, sender.sent.first.request.body);
        expect(sender.sent.last.headers['x-client'], 'test');
        expect(sender.sent.every((r) => !r.request.followRedirects), isTrue);
        expect(PluginCredentialsStore.instance.tokenFor('test-rule'), 'new');
      },
    );

    test('cancellation after 401 does not start a login', () async {
      await _saveCredentials();
      await PluginCredentialsStore.instance.saveToken('test-rule', 'old');
      final cancelToken = CancelToken();
      var calls = 0;
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: DefaultRuleRequestExecutor(
          textSender: (request, headers, token, config) async {
            calls++;
            expect(request.url, endpoint);
            cancelToken.cancel();
            throw unauthorized;
          },
        ),
      );
      await expectLater(
        engine.resolvePlayUrl(
          _config(auth: login, play: ApiPlayConfig()),
          endpoint,
          cancelToken: cancelToken,
        ),
        throwsA(isA<ChapterErrorException>()),
      );
      expect(calls, 1);
      expect(PluginCredentialsStore.instance.tokenFor('test-rule'), 'old');
    });

    for (final scenario in [
      'retry 401',
      'login failed',
      'fresh token',
      'no auth',
      '403',
      '500',
      'timeout',
      'invalid response',
    ]) {
      test('$scenario never causes repeated login', () async {
        await _saveCredentials();
        if (scenario != 'fresh token') {
          await PluginCredentialsStore.instance.saveToken('test-rule', 'old');
        }
        final Object failure = switch (scenario) {
          '403' => NetworkException(
            type: NetworkExceptionType.badResponse,
            message: 'forbidden',
            statusCode: 403,
          ),
          '500' => NetworkException(
            type: NetworkExceptionType.badResponse,
            message: 'server',
            statusCode: 500,
          ),
          'timeout' => NetworkException(
            type: NetworkExceptionType.receiveTimeout,
            message: 'timeout',
          ),
          'invalid response' => '{"data":{}}',
          _ => unauthorized,
        };
        final responses = switch (scenario) {
          'retry 401' => <Object>[
            unauthorized,
            '{"data":{"token":"new"}}',
            unauthorized,
          ],
          'login failed' => <Object>[unauthorized, unauthorized],
          'fresh token' => <Object>['{"data":{"token":"new"}}', unauthorized],
          _ => <Object>[failure],
        };
        final expectedRequests = responses.length;
        final sender = _ScriptedSender(responses);
        final engine = RuleEngine(
          logFailures: false,
          requestExecutor: DefaultRuleRequestExecutor(textSender: sender.call),
        );
        await expectLater(
          engine.resolvePlayUrl(
            _config(
              auth: scenario == 'no auth' ? null : login,
              play: ApiPlayConfig(),
            ),
            endpoint,
          ),
          throwsA(isA<ChapterErrorException>()),
        );
        expect(sender.sent, hasLength(expectedRequests));
        expect(
          sender.loginCalls,
          ['retry 401', 'login failed', 'fresh token'].contains(scenario)
              ? 1
              : 0,
        );
        expect(sender.responses, isEmpty);
      });
    }
  });

  test('a server error propagates without another login', () async {
    await _saveCredentials();
    await PluginCredentialsStore.instance.saveToken('test-rule', 'tok-1');
    final sender = _ScriptedSender([
      NetworkException(
        type: NetworkExceptionType.badResponse,
        message: '500',
        statusCode: 500,
      ),
    ]);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await expectLater(
      executor.execute(
        _request('https://example.org/api/search'),
        _config(auth: login),
      ),
      throwsA(isA<NetworkException>()),
    );
    expect(sender.loginCalls, 0);
  });

  test('a failed login surfaces as RuleAuthFailedException', () async {
    await _saveCredentials(password: 'wrong');
    final sender = _ScriptedSender(['{"error":"bad credentials"}']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await expectLater(
      executor.execute(
        _request('https://example.org/api/search'),
        _config(auth: login),
      ),
      throwsA(isA<RuleAuthFailedException>()),
    );
    expect(PluginCredentialsStore.instance.tokenFor('test-rule'), isNull);
  });

  test('tokenPrefix is prepended to the header value', () async {
    await _saveCredentials();
    final prefixed = ApiAuthConfig(
      login: ApiRequestConfig(
        method: 'POST',
        url: 'https://example.org/api/auth/login',
      ),
      tokenPrefix: 'Bearer ',
    );
    final sender = _ScriptedSender(['{"data":{"token":"abc"}}', '{}']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await executor.execute(
      _request('https://example.org/api/search'),
      _config(auth: prefixed),
    );
    expect(sender.sent.last.headers['authorization'], 'Bearer abc');
  });

  for (final url in [
    'http://example.org/api/auth/login',
    '/api/auth/login',
    'https:///login',
    'https://user:password@example.org/login',
    'https://@example.org/login',
    'https://example.org/login?user=@username',
    'https://example.org/@password',
    'https://example.org/login#@password',
  ]) {
    test('unsafe login rejected before sender: $url', () async {
      await _saveCredentials();
      final sender = _ScriptedSender([]);
      final executor = DefaultRuleRequestExecutor(textSender: sender.call);
      final auth = ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: url,
          bodyType: ApiBodyType.json,
          body: {'password': '@password'},
        ),
      );
      await expectLater(
        executor.login(_config(auth: auth)),
        throwsA(isA<RuleAuthFailedException>()),
      );
      expect(sender.sent, isEmpty);
    });
  }

  for (final query in <Map<String, dynamic>>[
    {'@username': 'value'},
    {
      'query': {
        'nested': ['prefix @password'],
      },
    },
  ]) {
    test('query credentials rejected recursively: $query', () async {
      await _saveCredentials();
      final sender = _ScriptedSender([]);
      final auth = ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/login',
          query: query,
        ),
      );
      await expectLater(
        DefaultRuleRequestExecutor(
          textSender: sender.call,
        ).login(_config(auth: auth)),
        throwsA(isA<RuleAuthFailedException>()),
      );
      expect(sender.sent, isEmpty);
    });
  }

  for (final cached in [false, true]) {
    test('HTTP token target rejected before login (cached=$cached)', () async {
      await _saveCredentials();
      if (cached)
        await PluginCredentialsStore.instance.saveToken('test-rule', 'cached');
      final sender = _ScriptedSender([]);
      await expectLater(
        DefaultRuleRequestExecutor(
          textSender: sender.call,
        ).execute(_request('http://example.org/search'), _config(auth: login)),
        throwsA(isA<ApiRuleFormatException>()),
      );
      expect(sender.sent, isEmpty);
    });
  }

  test('same path with different query still receives token', () async {
    await _saveCredentials();
    final auth = ApiAuthConfig(
      login: ApiRequestConfig(url: 'https://example.org/api?method=login'),
    );
    final sender = _ScriptedSender(['{"data":{"token":"valid"}}', 'ok']);
    await DefaultRuleRequestExecutor(textSender: sender.call).execute(
      _request('https://example.org/api?method=search'),
      _config(auth: auth),
    );
    expect(sender.sent.last.headers['authorization'], 'valid');
    expect(sender.sent.last.request.followRedirects, isFalse);
  });

  test('anonymous HTTP still follows redirects', () async {
    final sender = _ScriptedSender(['ok']);
    await DefaultRuleRequestExecutor(
      textSender: sender.call,
    ).execute(_request('http://example.org/search'), _config());
    expect(sender.sent.single.request.followRedirects, isTrue);
  });

  test('login and cached-token requests disable redirects', () async {
    await _saveCredentials();
    final sender = _ScriptedSender(['{"data":{"token":"first"}}', 'ok', 'ok']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    final request = _request('https://example.org/search');
    await executor.execute(request, _config(auth: login));
    await executor.execute(request, _config(auth: login));
    expect(sender.sent, hasLength(3));
    expect(sender.sent.every((r) => !r.request.followRedirects), isTrue);
    expect(request.followRedirects, isTrue);
  });

  test('form login and header templates remain supported', () async {
    await _saveCredentials();
    final sender = _ScriptedSender(['{"data":{"token":"valid"}}']);
    final auth = ApiAuthConfig(
      login: ApiRequestConfig(
        method: 'POST',
        url: 'https://example.org/login',
        headers: {'X-User': '@username'},
        bodyType: ApiBodyType.form,
        body: {'password': '@password'},
      ),
    );
    await DefaultRuleRequestExecutor(
      textSender: sender.call,
    ).login(_config(auth: auth));
    expect(sender.sent.single.headers['x-user'], 'user');
    expect(sender.sent.single.request.body, {'password': 'pass'});
    expect(sender.sent.single.request.followRedirects, isFalse);
  });

  test(
    'direct login request execution cannot bypass transport checks',
    () async {
      final sender = _ScriptedSender([]);
      final auth = ApiAuthConfig(
        login: ApiRequestConfig(url: 'http://example.org/login'),
      );
      await expectLater(
        DefaultRuleRequestExecutor(
          textSender: sender.call,
        ).execute(_request('http://example.org/login'), _config(auth: auth)),
        throwsA(isA<ApiRuleFormatException>()),
      );
      expect(sender.sent, isEmpty);
    },
  );

  group('token refresh', () {
    final unauthorized = NetworkException(
      type: NetworkExceptionType.badResponse,
      message: 'unauthorized',
      statusCode: 401,
    );

    test('refresh token can be sent in an explicit request header', () async {
      await _saveCredentials();
      final oldToken = _jwt(DateTime.utc(2026, 12, 17, 11), marker: 'old');
      final newToken = _jwt(DateTime.utc(2026, 12, 17, 13), marker: 'new');
      final sender = _ScriptedSender([
        '{"data":{"token":"$oldToken"}}',
        unauthorized,
        '{"data":{"token":"$newToken"}}',
        'ok',
      ]);
      final auth = ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/api/auth/login',
          bodyType: ApiBodyType.json,
          body: {'username': '@username', 'password': '@password'},
        ),
        refresh: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/api/auth/refresh',
          headers: {'Authorization': '@refreshToken'},
          bodyType: ApiBodyType.none,
        ),
        tokenPath: r'$.data.token',
        refreshTokenPath: r'$.data.token',
      );
      final executor = DefaultRuleRequestExecutor(textSender: sender.call);

      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: auth),
        ),
        'ok',
      );

      final refreshRequest = sender.sent[2];
      expect(refreshRequest.request.method, 'POST');
      expect(refreshRequest.request.bodyType, ApiBodyType.none);
      expect(refreshRequest.request.body, isNull);
      expect(refreshRequest.headers['authorization'], oldToken);
      expect(sender.sent.last.headers['authorization'], newToken);
      expect(PluginCredentialsStore.instance.tokenFor('test-rule'), newToken);
      expect(
        PluginCredentialsStore.instance.refreshTokenFor('test-rule'),
        newToken,
      );
    });

    test('refresh-only auth renews imported tokens without credentials', () async {
      final store = PluginCredentialsStore.instance;
      await store.saveTokens(
        'test-rule',
        token: _jwt(DateTime.utc(2026, 12, 17, 11), marker: 'expired'),
        refreshToken: 'refresh-only-1',
      );
      final refreshAuth = ApiAuthConfig(
        login: ApiRequestConfig(),
        refresh: _refreshAuth().refresh,
        tokenPath: r'$.access_token',
        refreshAccessTokenPath: r'$.data.token',
        refreshTokenPath: r'$.data.refresh_token',
      );
      final renewedToken = _jwt(
        DateTime.utc(2026, 12, 17, 13),
        marker: 'renewed',
      );
      final sender = _ScriptedSender([
        '{"data":{"token":"$renewedToken","refresh_token":"refresh-only-2"}}',
        'ok',
      ]);
      final executor = DefaultRuleRequestExecutor(textSender: sender.call);

      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: refreshAuth),
        ),
        'ok',
      );
      expect(sender.sent, hasLength(2));
      expect(sender.sent.first.request.url, 'https://example.org/auth/refresh');
      expect(sender.sent.last.headers['authorization'], renewedToken);
      expect(store.tokenFor('test-rule'), renewedToken);
      expect(store.refreshTokenFor('test-rule'), 'refresh-only-2');
    });

    test('login stores access and refresh tokens for later renewal', () async {
      await _saveCredentials();
      final sender = _ScriptedSender([
        '{"access_token":"access-1","refresh_token":"refresh-1"}',
        'ok',
      ]);
      final executor = DefaultRuleRequestExecutor(textSender: sender.call);

      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: _refreshAuth()),
        ),
        'ok',
      );

      expect(sender.loginCalls, 1);
      expect(_refreshCalls(sender), 0);
      expect(sender.sent.first.request.body, {
        'username': 'user',
        'password': 'pass',
      });
      expect(sender.sent.last.headers['authorization'], 'Bearer access-1');
      final store = PluginCredentialsStore.instance;
      expect(store.tokenFor('test-rule'), 'access-1');
      expect(store.refreshTokenFor('test-rule'), 'refresh-1');
    });

    for (final expiresIn in [
      const Duration(seconds: -1),
      const Duration(seconds: 30),
    ]) {
      test('refreshes before request when JWT expires in $expiresIn', () async {
        final now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.add(expiresIn), marker: 'old');
        final newAccess = _jwt(
          now.add(const Duration(hours: 1)),
          marker: 'new',
        );
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender([
          '{"access_token":"$newAccess","refresh_token":"refresh-2"}',
          'ok',
        ]);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );

        expect(
          await executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: _refreshAuth()),
          ),
          'ok',
        );

        expect(sender.sent, hasLength(2));
        final refreshRequest = sender.sent.first;
        expect(refreshRequest.request.method, 'POST');
        expect(refreshRequest.request.url, 'https://example.org/auth/refresh');
        expect(refreshRequest.request.body, {'refresh_token': 'refresh-1'});
        expect(refreshRequest.headers['content-type'], 'application/json');
        expect(refreshRequest.headers['apikey'], 'public-key');
        expect(refreshRequest.headers['authorization'], 'Bearer public-key');
        expect(
          refreshRequest.headers.values,
          isNot(contains('Bearer $oldAccess')),
        );
        expect(sender.sent.last.headers['authorization'], 'Bearer $newAccess');
        expect(store.tokenFor('test-rule'), newAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-2');
        expect(sender.loginCalls, 0);
      });
    }

    test(
      'a JWT outside the renewal window is used without refreshing',
      () async {
        final now = DateTime.utc(2026, 12, 17, 12);
        final validAccess = _jwt(now.add(const Duration(hours: 1)));
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: validAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender(['ok']);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );

        expect(
          await executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: _refreshAuth()),
          ),
          'ok',
        );
        expect(sender.sent, hasLength(1));
        expect(
          sender.sent.single.headers['authorization'],
          'Bearer $validAccess',
        );
        expect(_refreshCalls(sender), 0);
        expect(store.refreshTokenFor('test-rule'), 'refresh-1');
      },
    );

    test(
      'rejected playback token refreshes once and replays the same request',
      () async {
        const playEndpoint = 'https://example.org/api/play?episode=1';
        const media = 'https://example.org/video.m3u8';
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: 'old-access',
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender([
          unauthorized,
          '{"access_token":"new-access","refresh_token":"refresh-2"}',
          '{"data":{"url":"$media"}}',
        ]);
        final engine = RuleEngine(
          logFailures: false,
          requestExecutor: DefaultRuleRequestExecutor(textSender: sender.call),
        );
        final play = ApiPlayConfig(
          request: ApiRequestConfig(
            method: 'POST',
            url: playEndpoint,
            bodyType: ApiBodyType.json,
            body: {'episode': '@episodeUrl'},
            headers: {'X-Client': 'test'},
          ),
        );

        expect(
          await engine.resolvePlayUrl(
            _config(auth: _refreshAuth(), play: play),
            'episode-one',
          ),
          media,
        );

        expect(sender.sent, hasLength(3));
        expect(sender.sent[0].request.url, playEndpoint);
        expect(sender.sent[1].request.url, 'https://example.org/auth/refresh');
        expect(sender.sent[2].request.url, playEndpoint);
        expect(sender.sent[0].headers['authorization'], 'Bearer old-access');
        expect(sender.sent[1].request.body, {'refresh_token': 'refresh-1'});
        expect(sender.sent[2].headers['authorization'], 'Bearer new-access');
        expect(sender.sent[2].request.method, 'POST');
        expect(sender.sent[2].request.body, {'episode': 'episode-one'});
        expect(sender.sent[2].headers['x-client'], 'test');
        expect(sender.loginCalls, 0);
        expect(_refreshCalls(sender), 1);
        expect(store.tokenFor('test-rule'), 'new-access');
        expect(store.refreshTokenFor('test-rule'), 'refresh-2');
      },
    );

    test(
      'a rejected refreshed token is not refreshed or replayed again',
      () async {
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: 'old-access',
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender([
          unauthorized,
          '{"access_token":"new-access","refresh_token":"refresh-2"}',
          unauthorized,
        ]);
        final executor = DefaultRuleRequestExecutor(textSender: sender.call);
        await expectLater(
          executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: _refreshAuth()),
          ),
          throwsA(isA<NetworkException>()),
        );

        expect(sender.sent, hasLength(3));
        expect(sender.loginCalls, 0);
        expect(_refreshCalls(sender), 1);
        expect(store.tokenFor('test-rule'), 'new-access');
        expect(store.refreshTokenFor('test-rule'), 'refresh-2');
      },
    );

    test(
      'concurrent 401 responses share one rotating refresh request',
      () async {
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: 'old-access',
          refreshToken: 'refresh-1',
        );
        final refreshStarted = Completer<void>();
        final releaseRefresh = Completer<void>();
        CancelToken? refreshCancelToken;
        var refreshCalls = 0;
        var oldAccessAttempts = 0;
        var newAccessAttempts = 0;
        Future<String> sender(
          PreparedRuleRequest request,
          Map<String, dynamic> headers,
          CancelToken? cancelToken,
          RuleExecutionConfig config,
        ) async {
          if (request.url == 'https://example.org/auth/refresh') {
            refreshCalls++;
            expect(request.body, {'refresh_token': 'refresh-1'});
            if (!refreshStarted.isCompleted) refreshStarted.complete();
            refreshCancelToken = cancelToken;
            await releaseRefresh.future;
            return '{"access_token":"new-access","refresh_token":"refresh-2"}';
          }
          expect(request.url, 'https://example.org/api/search');
          if (headers['authorization'] == 'Bearer new-access') {
            newAccessAttempts++;
            return 'ok';
          }
          expect(headers['authorization'], 'Bearer old-access');
          oldAccessAttempts++;
          throw unauthorized;
        }

        final executor = DefaultRuleRequestExecutor(textSender: sender);
        final config = _config(auth: _refreshAuth());
        final first = executor.execute(
          _request('https://example.org/api/search'),
          config,
          cancelToken: CancelToken(),
        );
        await refreshStarted.future.timeout(const Duration(seconds: 2));
        final second = executor.execute(
          _request('https://example.org/api/search'),
          config,
          cancelToken: CancelToken(),
        );
        for (var i = 0; i < 100 && oldAccessAttempts < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(oldAccessAttempts, 2);
        expect(refreshCancelToken, isNotNull);
        expect(refreshCancelToken!.isCancelled, isFalse);
        releaseRefresh.complete();
        expect(await Future.wait([first, second]), ['ok', 'ok']);
        expect(refreshCalls, 1);
        expect(newAccessAttempts, 2);
        expect(store.tokenFor('test-rule'), 'new-access');
        expect(store.refreshTokenFor('test-rule'), 'refresh-2');
      },
    );

    test(
      'cancelling an in-flight refresh cancels the refresh request',
      () async {
        final now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
        await _saveCredentials();
        await PluginCredentialsStore.instance.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final refreshStarted = Completer<CancelToken?>();
        Future<String> sender(
          PreparedRuleRequest request,
          Map<String, dynamic> headers,
          CancelToken? cancelToken,
          RuleExecutionConfig config,
        ) async {
          if (request.url.endsWith('/auth/refresh')) {
            refreshStarted.complete(cancelToken);
            await cancelToken!.whenCancel;
            throw cancelToken.cancelError!;
          }
          throw StateError('unexpected request');
        }

        final executor = DefaultRuleRequestExecutor(
          textSender: sender,
          now: () => now,
        );
        final cancelToken = CancelToken();
        final operation = executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: _refreshAuth()),
          cancelToken: cancelToken,
        );
        final refreshCancelToken = await refreshStarted.future.timeout(
          const Duration(seconds: 2),
        );
        expect(refreshCancelToken, isNotNull);
        expect(refreshCancelToken!.isCancelled, isFalse);
        cancelToken.cancel('user cancelled');
        await expectLater(operation, throwsA(anything));
        expect(refreshCancelToken.isCancelled, isTrue);
        expect(
          PluginCredentialsStore.instance.tokenFor('test-rule'),
          oldAccess,
        );
      },
    );

    test(
      'persistent 429 cooldown stops refresh until Retry-After passes',
      () async {
        var now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
        final newAccess = _jwt(now.add(const Duration(hours: 1)));
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender([
          _rateLimited(retryAfter: '120'),
          '{"access_token":"$newAccess","refresh_token":"refresh-2"}',
          'ok',
        ]);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );
        final config = _config(auth: _refreshAuth());

        await expectLater(
          executor.execute(_request('https://example.org/api/search'), config),
          throwsA(
            isA<NetworkException>().having(
              (error) => error.statusCode,
              'status',
              429,
            ),
          ),
        );
        expect(sender.sent, hasLength(1));
        expect(store.tokenFor('test-rule'), oldAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-1');

        now = now.add(const Duration(seconds: 60));
        await expectLater(
          executor.execute(_request('https://example.org/api/search'), config),
          throwsA(isA<RuleAuthFailedException>()),
        );
        expect(sender.sent, hasLength(1));
        expect(_refreshCalls(sender), 1);

        now = now.add(const Duration(seconds: 61));
        expect(
          await executor.execute(
            _request('https://example.org/api/search'),
            config,
          ),
          'ok',
        );
        expect(sender.sent, hasLength(3));
        expect(_refreshCalls(sender), 2);
        expect(store.tokenFor('test-rule'), newAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-2');
      },
    );

    test('rejected refresh token falls back to one password login', () async {
      final now = DateTime.utc(2026, 12, 17, 12);
      final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
      final newAccess = _jwt(now.add(const Duration(hours: 1)));
      await _saveCredentials();
      final store = PluginCredentialsStore.instance;
      await store.saveTokens(
        'test-rule',
        token: oldAccess,
        refreshToken: 'expired-refresh',
      );
      final sender = _ScriptedSender([
        NetworkException(
          type: NetworkExceptionType.badResponse,
          message: 'invalid_grant',
          statusCode: 400,
        ),
        '{"access_token":"$newAccess","refresh_token":"refresh-3"}',
        'ok',
      ]);
      final executor = DefaultRuleRequestExecutor(
        textSender: sender.call,
        now: () => now,
      );

      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: _refreshAuth()),
        ),
        'ok',
      );
      expect(sender.sent.map((entry) => entry.request.url).toList(), [
        'https://example.org/auth/refresh',
        'https://example.org/api/auth/login',
        'https://example.org/api/search',
      ]);
      expect(sender.sent.first.request.body, {
        'refresh_token': 'expired-refresh',
      });
      expect(sender.sent[1].request.body, {
        'username': 'user',
        'password': 'pass',
      });
      expect(sender.sent.last.headers['authorization'], 'Bearer $newAccess');
      expect(sender.loginCalls, 1);
      expect(_refreshCalls(sender), 1);
      expect(store.tokenFor('test-rule'), newAccess);
      expect(store.refreshTokenFor('test-rule'), 'refresh-3');
    });

    test('fallback login also has a bounded replay', () async {
      final now = DateTime.utc(2026, 12, 17, 12);
      final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
      await _saveCredentials();
      final store = PluginCredentialsStore.instance;
      await store.saveTokens(
        'test-rule',
        token: oldAccess,
        refreshToken: 'expired-refresh',
      );
      final sender = _ScriptedSender([
        NetworkException(
          type: NetworkExceptionType.badResponse,
          message: 'invalid_grant',
          statusCode: 400,
        ),
        '{"access_token":"new-access","refresh_token":"refresh-3"}',
        unauthorized,
      ]);
      final executor = DefaultRuleRequestExecutor(
        textSender: sender.call,
        now: () => now,
      );
      await expectLater(
        executor.execute(
          _request('https://example.org/api/search'),
          _config(auth: _refreshAuth()),
        ),
        throwsA(isA<NetworkException>()),
      );
      expect(sender.sent, hasLength(3));
      expect(sender.loginCalls, 1);
      expect(_refreshCalls(sender), 1);
      expect(store.tokenFor('test-rule'), 'new-access');
      expect(store.refreshTokenFor('test-rule'), 'refresh-3');
    });

    test(
      'replacing a manual token discards the old paired refresh token',
      () async {
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: 'old-access',
          refreshToken: 'old-refresh',
        );
        await store.saveToken('test-rule', 'manual-access');
        expect(store.tokenFor('test-rule'), 'manual-access');
        expect(store.refreshTokenFor('test-rule'), isNull);

        await store.saveTokens(
          'test-rule',
          token: 'old-access',
          refreshToken: 'old-refresh',
        );
        await store.clearToken('test-rule');
        expect(store.tokenFor('test-rule'), isNull);
        expect(store.refreshTokenFor('test-rule'), isNull);
      },
    );

    test('rotates the stored refresh token for the next renewal', () async {
      var now = DateTime.utc(2026, 12, 17, 12);
      final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
      final secondAccess = _jwt(now.add(const Duration(hours: 1)));
      final thirdAccess = _jwt(
        now.add(const Duration(hours: 2)),
        marker: 'third',
      );
      await _saveCredentials();
      final store = PluginCredentialsStore.instance;
      await store.saveTokens(
        'test-rule',
        token: oldAccess,
        refreshToken: 'refresh-1',
      );
      final sender = _ScriptedSender([
        '{"access_token":"$secondAccess","refresh_token":"refresh-2"}',
        'ok',
        '{"access_token":"$thirdAccess","refresh_token":"refresh-3"}',
        'ok',
      ]);
      final executor = DefaultRuleRequestExecutor(
        textSender: sender.call,
        now: () => now,
      );
      final config = _config(auth: _refreshAuth());
      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          config,
        ),
        'ok',
      );
      expect(store.refreshTokenFor('test-rule'), 'refresh-2');
      now = now.add(const Duration(minutes: 59));
      expect(
        await executor.execute(
          _request('https://example.org/api/search'),
          config,
        ),
        'ok',
      );
      final refreshes = sender.sent
          .where((entry) => entry.request.url.endsWith('/auth/refresh'))
          .toList();
      expect(refreshes, hasLength(2));
      expect(refreshes[0].request.body, {'refresh_token': 'refresh-1'});
      expect(refreshes[1].request.body, {'refresh_token': 'refresh-2'});
      expect(store.tokenFor('test-rule'), thirdAccess);
      expect(store.refreshTokenFor('test-rule'), 'refresh-3');
    });

    test(
      'refresh keeps the prior token when response omits rotation',
      () async {
        var now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
        final newAccess = _jwt(now.add(const Duration(hours: 1)));
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender(['{"access_token":"$newAccess"}', 'ok']);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );
        final auth = ApiAuthConfig(
          login: _refreshAuth().login,
          refresh: _refreshAuth().refresh,
          tokenPath: r'$.access_token',
          refreshTokenPath: '',
        );
        expect(
          await executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: auth),
          ),
          'ok',
        );
        expect(store.tokenFor('test-rule'), newAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-1');
      },
    );

    test(
      'refresh keeps the prior token when response omits rotation',
      () async {
        final now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
        final newAccess = _jwt(now.add(const Duration(hours: 1)));
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender(['{"access_token":"$newAccess"}', 'ok']);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );
        final auth = ApiAuthConfig(
          login: _refreshAuth().login,
          refresh: _refreshAuth().refresh,
          tokenPath: r'$.access_token',
          refreshTokenPath: '',
        );
        expect(
          await executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: auth),
          ),
          'ok',
        );
        expect(store.tokenFor('test-rule'), newAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-1');
      },
    );

    test('refresh token survives a credentials store reload', () async {
      final store = PluginCredentialsStore.instance;
      await store.saveTokens(
        'test-rule',
        token: 'access-1',
        refreshToken: 'refresh-1',
      );
      final restored = PluginCredentialsStore.fresh();
      await restored.load();
      expect(restored.tokenFor('test-rule'), 'access-1');
      expect(restored.refreshTokenFor('test-rule'), 'refresh-1');
    });

    test(
      'unsafe refresh configuration fails before sending or clearing tokens',
      () async {
        final now = DateTime.utc(2026, 12, 17, 12);
        final oldAccess = _jwt(now.subtract(const Duration(minutes: 1)));
        await _saveCredentials();
        final store = PluginCredentialsStore.instance;
        await store.saveTokens(
          'test-rule',
          token: oldAccess,
          refreshToken: 'refresh-1',
        );
        final sender = _ScriptedSender([]);
        final executor = DefaultRuleRequestExecutor(
          textSender: sender.call,
          now: () => now,
        );
        final auth = ApiAuthConfig(
          login: _refreshAuth().login,
          refresh: ApiRequestConfig(
            method: 'POST',
            url: 'http://example.org/auth/refresh',
            bodyType: ApiBodyType.json,
            body: {'refresh_token': '@refreshToken'},
          ),
          refreshTokenPath: r'$.refresh_token',
        );
        await expectLater(
          executor.execute(
            _request('https://example.org/api/search'),
            _config(auth: auth),
          ),
          throwsA(isA<RuleAuthFailedException>()),
        );
        expect(sender.sent, isEmpty);
        expect(store.tokenFor('test-rule'), oldAccess);
        expect(store.refreshTokenFor('test-rule'), 'refresh-1');
      },
    );
  });
}
