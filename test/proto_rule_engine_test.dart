import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/plugin/api_rule_engine.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';
import 'package:kazumi/services/plugin/proto/proto_schema.dart';
import 'package:kazumi/services/plugin/proto/descriptor.pb.dart' as descriptor;
import 'package:kazumi/services/plugin/rule_engine.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:kazumi/services/plugin/rule_grpc.dart';

/// An independent standard schema for these tests, bundled like any rule schema.
///
/// syntax = "proto3";
/// package fixture.v1;
/// enum Choice { ZERO = 0; ONE = 1; }
/// message Type { int32 value = 1; string label = 2; }
/// message Outer { Type reply = 1; }
/// message Payload {
///   string text = 1; int32 n = 2; int64 big = 3; repeated string items = 4;
///   Type child = 5; bool flag = 6; bytes data = 7; Choice choice = 8;
///   uint32 u32 = 9; sint32 s32 = 10; sint64 s64 = 11; fixed32 f32 = 12;
///   sfixed32 sf32 = 13; fixed64 f64 = 14; sfixed64 sf64 = 15; float flt = 16;
///   double dbl = 17; repeated int32 nums = 18; repeated double doubles = 19;
/// }
/// service Echo { rpc Call(Payload) returns (Outer); }
Map<String, dynamic> _fixture() {
  final descriptor = File(
    'test/fixtures/protos/omofun-app.pb',
  ).readAsBytesSync();
  ApiRequestConfig request(String rpc) => ApiRequestConfig(
    method: 'POST',
    url: 'https://example.org/content.v1.ContentService/$rpc',
    bodyType: ApiBodyType.protobuf,
  );
  final plugin = Plugin.fromJson({
    'api': '${ApiEndpoints.apiLevel}',
    'type': 'anime',
    'name': 'protobuf-test',
    'version': '0.5',
    'baseURL': 'https://example.org',
    'grpc': {
      'descriptor': base64Encode(descriptor),
      'certificateSha256': 'a' * 64,
      'tlsServerName': 'example',
    },
    'searchMode': 'api',
    'chapterMode': 'api',
    'searchApiConfig': {
      'request': {
        ...request('SearchVods').toJson(),
        'body': {'keyword': '@keyword', 'page_size': 20},
      },
      'listPath': r'$.vods[*]',
      'namePath': r'$.title',
      'sourcePath': r'$.vod_id',
    },
    'chapterApiConfig': {
      'request': {
        ...request('GetVodDetail').toJson(),
        'body': {'vod_id': '@source'},
      },
      'roadsPath': r'$.vod.routes[*]',
      'roadNamePath': r'$.name',
      'episodesPath': r'$.group.episodes[*]',
      'episodeNamePath': r'$.name',
      'episodeUrlPath': r'$.resource',
      'episodePage': {'url': '@episodeUrl', 'query': <String, dynamic>{}},
      'play': {
        'request': {
          ...request('ParseResourceV2').toJson(),
          'headers': {'Authorization': '@token'},
          'body': {'resource': '@episodeUrl'},
        },
        'urlPath': r'$.play.url',
      },
    },
    'auth': {
      'enabled': true,
      'login': {
        'method': 'POST',
        'url': 'https://example.org/user.v1.UserService/Login',
        'bodyType': 'protobuf',
        'body': {'identifier': '@username', 'password': '@password'},
      },
      'headerName': 'Authorization',
      'tokenPrefix': 'Bearer ',
      'tokenPath': r'$.tokens.access_token',
    },
  });
  return plugin.toJson();
}

List<int> _testVarint(int value) {
  final out = <int>[];
  while (value >= 0x80) {
    out.add((value & 0x7f) | 0x80);
    value >>= 7;
  }
  out.add(value);
  return out;
}

List<int> _testLengthField(int number, List<int> payload) => [
  ..._testVarint((number << 3) | 2),
  ..._testVarint(payload.length),
  ...payload,
];

List<int> _testIntField(int number, int value) => [
  ..._testVarint(number << 3),
  ..._testVarint(value),
];

List<int> _testLoginWire({required String access, required String refresh}) =>
    _testLengthField(2, [
      ..._testLengthField(1, utf8.encode(access)),
      ..._testLengthField(2, utf8.encode(refresh)),
      ..._testIntField(3, 3600),
      ..._testIntField(4, 7200),
      ..._testLengthField(5, utf8.encode('Bearer')),
    ]);

List<int> _testPlayWire(String url) => [
  ..._testIntField(1, 200),
  ..._testLengthField(5, _testLengthField(1, utf8.encode(url))),
];

