// Integration regression for nested M3U8 downloads: a child playlist that
// fails must fail the episode instead of being retried and stored as a media
// segment. Runs the real DownloadManager against a loopback HTTP origin with
// isolated Hive storage; no external network or user data is touched.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TempPaths extends PathProviderPlatform {
  _TempPaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// 376-byte synthetic MPEG-TS packet pair; byte-comparable proof that the media
/// segment was downloaded instead of the child playlist text.
final List<int> _syntheticMedia =
    List<int>.generate(376, (i) => i % 188 == 0 ? 0x47 : 0);

const String _mainPlaylist =
    '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nchild.m3u8\n#EXT-X-ENDLIST\n';
const String _childPlaylist =
    '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nmedia.ts\n#EXT-X-ENDLIST\n';

class _RecordedRequest {
  const _RecordedRequest(this.path, this.status, this.bytes);

  final String path;
  final int status;
  final int bytes;
}

/// Loopback origin serving a nested HLS ladder. Child failures are scriptable
/// so a test can prove that the downloader never retries the playlist URL as a
/// media segment.
class _SyntheticHlsServer {
  _SyntheticHlsServer._(this._server);

  final HttpServer _server;
  late final StreamSubscription<HttpRequest> _subscription;
  final List<_RecordedRequest> requests = [];
  int childFailuresRemaining = 0;
  bool alwaysFailChild = false;

  static Future<_SyntheticHlsServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = _SyntheticHlsServer._(server);
    instance._subscription = server.listen(instance._handle);
    return instance;
  }

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  int get childRequests =>
      requests.where((request) => request.path == '/child.m3u8').length;

  int get mediaRequests =>
      requests.where((request) => request.path == '/media.ts').length;

  Future<void> close() async {
    await _subscription.cancel();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    var status = HttpStatus.ok;
    late List<int> body;
    if (path == '/main.m3u8') {
      body = utf8.encode(_mainPlaylist);
    } else if (path == '/child.m3u8') {
      if (alwaysFailChild || childFailuresRemaining > 0) {
        if (childFailuresRemaining > 0) childFailuresRemaining--;
        status = HttpStatus.serviceUnavailable;
        body = utf8.encode('synthetic child unavailable');
      } else {
        body = utf8.encode(_childPlaylist);
      }
    } else if (path == '/media.ts') {
      body = _syntheticMedia;
    } else {
      status = HttpStatus.notFound;
      body = const [];
    }
    requests.add(_RecordedRequest(path, status, body.length));
    request.response.statusCode = status;
    request.response.headers.contentType = path.endsWith('.ts')
        ? ContentType('video', 'mp2t')
        : ContentType('application', 'vnd.apple.mpegurl');
    request.response.add(body);
    await request.response.close();
  }
}

late Directory _taskRoot;
late PathProviderPlatform _originalPaths;
late HttpOverrides? _originalHttpOverrides;
late Level _originalLogLevel;

DownloadEpisode _pendingEpisode(String directory) => DownloadEpisode(
  1,
  'synthetic',
  0,
  DownloadStatus.pending,
  0,
  0,
  0,
  '',
  directory,
  '',
  null,
  '',
  0,
  '',
);

DownloadRequest _request(String recordKey, DownloadEpisode episode, String url) =>
    DownloadRequest(
      recordKey: recordKey,
      bangumiId: 1,
      bangumiName: 'Synthetic',
      pluginName: 'm3u8-nested',
      episodeNumber: 1,
      m3u8Url: url,
      httpHeaders: const {},
      adBlockerEnabled: false,
      episode: episode,
    );

Future<DownloadEpisode> _awaitTerminal(
  DownloadManager manager,
  DownloadEpisode episode,
) {
  final completer = Completer<DownloadEpisode>();
  manager.onProgress = (_, _, current, _) {
    if (!identical(current, episode) || completer.isCompleted) return;
    if (current.status == DownloadStatus.completed ||
        current.status == DownloadStatus.failed ||
        current.status == DownloadStatus.paused) {
      completer.complete(current);
    }
  };
  return completer.future.timeout(const Duration(seconds: 30));
}

