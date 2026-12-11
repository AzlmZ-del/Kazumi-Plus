import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/network/acceleration_mode.dart';
import 'package:kazumi/services/storage/storage.dart';

/// Rule repository mirrors use URL prefixes or path rewrites; unsupported URLs return null.
enum RulesMirror implements AccelerationMode {
  direct,
  gitcode,
  ghProxy,
  ghfast,
  ghProxyCom,
  ghProxyImciel,
  ghProxyNet,
  ghProxyCn,
  jsDelivr,
  jsDelivrGcore;

  /// Default to GitHub directly; the legacy enabled-by-default proxy returned persistent HTTP 500 errors.
  static RulesMirror get current =>
      values.asNameMap()[GStorage.getSetting(SettingsKeys.rulesMirror)] ??
      direct;

  @override
  String get label => switch (this) {
    ghProxy => 'gh-proxy',
    ghfast => 'ghfast',
    ghProxyCom => 'gh-proxy.com',
    ghProxyImciel => 'ghproxy.imciel',
    ghProxyNet => 'ghproxy.net',
    ghProxyCn => 'ghproxy.cn',
    jsDelivr => 'jsDelivr',
    jsDelivrGcore => 'jsDelivr Gcore',
    gitcode => 'GitCode',
    direct => 'GitHub',
  };

  @override
  String get description => switch (this) {
    ghProxy => '备用镜像',
    ghfast => '备用镜像',
    ghProxyCom => '备用镜像',
    ghProxyImciel => '备用镜像',
    ghProxyNet => '备用镜像',
    ghProxyCn => '备用镜像',
    jsDelivr => '国内镜像',
    jsDelivrGcore => '国内镜像',
    gitcode => '国内镜像',
    direct => '直连访问',
  };

  /// Allow slower mirrors 1–12 seconds to respond so probes report latency instead of false failures.
  Duration get probeTimeout => switch (this) {
    ghProxyCn => const Duration(seconds: 15),
    ghProxyNet => const Duration(seconds: 8),
    _ => const Duration(milliseconds: 1500),
  };

  /// Prefix mirrors prepend their base URL to the entire original URL.
  bool get _isPrefix => switch (this) {
    ghProxy ||
    ghfast ||
    ghProxyCom ||
    ghProxyImciel ||
    ghProxyNet ||
    ghProxyCn => true,
    _ => false,
  };

  /// Prefix for raw URLs outside [map]'s repositories; null for path mirrors and direct access.
  String? get prefixOrNull => _isPrefix && _prefix.isNotEmpty ? _prefix : null;

  /// Path mirrors accept GitHub raw URLs and rearrange their path segments.
  bool get _isJsDelivr => this == jsDelivr || this == jsDelivrGcore;

  /// GitCode only mirrors the official repository, not personal repositories.
  bool get mirrorsOnlyOfficial => this == gitcode;

  /// Match this mirror's own URL prefix so fallback latency is not attributed to it.
  bool appliesTo(String url) {
    final mapped = map(url);
    if (mapped == null) {
      return false;
    }
    if (_isPrefix) {
      return mapped.startsWith(_prefix);
    }
    if (_isJsDelivr) {
      return mapped.startsWith(_jsDelivrBase);
    }
    return mapped.startsWith(ApiEndpoints.gitcodeMirror);
  }

  String get _prefix => switch (this) {
    ghProxy => ApiEndpoints.ghProxyMirror,
    ghfast => ApiEndpoints.ghfastMirror,
    ghProxyCom => ApiEndpoints.ghProxyComMirror,
    ghProxyImciel => ApiEndpoints.ghProxyImcielMirror,
    ghProxyNet => ApiEndpoints.ghProxyNetMirror,
    ghProxyCn => ApiEndpoints.ghProxyCnMirror,
    _ => '',
  };

  String get _jsDelivrBase => this == jsDelivrGcore
      ? ApiEndpoints.jsDelivrGcoreMirror
      : ApiEndpoints.jsDelivrMirror;

  String? mapGithubRaw(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'raw.githubusercontent.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.length < 4 ||
        uri.pathSegments.any((part) => part.isEmpty)) {
      return null;
    }
    if (this == direct) return null;
    if (_isPrefix) return '$_prefix$url';
    if (_isJsDelivr) return _mapJsDelivr(url);
    // GitCode hosts only the official rules repository.
    return map(url) ?? '${ApiEndpoints.ghProxyMirror}$url';
  }

  /// Rewrite [url] for this mirror, or return null when unnecessary or unsupported.
  String? map(String url) {
    final official = url.startsWith(ApiEndpoints.pluginShop);
    final personal = url.startsWith(ApiEndpoints.personalPluginShop);
    if (!official && !personal) {
      return null;
    }
    if (this == direct) {
      return null;
    }
    if (_isPrefix) {
      return '$_prefix$url';
    }
    if (_isJsDelivr) {
      return _mapJsDelivr(url);
    }
    // Use GitCode for the official repository and gh-proxy otherwise.
    return official
        ? '${ApiEndpoints.gitcodeMirror}'
              '${url.substring(ApiEndpoints.pluginShop.length)}'
        : '${ApiEndpoints.ghProxyMirror}$url';
  }

  /// Strip only the raw host prefix to preserve owner/repo/ref for jsDelivr's gh/owner/repo@ref/path.
  String? _mapJsDelivr(String url) {
    const rawPrefix = ApiEndpoints.githubRawPrefix;
    if (!url.startsWith(rawPrefix)) {
      return null;
    }
    final segments = url.substring(rawPrefix.length).split('/');
    // A valid raw path needs at least owner/repo/ref/path.
    if (segments.length < 4) {
      return null;
    }
    final owner = segments[0];
    final repo = segments[1];
    final ref = segments[2];
    final rest = segments.skip(3).join('/');
    return '$_jsDelivrBase$owner/$repo@$ref/$rest';
  }
}
