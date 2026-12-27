<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/hero-dark.png">
    <img src=".github/assets/hero-light.png" alt="Signa — 开源 iPhone 与 iPad 本机 iOS IPA 签名工具" width="100%">
  </picture>
</p>

<h1 align="center">Signa — 开源 iPhone 本机 iOS IPA 签名工具</h1>

<p align="center">
  在 iPhone 与 iPad（iOS 17.0+）上直接使用任意 <code>.p12</code> 证书本机签名并侧载安装 <code>.ipa</code> 应用 —— 无需电脑、不依赖 <code>backloop.dev</code>、安装包零上传。
</p>

<p align="center">
  <a href="./README.md">English</a> · <strong>简体中文</strong> · <a href="./README_AR.md">العربية</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-1558BF?style=flat-square" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/License-GPL--3.0-2AA69A?style=flat-square" alt="License GPL-3.0">
  <img src="https://img.shields.io/badge/Languages-EN%20%C2%B7%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87%20%C2%B7%20%D8%A7%D9%84%D8%B9%D8%B1%D8%A8%D9%8A%D8%A9-3B4252?style=flat-square" alt="EN / 简体中文 / العربية">
</p>

> **还没有签名证书？** Signa 支持导入任意标准 `.p12` 与 `.mobileprovision` 证书；如果手头没有，可通过 [UDIDSign](https://udidsign.com/p12-certificate) 获取即买即发的设备绑定全权限 `.p12` 证书，支持在 Signa 内扫码或输入订单号一键同步。

---

## 为什么选择 Signa？

Signa 是一款开源的 iPhone 本机 IPA 签名工具（支持 **iOS 17.0+**），专注在精致界面、流畅速度与签名细节之间做好平衡。

- **精致的原生界面与交互** — 为现代 iOS 打造的原生 SwiftUI 设计，支持浅色与深色模式、下拉拉伸软件源头图、灵动岛与锁屏实时活动、五阶段签名震动反馈，并原生内置英文、简体中文与阿拉伯语（完整 RTL）。
- **流畅迅捷的本机签名与零上传安装** — 基于 `zsign`、OpenSSL 3 与 APFS 克隆实现高速本地签名；搭配轻量无状态 Cloudflare Worker（[`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)，MIT 协议）提供本机回环 OTA 安装，告别 `backloop.dev`，IPA 全程不离开手机，无需等待远程上传。
- **完全开源透明** — 客户端采用 GPL-3.0 全量开源，配套清单 Worker 采用 MIT 独立开源；`.p12` 私钥与密码仅保存在系统 Keychain，常用安装包目录直接接入 iOS「文件」App。
- **打磨到位的签名细节** — 自动识别全权限与通配符描述文件的能力差异，遇到含扩展组件（`.appex`）的应用时清晰给出处理选项；支持对称的 `.dylib` 注入与移除，并在调用系统安装前自动完成签名完整性自检。
- **兼容 AltStore 等主流社区软件源** — 默认预置可移除的 Signa 官方发布源（`https://udidsign.com/repo/signa.json`），同时兼容标准 HTTPS AltStore v2（以及 ESign / Feather / Scarlet）JSON 格式软件源，支持后台下载、历史版本选择与源内即时搜索。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/showcase-dark.png">
    <img src=".github/assets/showcase-light.png" alt="Signa iOS IPA 签名工具界面展示：应用库、支持扩展开关的签名页、带灵动岛的本机零上传安装与 AltStore v2 软件源" width="100%">
  </picture>
</p>

## 下载与安装

- **直接下载 IPA**：前往 [GitHub Releases](https://github.com/zwsn/Signa/releases) 获取最新版本，使用你的 `.p12` 证书签名安装。
- **官方软件源**：将 `https://udidsign.com/repo/signa.json` 添加到 AltStore、SideStore、Feather、ESign 或 Signa 中订阅更新（随 `v0.1.0` 发布上线）。
- **新手上手教程**：查看 [Signa 完整上手指南](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide)。

## 核心规格一览

| 项目 | 说明 |
| --- | --- |
| **支持平台** | iOS 17.0+（iPhone 与 iPad），无需越狱、无需电脑 |
| **签名引擎** | 本机 `zsign` + OpenSSL 3 + APFS 克隆 |
| **安装方式** | 本机回环（`127.0.0.1`）+ 无状态 Cloudflare Worker（约 `1 KB` 清单，IPA 零上传） |
| **证书兼容** | 任意标准 `.p12` + `.mobileprovision`（全权限与通配符描述文件） |
| **软件源格式** | 预置可移除官方源 + AltStore v2、ESign、Feather、Scarlet HTTPS JSON 源 |
| **界面语言** | English、简体中文、العربية（完整 RTL） |
| **开源协议** | GPL-3.0（iOS 客户端）· MIT（[`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)） |

## 本机零上传安装原理

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/architecture-dark.svg">
    <img src=".github/assets/architecture-light.svg" alt="Signa 基于无状态 Cloudflare Worker 与本机回环服务的 iOS 零上传 OTA 安装架构图" width="100%">
  </picture>
</p>

1. **本机回环服务**：签名完成后，Signa 在 iPhone 本地临时启动 `http://127.0.0.1:<port>/app.ipa` 回环 HTTP 服务。
2. **无状态 HTTPS 清单**：Signa 拉起 `itms-services://` 请求 `https://signa-ota.udidsign.com`（或你的自部署地址），Cloudflare Worker 仅通过自动续签 HTTPS 返回约 1 KB 的 `manifest.plist`。
3. **纯本地安装**：iOS `installd` 读取清单后直接从本机 `127.0.0.1` 拉取 `.ipa` 完成安装——安装包全程不离开设备，不依赖 `backloop.dev`、无共享 TLS 证书过期风险、无需远程存储。

## 自托管安装服务

Signa 默认内置无状态清单服务（`https://signa-ota.udidsign.com`），你也可以一键将独立 MIT 开源仓 [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) 部署到自己的 Cloudflare 免费账户：

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/zwsn/signa-ota-worker)

或通过 Wrangler 手动部署：

```sh
git clone https://github.com/zwsn/signa-ota-worker.git
cd signa-ota-worker
bun test
npx wrangler deploy
```

部署完成后在 **Signa → 设置 → 安装服务** 填入你的 Worker HTTPS 地址即可。

**教程与文档**：
- [Cloudflare Worker 自部署图文教程](https://udidsign.com/guides/signa-self-host-cloudflare-worker)
- [Signa 完整上手指南](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide)
- 接口与校验细节见 [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)

## 常见问题

**使用 Signa 需要电脑、越狱或 `backloop.dev` 吗？**  
不需要。Signa 支持在未越狱的 iPhone 与 iPad（iOS 17.0+）上直接使用任意有效的 `.p12` 证书和描述文件完成本机签名与安装，不依赖 `backloop.dev`。

**使用全权限（显式）描述文件可以安装多个应用或分身多开吗？**  
可以。你可以保留完整权限安装多个独立应用或修改 Bundle ID 实现多开；如果应用内含小组件、分享扩展等 `.appex` 组件，Signa 支持一键移除以保留完整权限，或切换到通配符描述文件保留扩展。

**Signa 会把我的 `.ipa` 安装包或 `.p12` 私钥上传到服务器吗？**  
不会。`.p12` 私钥与密码始终仅保存在系统 Keychain，签名完全在设备本地完成；清单 Worker 仅返回一个约 1 KB 的 XML `manifest.plist`，直接指向你手机上的本机回环地址。

## 从源码构建

环境要求：macOS、Xcode 26+（需 iOS 26+ SDK，最低运行支持仍为 iOS 17.0+）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
brew install xcodegen
xcodegen generate
open Signa.xcodeproj
```

在 Xcode 中选择你自己的 Apple Developer Team 进行签名（也可通过 `xcodebuild` 传入 `DEVELOPMENT_TEAM=<YOUR_TEAM> SIGNA_BUNDLE_ID_BASE=<YOUR_BUNDLE_ID>`）。默认 Bundle ID（`com.signa.app` 与 `com.signa.app.live-activity`）直接兼容 `com.*` 通配符描述文件。

运行单元测试：

```sh
swift test --package-path Packages/SignaCore
swift test --package-path Packages/SignaEngine
swift test --package-path Packages/SignaInstall
```

## 安全与隐私

- `.p12` 私钥与密码仅保存在 **iOS Keychain** 中，不会写入状态文件，也不会出现在「文件」App 的共享目录里。
- `Documents/Library` 与 `Documents/Signed` 目录直接接入系统「文件」App，方便管理安装包；应用状态、描述文件与图标缓存保留在私密的 `Application Support/Signa/` 目录中。
- 可选的证书同步不会仅凭裸设备 UDID 拉取 `.p12`，仅支持 120 秒单次令牌（`POST /api/cert-sync/v1/exchange`）或高熵 `P12-` 订单号（`POST /api/cert-sync/v1/order`），并在本机完成 SHA-256 与 CMS 校验。
- 所有软件源、跳转、下载与图片请求均强制使用 **HTTPS**。

## 开源协议与致谢

- **Signa iOS 客户端（`SignaApp/`、`SignaLiveActivity/`、`Packages/`）**: [GPL-3.0](./LICENSE)
- **配套无状态清单 Worker**: 独立开源仓 [`zwsn/signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)（**MIT**）

底层基于 [zsign](https://github.com/zhlynn/zsign)（MIT）、OpenSSL 3（Apache-2.0）与 zlib / minizip 构建。
