import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:kazumi/services/anime_schedule/bangumi_data_service.dart';

void main() {
  const official = '${ApiEndpoints.pluginShop}index.json';
  const personal = '${ApiEndpoints.personalPluginShop}Hanime1.json';
  const third = 'https://example.com/my/index.json';

  const data =
      'https://raw.githubusercontent.com/bangumi-data/bangumi-data/master/dist/data.json';
  final expectedDataUrls = {
    RulesMirror.direct: data,
    RulesMirror.gitcode: '${ApiEndpoints.ghProxyMirror}$data',
    RulesMirror.ghProxy: '${ApiEndpoints.ghProxyMirror}$data',
    RulesMirror.ghfast: '${ApiEndpoints.ghfastMirror}$data',
    RulesMirror.ghProxyCom: '${ApiEndpoints.ghProxyComMirror}$data',
    RulesMirror.ghProxyImciel: '${ApiEndpoints.ghProxyImcielMirror}$data',
    RulesMirror.ghProxyNet: '${ApiEndpoints.ghProxyNetMirror}$data',
    RulesMirror.ghProxyCn: '${ApiEndpoints.ghProxyCnMirror}$data',
    RulesMirror.jsDelivr:
        '${ApiEndpoints.jsDelivrMirror}bangumi-data/bangumi-data@master/dist/data.json',
    RulesMirror.jsDelivrGcore:
        '${ApiEndpoints.jsDelivrGcoreMirror}bangumi-data/bangumi-data@master/dist/data.json',
  };
  for (final mode in RulesMirror.values) {
    test('bangumi-data uses the selected ${mode.name} route', () {
      expect(BangumiDataService.dataUrlFor(mode), expectedDataUrls[mode]);
      expect(mode.map(data), isNull);
    });
    test('${mode.name} rejects non-raw or malformed dataset URLs', () {
      for (final url in [
        third,
        'http://raw.githubusercontent.com/a/b/main/file.json',
        'https://raw.githubusercontent.com.evil.test/a/b/main/file.json',
        'https://raw.githubusercontent.com/a/b/main',
        'https://raw.githubusercontent.com/a//main/file.json',
        'https://user@raw.githubusercontent.com/a/b/main/file.json',
        'https://raw.githubusercontent.com:8443/a/b/main/file.json',
      ]) {
        expect(mode.mapGithubRaw(url), isNull, reason: url);
      }
    });
  }
  test('GitCode keeps its official rules route', () {
    expect(
      RulesMirror.gitcode.mapGithubRaw(official),
      RulesMirror.gitcode.map(official),
    );
  });

  test('ghProxy prefixes the whole url', () {
    expect(
      RulesMirror.ghProxy.map(official),
      'https://cdn.gh-proxy.org/$official',
    );
    expect(
      RulesMirror.ghProxy.map(personal),
      'https://cdn.gh-proxy.org/$personal',
    );
  });

  test('ghfast prefixes the whole url', () {
    expect(RulesMirror.ghfast.map(official), 'https://ghfast.top/$official');
  });

  test('gitcode only rewrites the official repo', () {
    expect(
      RulesMirror.gitcode.map(official),
      'https://raw.gitcode.com/gh_mirrors/ka/KazumiRules/raw/main/index.json',
    );
    expect(
      RulesMirror.gitcode.map(personal),
      'https://cdn.gh-proxy.org/$personal',
    );
  });

  test('direct leaves built-ins alone', () {
    expect(RulesMirror.direct.map(official), isNull);
    expect(RulesMirror.direct.map(personal), isNull);
  });

  test('third party repositories are never rewritten', () {
    for (final mode in RulesMirror.values) {
      expect(mode.map(third), isNull, reason: mode.name);
    }
  });
}
