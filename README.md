<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/hero-dark.png">
    <img src=".github/assets/hero-light.png" alt="Signa — Open-source on-device iOS IPA signer for iPhone and iPad" width="100%">
  </picture>
</p>

<h1 align="center">Signa — Open-Source On-Device iOS IPA Signer</h1>

<p align="center">
  Sideload and sign <code>.ipa</code> apps directly on iPhone &amp; iPad (iOS 17.0+) with any <code>.p12</code> certificate — no computer, no <code>backloop.dev</code>, and zero uploads.
</p>

<p align="center">
  <strong>English</strong> · <a href="./README_ZH.md">简体中文</a> · <a href="./README_AR.md">العربية</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-1558BF?style=flat-square" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/License-GPL--3.0-2AA69A?style=flat-square" alt="License GPL-3.0">
  <img src="https://img.shields.io/badge/Languages-EN%20%C2%B7%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87%20%C2%B7%20%D8%A7%D9%84%D8%B9%D8%B1%D8%A8%D9%8A%D8%A9-3B4252?style=flat-square" alt="EN / Simplified Chinese / Arabic RTL">
</p>

> **Need a signing certificate?** Signa works with any standard `.p12` + `.mobileprovision` file. If you don't have one yet, [UDIDSign](https://udidsign.com/p12-certificate) provides instant device-bound full-entitlement `.p12` kits with built-in 1-tap QR / Order ID sync directly into Signa.

---

## Why Signa?

Signa is an open-source on-device `.ipa` signer for **iOS 17.0+**, focused on balancing a refined interface, smooth speed, and thoughtful signing details.

