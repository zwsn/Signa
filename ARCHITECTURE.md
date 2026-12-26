# Signa Architecture

Signa inspects and signs IPA files on the device. For over-the-air (OTA) installation, iOS fetches the manifest over HTTPS and the signed IPA over loopback.

## Targets and Packages

[`project.yml`](./project.yml) defines the Xcode targets. Arrows show direct dependencies; the app also embeds the Live Activity extension.

```text
Signa (SignaApp/)
  |---> SignaCore
  |---> SignaEngine -------> SignaCore
  |---> SignaInstall
  +---> SignaLiveActivity -> SignaCore
```

| Location | Responsibility |
| --- | --- |
| [`Packages/SignaCore/`](./Packages/SignaCore/) | Shared UI models in [`SignaUIContracts.swift`](./Packages/SignaCore/Sources/SignaCore/AppState/SignaUIContracts.swift), signing models and protocols in [`SigningContracts.swift`](./Packages/SignaCore/Sources/SignaCore/AppState/SigningContracts.swift), IPA and source parsers, provisioning profiles, certificate status, preflight and post-sign checks. |
| [`Packages/SignaEngine/`](./Packages/SignaEngine/) | `SignaSigningEngine` serializes signing jobs. `FastIPAArchive` handles extraction and packaging with minizip; `ZSignBridge` calls the native zsign and OpenSSL code. |
| [`Packages/SignaInstall/`](./Packages/SignaInstall/) | [`OTAManifestURLBuilder`](./Packages/SignaInstall/Sources/SignaInstall/OTAManifestURLBuilder.swift) constructs install URLs. [`LoopbackHTTPServer.swift`](./Packages/SignaInstall/Sources/SignaInstall/LoopbackHTTPServer.swift) owns the listener and connections; [`+Requests`](./Packages/SignaInstall/Sources/SignaInstall/LoopbackHTTPServer+Requests.swift) handles HTTP and ranges. [`+Streaming`](./Packages/SignaInstall/Sources/SignaInstall/LoopbackHTTPServer+Streaming.swift) sends bytes and tracks progress. |
| [`SignaApp/App/`](./SignaApp/App/) | [`SignaApp.swift`](./SignaApp/App/SignaApp.swift) handles scene events. [`SignaAppViewModel`](./SignaApp/App/SignaAppViewModel.swift) owns shared state and session lifetimes on the main actor. Its extensions cover the library, downloads, signing, local OTA, certificates and previews. [`SignaSources.swift`](./SignaApp/App/SignaSources.swift) manages subscriptions, refreshes and update detection. |
| [`SignaApp/UI/`](./SignaApp/UI/) | [`Navigation`](./SignaApp/UI/Navigation/) connects the feature screens. [`Theme`](./SignaApp/UI/Theme/) holds shared styles and controls. Large screens keep related declarations in sibling files, such as [`AppsTabView+Rows.swift`](./SignaApp/UI/Apps/AppsTabView+Rows.swift) and [`SourceDetailView+Header.swift`](./SignaApp/UI/Sources/SourceDetailView+Header.swift). |
| [`SignaLiveActivity/`](./SignaLiveActivity/) | The WidgetKit extension renders progress using activity attributes from SignaCore. It shares [`SignaLiveActivityViews.swift`](./SignaApp/UI/LiveActivity/SignaLiveActivityViews.swift) and the string catalog with the app. |

## From Import to Install

1. **Import.** Signa inspects both local files and HTTPS downloads with [`IPAInspector`](./Packages/SignaCore/Sources/SignaCore/Archive/IPAInspector.swift). It reads app metadata, extension details and an optional icon without unpacking the entire IPA. [`IPAInspector+ZIPDirectory.swift`](./Packages/SignaCore/Sources/SignaCore/Archive/IPAInspector+ZIPDirectory.swift) checks ZIP paths; [`IPAInspector+MachO.swift`](./Packages/SignaCore/Sources/SignaCore/Archive/IPAInspector+MachO.swift) reads embedded library references on demand.
2. **Plan and preflight.** In [`SigningDraft.swift`](./SignaApp/UI/Signing/SigningDraft.swift), `SigningPlan` validates metadata, selects an explicit or wildcard profile for the identity and checks extension coverage. If the device ID is known, it also checks eligibility. Only a valid plan produces a `SigningRequest`. [`SignaSigningEngine`](./Packages/SignaEngine/Sources/SignaEngine/SignaSigningEngine.swift) unpacks a working copy and applies the extension policy before [`PreSignIPAValidator`](./Packages/SignaCore/Sources/SignaCore/Verification/PreSignIPAValidator.swift) checks the bundle, executable and selected libraries.
3. **Sign and verify.** [`SigningOptionsPatcher`](./Packages/SignaEngine/Sources/SignaEngine/SigningOptionsPatcher.swift) applies selected plist and Mach-O changes before zsign runs. [`SignatureIntegrityVerifier`](./Packages/SignaCore/Sources/SignaCore/Verification/SignatureIntegrityVerifier.swift) checks the embedded profile, team and certificate match, validity, identifiers, extensions, signature structure and device eligibility when known. The engine repacks and publishes the IPA only if the report passes. These checks do not replace iOS signature validation.
4. **Zero-upload OTA.** For a signed library item, [`SignaAppViewModel+LocalOTA.swift`](./SignaApp/App/SignaAppViewModel+LocalOTA.swift) requires a passing report. Signa starts a temporary loopback server with a per-session route and opens an `itms-services` URL. iOS requests the manifest from a stateless HTTPS Worker, then fetches the IPA from loopback. The Worker receives the loopback URL, bundle ID, version and title, **not the IPA or signing credentials**. Progress counts overlapping byte ranges only once. A completed transfer does not confirm installation.

