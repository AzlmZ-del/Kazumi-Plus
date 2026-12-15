import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/webview/video/impl/video_webview_android_impl.dart';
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

class _DelayedView extends VideoWebviewAndroidImpl {
  final write = Completer<File>();

  @override
  Future<File> savePlaylist(String playlist) => write.future;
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

  group('Android HLS.js capture', () {
    const url = 'https://example.com/vod/list.m3u8?d';
    const body =
        '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:12\n'
        '#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-MAP:URI="init.gif?d"\n'
        '#EXTINF:10.01,\n../part.gif?d\n#EXT-X-ENDLIST\n';

    for (final nativeFirst in [false, true]) {
      test('resolves matching VOD once, nativeFirst=$nativeFirst', () async {
        final view = VideoWebviewAndroidImpl()..offset = 42;
        final events = view.onVideoURLParser.toList();
        if (nativeFirst) view.interceptPlaylist(url);
        await view.handleHlsPlaylist([url]);
        if (!nativeFirst) view.interceptPlaylist(url);
        await view.handleHlsPlaylist(['https://other.example/a.m3u8', body]);
        await view.handleHlsPlaylist([url, body]);
        await view.handleHlsPlaylist([url, body]);
        await view.dispose();
        final event = (await events).single;
        expect(event.offset, 42);
        expect(event.format, VideoSourceFormat.hls);
        final saved = await File(event.url).readAsString();
        expect(saved, contains('URI="https://example.com/vod/init.gif?d"'));
        expect(saved, contains('https://example.com/part.gif?d'));
      });
    }

    test(
      'ordinary, live, malformed and unsafe playlists keep the URL',
      () async {
        for (final text in [
          null,
          body.replaceAll('#EXT-X-ENDLIST', ''),
          body.replaceAll('../part.gif?d', 'file:///local.ts'),
          body.replaceAll('init.gif?d', 'data:text/plain,bad'),
          body.replaceAll('#EXTINF:10.01,', '#EXT-X-STREAM-INF:BANDWIDTH=800'),
          body.replaceAll('../part.gif?d', ''),
          body.replaceAll('../part.gif?d', 'a.ts\rfile:///local.ts'),
        ]) {
          final view = VideoWebviewAndroidImpl();
          final result = view.onVideoURLParser.toList();
          await view.handleHlsPlaylist([url]);
          view.interceptPlaylist(url);
          await view.handleHlsPlaylist([url, text]);
          await view.dispose();
          expect((await result).single, (
            url: url,
            offset: 0,
            format: VideoSourceFormat.auto,
          ));
        }
      },
    );

    testWidgets('URL fallback is bounded and cancelled on unload', (
      tester,
    ) async {
      final view = VideoWebviewAndroidImpl();
      final events = <VideoParserEvent>[];
      view.onVideoURLParser.listen(events.add);
      view.interceptPlaylist(url);
      await tester.pump(const Duration(milliseconds: 100));
      expect(events.single.url, url);
      await view.loadUrl(url, false);
      view.interceptPlaylist(url);
      await view.handleHlsPlaylist([url]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(events, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      expect(events, hasLength(2));
      await view.loadUrl(url, false);
      view.interceptPlaylist(url);
      await view.unloadPage();
      await tester.pump(const Duration(seconds: 3));
      expect(events, hasLength(2));
      await view.dispose();
    });

    test('duplicate callbacks cannot interrupt a pending write', () async {
      final view = _DelayedView();
      final events = view.onVideoURLParser.toList();
      view.interceptPlaylist(url);
      await view.handleHlsPlaylist([url]);
      final pending = view.handleHlsPlaylist([url, body]);
      await view.handleHlsPlaylist([url]);
      await view.handleHlsPlaylist([url, null]);
      view.write.complete(File('complete.m3u8'));
      await pending;
      await view.dispose();
      expect((await events).single.url, 'complete.m3u8');
    });

    test('failed writes fall back to the intercepted URL once', () async {
      final view = _DelayedView();
      final events = view.onVideoURLParser.toList();
      view.interceptPlaylist(url);
      await view.handleHlsPlaylist([url]);
      final pending = view.handleHlsPlaylist([url, body]);
      view.write.completeError(const FileSystemException('write failed'));
      await pending;
      await view.dispose();
      expect((await events).single, (
        url: url,
        offset: 0,
        format: VideoSourceFormat.auto,
      ));
    });

    test(
      'discard writes completing after navigation to another episode',
      () async {
        final view = _DelayedView();
        final events = view.onVideoURLParser.toList();
        await view.handleHlsPlaylist([url]);
        view.interceptPlaylist(url);
        final pending = view.handleHlsPlaylist([url, body]);
        await view.loadUrl(url, false, offset: 10);
        view.interceptPlaylist(url);
        view.write.complete(File('stale.m3u8'));
        await pending;
        await view.handleHlsPlaylist([url]);
        await view.handleHlsPlaylist([url, null]);
        await view.dispose();
        expect((await events).single, (
          url: url,
          offset: 10,
          format: VideoSourceFormat.auto,
        ));
      },
    );
  });
}