- **Refined Native iOS Interface** — Built with native SwiftUI for modern iOS, featuring Light and Dark modes, stretchy source hero headers, Dynamic Island and Lock Screen Live Activities, 5-stage haptic feedback, and built-in **English**, **Simplified Chinese**, and **Arabic (full RTL)**.
- **Fast Local Signing & Zero-Upload Install** — Uses `zsign`, OpenSSL 3, and APFS cloning for fast on-device signing, paired with a tiny stateless Cloudflare Worker ([`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker), MIT) for local loopback OTA installation — no `backloop.dev`, and your `.ipa` never leaves your iPhone.
- **Fully Open Source** — The iOS client is fully open source under GPL-3.0, and the companion manifest Worker is maintained in a separate MIT repo. `.p12` keys and passwords live solely in the iOS Keychain, while `Library/` and `Signed/` folders integrate directly with the iOS **Files** app.
- **Thoughtful Signing Details** — Automatically distinguishes full-entitlement and wildcard provisioning profiles with clear `.appex` extension options, supports symmetric `.dylib` injection and removal, and runs post-sign integrity verification automatically before handing packages to iOS.
- **Compatible with AltStore & Community Sources** — Pre-seeds the removable official Signa release source (`https://udidsign.com/repo/signa.json`) and supports standard HTTPS AltStore v2 (as well as ESign, Feather, and Scarlet) JSON repositories with background downloads, version history, and instant in-source search.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/showcase-dark.png">
    <img src=".github/assets/showcase-light.png" alt="Signa iOS IPA signer screens: Apps library, signing options with .appex toggle, local zero-upload install with Dynamic Island, and AltStore v2 sources" width="100%">
  </picture>
</p>

## Download & Install

- **Direct IPA Download**: Grab the latest release from [GitHub Releases](https://github.com/zwsn/Signa/releases) and sign it with your own `.p12` certificate.
- **Official Source Feed**: Add `https://udidsign.com/repo/signa.json` to AltStore, SideStore, Feather, ESign, or Signa (published alongside the `v0.1.0` release).
- **Step-by-Step Setup**: See the [Signa Open-Source iOS IPA Signer Guide](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide).

## At a Glance

| Capability | Details |
| --- | --- |
| **Platform** | iOS 17.0+ (iPhone & iPad), no jailbreak and no PC required |
| **Signing Engine** | On-device `zsign` + OpenSSL 3 + APFS clone |
| **OTA Install** | Local loopback (`127.0.0.1`) + stateless Cloudflare Worker (`~1 KB` manifest, zero `.ipa` upload) |
| **Certificate Support** | Any standard `.p12` + `.mobileprovision` (full-entitlement & wildcard profiles) |
| **Repositories** | Removable official Signa source + AltStore v2, ESign, Feather, and Scarlet HTTPS JSON sources |
| **Languages** | English, 简体中文, العربية (full RTL) |
| **License** | GPL-3.0 (iOS client) · MIT ([`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)) |

## How Local Zero-Upload Install Works

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/architecture-dark.svg">
    <img src=".github/assets/architecture-light.svg" alt="Signa local zero-upload iOS OTA installation architecture via stateless Cloudflare Worker and on-device loopback" width="100%">
  </picture>
</p>

1. **Local loopback server**: After signing, Signa serves the `.ipa` temporarily over `http://127.0.0.1:<port>/app.ipa` inside your iPhone.
2. **Stateless HTTPS manifest**: Signa invokes `itms-services://` pointing to `https://signa-ota.udidsign.com` (or your self-hosted copy), which returns only a ~1 KB `manifest.plist` over Cloudflare's auto-renewed HTTPS.
3. **On-device install**: iOS `installd` reads the tiny manifest and pulls the `.ipa` directly from `127.0.0.1` — your app package never leaves your device, with no `backloop.dev`, no shared TLS cert expiry, and no remote storage.

## Self-Host the Install Worker

Signa ships with a built-in stateless manifest endpoint (`https://signa-ota.udidsign.com`), and you can deploy your own copy of the standalone MIT-licensed [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) to Cloudflare's free tier in one click:

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/zwsn/signa-ota-worker)

Or deploy with Wrangler:

```sh
git clone https://github.com/zwsn/signa-ota-worker.git
cd signa-ota-worker
bun test
npx wrangler deploy
```

Then enter your Worker HTTPS URL in **Signa → Settings → Install Service**.

**Guides & Documentation**:
- [How to Self-Host Signa's Cloudflare Worker](https://udidsign.com/guides/signa-self-host-cloudflare-worker)
- [Signa Open-Source iOS IPA Signer Guide](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide)
- Endpoint and validation details: [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)

## FAQ

**Does Signa require a computer, jailbreak, or `backloop.dev`?**  
No. Signa signs and installs `.ipa` files directly on non-jailbroken iPhones and iPads running iOS 17.0+ using any valid `.p12` certificate and provisioning profile, without relying on `backloop.dev`.

**Can I sign multiple apps or clone apps with a standard full-entitlement (explicit) profile?**  
Yes. You can install multiple standalone apps or clone apps with custom Bundle IDs while keeping full entitlements. If an app includes embedded `.appex` extensions (such as Widgets or Share Extensions), Signa lets you strip them in one toggle or keep them when signing with a wildcard profile.

**Does Signa upload my `.ipa` files or `.p12` keys to any server?**  
Never. `.p12` keys and passwords remain strictly in the iOS Keychain, signing runs locally on-device, and the manifest Worker only generates a ~1 KB XML `manifest.plist` pointing back to your device's local loopback address.

## Build From Source

Requirements: macOS with Xcode 26+ (iOS 26+ SDK; deployment target remains iOS 17.0+), [XcodeGen](https://github.com/yonaskolb/XcodeGen), and SwiftPM.

```sh
brew install xcodegen
xcodegen generate
open Signa.xcodeproj
```

Select your own Apple Developer Team in Xcode Signing & Capabilities (or pass CLI overrides with `xcodebuild`: `DEVELOPMENT_TEAM=<YOUR_TEAM> SIGNA_BUNDLE_ID_BASE=<YOUR_BUNDLE_ID>`). Default Bundle IDs (`com.signa.app` and `com.signa.app.live-activity`) are compatible with `com.*` wildcard profiles.

Run unit tests:

```sh
swift test --package-path Packages/SignaCore
swift test --package-path Packages/SignaEngine
swift test --package-path Packages/SignaInstall
```

## Security & Privacy

- `.p12` private keys and passwords are stored exclusively in the **iOS Keychain** — never written to state JSON or exposed via Files sharing.
- `Documents/Library` and `Documents/Signed` are accessible in the iOS **Files** app for managing packages, while app state, profiles, and icon caches stay private in `Application Support/Signa/`.
- Optional certificate sync never fetches `.p12` credentials using a bare device UDID alone — only 120s single-use tokens (`POST /api/cert-sync/v1/exchange`) or high-entropy `P12-` order IDs (`POST /api/cert-sync/v1/order`), followed by local SHA-256 and CMS verification.
- All source feeds, redirects, downloads, and image fetches enforce **HTTPS only**.

## License & Credits

- **Signa iOS App (`SignaApp/`, `SignaLiveActivity/`, `Packages/`)**: [GPL-3.0](./LICENSE)
- **Companion Stateless Manifest Worker**: maintained separately as [`zwsn/signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) (**MIT**)

Powered by [zsign](https://github.com/zhlynn/zsign) (MIT), OpenSSL 3 (Apache-2.0), and zlib / minizip.
