import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// The proxy the operating system tells programs to use for the web.
///
/// Dart's [HttpClient] ignores it: on Windows a proxy app such as Clash sets
/// the "Internet Options" proxy (stored per user in the registry), which only
/// WinINet-based programs follow. Requests to services that are blocked
/// without it would otherwise simply time out.
abstract final class SystemProxy {
  static const _ttl = Duration(seconds: 20);
  static ({DateTime at, _OsProxy? proxy})? _cached;

  /// A [HttpClient.findProxy] directive for [uri]: `PROXY host:port; DIRECT`
  /// or `DIRECT`. Environment variables (`https_proxy` …) come first, as
  /// command-line tools treat them.
  static String directiveFor(Uri uri, {Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    if (_hasProxyVariable(env)) return HttpClient.findProxyFromEnvironment(uri, environment: env);
    if (!Platform.isWindows && !Platform.isMacOS) return 'DIRECT';
    final now = DateTime.now();
    final cached = _cached;
    final proxy = cached != null && now.difference(cached.at) < _ttl
        ? cached.proxy
        : (Platform.isWindows ? _readWindows() : _readMacOS());
    _cached = (at: now, proxy: proxy);
    return proxy?.directiveFor(uri) ?? 'DIRECT';
  }

  /// What the system proxy is, for settings (null when there is none).
  static String? describe() {
    final env = Platform.environment;
    for (final name in const ['https_proxy', 'HTTPS_PROXY', 'http_proxy', 'HTTP_PROXY', 'all_proxy', 'ALL_PROXY']) {
      final value = env[name];
      if (value != null && value.trim().isNotEmpty) return value.trim();
    }
    if (!Platform.isWindows && !Platform.isMacOS) return null;
    final proxy = Platform.isWindows ? _readWindows() : _readMacOS();
    _cached = (at: DateTime.now(), proxy: proxy);
    return proxy?.https ?? proxy?.http;
  }

  static bool _hasProxyVariable(Map<String, String> env) => const [
    'https_proxy',
    'HTTPS_PROXY',
    'http_proxy',
    'HTTP_PROXY',
  ].any((name) => (env[name] ?? '').trim().isNotEmpty);

  /// For tests: parses the two registry values Windows keeps.
  static String windowsDirective(Uri uri, {required String server, String bypass = ''}) =>
      _OsProxy.parseWindows(server, bypass)?.directiveFor(uri) ?? 'DIRECT';

  /// For tests: parses macOS `scutil --proxy` output.
  static String macosDirective(Uri uri, {required String scutilOutput}) =>
      _OsProxy.parseMacOS(scutilOutput)?.directiveFor(uri) ?? 'DIRECT';

  static _OsProxy? _readWindows() {
    try {
      const key = r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
      if (_Registry.dword(key, 'ProxyEnable') != 1) return null;
      final server = _Registry.string(key, 'ProxyServer');
      if (server == null || server.trim().isEmpty) return null;
      return _OsProxy.parseWindows(server, _Registry.string(key, 'ProxyOverride') ?? '');
    } catch (_) {
      return null;
    }
  }

  static _OsProxy? _readMacOS() {
    try {
      final res = Process.runSync('/usr/sbin/scutil', const ['--proxy']);
      if (res.exitCode != 0) return null;
      return _OsProxy.parseMacOS(res.stdout?.toString() ?? '');
    } catch (_) {
      return null;
    }
  }
}

class _OsProxy {
  _OsProxy(this.http, this.https, this.bypass);

  final String? http, https;
  final List<String> bypass;

  /// `ProxyServer` is either `host:port` for every protocol or
  /// `http=host:port;https=host:port;socks=…`. SOCKS alone cannot be used.
  static _OsProxy? parseWindows(String server, String override) {
    String? http, https, any;
    for (final part in server.split(';')) {
      final entry = part.trim();
      if (entry.isEmpty) continue;
      final eq = entry.indexOf('=');
      if (eq < 0) {
        any ??= _hostPort(entry);
        continue;
      }
      final scheme = entry.substring(0, eq).trim().toLowerCase();
      final address = _hostPort(entry.substring(eq + 1));
      if (scheme == 'http') http = address;
      if (scheme == 'https') https = address;
    }
    http ??= any;
    https ??= any ?? http;
    if (http == null && https == null) return null;
    final bypass = [
      for (final rule in override.split(';'))
        if (rule.trim().isNotEmpty) rule.trim().toLowerCase(),
    ];
    return _OsProxy(http, https, bypass);
  }

