class ServerAddress {
  const ServerAddress(this.host, this.port);
  final String host;
  final int port;

  factory ServerAddress.parse(String input) {
    final value = input
        .trim()
        .replaceFirst(RegExp(r'^http://', caseSensitive: false), '')
        .replaceFirst(RegExp(r'/+$'), '');
    final pieces = value.split(':');
    final octets = pieces.first.split('.');
    if (pieces.length > 2 ||
        octets.length != 4 ||
        octets.any(
          (part) =>
              !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(part) ||
              int.parse(part) > 255,
        )) {
      throw const FormatException('请输入局域网 IPv4 地址，可在冒号后填写端口');
    }
    final ip = octets.map(int.parse).toList();
    final private =
        ip[0] == 10 ||
        (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) ||
        (ip[0] == 192 && ip[1] == 168) ||
        (ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127);
    if (!private) {
      throw const FormatException('请输入家庭 Wi-Fi 或 VPN 使用的私有 IPv4 地址');
    }
    final port = pieces.length == 1 ? 8900 : int.tryParse(pieces.last);
    if (port == null ||
        port < 1 ||
        port > 65535 ||
        (pieces.length == 2 && !RegExp(r'^[0-9]+$').hasMatch(pieces.last))) {
      throw const FormatException('端口必须是 1 到 65535 的整数');
    }
    return ServerAddress(octets.join('.'), port);
  }

  Uri get origin => Uri(scheme: 'http', host: host, port: port);
  String get display => '$host:$port';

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
}