/// Lists regular files left in [directory]; failure must leave no artifacts.
Future<List<String>> _artifactNames(String directory) async {
  final dir = Directory(directory);
  if (!await dir.exists()) return const [];
  final names = <String>[];
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is File) names.add(p.basename(entity.path));
  }
  return names;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _originalLogLevel = Logger.level;
    _originalPaths = PathProviderPlatform.instance;
    _originalHttpOverrides = HttpOverrides.current;
    Logger.level = Level.off;

    _taskRoot = await Directory.systemTemp.createTemp('kazumi-m3u8-nested-');
    final hiveDir = await _taskRoot.createTemp('hive-');
    PathProviderPlatform.instance = _TempPaths(hiveDir.path);
    HttpOverrides.global = null;
    Hive.init(hiveDir.path);
    await GStorage.init();
    // Keep the loopback origin direct even if the machine uses a proxy.
    await GStorage.putSetting(SettingsKeys.proxyEnable, false);
    DioFactory.reset();
  });

  tearDownAll(() async {
    DioFactory.reset();
    await Hive.close();
    HttpOverrides.global = _originalHttpOverrides;
    PathProviderPlatform.instance = _originalPaths;
    Logger.level = _originalLogLevel;
    await _taskRoot.delete(recursive: true);
  });

  test('nested playlist downloads the real media segment', () async {
    final server = await _SyntheticHlsServer.start();
    addTearDown(server.close);
    final output = await _taskRoot.createTemp('healthy-');

    final episode = _pendingEpisode(output.path);
    final manager = DownloadManager();
    addTearDown(() => manager.cancel('healthy', 1));
    final terminal = _awaitTerminal(manager, episode);
    await manager.enqueue(
      _request('healthy', episode, '${server.baseUrl}/main.m3u8'),
    );
    await terminal;

    expect(episode.status, DownloadStatus.completed);
    expect(episode.errorMessage, isEmpty);
    expect(episode.progressPercent, 1.0);
    expect(episode.totalSegments, 1);
    expect(server.childRequests, 1);
    expect(server.mediaRequests, 1);
    expect(p.dirname(episode.localM3u8Path), output.path);
    expect(
      await File(p.join(output.path, 'seg_00000.ts')).readAsBytes(),
      _syntheticMedia,
    );
    expect(
      await File(p.join(output.path, 'playlist.m3u8')).readAsString(),
      contains('seg_00000.ts'),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('local sniffed playlist downloads network segments without persisting its path', () async {
    final server = await _SyntheticHlsServer.start();
    addTearDown(server.close);
    final output = await _taskRoot.createTemp('local-playlist-');
    final input = File(p.join(_taskRoot.path, 'sniffed.m3u8'));
    await input.writeAsString(
      '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\n'
      '${server.baseUrl}/media.ts\n#EXT-X-ENDLIST\n',
    );
    final episode = _pendingEpisode(output.path);
    final manager = DownloadManager();
    addTearDown(() => manager.cancel('local-playlist', 1));
    final terminal = _awaitTerminal(manager, episode);
    await manager.enqueue(_request('local-playlist', episode, input.path));
    await terminal;
    expect(episode.status, DownloadStatus.completed);
    expect(episode.networkM3u8Url, isEmpty);
    expect(server.requests.map((request) => request.path), ['/media.ts']);
    expect(await File(p.join(output.path, 'seg_00000.ts')).readAsBytes(),
        _syntheticMedia);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('child playlist failure fails the episode without artifacts', () async {
    final server = await _SyntheticHlsServer.start();
    addTearDown(server.close);
    // The next child fetch is a 503; any retry of the URL would return the
    // playlist, which is exactly what a broken implementation would store as a
    // media segment.
    server.childFailuresRemaining = 1;
    final output = await _taskRoot.createTemp('fail-once-');

    final episode = _pendingEpisode(output.path);
    final manager = DownloadManager();
    addTearDown(() => manager.cancel('fail-once', 1));
    final terminal = _awaitTerminal(manager, episode);
    await manager.enqueue(
      _request('fail-once', episode, '${server.baseUrl}/main.m3u8'),
    );
    await terminal;

    expect(episode.status, DownloadStatus.failed);
    expect(episode.errorMessage, isNotEmpty);
    expect(episode.errorMessage, contains('服务器异常'));
    // Exactly one playlist fetch; the failing child URL is never re-requested
    // as a segment and never becomes a local media file.
    expect(server.childRequests, 1);
    expect(server.requests.map((request) => request.path), [
      '/main.m3u8',
      '/child.m3u8',
    ]);
    expect(server.requests.last.status, HttpStatus.serviceUnavailable);
    expect(server.mediaRequests, 0);
    expect(episode.totalSegments, 0);
    expect(await _artifactNames(output.path), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('persistent child failures keep the episode failed', () async {
    final server = await _SyntheticHlsServer.start();
    addTearDown(server.close);
    server.alwaysFailChild = true;
    final output = await _taskRoot.createTemp('always-fail-');

    final episode = _pendingEpisode(output.path);
    final manager = DownloadManager();
    addTearDown(() => manager.cancel('always-fail', 1));
    final terminal = _awaitTerminal(manager, episode);
    await manager.enqueue(
      _request('always-fail', episode, '${server.baseUrl}/main.m3u8'),
    );
    await terminal;

    expect(episode.status, DownloadStatus.failed);
    expect(episode.errorMessage, isNotEmpty);
    expect(server.childRequests, 1);
    expect(server.mediaRequests, 0);
    expect(await _artifactNames(output.path), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('resume after a failed child fetch completes the same episode', () async {
    final server = await _SyntheticHlsServer.start();
    addTearDown(server.close);
    server.childFailuresRemaining = 1;
    final output = await _taskRoot.createTemp('resume-');

    final episode = _pendingEpisode(output.path);
    final manager = DownloadManager();
    addTearDown(() => manager.cancel('resume', 1));
    final request = _request('resume', episode, '${server.baseUrl}/main.m3u8');

    final failedTerminal = _awaitTerminal(manager, episode);
    await manager.enqueue(request);
    await failedTerminal;
    expect(episode.status, DownloadStatus.failed);
    expect(await _artifactNames(output.path), isEmpty);

    // The origin now serves the child playlist; the same episode object is
    // resumed and must complete with the real media segment.
    final resumedTerminal = _awaitTerminal(manager, episode);
    await manager.resume(request);
    await resumedTerminal;

    expect(episode.status, DownloadStatus.completed);
    expect(server.childRequests, 2);
    expect(server.mediaRequests, 1);
    expect(
      await File(p.join(output.path, 'seg_00000.ts')).readAsBytes(),
      _syntheticMedia,
    );
    expect(await File(p.join(output.path, 'playlist.m3u8')).exists(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
