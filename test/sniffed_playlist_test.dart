import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/webview/video/video_webview_controller.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TempPaths extends PathProviderPlatform {
  _TempPaths(this.root);

  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _TestWebview extends VideoWebviewController<Object?> {
  Future<void> notify(
    String url, {
    String? method,
    String? body,
    VideoSourceFormat format = VideoSourceFormat.auto,
  }) => notifySniffedSource(url, method: method, body: body, format: format);

  @override
  Future<void> init({
    String userAgent = '',
    SourceNetworkRoute route = const SourceNetworkRoute.system(),
  }) async {}

  @override
  Future<void> loadUrl(
    String url,
    bool useLegacyParser, {
    int offset = 0,
  }) async {}

  @override
  Future<void> unloadPage() async {}

  @override
  Future<void> dispose() async => disposeEventControllers();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    originalPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('kazumi-sniffed-playlist-');
    PathProviderPlatform.instance = _TempPaths(root.path);
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  test('GET or unknown requests keep the sniffed URL', () async {
    final controller = _TestWebview();
    for (final method in <String?>['GET', 'get', null]) {
      final event = controller.onVideoURLParser.first;
      await controller.notify(
        'https://example.com/path/playlist.m3u8',
        method: method,
        body: '#EXTM3U\n#EXTINF:1,\nseg.ts\n',
      );
      final resolved = await event;
      expect(resolved.url, 'https://example.com/path/playlist.m3u8');
      expect(resolved.format, VideoSourceFormat.auto);
    }
    // Without a response body the URL is still the only replayable source.
    final event = controller.onVideoURLParser.first;
    await controller.notify(
      'https://example.com/path/playlist.m3u8',
      method: 'POST',
    );
    expect((await event).url, 'https://example.com/path/playlist.m3u8');
    final files = await root
        .list()
        .where((entity) => entity is File)
        .toList();
    expect(files, isEmpty);
  });

  test('non-GET playlist body is played from an absolutized local copy', () async {
    final controller = _TestWebview();
    const body =
        '#EXTM3U\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:10,\n'
        'seg/one.ts\n'
        '#EXTINF:10,\n'
        'https://cdn.example.com/seg/two.ts\n'
        '#EXT-X-ENDLIST\n';

    final event = controller.onVideoURLParser.first;
    await controller.notify(
      'https://example.com/path/playlist.m3u8',
      method: 'post',
      body: body,
    );
    final resolved = await event;
    expect(resolved.format, VideoSourceFormat.hls);

    final file = File(resolved.url);
    expect(file.parent.path, root.path);
    expect(file.path, endsWith('.m3u8'));
    expect(await file.exists(), isTrue);

    final content = await file.readAsString();
    expect(content, contains('URI="https://example.com/path/key.bin"'));
    expect(content, contains('https://example.com/path/seg/one.ts'));
    // Absolute URIs must be left untouched.
    expect(content, contains('https://cdn.example.com/seg/two.ts'));

    // Identical bodies map to the same temp file, so retries reuse the copy.
    final retry = controller.onVideoURLParser.first;
    await controller.notify(
      'https://example.com/path/playlist.m3u8',
      method: 'POST',
      body: body,
    );
    expect((await retry).url, resolved.url);
  });
}
