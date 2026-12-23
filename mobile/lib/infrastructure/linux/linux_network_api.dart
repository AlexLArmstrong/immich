import 'dart:async';
import 'dart:convert';
import 'dart:io' hide WebSocket;
import 'dart:io' as io show WebSocket;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:immich_mobile/platform/network_api.g.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:web_socket/io_web_socket.dart';
import 'package:web_socket/web_socket.dart';

class LinuxNetworkApi extends NetworkApi {
  LinuxNetworkApi._();

  static final LinuxNetworkApi instance = LinuxNetworkApi._();

  static const _authCookies = {'immich_access_token', 'immich_is_authenticated', 'immich_auth_type'};
  static const _httpOnlyAuthCookies = {'immich_access_token', 'immich_auth_type'};
  static const _cookieExpiry = Duration(days: 400);
  static const _stateFile = 'network_state.json';
  static const _certFile = 'client_cert.p12';

  final _log = Logger('LinuxNetworkApi');

  Directory? _dir;
  Future<void>? _initializing;
  String _userAgent = 'immich-linux';
  Map<String, String> _headers = const {};
  List<Uri> _serverUrls = const [];
  final List<_StoredCookie> _cookies = [];
  ({Uint8List data, String password})? _cert;
  _LinuxClient? _client;

  Future<void> ensureInitialized() => _initializing ??= _init();

  Future<void> _init() async {
    _dir = await getApplicationSupportDirectory();
    try {
      final info = await PackageInfo.fromPlatform();
      _userAgent = 'immich-linux/${info.version}';
    } catch (e) {
      _log.warning('Could not read package info for the user agent', e);
    }
    await _restore();
    _rebuildClient();
    _log.info(
      'Initialized: ${_serverUrls.length} server url(s), ${_headers.length} custom header(s), '
      '${_cookies.length} cookie(s), mTLS: ${_cert != null}',
    );
  }

  http.Client get client {
    final client = _client;
    if (client == null) {
      throw StateError('LinuxNetworkApi.ensureInitialized() has not completed');
    }
    return client;
  }

  Future<WebSocket> connectWebSocket(Uri uri, {Iterable<String>? protocols}) async {
    final headers = _headersFor(uri);
    // ignore: close_sinks
    final socket = await io.WebSocket.connect(
      uri.toString(),
      protocols: protocols,
      headers: headers,
      customClient: _newHttpClient(),
    );
    return IOWebSocket.fromWebSocket(socket);
  }

  Map<String, String> headersFor(Uri url) => _headersFor(url);

  @override
  Future<void> addCertificate(ClientCertData clientData) async {
    await ensureInitialized();
    _newSecurityContext((data: clientData.data, password: clientData.password));
    _cert = (data: clientData.data, password: clientData.password);
    await _persistCert();
    _rebuildClient();
  }

  @override
  Future<void> selectCertificate(ClientCertPrompt promptText) {
    throw PlatformException(
      code: 'unsupported',
      message: 'Selecting a client certificate is not supported on Linux yet',
    );
  }

  @override
  Future<void> removeCertificate() async {
    await ensureInitialized();
    _cert = null;
    await _persistCert();
    _rebuildClient();
  }

  @override
  Future<bool> hasCertificate() async {
    await ensureInitialized();
    return _cert != null;
  }

  @override
  Future<int> getClientPointer() =>
      throw UnsupportedError('Linux has no native HTTP client; use LinuxNetworkApi.client');

  @override
  Future<void> setRequestHeaders(Map<String, String> headers, List<String> serverUrls, String? token) async {
    await ensureInitialized();
    _headers = Map.unmodifiable(headers);
    final urls = serverUrls.map(Uri.tryParse).nonNulls.where((u) => u.host.isNotEmpty).toList();
    final hostsChanged = !listEquals(urls.map((u) => u.host).toList(), _serverUrls.map((u) => u.host).toList());
    _serverUrls = urls;
    if (token != null && urls.isNotEmpty) {
      final expiresAt = DateTime.now().add(_cookieExpiry);
      final url = urls.first;
      _saveCookies(url, [
        _StoredCookie.auth('immich_access_token', token, url, expiresAt),
        _StoredCookie.auth('immich_is_authenticated', 'true', url, expiresAt),
        _StoredCookie.auth('immich_auth_type', 'password', url, expiresAt),
      ]);
    } else if (hostsChanged) {
      _syncAuthCookies();
    }
    await _persistState();
  }

  @override
  Future<void> clearCookies() async {
    await ensureInitialized();
    _cookies.clear();
    await _persistState();
  }

  @override
  Future<String> getAppGroupId() async => 'app.alextran.immich';

  HttpClient _newHttpClient() {
    final cert = _cert;
    return HttpClient(context: cert == null ? null : _newSecurityContext(cert))
      ..userAgent = _userAgent
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(minutes: 5)
      ..maxConnectionsPerHost = 64;
  }

