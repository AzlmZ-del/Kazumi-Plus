import 'dart:async';
import 'dart:io';

import 'package:dio/io.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/doh_fallback_resolver.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/storage/storage.dart';

class NetworkConfig {
  const NetworkConfig({
    this.connectTimeout = const Duration(seconds: 12),
    this.receiveTimeout = const Duration(seconds: 12),
    this.sendTimeout,
    this.proxyHost,
    this.proxyPort,
    this.forceDirect = false,
    this.allowBadCertificates = false,
    this.enableLog = true,
    this.enableDohFallback = false,
    this.dohResolver,
  });

  final Duration connectTimeout;
  final Duration receiveTimeout;
  final Duration? sendTimeout;
  final String? proxyHost;
  final int? proxyPort;
  final bool allowBadCertificates;
  final bool enableLog;
  final bool enableDohFallback;
  final DohFallbackResolver? dohResolver;

  bool get hasProxy => proxyHost != null && proxyPort != null;

  /// Whether to bypass all proxies, including the Windows system proxy.
  /// Used when a source rule explicitly requires bypassing system and manual
  /// proxies.
  final bool forceDirect;

  Uri? proxyForUri(Uri uri) {
    if (hasProxy) return Uri(scheme: 'http', host: proxyHost, port: proxyPort);
    if (Platform.isWindows) {
      final proxy = SystemProxyService.findProxy(uri);
      if (proxy.startsWith('PROXY ')) {
        return Uri.parse('http://${proxy.substring(6)}');
      }
    }
    return null;
  }

  IOHttpClientAdapter createAdapter() {
    final fallbackResolver = enableDohFallback && forceDirect && !hasProxy
        ? (dohResolver ?? DohFallbackResolver())
        : null;
    return IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        if (forceDirect) {
          // Explicit DIRECT is required: leaving findProxy unset makes dart:io
          // fall back to HTTP_PROXY / HTTPS_PROXY environment variables. On
          // 2026-11-06, a direct request with HTTPS_PROXY=127.0.0.1:7897 stalled
          // for 7.2 seconds and then failed during the TLS handshake.
          client.findProxy = (_) => 'DIRECT';
        } else if (hasProxy) {
          client.findProxy = (_) => 'PROXY $proxyHost:$proxyPort';
        } else if (Platform.isWindows) {
          client.findProxy = SystemProxyService.findProxy;
        }
        if (allowBadCertificates) {
          client.badCertificateCallback = (cert, host, port) => true;
        }
        if (fallbackResolver != null) {
          client.connectionFactory = (uri, proxyHost, proxyPort) {
            if (proxyHost != null || proxyPort != null) {
              return Future.error(
                SocketException('DoH fallback cannot handle proxy connections'),
              );
            }
            return _createDohConnectionTask(uri, fallbackResolver);
          };
        }
        return client;
      },
    );
  }

  Future<ConnectionTask<Socket>> _createDohConnectionTask(
    Uri uri,
    DohFallbackResolver resolver,
  ) {
    var cancelled = false;
    final cancellation = Completer<void>();
    ConnectionTask<Socket>? activeTask;
    Socket? activeSocket;
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);

    final Future<Socket> connectFuture = () async {
      final addresses = await resolver.lookup(uri.host);
      if (cancelled) {
        throw SocketException('Connection attempt cancelled');
      }
      if (addresses.isEmpty) {
        throw SocketException('Failed host lookup: ${uri.host}');
      }

      Object? lastError;
      StackTrace? lastStackTrace;
      for (final address in addresses) {
        if (cancelled) {
          throw SocketException('Connection attempt cancelled');
        }
        try {
          final task = await Socket.startConnect(address, port);
          if (cancelled) {
            task.cancel();
            throw SocketException('Connection attempt cancelled');
          }
          activeTask = task;
          final socket = await task.socket;
          activeTask = null;
          if (cancelled) {
            socket.destroy();
            throw SocketException('Connection attempt cancelled');
          }
          activeSocket = socket;
          if (uri.scheme == 'https') {
            final secureSocket = await SecureSocket.secure(
              socket,
              host: uri.host,
              onBadCertificate: allowBadCertificates ? (_) => true : null,
            );
            activeSocket = secureSocket;
            return secureSocket;
          }
          return socket;
        } catch (error, stackTrace) {
          activeTask = null;
          activeSocket?.destroy();
          activeSocket = null;
          lastError = error;
          lastStackTrace = stackTrace;
        }
      }

      if (lastError != null) {
        Error.throwWithStackTrace(lastError, lastStackTrace!);
      }
      throw SocketException('Unable to connect to ${uri.host}:$port');
    }();

    final socketFuture = Future.any<Socket>([
      connectFuture,
      cancellation.future.then<Socket>(
        (_) => throw SocketException('Connection attempt cancelled'),
      ),
    ]);
    unawaited(
      connectFuture.then<void>((socket) {
        if (cancelled) socket.destroy();
      }, onError: (Object _, StackTrace _) {}),
    );

    final task = ConnectionTask.fromSocket(socketFuture, () {
      if (cancelled) return;
      cancelled = true;
      if (!cancellation.isCompleted) cancellation.complete();
      activeTask?.cancel();
      activeSocket?.destroy();
    });
    return Future.value(task);
  }

  NetworkConfig copyWith({
    Duration? connectTimeout,
    Duration? receiveTimeout,
    Duration? sendTimeout,
    String? proxyHost,
    int? proxyPort,
    bool? clearProxy,
    bool? forceDirect,
    bool? allowBadCertificates,
    bool? enableLog,
    bool? enableDohFallback,
    DohFallbackResolver? dohResolver,
  }) {
    final shouldClearProxy = clearProxy ?? false;
    return NetworkConfig(
      connectTimeout: connectTimeout ?? this.connectTimeout,
      receiveTimeout: receiveTimeout ?? this.receiveTimeout,
      sendTimeout: sendTimeout ?? this.sendTimeout,
      proxyHost: shouldClearProxy ? null : proxyHost ?? this.proxyHost,
      proxyPort: shouldClearProxy ? null : proxyPort ?? this.proxyPort,
      forceDirect: forceDirect ?? this.forceDirect,
      allowBadCertificates: allowBadCertificates ?? this.allowBadCertificates,
      enableLog: enableLog ?? this.enableLog,
      enableDohFallback: enableDohFallback ?? this.enableDohFallback,
      dohResolver: dohResolver ?? this.dohResolver,
    );
  }

  static NetworkConfig fromSettings({
    Duration connectTimeout = const Duration(seconds: 12),
    Duration receiveTimeout = const Duration(seconds: 12),
    Duration? sendTimeout,
  }) {
    final bool proxyEnable = GStorage.getSetting(SettingsKeys.proxyEnable);
    if (!proxyEnable) {
      return NetworkConfig(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
      );
    }

    final proxyUrl = GStorage.getSetting(SettingsKeys.proxyUrl);
    final parsed = ProxyUtils.parseProxyUrl(proxyUrl);
    if (parsed == null) {
      KazumiLogger().w('Proxy: 代理地址格式错误或为空');
      return NetworkConfig(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
      );
    }

    return NetworkConfig(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
      proxyHost: parsed.$1,
      proxyPort: parsed.$2,
      allowBadCertificates: true,
    );
  }
}
