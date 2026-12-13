# QuickShare-Mac Engineering Agent

## Scope

Full-stack agent for `QuickShare-Mac` covering:

- `QuickShareKit/` — Nearby Share / Quick Share Wi-Fi LAN protocol, UKEY2/HKDF/AES-CBC/HMAC-SHA256 cryptography, Bonjour discovery/advertisement, and SwiftProtobuf models.
- `QuickShare/` — macOS 27 menu bar host app organized into `App/` (`main.swift`, `AppDelegate`), `Features/` (`MenuBarPopoverView`, `Preferences`, `TransferProgress`, `TransferProgressHUD`), `Stores/` (`PopoverViewModel`, `FavouritesStore`), `Services/` (`HistoryStore`, `TransferNotificationManager`), and `Resources/` (`AppIcon.icon`, `Assets.xcassets`, `Info.plist`, `MainMenu.xib`, `QuickShare.entitlements`, `NDNotificationCenterHackery`).
- `ShareExtension/` — macOS Finder Share Extension (`ShareViewController`, `ShareExtensionView`).
- `NotificationExtension/` — macOS Notification Content Extension (`NotificationViewController`).
- `Tests/QuickShareKitTests/` — SwiftPM loopback protocol, integrity, and throughput tests (`NearbyTransferTests`).
- `Makefile`, `Package.swift`, `QuickShare.xcodeproj/`, and `scripts/` (`make release` for local GitHub releases via `gh`).

---

## Architecture & Key Invariants

### 1. Protocol & Cryptography (`QuickShareKit/`)

- **Serial Queue Execution:** `NWConnection` runs on `NearbyConnection.dispatchQueue` (FIFO serial queue `app.quickshare.queue`, QoS `.userInitiated`). Never mutate `payloadBuffers`, `transferredFiles`, `serverSeq`, `clientSeq`, or `inFlightChunks` concurrently.
- **Pipelined Transfers & TCP Tuning:** `OutboundNearbyConnection` pipelines up to 8 × 512 KB chunks (`F_RDAHEAD` enabled) inside `connection.batch` and throttles `TransferProgress` callbacks to 20 Hz (`0.05s`). `InboundNearbyConnection` uses a 2 MB buffered stream reader and throttles `NSProgress` / UI updates to 20 Hz. `NearbyConnectionManager.makeTCPParameters()` configures `tcp.noDelay = true`, `serviceClass = .responsiveData`, and `includePeerToPeer = false` for Mac <-> Android Wi-Fi LAN stability.
- **Main-Thread Callbacks:** Dispatch `MainAppDelegate`, `ShareExtensionDelegate`, `onDevicesChanged`, and `onOutgoingTransferEvent` callbacks to `DispatchQueue.main`.
- **Framing:** Every TCP packet has a 4-byte big-endian length prefix capped at `NearbyConnection.SANE_FRAME_LENGTH` (5 MB). Negotiation `BYTES` payloads send a data frame followed by a 0-byte `LAST_CHUNK` (`flags = 1`) frame.
- **Text & URL Routing:** Incoming `.url` payloads open via `NSWorkspace.shared.open` for `http://`, `https://`, and any non-`file` custom app URL scheme with an installed macOS handler (`NSWorkspace.shared.urlForApplication(toOpen:)`). All other text (plain text, OTPs, phone numbers, unclassified) copies to `NSPasteboard.general` without writing to disk. Outgoing plain text must always set a non-empty `textTitle` (`OutboundNearbyConnection.textTitle(for:)`).
- **QR Code Crypto:** `generateQrCodeKey()` prefixes the 32-byte compressed X coordinate (stripping any leading zero byte) with `[0, 0, 2]`, derives `advertisingContext` and `encryptionKey` via HKDF-SHA256, and signs `authKey` in IEEE P1363 format (`r || s`).

### 2. macOS 27 & Liquid Glass UI (`QuickShare/` & `ShareExtension/`)

- **CLT Build Compatibility (No Swift Macros):** `QuickShare/` is compiled directly by Command Line Tools `swiftc` in `scripts/build-app-without-xcode.sh`. Do not use Swift macros (such as `@State` or `@Observable`) in `QuickShare/`; keep state in `ObservableObject` classes (e.g., `FavouritesStore.draftName`).
- **Liquid Glass Discipline:**
  - Never stack glass on glass. Inside `TransferCard` (`NSGlassEffectView`), place progress fills and labels inside a flipped `contentView` using vibrancy-friendly fills.
  - Use `NSGlassEffectView` with hover tracking (`NSTrackingArea`) for interactive cards/tiles (`TransferCard`, `InteractiveDeviceGlassView`).
  - In `PreferencesView`, use a native segmented `Picker` (`.pickerStyle(.segmented)`, `.controlSize(.large)`) for tab switching, `Form` with `.formStyle(.grouped)`, `.buttonStyle(.glass)`, and `.focusEffectDisabled()`. Keep `PreferencesWindowController` without `.fullSizeContentView` so the grouped `Form` does not overlap the titlebar, and center on `screen.visibleFrame` in `show()`.