List<int> _descriptorWithRefresh() {
  final set = descriptor.FileDescriptorSet.fromBuffer(
    File('test/fixtures/protos/omofun-app.pb').readAsBytesSync(),
  );
  final userFile = set.file.firstWhere((file) => file.package == 'user.v1');
  descriptor.FieldDescriptorProto field(
    String name,
    int number,
    descriptor.FieldDescriptorProto_Type type, {
    String typeName = '',
  }) => descriptor.FieldDescriptorProto()
    ..name = name
    ..number = number
    ..label = descriptor.FieldDescriptorProto_Label.LABEL_OPTIONAL
    ..type = type
    ..typeName = typeName;
  userFile.messageType.addAll([
    descriptor.DescriptorProto()
      ..name = 'RefreshTokenRequest'
      ..field.add(
        field(
          'refresh_token',
          1,
          descriptor.FieldDescriptorProto_Type.TYPE_STRING,
        ),
      ),
    descriptor.DescriptorProto()
      ..name = 'RefreshTokenResponse'
      ..field.add(
        field(
          'tokens',
          1,
          descriptor.FieldDescriptorProto_Type.TYPE_MESSAGE,
          typeName: '.user.v1.AuthTokens',
        ),
      ),
  ]);
  userFile.service
      .firstWhere((service) => service.name == 'UserService')
      .method
      .add(
        descriptor.MethodDescriptorProto()
          ..name = 'RefreshToken'
          ..inputType = '.user.v1.RefreshTokenRequest'
          ..outputType = '.user.v1.RefreshTokenResponse',
      );
  return set.writeToBuffer();
}

List<int> _testRefreshWire({required String access, required String refresh}) =>
    _testLengthField(1, [
      ..._testLengthField(1, utf8.encode(access)),
      ..._testLengthField(2, utf8.encode(refresh)),
      ..._testIntField(3, 3600),
      ..._testIntField(4, 7200),
      ..._testLengthField(5, utf8.encode('Bearer')),
    ]);

String _testExpiredJwt() {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'exp': 1})))
      .replaceAll('=', '');
  return 'eyJhbGciOiJub25lIn0.$payload.signature';
}

RuleExecutionConfig _testConfig(Plugin plugin) => RuleExecutionConfig(
  pluginName: plugin.name,
  baseUrl: plugin.baseUrl,
  usePost: false,
  searchMode: RuleMode.api,
  chapterMode: RuleMode.api,
  searchUrl: '',
  searchList: '',
  searchName: '',
  searchResult: '',
  chapterRoads: '',
  chapterResult: '',
  searchApiConfig: plugin.searchApiConfig,
  chapterApiConfig: plugin.chapterApiConfig,
  antiCrawlerConfig: AntiCrawlerConfig.empty(),
  grpc: plugin.grpc,
  auth: plugin.auth,
  play: plugin.chapterApiConfig.play,
);