  SecurityContext _newSecurityContext(({Uint8List data, String password}) cert) =>
      SecurityContext(withTrustedRoots: true)
        ..useCertificateChainBytes(cert.data, password: cert.password)
        ..usePrivateKeyBytes(cert.data, password: cert.password);

  void _rebuildClient() {
    final previous = _client;
    _client = _LinuxClient(this, IOClient(_newHttpClient()));
    if (previous != null) {
      Timer(const Duration(minutes: 1), previous.inner.close);
    }
  }

  Map<String, String> _headersFor(Uri url) {
    final result = <String, String>{..._headers};
    final cookie = _cookieHeaderFor(url);
    if (cookie != null) {
      result[HttpHeaders.cookieHeader] = cookie;
    }
    if (url.userInfo.isNotEmpty) {
      result[HttpHeaders.authorizationHeader] = 'Basic ${base64Encode(utf8.encode(Uri.decodeComponent(url.userInfo)))}';
    }
    return result;
  }

  String? _cookieHeaderFor(Uri url) {
    final now = DateTime.now();
    final expired = _cookies.where((c) => c.expiresAt.isBefore(now)).toList();
    if (expired.isNotEmpty) {
      _cookies.removeWhere(expired.contains);
      _syncAuthCookies();
      unawaited(_persistState());
    }
    final matching = _cookies.where((c) => c.matches(url));
    if (matching.isEmpty) {
      return null;
    }
    return matching.map((c) => '${c.name}=${c.value}').join('; ');
  }

  void _onResponse(Uri url, List<String> setCookieHeaders) {
    if (setCookieHeaders.isEmpty) {
      return;
    }
    final parsed = <_StoredCookie>[];
    for (final header in setCookieHeaders) {
      try {
        parsed.add(_StoredCookie.fromSetCookie(Cookie.fromSetCookieValue(header), url));
      } catch (e) {
        _log.fine('Ignoring malformed Set-Cookie header from ${url.host}', e);
      }
    }
    if (parsed.isNotEmpty && _saveCookies(url, parsed)) {
      unawaited(_persistState());
    }
  }

  bool _saveCookies(Uri url, List<_StoredCookie> cookies) {
    final changed = cookies.any((n) => !_cookies.any((e) => e.sameIdentity(n) && e.value == n.value));
    _cookies.removeWhere((e) => cookies.any(e.sameIdentity));
    final now = DateTime.now();
    _cookies.addAll(cookies.where((c) => c.expiresAt.isAfter(now)));
    final synced = _serverUrls.any((u) => u.host == url.host) && _syncAuthCookies();
    return changed || synced;
  }

  bool _syncAuthCookies() {
    final hosts = _serverUrls.map((u) => u.host).toSet();
    final now = DateTime.now();
    final sources = <String, _StoredCookie>{
      for (final c in _cookies)
        if (_authCookies.contains(c.name) && hosts.contains(c.domain) && c.expiresAt.isAfter(now)) c.name: c,
    };
    if (sources.isEmpty) {
      final before = _cookies.length;
      _cookies.removeWhere((c) => _authCookies.contains(c.name) && hosts.contains(c.domain));
      return _cookies.length != before;
    }
    var changed = false;
    for (final url in _serverUrls) {
      for (final source in sources.values) {
        if (_cookies.any((c) => c.name == source.name && c.domain == url.host && c.value == source.value)) {
          continue;
        }
        _cookies.removeWhere((c) => c.name == source.name && c.domain == url.host);
        _cookies.add(_StoredCookie.auth(source.name, source.value, url, source.expiresAt));
        changed = true;
      }
    }
    return changed;
  }

  File get _state => File(p.join(_dir!.path, _stateFile));
  File get _certPath => File(p.join(_dir!.path, _certFile));
  File get _certPasswordPath => File(p.join(_dir!.path, '$_certFile.password'));

  Future<void> _restore() async {
    try {
      if (_state.existsSync()) {
        final json = jsonDecode(await _state.readAsString()) as Map<String, dynamic>;
        _headers = Map.unmodifiable((json['headers'] as Map? ?? {}).cast<String, String>());
        _serverUrls = (json['serverUrls'] as List? ?? []).cast<String>().map(Uri.parse).toList();
        _cookies
          ..clear()
          ..addAll((json['cookies'] as List? ?? []).cast<Map<String, dynamic>>().map(_StoredCookie.fromJson));
      }
    } catch (e, stack) {
      _log.warning('Discarding unreadable network state', e, stack);
      _cookies.clear();
    }
    try {
      if (_certPath.existsSync() && _certPasswordPath.existsSync()) {
        final cert = (data: await _certPath.readAsBytes(), password: await _certPasswordPath.readAsString());
        _newSecurityContext(cert);
        _cert = cert;
      }
    } catch (e, stack) {
      _log.severe('Stored client certificate could not be loaded, ignoring it', e, stack);
    }
  }

