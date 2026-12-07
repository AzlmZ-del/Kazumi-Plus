import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/player/external_player.dart';
import 'package:logger/logger.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.predidit.kazumi/intent');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Level previousLogLevel;

  setUp(() {
    previousLogLevel = Logger.level;
    Logger.level = Level.off;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    Logger.level = previousLogLevel;
  });

  test('openWithMime forwards url and mime type and reports success', () async {
    final launched = await ExternalPlayer.launchUrlWithMime(
      'https://example.com/video.mp4',
      'video/mp4',
    );

    expect(launched, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'openWithMime');
    expect(calls.single.arguments, <String, String>{
      'url': 'https://example.com/video.mp4',
      'mimeType': 'video/mp4',
    });
  });

  test('platform exception is reported as a failed launch', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(
        code: 'synthetic-failure',
        message: 'no external player',
      );
    });

    final launched = await ExternalPlayer.launchUrlWithMime(
      'https://example.com/video.mp4',
      'video/mp4',
    );

    expect(launched, isFalse);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'openWithMime');
    expect(calls.single.arguments, <String, String>{
      'url': 'https://example.com/video.mp4',
      'mimeType': 'video/mp4',
    });
  });
}