void main() {
  final ruleJson = _fixture();
  final schema = ProtoSchema.fromDescriptorSet(
    base64Decode(ruleJson['grpc']['descriptor'] as String),
  );
  final plugin = Plugin.fromJson(ruleJson);
  test(
    'uint64 accepts its full unsigned range without native int overflow',
    () {
      final message = descriptor.DescriptorProto()
        ..name = 'Unsigned'
        ..field.add(
          descriptor.FieldDescriptorProto()
            ..name = 'value'
            ..number = 1
            ..label = descriptor.FieldDescriptorProto_Label.LABEL_OPTIONAL
            ..type = descriptor.FieldDescriptorProto_Type.TYPE_UINT64,
        );
      final file = descriptor.FileDescriptorProto()
        ..name = 'unsigned.proto'
        ..package = 'range'
        ..syntax = 'proto3'
        ..messageType.add(message)
        ..service.add(
          descriptor.ServiceDescriptorProto()
            ..name = 'Echo'
            ..method.add(
              descriptor.MethodDescriptorProto()
                ..name = 'Call'
                ..inputType = '.range.Unsigned'
                ..outputType = '.range.Unsigned',
            ),
        );
      final set = descriptor.FileDescriptorSet()..file.add(file);
      final codec = ProtoSchema.fromDescriptorSet(set.writeToBuffer());
      const method = '/range.Echo/Call';
      expect(codec.encodeRequest(method, {'value': 1}), [8, 1]);
      final maxWire = [8, ...List.filled(9, 255), 1];
      expect(
        codec.encodeRequest(method, {'value': '18446744073709551615'}),
        maxWire,
      );
      expect(
        codec.decodeResponse(method, maxWire)['value'],
        '18446744073709551615',
      );
      for (final invalid in ['-1', '18446744073709551616']) {
        expect(
          () => codec.encodeRequest(method, {'value': invalid}),
          throwsFormatException,
        );
      }
    },
  );

  test('standard protobuf schema drives named request and response codecs', () {
    final search = schema.encodeRequest(
      '/content.v1.ContentService/SearchVods',
      {'keyword': '火影 & 海贼', 'page_size': 20},
    );
    expect(search, [10, 15, ...utf8.encode('火影 & 海贼'), 24, 20]);
    expect(
      schema.encodeRequest('/content.v1.ContentService/GetVodDetail', {
        'vod_id': '4705',
      }),
      [8, 225, 36],
    );
    expect(
      schema.encodeRequest('/content.v1.ContentService/GetVodDetail', {
        'vod_id': 4705,
      }),
      [8, 225, 36],
    );
    expect(
      schema.encodeRequest('/content.v1.ContentService/GetVodDetail', {
        'vod_id': '-1',
      }),
      [8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 1],
    );
    expect(
      () => schema.encodeRequest('/content.v1.ContentService/GetVodDetail', {
        'vod_id': '9223372036854775808',
      }),
      throwsFormatException,
    );
    expect(
      schema
          .encodeRequest('/content.v1.ContentService/ParseResourceV2', {
            'resource': 'abc_2',
          })
          .sublist(0, 6),
      [10, 5, 97, 98, 99, 95],
    );
    for (final bad in [1, true, 1.2, {}, []]) {
      expect(
        () => schema.encodeRequest('/content.v1.ContentService/SearchVods', {
          'keyword': bad,
        }),
        throwsFormatException,
        reason: '$bad',
      );
    }
    expect(
      () => schema.encodeRequest('/content.v1.ContentService/GetVodDetail', {
        'vod_id': 'bad',
      }),
      throwsFormatException,
    );
    expect(
      () => schema.encodeRequest('/content.v1.ContentService/SearchVods', {
        'exists': 1,
      }),
      throwsFormatException,
    );
    expect(
      () => schema.encodeRequest('/unknown.Service/Method', {}),
      throwsFormatException,
    );
    expect(
      () => schema.decodeResponse(
        '/content.v1.ContentService/GetVodDetail',
        const [8],
      ),
      throwsFormatException,
    );
    expect(ApiEndpoints.apiLevel, 10);
    expect(ruleJson['api'], '10');
    expect(plugin.requiresNewerClient, isFalse);
    expect(
      plugin.grpc!.descriptor,
      base64Encode(
        File('test/fixtures/protos/omofun-app.pb').readAsBytesSync(),
      ),
    );
    expect(ruleJson.toString().contains('responseWire'), isFalse);
    expect(ruleJson.toString().contains('passthroughSchemes'), isFalse);
    expect(ruleJson['auth'].toString().contains('directToken'), isFalse);
  });

  test(
    'unknown length-delimited fields are skipped by their actual length without shifting following fields',
    () {
      List<int> varint(int value) {
        final out = <int>[];
        while (value >= 0x80) {
          out.add((value & 0x7f) | 0x80);
          value >>= 7;
        }
        out.add(value);
        return out;
      }

      List<int> delimited(int number, List<int> payload) => [
        ...varint((number << 3) | 2),
        ...varint(payload.length),
        ...payload,
      ];
      final details = <int>[
        ...delimited(1, [8, 0xa5, 0x90, 0x01]),
        ...delimited(2, utf8.encode('FX战士久留美')),
        // Fields 19 and 23 are unknown to the fixture schema, and both use
        // multi-byte length prefixes. Field 17 is a declared int32 varint.
        ...delimited(19, List.filled(161, 0xaa)),
        ...varint(17 << 3), ...varint(9),
        ...delimited(23, List.filled(300, 0xbb)),
        ...delimited(18, utf8.encode('ok')),
      ];
      final decoded = schema.decodeResponse(
        '/content.v1.ContentService/GetVodDetail',
        delimited(1, details),
      );
      final vod = decoded['vod'] as Map<String, Object?>;
      expect(vod['title'], 'FX战士久留美');
      expect(
        vod['comment_count'],
        9,
        reason: 'a known field after the skipped field must remain aligned',
      );
      expect(vod['status'], 'ok');
      expect(vod['routes'], isEmpty);
      expect(
        () => schema.decodeResponse(
          '/content.v1.ContentService/GetVodDetail',
          delimited(1, [8, 1, 18, 0xa1, 0x01]),
        ),
        throwsFormatException,
        reason: 'unknown length must include its payload',
      );
    },
  );

  test(
    'named protobuf inputs and @token header are generic and round trip through rules',
    () {
      final strategy = const ApiRuleStrategy();
      final search = strategy.prepareRequest(
        plugin.searchApiConfig.request,
        const {'keyword': '火影 & 海贼'},
      );
      expect(search.isGrpc, isTrue);
      expect(search.headers, isEmpty);
      expect(search.body, {'keyword': '火影 & 海贼', 'page_size': 20});
      final detail = strategy.prepareRequest(
        plugin.chapterApiConfig.request,
        const {'source': '4705'},
      );
      expect(detail.body, {'vod_id': '4705'});
      expect(detail.headers, isEmpty);
      final play = strategy.preparePlayRequest(
        plugin.chapterApiConfig.play!,
        'opaque_id_2',
      );
      expect(play.isGrpc, isTrue);
      expect(play.body, {'resource': 'opaque_id_2'});
      expect(
        play.headers['authorization'],
        ApiRuleStrategy.grpcTokenPlaceholder,
      );
      final roundTrip = Plugin.fromJson(plugin.toJson());
      expect(roundTrip.grpc!.toJson(), plugin.grpc!.toJson());
      for (final bad in [
        ApiRequestConfig(
          method: 'GET',
          url: 'https://example.org/pkg.Service/Run',
          bodyType: ApiBodyType.protobuf,
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'http://example.org/pkg.Service/Run',
          bodyType: ApiBodyType.protobuf,
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/pkg.Service/Run?x=1',
          bodyType: ApiBodyType.protobuf,
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'https://user:pw@example.org/pkg.Service/Run',
          bodyType: ApiBodyType.protobuf,
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/not-rpc',
          bodyType: ApiBodyType.protobuf,
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/pkg.Service/Run',
          bodyType: ApiBodyType.protobuf,
          body: 'text',
        ),
        ApiRequestConfig(
          method: 'POST',
          url: 'https://example.org/pkg.Service/Run',
          bodyType: ApiBodyType.protobuf,
          headers: {'content-type': 'text/plain'},
        ),
      ]) {
        expect(
          () => strategy.prepareRequest(bad, const {}),
          throwsA(isA<ApiRuleFormatException>()),
          reason: bad.url,
        );
      }
    },
  );

  test(
    'native gRPC decodes server wire responses then applies ordinary field paths and scoped authorization',
    () async {
      final freshStore = PluginCredentialsStore.instance;
      final calls = <String, List<int>>{};
      final capturedHeaders = <Map<String, String>>[];
      // Independent protobuf wire fixtures recorded as numeric bytes, not computed by the runtime under test.
      // SearchVodsResponse: total=1, vods=[{vod_id=4705,title=火影}], next_cursor=next, has_more=true.
      const searchWire = [
        8,
        1,
        18,
        11,
        8,
        225,
        36,
        18,
        6,
        231,
        129,
        171,
        229,
        189,
        177,
        26,
        4,
        110,
        101,
        120,
        116,
        32,
        1,
      ];
      // ParseResourceV2Response: code=200, message=解析成功, play={url=https://cdn.example/stream.mp4?sig=demo,headers=[Referer,https://example.org/]}.
      const parseWire = [
        8,
        200,
        1,
        18,
        12,
        232,
        167,
        163,
        230,
        158,
        144,
        230,
        136,
        144,
        229,
        138,
        159,
        42,
        76,
        10,
        39,
        104,
        116,
        116,
        112,
        115,
        58,
        47,
        47,
        99,
        100,
        110,
        46,
        101,
        120,
        97,
        109,
        112,
        108,
        101,
        47,
        115,
        116,
        114,
        101,
        97,
        109,
        46,
        109,
        112,
        52,
        63,
        115,
        105,
        103,
        61,
        100,
        101,
        109,
        111,
        18,
        31,
        10,
        7,
        82,
        101,
        102,
        101,
        114,
        101,
        114,
        18,
        20,
        104,
        116,
        116,
        112,
        115,
        58,
        47,
        47,
        101,
        120,
        97,
        109,
        112,
        108,
        101,
        46,
        111,
        114,
        103,
        47,
        24,
        0,
      ];
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: DefaultRuleRequestExecutor(
          textSender: (request, headers, token, config) async =>
              throw StateError('HTTP sender used for gRPC'),
        ),
        grpcCaller:
            ({
              required Uri endpoint,
              required String method,
              required List<int> body,
              required Map<String, String> metadata,
              required String certificateSha256,
              required String tlsServerName,
              required Duration timeout,
              Future<void>? cancelSignal,
            }) async {
              calls[method] = body;
              capturedHeaders.add(metadata);
              return RuleGrpcResult(
                status: 0,
                message: '',
                body: method.endsWith('/SearchVods') ? searchWire : parseWire,
              );
            },
      );
      final config = RuleExecutionConfig(
        pluginName: plugin.name,
        baseUrl: plugin.baseUrl,
        usePost: false,
        searchMode: RuleMode.api,
        chapterMode: RuleMode.api,
        searchUrl: '',
        searchList: '',
        searchName: '',
        searchResult: '',
        chapterRoads: '',
        chapterResult: '',
        searchApiConfig: plugin.searchApiConfig,
        chapterApiConfig: plugin.chapterApiConfig,
        antiCrawlerConfig: AntiCrawlerConfig.empty(),
        grpc: plugin.grpc,
        auth: plugin.auth,
        play: plugin.chapterApiConfig.play,
      );
      final found = await engine.search(config, '火影');
      expect(found.response.data.single.name, '火影');
      expect(found.response.data.single.src, '4705');
      expect(capturedHeaders.single.keys, isNot(contains('authorization')));
      expect(calls.keys.single, '/content.v1.ContentService/SearchVods');
      final direct =
          'https://cdn.example/path/episode-01.m3u8?sig=abc&token=stay';
      const opaqueResource = '0123456789abcdef0123456789abcde_2';
      // The player and download controllers must pass this unchanged. Joining
      // it to the API base would produce example.org/<resource> instead.
      expect(plugin.buildPlayResourceUrl(opaqueResource), opaqueResource);
      expect(
        plugin.buildFullUrl(opaqueResource),
        'https://example.org/$opaqueResource',
      );
      expect(plugin.buildPlayResourceUrl(direct), direct);
      final normalHttp = Plugin.fromJson({
        ...ruleJson,
        'grpc': null,
        'baseURL': 'https://pages.example/',
        'chapterApiConfig': {
          ...(ruleJson['chapterApiConfig'] as Map<String, dynamic>),
          'play': {
            'request': {
              'method': 'POST',
              'url': 'https://api.example/play',
              'bodyType': 'json',
            },
            'urlPath': r'$.url',
          },
        },
      });
      expect(
        normalHttp.buildPlayResourceUrl('video/1'),
        'https://pages.example/video/1',
      );
      expect(
        normalHttp.buildPlayResourceUrl('https://cdn.example/already-full'),
        'https://cdn.example/already-full',
      );
      expect(await engine.resolvePlayUrl(config, direct), direct);
      expect(calls.length, 1, reason: 'HTTPS media stays untouched; no RPC');
      await expectLater(
        engine.resolvePlayUrl(config, '0123456789abcdef0123456789abcde_2'),
        throwsA(isA<RuleAuthRequiredException>()),
      );
      expect(calls.length, 1, reason: 'no anonymous parse transmitted');
      await freshStore.saveToken(plugin.name, 'Bearer test-value');
      expect(
        await engine.resolvePlayUrl(
          config,
          '0123456789abcdef0123456789abcde_2',
        ),
        'https://cdn.example/stream.mp4?sig=demo',
      );
      expect(capturedHeaders.last['authorization'], 'Bearer test-value');
      expect(calls.keys.last, '/content.v1.ContentService/ParseResourceV2');
      expect(calls[calls.keys.last], [
        10,
        33,
        ...utf8.encode('0123456789abcdef0123456789abcde_2'),
      ]);
      expect(await engine.resolvePlayUrl(config, direct), direct);
      expect(
        calls.length,
        2,
        reason:
            'a saved token does not make HTTPS resources invoke the parse API',
      );
    },
  );

  test(
    'native protobuf account login uses named fields, stores issued tokens and fails safely',
    () async {
      final syntheticUser = 'alice@example.test';
      final syntheticPassword = 'example-password-!';
      final originalStore = PluginCredentialsStore.instance;
      final store = PluginCredentialsStore.fresh();
      PluginCredentialsStore.instance = store;
      addTearDown(() => PluginCredentialsStore.instance = originalStore);
      final config = _testConfig(plugin);
      expect(config.auth!.login.bodyType, ApiBodyType.protobuf);
      expect(config.auth!.usesSavedToken, isFalse);

      // Define the two expected LoginRequest wire strings independently.
      final credentialWire = <int>[
        ..._testLengthField(1, utf8.encode(syntheticUser)),
        ..._testLengthField(2, utf8.encode(syntheticPassword)),
      ];
      final loginResponse = schema.decodeResponse(
        '/user.v1.UserService/Login',
        _testLoginWire(access: 'issued-access-1', refresh: 'issued-refresh-1'),
      );
      expect(
        (loginResponse['tokens'] as Map)['access_token'],
        'issued-access-1',
      );
      expect((loginResponse['tokens'] as Map)['token_type'], 'Bearer');
      expect((loginResponse['tokens'] as Map)['expires_in'], 3600);
      expect((loginResponse['tokens'] as Map)['refresh_expires_in'], 7200);
      expect(
        schema.encodeRequest('/user.v1.UserService/Login', {
          'identifier': syntheticUser,
          'password': syntheticPassword,
        }),
        credentialWire,
      );

      var loginCalls = 0;
      var parseCalls = 0;
      var rejectLogin = false;
      var failLoginUnavailable = false;
      var acceptButNoTokens = false;
      var parseUnauthorizedUntil = 0;
      final loginBodies = <List<int>>[];
      final loginHeaders = <Map<String, String>>[];
      final parseHeaders = <Map<String, String>>[];
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: DefaultRuleRequestExecutor(
          textSender: (request, headers, token, cfg) async =>
              throw StateError('HTTP sender used for native login test'),
        ),
        grpcCaller:
            ({
              required Uri endpoint,
              required String method,
              required List<int> body,
              required Map<String, String> metadata,
              required String certificateSha256,
              required String tlsServerName,
              required Duration timeout,
              Future<void>? cancelSignal,
            }) async {
              if (method == '/user.v1.UserService/Login') {
                loginCalls++;
                if (failLoginUnavailable) {
                  return RuleGrpcResult(
                    status: 14,
                    message: 'upstream temporarily unavailable',
                    body: const [],
                  );
                }
                loginBodies.add(body);
                loginHeaders.add(metadata);
                if (rejectLogin) {
                  return RuleGrpcResult(
                    status: 5,
                    message: '账号或密码错误',
                    body: const [],
                  );
                }
                if (acceptButNoTokens) {
                  return RuleGrpcResult(status: 0, message: '', body: const []);
                }
                return RuleGrpcResult(
                  status: 0,
                  message: '',
                  body: _testLoginWire(
                    access: 'issued-access-$loginCalls',
                    refresh: 'issued-refresh-$loginCalls',
                  ),
                );
              }
              if (method == '/content.v1.ContentService/ParseResourceV2') {
                parseCalls++;
                parseHeaders.add(metadata);
                if (parseCalls <= parseUnauthorizedUntil) {
                  return RuleGrpcResult(
                    status: 16,
                    message: '请重新登录',
                    body: const [],
                  );
                }
                return RuleGrpcResult(
                  status: 0,
                  message: '',
                  body: _testPlayWire(
                    'https://cdn.example/fresh-$parseCalls.mp4',
                  ),
                );
              }
              throw StateError('Unexpected RPC $method');
            },
      );

      // Missing local account fails before authentication RPC is sent.
      await expectLater(
        engine.login(config),
        throwsA(isA<RuleAuthRequiredException>()),
      );
      expect(loginCalls, 0);
      expect(store.usernameFor(plugin.name), isNull);
      await expectLater(
        engine.resolvePlayUrl(config, 'opaque-resource-1'),
        throwsA(isA<RuleAuthRequiredException>()),
      );
      expect(loginCalls, 0);
      expect(parseCalls, 0);

      // The account exists only locally. Its plaintext password goes only in
      // the protobuf LoginRequest body, never in metadata or the rule file.
      await store.saveCredentials(
        plugin.name,
        username: syntheticUser,
        password: syntheticPassword,
      );
      expect(await engine.login(config), 'issued-access-1');
      expect(loginBodies.single, credentialWire);
      expect(loginHeaders.single.keys, isNot(contains('authorization')));
      expect(store.tokenFor(plugin.name), 'issued-access-1');
      expect(store.usernameFor(plugin.name), syntheticUser);
      expect(ruleJson.toString(), isNot(contains(syntheticPassword)));
      expect(ruleJson.toString(), isNot(contains('issued-access-1')));

      // Freshly obtained token is sent with the configured prefix once.
      expect(
        await engine.resolvePlayUrl(config, 'opaque-resource-1'),
        'https://cdn.example/fresh-1.mp4',
      );
      expect(parseHeaders.single['authorization'], 'Bearer issued-access-1');
      expect(loginCalls, 1);
      expect(parseCalls, 1);

      // Expired cached access token triggers exactly one re-login and replay.
      parseUnauthorizedUntil = 2;
      expect(
        await engine.resolvePlayUrl(config, 'opaque-resource-2'),
        'https://cdn.example/fresh-3.mp4',
      );
      expect(loginCalls, 2);
      expect(parseCalls, 3);
      expect(store.tokenFor(plugin.name), 'issued-access-2');
      expect(parseHeaders[1]['authorization'], 'Bearer issued-access-1');
      expect(parseHeaders[2]['authorization'], 'Bearer issued-access-2');
      expect(loginHeaders.last.keys, isNot(contains('authorization')));

      // A failed replay does not start a login loop.
      parseUnauthorizedUntil = 5;
      await expectLater(
        engine.resolvePlayUrl(config, 'opaque-resource-3'),
        throwsA(isA<ChapterErrorException>()),
      );
      expect(loginCalls, 3);
      expect(parseCalls, 5);
      expect(parseHeaders[4]['authorization'], 'Bearer issued-access-3');
      parseUnauthorizedUntil = 0;

      // A rejected explicit login clears the old access token and reports
      // invalid credentials; the locally entered account stays available.
      rejectLogin = true;
      await expectLater(
        engine.login(config),
        throwsA(
          isA<RuleAuthFailedException>().having(
            (failure) => failure.badCredentials,
            'badCredentials',
            isTrue,
          ),
        ),
      );
      expect(loginCalls, 4);
      expect(loginBodies.last, credentialWire);
      expect(loginHeaders.last.keys, isNot(contains('authorization')));
      expect(store.tokenFor(plugin.name), isNull);
      expect(store.hasCredentials(plugin.name), isTrue);

      // Transport/configuration errors are not mislabeled as wrong passwords.
      rejectLogin = false;
      acceptButNoTokens = true;
      // Missing payload is specifically an incomplete success reply, below.

      // A malformed/incomplete success envelope is never mistaken for a token.
      acceptButNoTokens = true;
      await expectLater(
        engine.login(config),
        throwsA(isA<RuleAuthFailedException>()),
      );
      expect(loginCalls, 5);
      expect(store.tokenFor(plugin.name), isNull);

      // Non-auth transport failures retain their distinct cause instead of
      // telling the user their password is wrong.
      acceptButNoTokens = false;
      failLoginUnavailable = true;
      await expectLater(
        engine.login(config),
        throwsA(
          isA<RuleAuthFailedException>()
              .having(
                (failure) => failure.badCredentials,
                'badCredentials',
                isFalse,
              )
              .having(
                (failure) => failure.cause,
                'cause',
                isA<ApiRuleFormatException>(),
              ),
        ),
      );
      expect(loginCalls, 6);
      expect(store.tokenFor(plugin.name), isNull);
    },
  );

  test(
    'native gRPC refresh rotates tokens and replays an unauthenticated play once',
    () async {
      final originalStore = PluginCredentialsStore.instance;
      final store = PluginCredentialsStore.fresh();
      PluginCredentialsStore.instance = store;
      addTearDown(() => PluginCredentialsStore.instance = originalStore);

      final refreshRule = Map<String, dynamic>.from(ruleJson);
      refreshRule['grpc'] = {
        ...(ruleJson['grpc'] as Map<String, dynamic>),
        'descriptor': base64Encode(_descriptorWithRefresh()),
      };
      final auth = Map<String, dynamic>.from(ruleJson['auth'] as Map);
      auth['refreshTokenPath'] = r'$.tokens.refresh_token';
      auth['refresh'] = {
        'method': 'POST',
        'url': 'https://example.org/user.v1.UserService/RefreshToken',
        'bodyType': 'protobuf',
        'body': {'refresh_token': '@refreshToken'},
      };
      refreshRule['auth'] = auth;
      final refreshPlugin = Plugin.fromJson(refreshRule);
      final config = _testConfig(refreshPlugin);
      final refreshSchema = ProtoSchema.fromDescriptorSet(
        base64Decode(refreshPlugin.grpc!.descriptor),
      );
      expect(
        (refreshSchema.decodeResponse(
              '/user.v1.UserService/RefreshToken',
              _testRefreshWire(access: 'new-access', refresh: 'refresh-2'),
            )['tokens']
            as Map)['refresh_token'],
        'refresh-2',
      );
      await store.saveTokens(
        refreshPlugin.name,
        token: _testExpiredJwt(),
        refreshToken: 'refresh-1',
      );

      var parseCalls = 0;
      var refreshCalls = 0;
      var loginCalls = 0;
      final parseHeaders = <String?>[];
      final refreshBodies = <List<int>>[];
      final refreshHeaders = <Map<String, String>>[];
      Future<RuleGrpcResult> caller({
        required Uri endpoint,
        required String method,
        required List<int> body,
        required Map<String, String> metadata,
        required String certificateSha256,
        required String tlsServerName,
        required Duration timeout,
        Future<void>? cancelSignal,
      }) async {
        if (method == '/user.v1.UserService/RefreshToken') {
          refreshCalls++;
          refreshBodies.add(body);
          refreshHeaders.add(metadata);
          return RuleGrpcResult(
            status: 0,
            message: '',
            body: _testRefreshWire(access: 'new-access', refresh: 'refresh-2'),
          );
        }
        if (method == '/content.v1.ContentService/ParseResourceV2') {
          parseCalls++;
          parseHeaders.add(metadata['authorization']);
          if (parseCalls == 1) {
            return RuleGrpcResult(
              status: 16,
              message: 'token expired',
              body: const [],
            );
          }
          return RuleGrpcResult(
            status: 0,
            message: '',
            body: _testPlayWire('https://cdn.example/after-refresh.mp4'),
          );
        }
        if (method == '/user.v1.UserService/Login') {
          loginCalls++;
          return RuleGrpcResult(
            status: 16,
            message: 'unexpected login',
            body: const [],
          );
        }
        throw StateError('Unexpected RPC $method');
      }

      final executor = DefaultRuleRequestExecutor(
        textSender: (request, headers, token, cfg) async =>
            throw StateError('HTTP sender used for native refresh test'),
        grpcCaller: caller,
        schemaLoader: (_) => refreshSchema,
      );
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: executor,
        grpcCaller: caller,
      );

      expect(
        await engine.resolvePlayUrl(config, 'opaque-resource-0'),
        'https://cdn.example/after-refresh.mp4',
      );
      expect(parseCalls, 2);
      expect(refreshCalls, 1);
      expect(loginCalls, 0);
      expect(parseHeaders, [
        'Bearer ${_testExpiredJwt()}',
        'Bearer new-access',
      ]);
      expect(
        refreshBodies.single,
        _testLengthField(1, utf8.encode('refresh-1')),
      );
      expect(refreshHeaders.single.keys, isNot(contains('authorization')));
      expect(store.tokenFor(refreshPlugin.name), 'new-access');
      expect(store.refreshTokenFor(refreshPlugin.name), 'refresh-2');

      expect(
        await engine.resolvePlayUrl(config, 'opaque-resource-1'),
        'https://cdn.example/after-refresh.mp4',
      );
      expect(parseCalls, 3);
      expect(refreshCalls, 1);
      expect(loginCalls, 0);
      expect(parseHeaders.last, 'Bearer new-access');
    },
  );

  test(
    'native gRPC refresh rejection falls back to one password login',
    () async {
      final originalStore = PluginCredentialsStore.instance;
      final store = PluginCredentialsStore.fresh();
      PluginCredentialsStore.instance = store;
      addTearDown(() => PluginCredentialsStore.instance = originalStore);

      final refreshRule = Map<String, dynamic>.from(ruleJson);
      refreshRule['grpc'] = {
        ...(ruleJson['grpc'] as Map<String, dynamic>),
        'descriptor': base64Encode(_descriptorWithRefresh()),
      };
      final auth = Map<String, dynamic>.from(ruleJson['auth'] as Map);
      auth['refreshTokenPath'] = r'$.tokens.refresh_token';
      auth['refresh'] = {
        'method': 'POST',
        'url': 'https://example.org/user.v1.UserService/RefreshToken',
        'bodyType': 'protobuf',
        'body': {'refresh_token': '@refreshToken'},
      };
      refreshRule['auth'] = auth;
      final refreshPlugin = Plugin.fromJson(refreshRule);
      final config = _testConfig(refreshPlugin);
      final refreshSchema = ProtoSchema.fromDescriptorSet(
        base64Decode(refreshPlugin.grpc!.descriptor),
      );
      await store.saveCredentials(
        refreshPlugin.name,
        username: 'alice@example.test',
        password: 'example-password-!',
      );
      await store.saveTokens(
        refreshPlugin.name,
        token: _testExpiredJwt(),
        refreshToken: 'refresh-1',
      );

      var parseCalls = 0;
      var refreshCalls = 0;
      var loginCalls = 0;
      final loginBodies = <List<int>>[];
      Future<RuleGrpcResult> caller({
        required Uri endpoint,
        required String method,
        required List<int> body,
        required Map<String, String> metadata,
        required String certificateSha256,
        required String tlsServerName,
        required Duration timeout,
        Future<void>? cancelSignal,
      }) async {
        if (method == '/user.v1.UserService/RefreshToken') {
          refreshCalls++;
          return RuleGrpcResult(
            status: 16,
            message: 'refresh token rejected',
            body: const [],
          );
        }
        if (method == '/user.v1.UserService/Login') {
          loginCalls++;
          loginBodies.add(body);
          return RuleGrpcResult(
            status: 0,
            message: '',
            body: _testLoginWire(
              access: 'login-access',
              refresh: 'login-refresh',
            ),
          );
        }
        if (method == '/content.v1.ContentService/ParseResourceV2') {
          parseCalls++;
          if (parseCalls == 1) {
            return RuleGrpcResult(
              status: 16,
              message: 'token expired',
              body: const [],
            );
          }
          return RuleGrpcResult(
            status: 0,
            message: '',
            body: _testPlayWire('https://cdn.example/after-login.mp4'),
          );
        }
        throw StateError('Unexpected RPC $method');
      }

      final executor = DefaultRuleRequestExecutor(
        textSender: (request, headers, token, cfg) async =>
            throw StateError('HTTP sender used for native refresh fallback'),
        grpcCaller: caller,
        schemaLoader: (_) => refreshSchema,
      );
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: executor,
        grpcCaller: caller,
      );

      expect(
        await engine.resolvePlayUrl(config, 'opaque-resource-0'),
        'https://cdn.example/after-login.mp4',
      );
      expect(parseCalls, 2);
      expect(refreshCalls, 1);
      expect(loginCalls, 1);
      expect(loginBodies.single, [
        ..._testLengthField(1, utf8.encode('alice@example.test')),
        ..._testLengthField(2, utf8.encode('example-password-!')),
      ]);
      expect(store.tokenFor(refreshPlugin.name), 'login-access');
      expect(store.refreshTokenFor(refreshPlugin.name), 'login-refresh');
    },
  );

  test(
    'cancelling gRPC refresh signals the in-flight RPC and keeps tokens',
    () async {
      final originalStore = PluginCredentialsStore.instance;
      final store = PluginCredentialsStore.fresh();
      PluginCredentialsStore.instance = store;
      addTearDown(() => PluginCredentialsStore.instance = originalStore);

      final refreshRule = Map<String, dynamic>.from(ruleJson);
      refreshRule['grpc'] = {
        ...(ruleJson['grpc'] as Map<String, dynamic>),
        'descriptor': base64Encode(_descriptorWithRefresh()),
      };
      final auth = Map<String, dynamic>.from(ruleJson['auth'] as Map);
      auth['refreshTokenPath'] = r'$.tokens.refresh_token';
      auth['refresh'] = {
        'method': 'POST',
        'url': 'https://example.org/user.v1.UserService/RefreshToken',
        'bodyType': 'protobuf',
        'body': {'refresh_token': '@refreshToken'},
      };
      refreshRule['auth'] = auth;
      final refreshPlugin = Plugin.fromJson(refreshRule);
      final config = _testConfig(refreshPlugin);
      final refreshSchema = ProtoSchema.fromDescriptorSet(
        base64Decode(refreshPlugin.grpc!.descriptor),
      );
      await store.saveTokens(
        refreshPlugin.name,
        token: 'old-access',
        refreshToken: 'old-refresh',
      );
      final refreshStarted = Completer<void>();
      final refreshCancelled = Completer<void>();
      Future<RuleGrpcResult> caller({
        required Uri endpoint,
        required String method,
        required List<int> body,
        required Map<String, String> metadata,
        required String certificateSha256,
        required String tlsServerName,
        required Duration timeout,
        Future<void>? cancelSignal,
      }) async {
        if (method == '/content.v1.ContentService/ParseResourceV2') {
          return RuleGrpcResult(
            status: 16,
            message: 'token expired',
            body: const [],
          );
        }
        if (method == '/user.v1.UserService/RefreshToken') {
          refreshStarted.complete();
          expect(cancelSignal, isNotNull);
          await cancelSignal;
          refreshCancelled.complete();
          return RuleGrpcResult(
            status: 1,
            message: 'cancelled',
            body: const [],
          );
        }
        throw StateError('Unexpected RPC $method');
      }

      final executor = DefaultRuleRequestExecutor(
        textSender: (request, headers, token, cfg) async =>
            throw StateError('HTTP sender used for gRPC refresh cancellation'),
        grpcCaller: caller,
        schemaLoader: (_) => refreshSchema,
      );
      final engine = RuleEngine(
        logFailures: false,
        requestExecutor: executor,
        grpcCaller: caller,
      );
      final cancelToken = CancelToken();
      final operation = engine.resolvePlayUrl(
        config,
        'opaque-resource-0',
        cancelToken: cancelToken,
      );
      await refreshStarted.future.timeout(const Duration(seconds: 2));
      cancelToken.cancel('user cancelled');
      await expectLater(operation, throwsA(anything));
      await refreshCancelled.future.timeout(const Duration(seconds: 2));
      expect(store.tokenFor(refreshPlugin.name), 'old-access');
      expect(store.refreshTokenFor(refreshPlugin.name), 'old-refresh');
    },
  );
}