  /// Parses `scutil --proxy` dictionary output on macOS (e.g. set by FlClash,
  /// ClashX, Surge, or System Settings → Network → Proxies).
  static _OsProxy? parseMacOS(String text) {
    final fields = <String, String>{};
    final bypass = <String>[];
    var inExceptions = false;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (inExceptions) {
        if (line == '}') {
          inExceptions = false;
          continue;
        }
        final sep = line.indexOf(' : ');
        final entry = (sep >= 0 ? line.substring(sep + 3) : line).trim().toLowerCase();
        if (entry.isNotEmpty) bypass.add(entry);
        continue;
      }
      if (line.startsWith('ExceptionsList') && line.endsWith('{')) {
        inExceptions = true;
        continue;
      }
      final sep = line.indexOf(' : ');
      if (sep > 0) {
        fields[line.substring(0, sep).trim()] = line.substring(sep + 3).trim();
      }
    }
    String? endpoint(String enableKey, String hostKey, String portKey) {
      if (fields[enableKey] != '1') return null;
      final host = fields[hostKey];
      final port = fields[portKey];
      if (host == null || host.isEmpty) return null;
      return (port != null && port.isNotEmpty) ? '$host:$port' : host;
    }

    final http = endpoint('HTTPEnable', 'HTTPProxy', 'HTTPPort');
    final https = endpoint('HTTPSEnable', 'HTTPSProxy', 'HTTPSPort') ?? http;
    if (http == null && https == null) return null;
    if (fields['ExcludeSimpleHostnames'] == '1' && !bypass.contains('<local>')) {
      bypass.add('<local>');
    }
    return _OsProxy(http, https, bypass);
  }

  static String? _hostPort(String value) {
    var v = value.trim();
    final scheme = v.indexOf('://');
    if (scheme >= 0) v = v.substring(scheme + 3);
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v.isEmpty ? null : v;
  }

  String directiveFor(Uri uri) {
    final host = uri.host.toLowerCase();
    if (_bypassed(host)) return 'DIRECT';
    final proxy = uri.scheme == 'https' ? https : http;
    return proxy == null ? 'DIRECT' : 'PROXY $proxy; DIRECT';
  }

  bool _bypassed(String host) {
    for (final rule in bypass) {
      if (rule == '<local>') {
        if (!host.contains('.') || host == '127.0.0.1' || host == '::1') return true;
        continue;
      }
      final pattern = RegExp('^${RegExp.escape(rule).replaceAll(r'\*', '.*')}\$');
      if (pattern.hasMatch(host)) return true;
    }
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }
}

/// Just enough of advapi32 to read two values under HKEY_CURRENT_USER.
abstract final class _Registry {
  // HKEY_CURRENT_USER is ((HKEY)(ULONG_PTR)((LONG)0x80000001)): sign-extended.
  static const int _hkeyCurrentUser = -0x7FFFFFFF;
  static const int _rrfRtRegDword = 0x00000010;
  static const int _rrfRtRegSz = 0x00000002;

  static final _getValue = DynamicLibrary.open('advapi32.dll')
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>),
        int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Uint32>, Pointer<Void>, Pointer<Uint32>)
      >('RegGetValueW');

  static int? dword(String key, String value) => using((arena) {
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = sizeOf<Uint32>();
    final status = _getValue(
      _hkeyCurrentUser,
      key.toNativeUtf16(allocator: arena),
      value.toNativeUtf16(allocator: arena),
      _rrfRtRegDword,
      nullptr,
      data.cast(),
      size,
    );
    return status == 0 ? data.value : null;
  });

  static String? string(String key, String value) => using((arena) {
    final subKey = key.toNativeUtf16(allocator: arena), name = value.toNativeUtf16(allocator: arena);
    final size = arena<Uint32>();
    if (_getValue(_hkeyCurrentUser, subKey, name, _rrfRtRegSz, nullptr, nullptr, size) != 0) return null;
    if (size.value == 0) return '';
    final buffer = arena<Uint8>(size.value + 2);
    if (_getValue(_hkeyCurrentUser, subKey, name, _rrfRtRegSz, nullptr, buffer.cast(), size) != 0) return null;
    return buffer.cast<Utf16>().toDartString();
  });
}