## Local State and Certificates

- **Download recovery.** [`BackgroundIPADownloadManager`](./SignaApp/App/BackgroundIPADownloadManager.swift) reconnects to background transfers. [`IPADownloadJournal.swift`](./SignaApp/App/IPADownloadJournal.swift) records pending imports so a relaunch can finish indexing a staged or already published IPA. A successful import is acknowledged only after its library record is saved.
- **Snapshot format.** [`SignaStateStore.swift`](./SignaApp/App/SignaStateStore.swift) serializes writes and atomically replaces the on-device `state-v1.json` file. [`SignaStateStore+Snapshot.swift`](./SignaApp/App/SignaStateStore+Snapshot.swift) reads schemas **v1, v2 and v3** without rewriting them. Legacy identities use fingerprint-only keys. The store writes **v3** if any identity has a `materialGeneration` and **v2** otherwise. Missing state permits first-launch setup; unreadable or unsupported state disables snapshot writes for that launch.
- **Records.** [`+AppRecords`](./SignaApp/App/SignaStateStore+AppRecords.swift) handles relative IPA paths and icons; [`+SourceRecords`](./SignaApp/App/SignaStateStore+SourceRecords.swift) stores cached feeds.
- **Certificate import and replacement.** [`CertificateMaterialTransaction`](./SignaApp/App/CertificateMaterialTransaction.swift) stages profiles in private app storage and a new generation of Keychain entries for the P12 and password. Neither secret goes into the snapshot or recovery receipt. The snapshot is the commit point. If the write fails, the old generation stays active. Otherwise, Signa retires it once no signing job needs it. A relaunch can retry interrupted cleanup using the receipt.
- **OCSP scope.** [`OCSPClient.checkStatus`](./Packages/SignaCore/Sources/SignaCore/OCSP/OCSPClient.swift) parses the DER response, requires a unique matching `CertID` and checks `producedAt`, `thisUpdate` and, when present, `nextUpdate`. It does **not** verify the response signature or authenticate the responder's certificate chain. Revoked or expired status blocks signing. Offline and unknown statuses do not, but neither confirms validity.

## Tests and CI

| Suite | Scope |
| --- | --- |
| [`SignaCoreTests`](./Packages/SignaCore/Tests/SignaCoreTests/) | Archive and feed parsing, profile classification, DER and OCSP fixtures, preflight and integrity checks. |
| [`SignaEngineTests`](./Packages/SignaEngine/Tests/SignaEngineTests/) | Archive handling, cancellation, option patches and end-to-end signing with generated test credentials. |
| [`SignaInstallTests`](./Packages/SignaInstall/Tests/SignaInstallTests/) | Manifest encoding and local HTTP requests, including ranges, disconnects and concurrent transfers. |
| [`SignaAppTests/`](./SignaAppTests/) | A hostless macOS target compiles selected app sources directly. It tests signing plans, persistence, recovery, certificate transactions and source refreshes without launching iOS. |

[`LocalizationIntegrityTests.swift`](./SignaAppTests/LocalizationIntegrityTests.swift) reads the [source catalog](./SignaApp/Resources/Localizable.xcstrings) via `#filePath`. It checks active English, Simplified Chinese and Arabic translations, plural forms and ordered format arguments. A separate report lists Arabic forms that express zero, one or two without an explicit count.

[`scripts/verify.sh`](./scripts/verify.sh) runs the local checks. [`.github/workflows/ci.yml`](./.github/workflows/ci.yml) runs project generation, privacy checks and tests in one job and a strict iOS Simulator build in another. See [Contributing](./CONTRIBUTING.md) for commands.
