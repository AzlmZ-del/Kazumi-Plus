import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:kazumi/services/network/bangumi_image_url_rewriter.dart';
import 'package:kazumi/services/network/image_acceleration.dart';
import 'package:kazumi/services/network/image_file_response.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/constants.dart' show bangumiHTTPHeader;

class ImageFileService extends FileService {
  ImageFileService({
    required ImageAcceleration Function() acceleration,
    required http.Client Function() clientFactory,
    required FileService echService,
  }) : _acceleration = acceleration,
       _clientFactory = clientFactory,
       _echService = echService;

  final ImageAcceleration Function() _acceleration;
  final http.Client Function() _clientFactory;
  final FileService _echService;
  final _clients = <http.Client>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
  }

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    if (_closed) throw StateError('Image file service is closed');
    final mode = _acceleration();
    var source = Uri.parse(url);
    if (!BangumiImageUrlRewriter.isBangumiImage(source)) {
      return _fetch(source, headers);
    }
    final anonymous = _withoutToken(headers);
    if (!anonymous.keys.any((key) => key.toLowerCase() == 'user-agent')) {
      anonymous['user-agent'] = bangumiHTTPHeader['user-agent']!;
    }
    if (source.userInfo.isNotEmpty) {
      throw http.ClientException(
        'User info is not allowed in image URLs',
        source,
      );
    }
    final standardPort = source.port == (source.scheme == 'https' ? 443 : 80);
    if (!standardPort ||
        (source.host == 'lain.bgm.tv' && !source.path.startsWith('/pic/'))) {
      return _fetch(source, anonymous);
    }
    // Explicit HTTP :80 must not survive the HTTPS upgrade.
    source = source.replace(scheme: 'https', port: 443);
    final FileServiceResponse response;
    switch (mode) {
      case ImageAcceleration.direct:
        response = await _fetch(source, anonymous);
      case ImageAcceleration.ech:
        response = await _echService.get(source.toString(), headers: anonymous);
      case ImageAcceleration.mirror:
        response = await _fetch(
          BangumiImageUrlRewriter.rewrite(source),
          anonymous,
        );
    }
    return _retryWithToken(response, source, anonymous);
  }

  static Map<String, String> _withoutToken(Map<String, String>? headers) =>
      {...?headers}
        ..removeWhere((key, _) => key.toLowerCase() == 'authorization');

  Future<FileServiceResponse> _retryWithToken(
    FileServiceResponse response,
    Uri source,
    Map<String, String> headers,
  ) async {
    // Some restricted resources are hidden as 404; this is not proof of auth failure.
    if (!{401, 403, 404}.contains(response.statusCode)) return response;
    final token = GStorage.getSetting(SettingsKeys.bangumiAccessToken).trim();
    if (token.isEmpty || _closed) return response;
    try {
      final retry = await _fetch(source, {
        ...headers,
        'Authorization': 'Bearer $token',
      }, secureRedirects: true);
      return _canUse(retry.statusCode) ? retry : response;
    } on Exception {
      return response;
    }
  }

  static bool _canUse(int statusCode) =>
      statusCode == 200 || statusCode == 202 || statusCode == 304;

  Future<FileServiceResponse> _fetch(
    Uri uri,
    Map<String, String>? headers, {
    bool secureRedirects = false,
  }) async {
    final client = _clientFactory();
    _clients.add(client);
    late final http.StreamedResponse response;
    try {
      var target = uri;
      var requestHeaders = {...?headers};
      for (var redirects = 0; ; redirects++) {
        final request = http.Request('GET', target)
          ..followRedirects = !secureRedirects;
        request.headers.addAll(requestHeaders);
        final current = await client.send(request);
        final location = current.headers['location'];
        if (!secureRedirects || !current.isRedirect || location == null) {
          response = current;
          break;
        }
        await current.stream.listen(null).cancel();
        final next = target.resolve(location);
        if (redirects >= 5 ||
            next.scheme != 'https' ||
            next.port != 443 ||
            next.userInfo.isNotEmpty) {
          throw http.ClientException(
            'Unsafe or excessive image redirect',
            next,
          );
        }
        // Authentication belongs to the initial image endpoint only.
        requestHeaders = _withoutToken(requestHeaders);
        if (target.origin != next.origin) {
          requestHeaders.removeWhere(
            (key, _) => const {
              'cookie',
              'cookie2',
              'proxy-authorization',
              'proxy-authenticate',
              'www-authenticate',
              'host',
            }.contains(key.toLowerCase()),
          );
        }
        target = next;
      }
    } catch (_) {
      _release(client);
      rethrow;
    }
    return createImageFileResponse(
      response,
      contentLength: response.contentLength,
      onComplete: () => _release(client),
    );
  }

  void _release(http.Client client) {
    if (_clients.remove(client)) client.close();
  }
}
