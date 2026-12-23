# Third-Party Notices (`SignaEngine`)

`SignaEngine` bundles and links only permissive, GPL-3.0-compatible open-source dependencies from official upstream sources:

1. **`zsign`** — **MIT License**
   - Upstream: `https://github.com/zhlynn/zsign`
   - Vendored commit: `9299685bab7ef99827e06e5dfda93af747386590`
   - Scope: Core Mach-O / bundle signing files (`Sources/CZSign/zsign/`), excluding CLI `zsign.cpp`, `certcheck.*`, `metadata.*`, and `common/archive.*`.
   - License text: [Sources/CZSign/LICENSE.zsign.MIT](./Sources/CZSign/LICENSE.zsign.MIT)

2. **`minizip` (Classic contrib from zlib)** — **zlib License**
   - Source: `src/third-party/minizip/` from `zhlynn/zsign` (`9299685bab7ef99827e06e5dfda93af747386590`)
   - Scope: `ioapi.{h,c}`, `zip.{h,c}`, `unzip.{h,c}`, `crypt.h` (linked directly against Apple system `libz`).

3. **`OpenSSL` (via `krzyzanowskim/OpenSSL` XCFramework)** — **Apache License 2.0**
   - Upstream: `https://github.com/krzyzanowskim/OpenSSL`
   - Pinned release: `3.6.5000`
