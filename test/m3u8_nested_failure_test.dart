import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/utils/m3u8_parser.dart';

List<M3u8Segment> _segments(String name) => [
  M3u8Segment(
    duration: 10,
    uri: 'https://example.invalid/$name',
    discontinuityGroup: 0,
  ),
];

void main() {
  test(
    'nested fetch errors propagate without becoming media segments',
    () async {
      final error = StateError('synthetic fetch failure');
      await expectLater(
        M3u8Parser.resolveNestedSegments(
          _segments('child.m3u8'),
          (_) async => throw error,
        ),
        throwsA(same(error)),
      );
    },
  );

  test('invalid nested playlist numbers propagate parse errors', () async {
    await expectLater(
      M3u8Parser.resolveNestedSegments(
        _segments('child.m3u8'),
        (_) async =>
            '#EXTM3U\n#EXT-X-TARGETDURATION:invalid\n#EXTINF:10,\nmedia.ts\n#EXT-X-ENDLIST\n',
      ),
      throwsFormatException,
    );
  });

  test('depth exhaustion fails only when nested references remain', () async {
    var fetched = false;
    await expectLater(
      M3u8Parser.resolveNestedSegments(_segments('child.m3u8'), (_) async {
        fetched = true;
        return '';
      }, maxDepth: 0),
      throwsFormatException,
    );
    expect(fetched, isFalse);
    final media = _segments('media.ts');
    expect(
      await M3u8Parser.resolveNestedSegments(
        media,
        (_) async => throw StateError('must not fetch'),
        maxDepth: 0,
      ),
      same(media),
    );
  });

  for (final content in [
    '',
    '<html>upstream error</html>',
    '#EXTM3U\n#EXT-X-ENDLIST\n',
    '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nvariant.m3u8\n',
  ]) {
    test('rejects unusable nested content: $content', () async {
      await expectLater(
        M3u8Parser.resolveNestedSegments(
          _segments('child.m3u8'),
          (_) async => content,
        ),
        throwsFormatException,
      );
    });
  }

  test('cyclic nesting stops at the configured depth', () async {
    var attempts = 0;
    await expectLater(
      M3u8Parser.resolveNestedSegments(_segments('child.m3u8'), (_) async {
        attempts++;
        return '#EXTM3U\n#EXTINF:10,\nchild.m3u8\n#EXT-X-ENDLIST\n';
      }, maxDepth: 2),
      throwsFormatException,
    );
    expect(attempts, 2);
  });

  test('last allowed expansion preserves keys, groups and media order', () async {
    final result = await M3u8Parser.resolveNestedSegments(
      [
        ..._segments('before.ts'),
        M3u8Segment(
          duration: 20,
          uri: 'https://example.invalid/child.m3u8',
          discontinuityGroup: 1,
        ),
        M3u8Segment(
          duration: 10,
          uri: 'https://example.invalid/after.ts',
          discontinuityGroup: 2,
        ),
      ],
      (_) async =>
          '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x01\n#EXTINF:10,\na.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:10,\nb.ts\n#EXT-X-ENDLIST\n',
      maxDepth: 1,
    );
    expect(result.map((s) => s.uri.split('/').last), [
      'before.ts',
      'a.ts',
      'b.ts',
      'after.ts',
    ]);
    expect(result.map((s) => s.discontinuityGroup), [0, 1, 2, 3]);
    expect(result[1].key!.uri, 'https://example.invalid/key.bin');
    expect(result[2].key, result[1].key);
    expect(result[1].key!.iv, '0x01');
  });
}
