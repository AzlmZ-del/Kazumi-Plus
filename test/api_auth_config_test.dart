import 'package:kazumi/plugins/api_auth_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ApiAuthConfig', () {
    test('parses a full login config', () {
      final config = ApiAuthConfig.fromJson(const {
        'login': {
          'method': 'POST',
          'url': 'https://example.com/api/auth/login',
          'bodyType': 'json',
          'body': {'username': '@username', 'password': '@password'},
          'headers': {'X-App-Name': 'demo'},
        },
        'tokenPath': r'$.data.token',
        'headerName': 'Authorization',
        'tokenPrefix': '',
      });

      expect(config.login.method, 'POST');
      expect(config.login.url, 'https://example.com/api/auth/login');
      expect(config.login.bodyType, ApiBodyType.json);
      expect(config.login.headers['X-App-Name'], 'demo');
      expect(config.tokenPath, r'$.data.token');
      expect(config.headerName, 'Authorization');
      expect(config.tokenPrefix, '');
    });

    test('falls back to defaults for missing fields', () {
      final config = ApiAuthConfig.fromJson(const {
        'login': {'url': 'https://example.com/login'},
      });

      expect(config.login.method, 'POST');
      expect(config.login.bodyType, ApiBodyType.json);
      // The login body template is the overwhelmingly common shape, and a
      // missing tokenPath would make the rule unrunnable anyway.
      expect(config.tokenPath, r'$.data.token');
      expect(config.headerName, 'Authorization');
      // Empty by default: several sites return tokens that already carry the
      // "Bearer " prefix, and blindly prepending one breaks them.
      expect(config.tokenPrefix, '');
      expect(config.toJson().containsKey('refreshOnStatus'), isFalse);
    });

    test('ignores legacy refreshOnStatus', () {
      final config = ApiAuthConfig.fromJson(const {
        'login': {'url': 'https://example.com/login'},
        'refreshOnStatus': [401, 403],
      });

      expect(config.toJson().containsKey('refreshOnStatus'), isFalse);
    });

    test('parses refresh request and rotated token path', () {
      final config = ApiAuthConfig.fromJson(const {
        'login': {
          'method': 'POST',
          'url': 'https://example.com/auth/token?grant_type=password',
          'headers': {'apikey': 'public-key'},
          'bodyType': 'json',
          'body': {'email': '@username', 'password': '@password'},
        },
        'refresh': {
          'method': 'POST',
          'url': 'https://example.com/auth/token?grant_type=refresh_token',
          'headers': {'apikey': 'public-key'},
          'bodyType': 'json',
          'body': {'refresh_token': '@refreshToken'},
        },
        'tokenPath': r'$.access_token',
        'refreshTokenPath': r'$.refresh_token',
        'headerName': 'Authorization',
        'tokenPrefix': 'Bearer ',
      });

      expect(config.canRefresh, isTrue);
      expect(config.refresh?.method, 'POST');
      expect(
        config.refresh?.url,
        'https://example.com/auth/token?grant_type=refresh_token',
      );
      expect(config.refresh?.headers['apikey'], 'public-key');
      expect(config.refresh?.bodyType, ApiBodyType.json);
      expect(config.refresh?.body, {'refresh_token': '@refreshToken'});
      expect(config.refreshTokenPath, r'$.refresh_token');

      final roundTrip = ApiAuthConfig.fromJson(config.toJson());
      expect(roundTrip.toJson(), config.toJson());
      expect(
        roundTrip.copyWith(enabled: false).toJson(),
        config.copyWith(enabled: false).toJson(),
      );
      expect(roundTrip.refresh?.body, {'refresh_token': '@refreshToken'});
    });

    test('supports a refresh-only config and refresh access token path', () {
      final config = ApiAuthConfig.fromJson(const {
        'login': {'url': ''},
        'refresh': {'url': 'https://example.com/refresh'},
        'refreshAccessTokenPath': r'$.data.token',
      });

      expect(config.usesSavedToken, isTrue);
      expect(config.canRefresh, isTrue);
      expect(config.refreshAccessTokenPath, r'$.data.token');
      expect(
        ApiAuthConfig.fromJson(config.toJson()).refreshAccessTokenPath,
        r'$.data.token',
      );
    });

    test(
      'refresh-only defaults normalize POST JSON without changing legacy output',
      () {
        final legacy = ApiAuthConfig.fromJson(const {
          'login': {'url': 'https://example.com/login'},
        });
        expect(legacy.canRefresh, isFalse);
        expect(legacy.toJson().containsKey('refresh'), isFalse);
        expect(legacy.toJson().containsKey('refreshTokenPath'), isFalse);

        final config = ApiAuthConfig.fromJson(const {
          'login': {'url': 'https://example.com/login'},
          'refresh': {
            'url': 'https://example.com/token?grant_type=refresh_token',
          },
          'refreshTokenPath': '',
        });
        expect(config.canRefresh, isTrue);
        expect(config.refresh?.method, 'POST');
        expect(config.refresh?.bodyType, ApiBodyType.json);
        expect(config.refreshTokenPath, '');
      },
    );
  });
}
