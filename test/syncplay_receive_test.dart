import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/player/syncplay_client.dart';

List<int> _chat(String message) => utf8.encode(
  '${jsonEncode({
    'Chat': {'username': 'peer', 'message': message},
  })}\r\n',
);

void main() {
  late ServerSocket server;
  late Socket peer;
  late StreamSubscription<Socket> accepts;
  late StreamSubscription<List<int>> peerReads;
  late SyncplayClient client;
  late StreamIterator<Map<String, dynamic>> chats;
  late StreamSubscription<Map<String, dynamic>> general;
  late List<Object> errors;

  setUp(() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<Socket>();
    accepts = server.listen(accepted.complete);
    client = SyncplayClient(host: server.address.address, port: server.port);
    chats = StreamIterator(client.onChatMessage);
    errors = [];
    general = client.onGeneralMessage.listen((_) {}, onError: errors.add);
    await client.connect(enableTLS: false);
    peer = await accepted.future;
    peerReads = peer.listen((_) {}, onError: (Object _) {});
  });

  tearDown(() async {
    await chats.cancel();
    await general.cancel();
    await client.disconnect();
    peer.destroy();
    await peerReads.cancel();
    await accepts.cancel();
    await server.close();
  });

  Future<void> expectChat(String text) async {
    expect(await chats.moveNext().timeout(const Duration(seconds: 2)), isTrue);
    expect(chats.current, {'username': 'peer', 'message': text});
  }

  for (final text in [
    'unmatched {',
    'unmatched }',
    r'quote " slash \ and { }',
  ]) {
    test('string content does not affect framing: $text', () async {
      final received = expectChat(text);
      peer.add([..._chat(text), ..._chat('next')]);
      await peer.flush();
      await received;
      await expectChat('next');
      expect(errors, isEmpty);
    });
  }

  test('split Chinese and emoji bytes survive separate reads', () async {
    final received = expectChat('中文 😀');
    final bytes = _chat('中文 😀');
    final split = bytes.indexOf(0xe4) + 1;
    peer.add(bytes.sublist(0, split));
    await peer.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    peer.add(bytes.sublist(split, split + 2));
    await peer.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (final byte in bytes.sublist(split + 2)) {
      peer.add([byte]);
      await peer.flush();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await received;
    final next = expectChat('after unicode');
    peer.add(_chat('after unicode'));
    await peer.flush();
    await next;
    expect(errors, isEmpty);
  });

  test('waits for split CRLF and handles coalesced frames', () async {
    final frame = _chat('complete JSON without delimiter');
    final first = chats.moveNext();
    var delivered = false;
    unawaited(first.then((_) => delivered = true));
    peer.add(frame.sublist(0, frame.length - 1));
    await peer.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(delivered, isFalse);
    peer.add([10, ..._chat('second'), ..._chat('third')]);
    await peer.flush();
    expect(await first.timeout(const Duration(seconds: 2)), isTrue);
    expect(chats.current['message'], 'complete JSON without delimiter');
    await expectChat('second');
    await expectChat('third');
    expect(errors, isEmpty);
  });

  for (final acceptedTLS in [false, true]) {
    test(
      'split STARTTLS reply preserves upgrade boundary ($acceptedTLS)',
      () async {
        final tlsServer = await RawServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final accepted = Completer<RawSocket>();
        final listener = tlsServer.listen(accepted.complete);
        final tlsClient = SyncplayClient(
          host: 'localhost',
          port: tlsServer.port,
        );
        final tlsErrors = <Object>[];
        final messages = tlsClient.onGeneralMessage.listen(
          (_) {},
          onError: tlsErrors.add,
        );
        final tlsChats = StreamIterator(tlsClient.onChatMessage);
        RawSocket? transport;
        RawSecureSocket? secure;
        StreamSubscription<RawSocketEvent>? reads;
        addTearDown(() async {
          await tlsChats.cancel();
          await messages.cancel();
          await tlsClient.disconnect();
          await reads?.cancel();
          transport?.close();
          secure?.close();
          await listener.cancel();
          await tlsServer.close();
        });
        if (acceptedTLS) {
          SecurityContext.defaultContext.setTrustedCertificates(
            'test/fixtures/tls/localhost-cert.pem',
          );
        }
        final connecting = tlsClient.connect(enableTLS: true);
        final outcome = acceptedTLS
            ? expectLater(connecting, completes)
            : expectLater(
                connecting,
                throwsA(isA<SyncplayConnectionException>()),
              );
        final socket = transport = await accepted.future;
        final request = Completer<void>();
        final bytes = <int>[];
        reads = socket.listen((event) {
          if (event == RawSocketEvent.read) {
            final chunk = socket.read();
            if (chunk != null) bytes.addAll(chunk);
            if (!request.isCompleted &&
                bytes.length >= 2 &&
                bytes[bytes.length - 2] == 13 &&
                bytes.last == 10) {
              request.complete();
            }
          }
        }, onError: (Object _) {});
        await request.future.timeout(const Duration(seconds: 2));
        expect(jsonDecode(utf8.decode(bytes)), {
          'TLS': {'startTLS': 'send'},
        });
        final reply = utf8.encode(
          '${jsonEncode({
            'TLS': {'startTLS': acceptedTLS ? 'true' : 'false'},
          })}\r\n',
        );
        expect(
          socket.write(reply.sublist(0, reply.length - 1)),
          reply.length - 1,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(tlsClient.isConnected, isFalse);
        expect(socket.write([10]), 1);
        if (acceptedTLS) {
          final context = SecurityContext()
            ..useCertificateChain('test/fixtures/tls/localhost-cert.pem')
            ..usePrivateKey('test/fixtures/tls/localhost-key.pem');
          secure = await RawSecureSocket.secureServer(
            socket,
            context,
            subscription: reads,
          ).timeout(const Duration(seconds: 3));
          reads = secure.listen((event) {
            if (event == RawSocketEvent.read) secure!.read();
          }, onError: (Object _) {});
          await outcome;
          expect(tlsClient.isConnected, isTrue);
          final frame = _chat('TLS 中文 { }');
          final received = tlsChats.moveNext();
          expect(secure.write(frame), frame.length);
          expect(await received.timeout(const Duration(seconds: 2)), isTrue);
          expect(tlsChats.current['message'], 'TLS 中文 { }');
          expect(tlsErrors, isEmpty);
        } else {
          await outcome;
          expect(tlsClient.isConnected, isFalse);
        }
      },
    );
  }

  for (final bad in <List<int>>[
    [0xff, 13, 10],
    utf8.encode('{invalid JSON}\r\n'),
  ]) {
    test(
      'reports an invalid frame and receives the next valid frame ($bad)',
      () async {
        final recovered = expectChat('recovered');
        peer.add([...bad, ..._chat('recovered')]);
        await peer.flush();
        await recovered;
        await pumpEventQueue();
        expect(errors, hasLength(1));
        expect(errors.single, isA<SyncplayProtocolException>());
      },
    );
  }
}
