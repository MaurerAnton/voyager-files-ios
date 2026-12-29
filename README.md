<!-- SPDX-License-Identifier: GPL-3.0-only -->
# Voyager Files for iOS

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

A complete, native iOS (Swift + SwiftUI) port of **Voyager Files** (`AlanHuang99/Voyager`, upstream GPL-3.0-only) — an open-source file manager for local storage, security-scoped folders, SFTP, FTP, SMB2/3, WebDAV, archives, duplicate cleanup, storage analysis, and Trash.

## Features

- **Local Storage & Security-Scoped Folders**: Browse the workspace and document provider folders via `FileManager` and `UIDocumentPickerViewController` with persisted security-scoped bookmarks.
- **Trash with Restore**: Safe `.VoyagerTrash` staging with `.properties` metadata, atomic finalization, pending-entry recovery, restore, permanent delete, and empty Trash.
- **Browser & Navigation**: List, compact list, and grid layouts with thumbnails, breadcrumbs, in-folder search, type filters, sorting, multi-selection, per-file context menus, swipe actions, and multi-session switcher.
- **File Operations**: Copy, move, rename, create folder/file, hide/unhide local items, share (`UIActivityViewController`), QuickLook preview, and live transfer progress with cancellation.
- **Archive Engine**: Create and extract ZIP, TAR, TAR.GZ / TGZ, TAR.LZ4, GZIP, and LZ4 archives with path-traversal protection, extraction reports, and archive inspection preview.
- **Recents, Storage Analysis & Duplicates**: Recent files grouped by date, storage usage overview, review categories (old media, archives, installers, old downloads), largest folders, large files, and SHA-256 verified duplicate cleanup.
- **Shared-Storage Search**: Cross-location filename search with type filters and sorting.
- **Native Remote Protocols**:
  - **WebDAV**: `URLSession` `PROPFIND`/`GET`/`Range`/`PUT`/`MKCOL`/`DELETE`/`MOVE`/`COPY` with XML multistatus parser, Basic and Digest authentication, and byte-range streaming source.
  - **FTP / FTPS**: `Network.framework` control/data channels (PASV/EPSV, MLSD/LIST parsers, RETR/STOR/DELE/MKD/RMD/RNFR/RNTO, TLS upgrade).
  - **SFTP**: Pure-Swift SSH-2 binary framing with `CryptoKit` Curve25519 key generation, ChaCha20/HMAC-SHA256 packet codec, known-hosts verification, and SFTP v3 protocol client over `NWConnection`.
  - **SMB2/3**: Pure-Swift NetBIOS/SMB2 header framing, NTLMv2 authentication (`CryptoKit`), NEGOTIATE/SESSION_SETUP/TREE_CONNECT/CREATE/QUERY_DIRECTORY/READ/WRITE/CLOSE/SET_INFO, and share discovery helpers.
- **Secure Credentials**: AES-256-GCM encryption backed by iOS Keychain (`Security.framework`) with in-memory test cipher support.
- **Customization**: 21 theme palettes, configurable search bar mode, reorderable/hideable Home sections, remote download policy, and session auto-close settings.

## Architecture

- `VoyagerCore` (`static library`): Models, local/remote providers, archive & LZ4/GZIP codecs, Trash manager, storage analysis, duplicate scanner, Keychain credential storage, and ViewModels.
- `Voyager` (iOS app): SwiftUI screens, sheets, document picker, QuickLook, and share sheet integrations.
- `VoyagerTests`: Unit and protocol codec tests linking `VoyagerCore`.
- `VoyagerUITests`: End-to-end XCUITests against the iOS Simulator.

## Build & Test

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
xcodebuild test -project Voyager.xcodeproj -scheme Voyager \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

## License

Licensed under the GNU General Public License v3.0 only (`GPL-3.0-only`). See [LICENSE](LICENSE) and [NOTICE](NOTICE).
