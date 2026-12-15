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
    final output =
        await executor.execute(_request('https://example.org/api/x'), _config());
    expect(output, '{"ok":true}');
    expect(sender.sent.single.request.url, 'https://example.org/api/x');
    expect(sender.sent.single.headers.containsKey('authorization'), isFalse);
  });

  test('missing credentials fail before any request is sent', () async {
    final sender = _ScriptedSender(['{}']);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await expectLater(
      executor.execute(
          _request('https://example.org/api/x'), _config(auth: login)),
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
        _request('https://example.org/api/search'), _config(auth: login));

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
          _request('https://example.org/api/search'), _config(auth: login)),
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

    test('refreshes once and replays the exact request with the new token', () async {
      await _saveCredentials();
      await PluginCredentialsStore.instance.saveToken('test-rule', 'old');
      final sender = _ScriptedSender([
        unauthorized, '{"data":{"token":"new"}}', success,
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
    });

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
          '500' => NetworkException(type: NetworkExceptionType.badResponse, message: 'server', statusCode: 500),
          'timeout' => NetworkException(type: NetworkExceptionType.receiveTimeout, message: 'timeout'),
          'invalid response' => '{"data":{}}',
          _ => unauthorized,
        };
        final responses = switch (scenario) {
          'retry 401' => <Object>[unauthorized, '{"data":{"token":"new"}}', unauthorized],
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
          engine.resolvePlayUrl(_config(auth: scenario == 'no auth' ? null : login, play: ApiPlayConfig()), endpoint),
          throwsA(isA<ChapterErrorException>()),
        );
        expect(sender.sent, hasLength(expectedRequests));
        expect(sender.loginCalls, ['retry 401', 'login failed', 'fresh token'].contains(scenario) ? 1 : 0);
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
          _request('https://example.org/api/search'), _config(auth: login)),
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
          _request('https://example.org/api/search'), _config(auth: login)),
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
    final sender = _ScriptedSender([
      '{"data":{"token":"abc"}}',
      '{}',
    ]);
    final executor = DefaultRuleRequestExecutor(textSender: sender.call);
    await executor.execute(
        _request('https://example.org/api/search'), _config(auth: prefixed));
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
      final auth = ApiAuthConfig(login: ApiRequestConfig(
        method: 'POST', url: url,
        bodyType: ApiBodyType.json, body: {'password': '@password'},
      ));
      await expectLater(executor.login(_config(auth: auth)),
          throwsA(isA<RuleAuthFailedException>()));
      expect(sender.sent, isEmpty);
    });
  }

  for (final query in <Map<String, dynamic>>[
    {'@username': 'value'},
    {'query': {'nested': ['prefix @password']}},
  ]) {
    test('query credentials rejected recursively: $query', () async {
      await _saveCredentials();
      final sender = _ScriptedSender([]);
      final auth = ApiAuthConfig(login: ApiRequestConfig(
        method: 'POST', url: 'https://example.org/login', query: query,
      ));
      await expectLater(DefaultRuleRequestExecutor(textSender: sender.call)
          .login(_config(auth: auth)), throwsA(isA<RuleAuthFailedException>()));
      expect(sender.sent, isEmpty);
    });
  }

  for (final cached in [false, true]) {
    test('HTTP token target rejected before login (cached=$cached)', () async {
      await _saveCredentials();
      if (cached) await PluginCredentialsStore.instance.saveToken('test-rule', 'cached');
      final sender = _ScriptedSender([]);
      await expectLater(DefaultRuleRequestExecutor(textSender: sender.call).execute(
        _request('http://example.org/search'), _config(auth: login)),
        throwsA(isA<ApiRuleFormatException>()));
      expect(sender.sent, isEmpty);
    });
  }

  test('same path with different query still receives token', () async {
    await _saveCredentials();
    final auth = ApiAuthConfig(login: ApiRequestConfig(
      url: 'https://example.org/api?method=login',
    ));
    final sender = _ScriptedSender(['{"data":{"token":"valid"}}', 'ok']);
    await DefaultRuleRequestExecutor(textSender: sender.call).execute(
      _request('https://example.org/api?method=search'), _config(auth: auth));
    expect(sender.sent.last.headers['authorization'], 'valid');
    expect(sender.sent.last.request.followRedirects, isFalse);
  });

  test('anonymous HTTP still follows redirects', () async {
    final sender = _ScriptedSender(['ok']);
    await DefaultRuleRequestExecutor(textSender: sender.call).execute(
      _request('http://example.org/search'), _config());
    expect(sender.sent.single.request.followRedirects, isTrue);
  });

  test('login and cached-token requests disable redirects', () async {
    await _saveCredentials();
    final sender = _ScriptedSender([
      '{"data":{"token":"first"}}', 'ok', 'ok',
    ]);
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
    final auth = ApiAuthConfig(login: ApiRequestConfig(
      method: 'POST', url: 'https://example.org/login',
      headers: {'X-User': '@username'}, bodyType: ApiBodyType.form,
      body: {'password': '@password'},
    ));
    await DefaultRuleRequestExecutor(textSender: sender.call).login(_config(auth: auth));
    expect(sender.sent.single.headers['x-user'], 'user');
    expect(sender.sent.single.request.body, {'password': 'pass'});
    expect(sender.sent.single.request.followRedirects, isFalse);
  });

  test('direct login request execution cannot bypass transport checks', () async {
    final sender = _ScriptedSender([]);
    final auth = ApiAuthConfig(login: ApiRequestConfig(url: 'http://example.org/login'));
    await expectLater(DefaultRuleRequestExecutor(textSender: sender.call).execute(
      _request('http://example.org/login'), _config(auth: auth)),
      throwsA(isA<ApiRuleFormatException>()));
    expect(sender.sent, isEmpty);
  });
}
