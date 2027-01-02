<div align="center">
  <img src="icon/peachcine_icon.png" width="88" alt="PeachCine · 桃匣" />
  <h1>PeachCine · 桃匣</h1>
  <p><b>专为自托管 Peach 打造的 Android 原生影音客户端</b></p>
  <p>A dedicated Android cinema client for your self-hosted <a href="https://github.com/peach-mitao/peach">Peach</a> media server.</p>
  <p>
    <img src="https://img.shields.io/badge/Android-8.0%2B-C85A6E?style=flat-square" alt="Android 8.0+" />
    <img src="https://img.shields.io/badge/Player-Media3%20ExoPlayer-1F2937?style=flat-square" alt="Media3 ExoPlayer" />
    <img src="https://img.shields.io/badge/License-AGPL--3.0-8C3B4A?style=flat-square" alt="AGPL-3.0" />
  </p>
</div>

---

## 简介

**PeachCine（桃匣）** 直接连接部署在你自己 NAS 或内网主机上的 [Peach](https://github.com/peach-mitao/peach) 服务，把馆藏浏览、原生硬件解码播放与跨端观影记录整合进一个克制、顺手的 Android 应用中：

- **顺手的移动端观影体验**：基于 Android Media3 ExoPlayer，硬件直放 4K 与高清片源，支持画中画、后台播放、全屏锁屏与自定义快进步长。
- **克制的访问边界**：默认只读浏览，绝不触碰 NAS 原始媒体文件、回收站或服务端配置；个人观影状态同步默认关闭，开启后也只走严格接口白名单。
- **自己的服务，自己掌控**：没有账号体系、没有统计埋点，也没有未经确认的后台外网请求。

---

## 主要特性

### 片库与发现
- **首页工作台**：聚合「继续观看」、本机历史与「随便看」不重复推荐，打开就能接着看。
- **多形态浏览**：支持横版 / 竖版 / 紧凑布局切换，按标签、演职员、出品方与多维条件快速筛选。
- **馆藏与观看统计**：汇总片库分布及真实观看时长、播放次数与进度数据。

### 原生播放与字幕
- **硬件解码管道**：默认启用系统硬件解码，兼容 HTTP/HTTPS Range 直放与 HLS 流，支持音轨切换、画面比例调节、倍速、全屏锁屏与画中画（PiP）。
- **进度条预览与推荐**：拖动进度条或画面横向滑动快进时悬浮展示缩略图预览（兼容服务端时间轴预览与九宫格回退），并提供相关作品推荐。
- **完整字幕体验**：支持内嵌字幕、外挂字幕与在线字幕搜索，提供时间轴偏移微调并记忆各片字幕偏好。

### 人物、动态与在线目录
- **人物聚合与在线片单**：人物主页支持在「馆藏作品」与「在线作品」间切换，可查看库外作品元数据与预览画廊。
- **隔离预告片预览**：支持按需播放库外作品预告片，独立于正片播放记录，不污染续播进度与观影统计。
- **动态追踪**：支持按已关注人物快速筛选最新作品，并可切换查看「关注更新」。

### 远程连接、双向同步与隐私保护
- **局域网与 HTTPS 远程访问**：支持局域网 HTTP 与受信任 CA 证书的 HTTPS 域名连接，并可配置备用地址实现内外网一键切换（主/备源各自独立保存凭据并在切换时自动隔离本地状态）。
- **可选双向同步**：在设置中手动开启「同步观影记录到 Peach」后，可同步续播进度、播放次数、真实观看时长、已看 / 不喜欢 / 喜欢 / 5 星评分、稍后再看、想看清单以及字幕选择与偏移；离线或服务端返回 `409` 只读时自动降级到本机 SQLite。
- **隐私与本机防护**：Token 存放于 Android 系统安全存储，支持生物识别应用锁与防截屏安全模式。
- **可控的应用更新**：支持检测当前 Peach 服务端版本；应用自身仅在「设置 → 关于 → 检查更新」手动点击时查询 GitHub Release，校验 SHA-256 后调起系统安装器完成覆盖升级。

---

## 快速上手

1. 前往 [**Releases**](https://github.com/Neiou8/PeachCine/releases) 下载最新安装包 `PeachCine-v<版本>-android.apk` 并安装（需 Android 8.0+）。
2. 打开 PeachCine，填写你的 Peach 服务地址（例如局域网 `192.168.0.2:8900` 或反代后的 `https://peach.example.com`）。
3. 点击「测试连接」，按提示输入访问口令或 API Token，保存后即可浏览与播放。

> [!NOTE]
> 公网访问请务必使用配置了受信任公共 CA 证书的 HTTPS 域名；HTTP 明文连接仅适用于可信局域网或可信 VPN（如 WireGuard / Tailscale）环境。

---

## 安全与权限说明

- **同源凭据隔离**：访问 Token 仅通过请求头发送至当前已连接的 Peach 服务端，不进入日志或 URL，且禁止跨源重定向与 HTTPS→HTTP 协议降级。
- **写入白名单**：同步开关关闭时零写入；开启后仅允许提交个人观影状态（续播、字幕记忆、播放/观看活动、评价反馈、喜欢、稍后再看、想看清单），禁止任何文件整理、删除、批量处置或系统配置修改请求。

---

## 从源码构建

环境要求：Flutter `3.47+`（Dart `3.10+`）、JDK `17+`、Android SDK。

```bash
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release
```

---

## 开源许可与声明

- 本项目遵循 [AGPL-3.0-or-later](LICENSE) 协议开源，Copyright (C) 2026 The PeachCine contributors。
- 参照并适配自 [peach-mitao/peach](https://github.com/peach-mitao/peach)（AGPL-3.0-or-later）。
- PeachCine 仅用于管理与播放个人自建影音库，不提供任何影视资源或付费内容访问权。
