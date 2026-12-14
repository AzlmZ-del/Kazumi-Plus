<div align=center>

<h1>Kazumi Plus</h1>

<img src="assets/images/logo/logo_rounded.png" width=200></img>

<img src="https://img.shields.io/badge/Flutter-03A9F4?style=for-the-badge&logo=flutter&logoColor=white"></img>
<img src="https://img.shields.io/badge/Dart-00B4AB?style=for-the-badge&logo=Dart&logoColor=white"></img>
<img src="https://img.shields.io/badge/License-GPL--3.0-blue?style=for-the-badge"></img>

<p>基于 <a href="https://github.com/Predidit/Kazumi">Predidit/Kazumi</a> 的个人魔改版番剧采集与在线观看程序。</p>
</div>

> **这不是官方项目。** 与上游作者、官方仓库无关，也**没有向上游提 PR 的打算**。
> 改动全部由个人需求驱动，按自己手头的源和用法维护，不承诺功能通用性。

## 这是什么

上游 [Kazumi](https://github.com/Predidit/Kazumi) 是使用 Flutter 开发的番剧采集与在线观看程序，
支持基于 XPath 的网页规则和基于 JSON API 的规则，以及播放器、弹幕、Anime4K 超分、追番、
时间表、下载、跨设备同步、DLNA 投屏和 Syncplay 一起看等功能。
这个仓库在上游基础上继续修改规则、网络、同步、下载及界面，按个人需求维护。

应用显示名是 **Kazumi Plus**。Android 的 `applicationId` 为 `com.patch.kazumi`，
与官方版 `com.predidit.kazumi` 不冲突，**Android 上可以与官方版同时安装**。

配套的规则仓库在 [**AzlmZ-del/Kazumi-Plus-Rules**](https://github.com/AzlmZ-del/Kazumi-Plus-Rules)。

## 主要改动

以下按当前源码说明，部分改动可能尚未包含在最新安装包中，已发布内容请以对应 Release 的说明为准。

| 功能 | 说明 |
|---|---|
| **多规则仓库** | 可同时挂多个第三方仓库，规则条目记录来源；目录聚合、同名去重、按仓库地址路由下载，另有独立管理页 |
| **内置个人仓库** | 官方仓库与 `AzlmZ-del/Kazumi-Plus-Rules` 均内置，可关闭、不可删除；首次使用默认只启用个人仓库，官方仓库可手动开启 |
| **网络加速** | Bangumi 接口与图片各自选择直连 / ECH / 镜像；规则仓库选择 GitHub 直连或镜像，提供 gh-proxy、ghfast、jsDelivr、GitCode 等选项和延迟检测 |
| **规则登录与播放接口** | 规则可声明登录流程，本地保存凭据并缓存、复用登录令牌；可通过播放接口解析视频直链 |
| **详情页增强** | 剧集页签、已播出/未播出区分、剧集简介内联展开、独立剧集讨论页和内部浏览器 |
| **Bangumi** | R18 条目搜索、无中文名条目可选保留；部分评论请求在镜像失败时回退官方 ECH 通道，有权限要求的内容仍需有效账号授权 |
| **时间表增强** | 按放送时刻分组，显示平台档期与剧集标签；平台链接可在内部浏览器或系统浏览器中打开 |
| **下载增强** | 下载线路选择、从已有记录继续添加剧集；Android 可将已下载的本地 HLS 重封装为 MP4，并保留独立的弹幕缓存文件 |
| **同步与备份** | 扩展 Bangumi Token / 网页会话登录与追番冲突处理；WebDAV 可选同步历史、收藏、弹幕屏蔽词及备份账号信息，另有本地备份与恢复 |
| **独立 Android 包名** | Android 上与官方版并存安装 |

规则仓库的镜像改写只作用于两个内置仓库，第三方仓库按其配置地址访问。
GitCode 只镜像官方仓库，个人仓库在该选项下回退到 gh-proxy。

## 规则与兼容性

当前上游也支持 JSON API 规则与验证码配置。搜索和章节可分别选择 XPath / API，
也可混合使用；API 模式本身不要求使用本版。以下区分上游共有字段与本版扩展：

| 字段 | 用途 | 兼容性 |
|---|---|---|
| `searchMode` / `chapterMode` | 分别选择 `xpath` 或 `api` | 当前上游已支持 |
| `searchApiConfig` / `chapterApiConfig` | API 请求与响应字段映射 | 当前上游已支持 |
| `chapterApiConfig.episodePage` | 生成剧集播放页 URL 的模板 | 当前上游已支持 |
| `antiCrawlerConfig` | XPath 搜索的验证码配置 | 当前上游已支持 |
| `auth` | 登录请求、`tokenPath` 与令牌请求头 | 本版扩展 |
| `chapterApiConfig.play` | 将剧集入口解析为媒体直链的 API 配置 | 本版扩展 |

依赖 `auth` 或 `chapterApiConfig.play` 的规则需要本版；当前上游会忽略这些扩展，
重新保存或导出时也不会保留。配置 `play` 后会跳过 WebView，接口解析失败时不会自动回退到 WebView。
规则文件只描述登录流程，账号密码由用户在客户端填写。

## 安装

从本仓库的 [Releases](https://github.com/AzlmZ-del/Kazumi-Plus/releases) 下载，按设备选择：

| 平台 | 安装包 | 使用方式 |
|---|---|---|
| Android | **arm64-v8a APK** | 下载后安装；不提供其他 Android 架构的发布包 |
| Windows x64 | **MSIX / ZIP** | MSIX 安装使用；ZIP 需完整解压后运行 `KazumiPlus.exe`，保留同目录的依赖与资源 |

**设置 → 关于 → 检查更新** 读取本仓库的最新 Release，可下载安装包。
Android 会调用系统安装器，Windows MSIX 会打开安装包；ZIP 需退出应用后手动解压替换。
其他平台保留上游的构建配置，需自行构建，兼容性以实际构建与运行结果为准。

Linux 用户如需应用图标和系统托盘，请安装自行构建的 `.deb` 包。`.tar.gz` 仅供二次打包，直接解压运行可能缺少图标和托盘功能。

> Android 覆盖升级需要包名、签名一致，且版本码不低于已安装版本。
> 早期 debug 签名或使用不同密钥的自编译包，无法直接覆盖发布包，可能出现
> `INSTALL_FAILED_UPDATE_INCOMPATIBLE`。需要卸载时，请先备份数据。

## 构建

当前配置要求 **Flutter `>=3.50.3`**、Dart `>=3.10.0 <4.0.0`；可使用 Flutter 3.50.3
及其自带的 Dart。工具链准备见 [Flutter 官方文档](https://docs.flutter.dev/get-started/install)。
依赖还包含 GitHub 与原生构建资源，构建时需要相应的网络访问能力。

- Android：准备 Android SDK、JDK（Android 发布工作流使用 JDK 21），当前固定 NDK 为 `28.2.13676358`。
- Windows：在 Windows 上准备 Visual Studio 的“使用 C++ 的桌面开发”工作负载及 Windows SDK。

弹弹play 与 Bangumi 镜像接口的签名凭据通过以下四个 `--dart-define` 注入；
凭据读取代码使用 `String.fromEnvironment`，默认值为空。未提供凭据时，相关接口可能不可用。
Flutter 不会自动加载 `.env`；本机私有构建脚本未纳入版本库，公开构建请使用 Flutter 命令。

先在仓库根目录获取依赖：

```bash
flutter pub get
```

Android arm64 示例（以下为 Bash 的续行语法，将占位值换成自己的凭据）：

```bash
flutter build apk --release --split-per-abi --target-platform android-arm64 \
  --dart-define=DANDANAPI_APPID=YOUR_DANDAN_APPID \
  --dart-define=DANDANAPI_KEY=YOUR_DANDAN_KEY \
  --dart-define=KAZUMI_APPID=YOUR_MIRROR_APPID \
  --dart-define=KAZUMI_KEY=YOUR_MIRROR_KEY
```

产物为 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`。
Android 签名从本地 `android/key.properties` 读取，文件中的 `storeFile` 相对 `android/` 目录解析。
未配置时会使用 debug 密钥，即使指定 `--release` 也无法覆盖使用发布密钥签名的版本。

Windows x64 示例（PowerShell）：

```powershell
flutter build windows --release `
  --dart-define=DANDANAPI_APPID=YOUR_DANDAN_APPID `
  --dart-define=DANDANAPI_KEY=YOUR_DANDAN_KEY `
  --dart-define=KAZUMI_APPID=YOUR_MIRROR_APPID `
  --dart-define=KAZUMI_KEY=YOUR_MIRROR_KEY
```

产物位于 `build/windows/x64/runner/Release/`，分发时需保留整个目录。
如需生成 MSIX，可在 Windows 构建完成后运行 `dart run msix:create`；当前配置不自动签名，
生成可安装、可覆盖升级的 MSIX 还需配置相应的签名证书。

## 免责声明

本项目基于 GNU 通用许可证第 3 版（GPL-3.0）授权。**不提供任何视频内容**，
不内嵌视频文件、字幕或账号，规则只描述公开站点的搜索、章节与播放接口。

不保证适用性、可靠性或准确性。在法律允许的最大范围内，作者与贡献者不承担任何因使用
本软件而产生的直接、间接、偶然、特殊或后果性损害赔偿责任。

使用本项目需遵守所在地法律法规，不得进行任何侵犯第三方知识产权的行为。

## 致谢

图标来自 [Yuquanaaa](https://www.pixiv.net/users/66219277) 发表在
[Pixiv](https://www.pixiv.net/artworks/116666979) 上的作品，版权归原作者所有，
本项目已获授权使用。**该图标不是自由使用的**，未经原作者明确授权，任何人不得擅自使用、
复制、修改或分发。内嵌字体为 [Mi Sans](https://hyperos.mi.com/font/zh/details/sc/)，
由 [Xiaomi](https://www.mi.com/index.html) 开发并拥有版权。

上游生态里的这些项目撑起了本版绝大部分能力：[XpathSelector](https://github.com/simonkimi/xpath_selector)、
[弹弹play](https://www.dandanplay.com/)、[Bangumi](https://bangumi.tv/)、
[Anime4K](https://github.com/bloc97/Anime4K)、[SyncPlay](https://github.com/Syncplay/syncplay)、
[trace.moe](https://trace.moe)、[media-kit](https://github.com/media-kit/media-kit)、
[avbuild](https://github.com/wang-bin/avbuild)、[hive](https://github.com/isar/hive)，
以及 [上游所有贡献者](https://github.com/Predidit/Kazumi/graphs/contributors)。
