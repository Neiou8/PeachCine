class ServerAddress {
  const ServerAddress(this.host, this.port, {this.scheme = 'http'});

  final String host;
  final int port;
  final String scheme;

  bool get isHttps => scheme == 'https';

  static final _ipv4Octet = RegExp(r'^(0|[1-9][0-9]{0,2})$');
  static final _portPattern = RegExp(r'^[0-9]+$');
  static final _domainLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _numericOnly = RegExp(r'^[0-9]+$');

  static bool _isPrivateIpv4(List<int> ip) {
    return ip[0] == 10 ||
        (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) ||
        (ip[0] == 192 && ip[1] == 168) ||
        (ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127);
  }

  static List<int>? _parseIpv4(String host) {
    final octets = host.split('.');
    if (octets.length != 4) return null;
    final parsed = <int>[];
    for (final part in octets) {
      if (!_ipv4Octet.hasMatch(part)) return null;
      final n = int.parse(part);
      if (n > 255) return null;
      parsed.add(n);
    }
    return parsed;
  }

  static bool _isValidDomain(String host) {
    if (host.isEmpty || host.length > 253) return false;
    final labels = host.split('.');
    if (labels.length < 2) return false;
    if (_numericOnly.hasMatch(labels.last)) return false;
    for (final label in labels) {
      if (!_domainLabel.hasMatch(label)) return false;
    }
    return true;
  }

  factory ServerAddress.parse(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('请输入局域网 IPv4 地址或 HTTPS 域名');
    }
    for (final unit in trimmed.codeUnits) {
      if (unit <= 0x20 || unit == 0x7F) {
        throw const FormatException('服务器地址不能包含空格或控制字符');
      }
    }
    if (trimmed.contains('@') ||
        trimmed.contains('?') ||
        trimmed.contains('#') ||
        trimmed.contains('\\')) {
      throw const FormatException('服务器地址只能包含协议、主机名和端口');
    }

    String? explicitScheme;
    var rest = trimmed;
    final schemeIdx = trimmed.indexOf('://');
    if (schemeIdx >= 0) {
      final rawScheme = trimmed.substring(0, schemeIdx).toLowerCase();
      if (rawScheme != 'http' && rawScheme != 'https') {
        throw const FormatException('仅支持 http://（局域网/VPN）或 https:// 协议');
      }
      explicitScheme = rawScheme;
      rest = trimmed.substring(schemeIdx + 3);
    }

    rest = rest.replaceFirst(RegExp(r'/+$'), '');
    if (rest.isEmpty || rest.contains('/')) {
      throw const FormatException('服务器地址不能包含路径，请只填写域名或 IP 与端口');
    }

    final pieces = rest.split(':');
    if (pieces.length > 2) {
      throw const FormatException('服务器地址格式无效，请填写 IPv4 或域名（可在冒号后填写端口）');
    }
    final rawHost = pieces.first.toLowerCase();
    final ip = _parseIpv4(rawHost);

    late final String resolvedScheme;
    late final String resolvedHost;

    if (ip != null) {
      if (!_isPrivateIpv4(ip)) {
        throw const FormatException(
          '公网访问请使用 HTTPS 域名，明文 HTTP 仅支持局域网或 VPN 私有 IPv4',
        );
      }
      resolvedScheme = explicitScheme ?? 'http';
      resolvedHost = ip.join('.');
    } else if (_isValidDomain(rawHost)) {
      if (explicitScheme == 'http') {
        throw const FormatException(
          '域名连接必须使用 https://，明文 HTTP 仅支持局域网/VPN 私有 IPv4',
        );
      }
      resolvedScheme = 'https';
      resolvedHost = rawHost;
    } else {
      throw const FormatException(
        '请输入局域网私有 IPv4 地址，或完整的 HTTPS 域名（如 https://peach.example.com）',
      );
    }

    final defaultPort = resolvedScheme == 'https' ? 443 : 8900;
    final port = pieces.length == 1
        ? defaultPort
        : (_portPattern.hasMatch(pieces.last)
              ? int.tryParse(pieces.last)
              : null);
    if (port == null || port < 1 || port > 65535) {
      throw const FormatException('端口必须是 1 到 65535 的整数');
    }

    return ServerAddress(resolvedHost, port, scheme: resolvedScheme);
  }

  Uri get origin => Uri(scheme: scheme, host: host, port: port);

  /// 兼容旧版：HTTP 仍以 `host:port` 作为显示与主键；HTTPS 显式带 `https://` 前缀。
  String get display {
    if (isHttps) {
      return port == 443 ? 'https://$host' : 'https://$host:$port';
    }
    return '$host:$port';
  }

  String get canonicalUrl => isHttps
      ? (port == 443 ? 'https://$host' : 'https://$host:$port')
      : 'http://$host:$port';

  Uri resolve(String path) {
    final uri = Uri.parse(path);
    if (!path.startsWith('/') ||
        uri.hasAuthority ||
        uri.hasScheme ||
        uri.hasFragment ||
        path.contains('\\')) {
      throw const FormatException('服务器返回了无效的资源地址');
    }
    return origin.resolveUri(uri);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ServerAddress &&
          other.scheme == scheme &&
          other.host == host &&
          other.port == port;

  @override
  int get hashCode => Object.hash(scheme, host, port);

  @override
  String toString() => canonicalUrl;
}
