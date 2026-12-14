import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/plugin/rule_repository.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/config/rules_repository_config.dart';

void main() {
  group('RuleRepository', () {
    const personal =
        'https://raw.githubusercontent.com/AzlmZ-del/Kazumi-Plus-Rules/main/';
    const labels = {
      personal: 'Kazumi-Plus-Rules',
      '${personal}index.json': 'Kazumi-Plus-Rules',
      'https://cdn.jsdelivr.net/gh/AzlmZ-del/Kazumi-Plus-Rules@main/': 'Kazumi-Plus-Rules',
      'https://raw.gitcode.com/gh_mirrors/ka/KazumiRules/raw/main/': 'KazumiRules',
      'https://gitlab.com/owner/rules-repo/-/raw/main/': 'rules-repo',
      'https://example.com/mirror/rules/': 'rules',
      'https://example.com': 'example.com',
    };
    for (final entry in labels.entries) {
      test('infers a display label from ${entry.key}', () {
        final repository = RuleRepository(
          url: RulesRepositoryConfig.baseUri(entry.key),
        );
        expect(repository.displayLabel, entry.value);
        expect(repository.label, isEmpty);
      });
    }

    test('uses the label when provided', () {
      const repository = RuleRepository(url: personal, label: '我的镜像');
      expect(repository.displayLabel, '我的镜像');
      expect(repository.inferredLabel, 'Kazumi-Plus-Rules');
    });

    test('recognizes the official repository', () {
      expect(
        RuleRepository(url: ApiEndpoints.pluginShop).isOfficial,
        isTrue,
      );
      expect(
        const RuleRepository(url: 'https://example.com/rules/').isOfficial,
        isFalse,
      );
    });

    test('copyWith keeps the url stable', () {
      const repository = RuleRepository(url: 'https://example.com/rules/');
      final renamed = repository.copyWith(label: '镜像');
      final disabled = renamed.copyWith(enabled: false);

      expect(disabled.url, repository.url);
      expect(disabled.label, '镜像');
      expect(disabled.enabled, isFalse);
    });
  });

  group('RuleRepositoryList.defaults', () {
    test('keeps the official repo but leaves it disabled by default', () {
      final repositories = RuleRepositoryList.defaults();

      expect(repositories, hasLength(2));
      expect(repositories.first.isOfficial, isTrue);
      expect(repositories.last.isPersonal, isTrue);
      // 默认只聚合个人仓库；官方仓库内置保留，但需要手动启用。
      expect(repositories.first.enabled, isFalse);
      expect(repositories.last.enabled, isTrue);
    });
  });

  group('RuleRepositoryList.decode', () {
    test('treats an empty value as never configured', () {
      for (final raw in ['', '   ', '\n']) {
        final repositories = RuleRepositoryList.decode(raw);
        expect(repositories, hasLength(2));
        expect(repositories.first.isOfficial, isTrue);
        expect(repositories.first.enabled, isFalse);
        expect(repositories.last.isPersonal, isTrue);
        expect(repositories.last.enabled, isTrue);
      }
    });

    test('falls back to defaults on malformed JSON', () {
      for (final raw in ['not json', '{}', '[1,2,3]', '"text"']) {
        final repositories = RuleRepositoryList.decode(raw);
        expect(repositories, hasLength(2));
        expect(repositories.first.isOfficial, isTrue);
        expect(repositories.last.isPersonal, isTrue);
      }
    });

    test('decodes a round-tripped list', () {
      final source = <RuleRepository>[
        RuleRepository(url: RuleRepositoryList.officialUrl),
        RuleRepository(url: RuleRepositoryList.personalUrl),
        const RuleRepository(
          url: 'https://cdn.example.com/gh/me/Rules/',
          label: '我的镜像',
          enabled: false,
        ),
      ];
      final decoded = RuleRepositoryList.decode(
        RuleRepositoryList.encode(source),
      );

      expect(decoded, source);
    });

    test('keeps enabled state and label of the official repository', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {
            'url': RuleRepositoryList.officialUrl,
            'label': '官方（备用）',
            'enabled': false,
          },
        ]),
      );

      expect(decoded, hasLength(2));
      expect(decoded.first.label, '官方（备用）');
      expect(decoded.first.enabled, isFalse);
      expect(decoded.last.isPersonal, isTrue);
    });

    test('skips a single corrupt entry instead of dropping everything', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': RuleRepositoryList.officialUrl, 'enabled': true},
          'this is not an object',
          {'label': 'missing url'},
          {'url': 'ftp://example.com/rules/', 'enabled': true},
          {'url': 'https://example.com/rules/', 'enabled': true},
        ]),
      );

      expect(decoded, hasLength(3));
      expect(decoded.first.isOfficial, isTrue);
      expect(decoded.last.url, 'https://example.com/rules/');
    });

    test('drops duplicate urls, keeping the first occurrence', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': RuleRepositoryList.officialUrl, 'label': 'first'},
          {'url': RuleRepositoryList.officialUrl, 'label': 'second'},
        ]),
      );

      expect(decoded, hasLength(2));
      expect(decoded.first.label, 'first');
    });

    test('defaults missing or non-boolean enabled to true', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': 'https://example.com/a/'},
          {'url': 'https://example.com/b/', 'enabled': 'yes'},
        ]),
      );

      // Both built-ins are re-inserted at the front, so four entries expected.
      expect(decoded, hasLength(4));
      // 自定义条目缺 enabled 时按启用处理；内置官方仓库仍是默认关闭档位。
      expect(decoded.skip(2).every((repository) => repository.enabled), isTrue);
      expect(decoded.first.enabled, isFalse);
      expect(decoded[1].enabled, isTrue);
      expect(decoded.map((repository) => repository.url), [
        RuleRepositoryList.officialUrl,
        RuleRepositoryList.personalUrl,
        'https://example.com/a/',
        'https://example.com/b/',
      ]);
    });

    test('ignores a non-string label', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': 'https://example.com/a/', 'label': 42},
        ]),
      );

      expect(decoded.last.label, isEmpty);
    });

    test('moves a displaced official repository back to the front', () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': 'https://example.com/a/', 'enabled': true},
          {'url': RuleRepositoryList.officialUrl, 'enabled': false},
        ]),
      );

      expect(decoded, hasLength(3));
      expect(decoded.first.isOfficial, isTrue);
      expect(decoded.first.enabled, isFalse);
      expect(decoded.last.url, 'https://example.com/a/');
    });

    test('re-inserts a missing official repository without dropping others',
        () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': 'https://example.com/a/', 'enabled': true},
        ]),
      );

      expect(decoded, hasLength(3));
      expect(decoded.first.isOfficial, isTrue);
      // 补回来的内置仓库沿用默认档位：官方默认关闭，不会因补回而被动开启。
      expect(decoded.first.enabled, isFalse);
      expect(decoded.last.url, 'https://example.com/a/');
    });

    test('keeps every repository disabled when the user turned them all off',
        () {
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': RuleRepositoryList.officialUrl, 'enabled': false},
          {'url': RuleRepositoryList.personalUrl, 'enabled': false},
          {'url': 'https://example.com/a/', 'enabled': false},
        ]),
      );

      expect(decoded, hasLength(3));
      expect(decoded.every((repository) => !repository.enabled), isTrue);
    });

    test('keeps a repository saved under the personal repository\'s old address',
        () {
      // 旧地址迁移在 c21e21d7 主动删除（改地址是 2.4.1/2.4.2 时代的事，
      // 那两个版本从未内置个人仓库，实际没人会在配置里留下旧地址）。
      // 现在旧地址条目按普通自定义仓库保留，内置个人仓库仍补在 index 1。
      final decoded = RuleRepositoryList.decode(
        jsonEncode([
          {'url': RuleRepositoryList.officialUrl, 'enabled': true},
          {
            'url':
                'https://raw.githubusercontent.com/AzlmZ-del/KazumiRules/main/',
            'label': '个人仓库',
            'enabled': false,
          },
        ]),
      );

      expect(decoded, hasLength(3));
      expect(decoded[0].url, RuleRepositoryList.officialUrl);
      expect(decoded[1].url, RuleRepositoryList.personalUrl);
      expect(decoded[2].url,
          'https://raw.githubusercontent.com/AzlmZ-del/KazumiRules/main/');
      expect(decoded[2].label, '个人仓库');
      expect(decoded[2].enabled, isFalse);
    });
  });

  group('RuleRepositoryList.encode', () {
    test('produces a compact JSON array', () {
      final raw = RuleRepositoryList.encode([
        RuleRepository(url: RuleRepositoryList.officialUrl),
        const RuleRepository(url: 'https://example.com/a/', label: 'A'),
      ]);

      final parsed = jsonDecode(raw);
      expect(parsed, isA<List<dynamic>>());
      expect((parsed as List<dynamic>), hasLength(2));
      expect(parsed.first, {
        'url': RuleRepositoryList.officialUrl,
        'label': '',
        'enabled': true,
      });
    });

    test('round-trips an empty list as an empty array', () {
      expect(RuleRepositoryList.encode(const []), '[]');
      // Decoding an empty array restores the defaults rather than yielding an
      // unusable empty repository list.
      expect(RuleRepositoryList.decode('[]'), hasLength(2));
    });
  });
}