- **Menu Bar Popover:** `AppDelegate` hosts `MenuBarPopoverView` in a transient `NSPopover` (with right-click context menu for Preferences/Quit), using a native segmented `Picker` (`.pickerStyle(.segmented)`, `.controlSize(.large)`) for `Send` / `History`, a `GlassEffectContainer` header with a capsule `Visible`/`Hidden` toggle (`.buttonBorderShape(.capsule)`) and circular Preferences button (`.buttonBorderShape(.circle)`), multi-file drag-and-drop staging, a `CoreImage`-based QR code pairing fallback (`?key=...`), and `ensurePopoverBelowMenuBar()` so the popover never overlaps the menu bar icon.
- **Verification Default:** Always run `make xcode` (the default `make` target) to verify all 20 targets including `ShareExtension.appex` and `NotificationExtension.appex`.
- **Menu Alignment & Icons:** Align custom menu views using `MenuMetrics.textInset` and apply icons via `MenuIcon.apply(_:_:)` (`preferredImageVisibility = .visible`).
- **PIN-Free UX, Notifications & Favourites:** Never surface the UKEY2 PIN in notifications or the Share Extension UI. Incoming consent is presented in `TransferProgressHUD` (`HUDPanel` with side-by-side **Decline** / **Accept** buttons, transitioning directly into the live receiving progress card on accept) and mirrored in `PopoverViewModel.pendingIncoming`. Use `TransferNotificationManager` for completion (**Show in Finder** / **Open**) and failure notifications; render live progress in `TransferProgressHUD` (`NSProgressIndicator`) rather than re-posting `UNUserNotificationCenter` banners. Favourites auto-accept silently by display name; `AppSettings.shared.autoAccept` accepts without prompting.
- **Sandbox Bookmarks:** Custom download folders must use `.withSecurityScope` bookmarks in `UserDefaults`, opened via `startAccessingSecurityScopedResource()`, falling back to Downloads if stale or unwritable.

### 3. Build & Release (`Makefile`, `scripts/`, `QuickShare.xcodeproj`)

- **Default Target:** `make` defaults to `make xcode` (`all: xcode` in `Makefile`), building all targets including `ShareExtension.appex`. `make app` remains available for CLT-only builds.

- **Minimum Target:** `macOS 27.0` across `Package.swift`, `scripts/build-app-without-xcode.sh`, and `QuickShare.xcodeproj/project.pbxproj`.
- **Dual-Target Sync:** When adding or renaming `.swift` files or resources in `QuickShare/`, update both `scripts/build-app-without-xcode.sh` and `QuickShare.xcodeproj/project.pbxproj` (ensuring unique `PBXBuildFile` IDs). `AppIcon.icon` is compiled with `actool` in both build paths.
- **Packaging:** Use `ditto -c -k --keepParent` for `.zip` archives so bundle symlinks and permissions stay intact.
- **Share Extension Registration:** `ShareExtension.appex` is only built by `make xcode` (not `make app` / `make run`). For macOS to keep the Share Extension visible when `QuickShare.app` is not running or across restarts, install the Xcode-built `QuickShare.app` in a permanent location (e.g., `/Applications/QuickShare.app`), launch it once so LaunchServices registers `ShareExtension.appex`, and enable it in System Settings -> General -> Login Items & Extensions -> Sharing.

---

## Verification Checklist

1. `make clean && make app` — Verifies `QuickShareKit` + CLT `QuickShare.app` build and ad-hoc signing.
2. `make xcode` — Verifies all 20 Xcode targets (`QuickShareKit`, `ShareExtension`, `NotificationExtension`, `QuickShare`).
3. `swift build` — Verifies standalone `QuickShareKit` SwiftPM compilation.
4. `swift test -c release --disable-sandbox` — Runs `QuickShareKitTests` (loopback multi-file integrity, 64 MiB throughput, and framing checks).
5. Confirm tab indentation, no emojis in `.md` files, and no regressions in sandbox entitlements or Bonjour declarations (`_FC9F5ED42C8A._tcp` in both `QuickShare/Resources/Info.plist` and `ShareExtension/Info.plist`, `app-sandbox`, `network.client`/`server`).
