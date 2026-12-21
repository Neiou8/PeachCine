# 桃匣 · PeachCine

**桃匣（PeachCine）** 是直连 [Peach](https://github.com/peach-mitao/peach) 媒体库服务的 Android 客户端。

## 快速连接

1. 打开桃匣，输入 Peach 服务端地址（例如 `192.168.0.2:8900`）。
2. 点击「测试连接」，按提示输入 Peach 访问口令或 API Token，保存后进入片库。

> 桃匣支持 HTTP 明文连接以便直连局域网。通过公网访问时请使用 HTTPS 或 VPN，避免 Token 明文传输。

## 构建

要求 Flutter 3.47 stable（Dart ≥ 3.10）及 JDK 17+。

```sh
flutter pub get
flutter build apk --release
```

## License

本项目采用 [AGPL-3.0-or-later](LICENSE) 许可，Copyright (C) 2026 The PeachCine contributors。参照并移植自 [peach-mitao/peach](https://github.com/peach-mitao/peach)（AGPL-3.0-or-later）。

桃匣PeachCine仅用于管理个人影视，不提供影片资源或付费内容访问权。