  Future<void> _writes = Future.value();

  Future<void> _persistState() async {
    if (_dir == null) {
      return;
    }
    final json = jsonEncode({
      'headers': _headers,
      'serverUrls': _serverUrls.map((u) => u.toString()).toList(),
      'cookies': _cookies.map((c) => c.toJson()).toList(),
    });
    await _writePrivate(_state, utf8.encode(json));
  }

  Future<void> _persistCert() async {
    final cert = _cert;
    if (cert == null) {
      for (final file in [_certPath, _certPasswordPath]) {
        if (file.existsSync()) {
          await file.delete();
        }
      }
      return;
    }
    await _writePrivate(_certPath, cert.data);
    await _writePrivate(_certPasswordPath, utf8.encode(cert.password));
  }

  Future<void> _writePrivate(File file, List<int> bytes) {
    final write = _writes.then((_) => _writePrivateNow(file, bytes));
    _writes = write.then<void>((_) {}, onError: (Object e) => _log.warning('Could not save ${file.path}', e));
    return write;
  }

  Future<void> _writePrivateNow(File file, List<int> bytes) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await Process.run('chmod', ['600', tmp.path]);
    await tmp.rename(file.path);
  }
}

class _LinuxClient extends http.BaseClient {
  final LinuxNetworkApi _api;
  final IOClient inner;

  _LinuxClient(this._api, this.inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    for (final MapEntry(:key, :value) in _api._headersFor(request.url).entries) {
      request.headers.putIfAbsent(key, () => value);
    }
    final response = await inner.send(request);
    _api._onResponse(request.url, _splitSetCookie(response.headers['set-cookie']));
    return response;
  }

  @override
  void close() {}

  static List<String> _splitSetCookie(String? value) {
    if (value == null || value.isEmpty) {
      return const [];
    }
    return value.split(RegExp(r',(?=\s*[^;,=\s]+=)')).map((s) => s.trim()).toList();
  }
}

class _StoredCookie {
  final String name;
  final String value;
  final String domain;
  final String path;
  final DateTime expiresAt;
  final bool secure;
  final bool httpOnly;
  final bool hostOnly;

  const _StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.expiresAt,
    required this.secure,
    required this.httpOnly,
    required this.hostOnly,
  });

  factory _StoredCookie.auth(String name, String value, Uri url, DateTime expiresAt) => _StoredCookie(
    name: name,
    value: value,
    domain: url.host,
    path: '/',
    expiresAt: expiresAt,
    secure: url.scheme == 'https',
    httpOnly: LinuxNetworkApi._httpOnlyAuthCookies.contains(name),
    hostOnly: true,
  );

  factory _StoredCookie.fromSetCookie(Cookie cookie, Uri url) {
    final domain = cookie.domain?.replaceFirst(RegExp(r'^\.'), '');
    final DateTime expiresAt;
    if (cookie.maxAge != null) {
      expiresAt = DateTime.now().add(Duration(seconds: cookie.maxAge!));
    } else {
      expiresAt = cookie.expires ?? DateTime.now().add(LinuxNetworkApi._cookieExpiry);
    }
    return _StoredCookie(
      name: cookie.name,
      value: cookie.value,
      domain: domain ?? url.host,
      path: cookie.path ?? '/',
      expiresAt: expiresAt,
      secure: cookie.secure,
      httpOnly: cookie.httpOnly,
      hostOnly: domain == null,
    );
  }

  factory _StoredCookie.fromJson(Map<String, dynamic> json) => _StoredCookie(
    name: json['name'] as String,
    value: json['value'] as String,
    domain: json['domain'] as String,
    path: json['path'] as String,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(json['expiresAt'] as int),
    secure: json['secure'] as bool,
    httpOnly: json['httpOnly'] as bool,
    hostOnly: json['hostOnly'] as bool,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'expiresAt': expiresAt.millisecondsSinceEpoch,
    'secure': secure,
    'httpOnly': httpOnly,
    'hostOnly': hostOnly,
  };

  bool sameIdentity(_StoredCookie other) => name == other.name && domain == other.domain && path == other.path;

  bool matches(Uri url) {
    final host = url.host;
    final domainMatches = hostOnly ? host == domain : host == domain || host.endsWith('.$domain');
    if (!domainMatches) {
      return false;
    }
    if (secure && url.scheme != 'https' && url.scheme != 'wss') {
      return false;
    }
    final requestPath = url.path.isEmpty ? '/' : url.path;
    return requestPath == path || requestPath.startsWith(path.endsWith('/') ? path : '$path/');
  }
}
