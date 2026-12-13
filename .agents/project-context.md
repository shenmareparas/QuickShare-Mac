# QuickShare-Mac Project Context

## Overview

QuickShare-Mac is a sandboxed macOS menu bar application (`LSUIElement = true`, bundle ID `app.quickshare.mac`, minimum macOS 27.0) that implements Google's Quick Share (formerly Nearby Share) protocol over Wi-Fi LAN. It is derived from the public-domain [NearDrop](https://github.com/grishka/NearDrop) protocol core and adds clipboard receiving, direct URL opening, PIN-free incoming transfer acceptance, favourite-device silent auto-accept, outgoing clipboard/file sharing from the menu bar, transfer history, and per-file live progress cards.

## Repository Layout

- `QuickShareKit/` — Standalone SwiftPM library (`Package.swift`) implementing the Nearby Share protocol, cryptography, mDNS discovery/advertisement, and generated SwiftProtobuf models.
  - `NearbyConnectionManager.swift` — Singleton (`NearbyConnectionManager.shared`) managing the TCP `NWListener`, `NetService` mDNS advertisement, `NWBrowser` device discovery, QR code key generation, and active inbound/outbound connections.
  - `NearbyConnection.swift` — Base connection class handling 4-byte big-endian length-prefixed framing on a serial `DispatchQueue` (`app.quickshare.queue`), UKEY2 key derivation, HKDF-SHA256, AES-256-CBC (`CommonCrypto`) + HMAC-SHA256 (`CryptoKit`) `SecureMessage` encryption/decryption, `DeviceToDeviceMessage` sequence numbers, `KEEP_ALIVE`, and `DISCONNECTION`.
  - `InboundNearbyConnection.swift` — Server-side state machine for receiving files, URLs (`http://`, `https://`, and non-`file` custom app schemes with an installed macOS handler opened via `NSWorkspace.shared.open`), and plain text (copied to `NSPasteboard.general`), plus `cancel()` for in-flight transfers.
  - `OutboundNearbyConnection.swift` — Client-side state machine for sending files (pipelined 512 KB chunks with `F_RDAHEAD` and 50 ms progress throttling), URLs, and plain text snippets, plus optional QR code handshake signing and `handleConnectionClosure()` cleanup on unexpected closure/cancellation.
  - `Data+Extensions.swift` & `SymmetricKey+Extensions.swift` — URL-safe Base64, secure random bytes, and `SymmetricKey` data extraction.
  - `ProtobufSource/` & `Protobuf/` & `GenerateProtobuf.sh` — Google `.proto` definitions (Apache-2.0) and generated `.pb.swift` files.
- `QuickShare/` — Menu bar host application (`AppDelegate` bootstrapped programmatically in `App/main.swift` without a main nib).
  - `App/main.swift` — Sets `NSApplication.shared` activation policy to `.accessory` and attaches `AppDelegate`.
  - `App/AppDelegate.swift` — Hosts the transient `NSPopover` (`MenuBarPopoverView`) on `statusItem.button` (anchored below the menu bar via `ensurePopoverBelowMenuBar()`, with right-click context menu for Preferences/Quit), routes `UNUserNotificationCenter` responses via `TransferNotificationManager.shared`, drives `TransferProgressHUDController.shared`, and coordinates `NearbyConnectionManager.shared`, `TransferProgressController.shared`, `HistoryStore.shared`, and `FavouritesStore.shared`.
  - `Stores/PopoverViewModel.swift` & `Features/MenuBar/MenuBarPopoverView.swift` — SwiftUI + Liquid Glass menu bar popover with a native segmented `Picker` (`Send` / `History`, `.controlSize(.large)`), a `GlassEffectContainer` header with a capsule `Visible`/`Hidden` toggle (`.buttonBorderShape(.capsule)`) and circular Preferences button (`.buttonBorderShape(.circle)`), multi-file drag-and-drop staging, one-click device sending, clipboard sharing, `CoreImage` QR code pairing fallback (`?key=...`), `discoveryError` surfacing, live transfer progress cards (with real transfer cancellation), and recent history.
  - `Features/Transfers/TransferProgress.swift` — `TransferProgressController` (rate EMA, decay timer, menu bar status string, `TransferFormat`) and AppKit Liquid Glass menu views (`TransferCard` backed by `NSGlassEffectView`, `FileRowView`, `LayerBackgroundView`, `MenuMetrics`, `MenuIcon`).
  - `Features/Transfers/TransferProgressHUD.swift` — Non-activating AirDrop-style floating Liquid Glass `HUDPanel` (`NSPanel`) anchored in the top-right corner of the primary display, rendering side-by-side **Decline** / **Accept** consent cards and live transfer progress cards (`NSProgressIndicator` bar + **Cancel** button, auto-suppressed while the popover is open).
  - `Services/TransferNotificationManager.swift` — Manages AirDrop-style `UNUserNotificationCenter` notifications for completion (**Show in Finder** / **Open**) and failures without re-popping banners during progress.
  - `Features/Preferences/Preferences.swift` — `AppSettings` (`UserDefaults`-backed `ObservableObject`), `ReceivedFiles` (security-scoped bookmark persistence for custom download folder), `LoginItem` (`SMAppService.mainApp`), and `PreferencesView` (native segmented `Picker` for General, Discovery, and Storage with `.controlSize(.large)`, `.formStyle(.grouped)`, `.buttonStyle(.glass)`) hosted in `PreferencesWindowController` (`titlebarAppearsTransparent = true`, without `.fullSizeContentView`, centered on `screen.visibleFrame`).
  - `Services/HistoryStore.swift` — `HistoryStore` persisting the last 10 transfers (`HistoryItem`, `HistoryKind`) in `UserDefaults` as JSON.
  - `Stores/FavouritesStore.swift` — `FavouritesStore` persisting trusted device names in `UserDefaults` for silent auto-accept.
  - `Resources/NDNotificationCenterHackery.h/.m` & `App/QuickShare-Bridging-Header.h` — Objective-C helper configuring AirDrop-style notification behavior (`hasDefaultAction = false`, `shouldDisplayActionsInline = true` when supported) via `respondsToSelector:` guards.
  - `Resources/AppIcon.icon` — macOS 27 Liquid Glass Icon Composer bundle (`icon.json` + `Assets/QuickShareArrows.svg`), compiled via `actool` into `Assets.car` and fallback `AppIcon.icns`.
  - `Resources/QuickShare.entitlements` & `Resources/Info.plist` — Sandbox, Downloads/user-selected file access, network client/server, and `_FC9F5ED42C8A._tcp` Bonjour declaration.
- `ShareExtension/` — macOS Finder Share Extension (`com.apple.share-services`), built via `QuickShare.xcodeproj` (`make xcode`).
  - `ShareViewController.swift` (`preferredContentSize` `400 x 340`, launches `QuickShare.app` in background if not running, encodes `?key=` in QR codes), `ShareExtensionView.swift` (SwiftUI + Liquid Glass device list, inline QR code toggle, discovery error surfacing, and transfer progress/retry states), `Info.plist` (declares `NSBonjourServices` `_FC9F5ED42C8A._tcp` and `NSLocalNetworkUsageDescription`), `ShareExtension.entitlements`.
- `NotificationExtension/` — `UNNotificationContentExtension` (`NotificationViewController.swift`, `Info.plist`, `NotificationExtension.entitlements`) built via `QuickShare.xcodeproj` (`make xcode`) for expanded transfer notifications.
- `scripts/` — No-Xcode build (`build-app-without-xcode.sh`), release packaging (`package-release.sh`), and menu bar template icon generation (`make-icons.sh`, `make-icons.swift`, `assets/Quickshare.svg`).
- `Makefile` — Build and local release entry points (`make`, `make run`, `make package`, `make release`, `make icons`, `make xcode`, `make clean`).
- `docs/PROTOCOL.md` — Reverse-engineered specification of the Nearby Share Wi-Fi LAN protocol.
- `Tests/QuickShareKitTests/` — SwiftPM test suite (`NearbyTransferTests.swift`) verifying loopback multi-file integrity, throughput, and framing.

## Key Technical & Build Constraints

1. **Dual Build Paths (Xcode Default vs CLT):**
   - `make` defaults to `make xcode` (`xcodebuild -project QuickShare.xcodeproj -scheme QuickShare -configuration Release build`), building the full universal app including `ShareExtension` and `.xib` resources.
   - `make app` (`scripts/build-app-without-xcode.sh`) builds `QuickShareKit` with `swift build -c release`, compiles `QuickShare/*.swift` + `NDNotificationCenterHackery.m` directly with `xcrun swiftc -O` and `clang`, and compiles `AppIcon.icon` with `xcrun actool`. This produces an **arm64-only** `build/QuickShare.app` without `ShareExtension`.
   - **Share Extension persistence:** macOS discovers `ShareExtension.appex` via LaunchServices even when `QuickShare.app` is not running, provided the Xcode-built `QuickShare.app` lives in a permanent location (such as `/Applications/QuickShare.app`), has been launched once, and is enabled under System Settings -> General -> Login Items & Extensions -> Sharing. Running `make app` / `make run` afterwards builds `build/QuickShare.app` without `ShareExtension`.
   - **Important Swift constraint:** Code in `QuickShare/` must compile with Command Line Tools `swiftc` alone — avoid Swift macros (such as `@State` or `@Observable`) that require the full Xcode toolchain (see `FavouritesStore.draftName` comment in `QuickShare/Favourites.swift`).
2. **Dependencies (`Package.swift` / `Package.resolved`):**
   - `apple/swift-protobuf` (`>= 1.21.0`)
   - `leif-ibsen/SwiftECC` (`>= 3.0.0`, brings `BigInt` and `ASN1`)
   - `QRCode` (used by `ShareExtension` in `QuickShare.xcodeproj`)
3. **Protocol & Transport Details:**
   - Bonjour service type: `_FC9F5ED42C8A._tcp.` with 10-byte URL-safe Base64 service name (`0x23` + 4-byte endpoint ID + `0xFC, 0x9F, 0x5E` + `0x00, 0x00`) and TXT record `n` containing URL-safe Base64 `EndpointInfo`.
   - TCP frames are prefixed with a 4-byte big-endian length (`SANE_FRAME_LENGTH = 5 MB`).
   - Key exchange: UKEY2 (`P256_SHA512`, `AES_256_CBC-HMAC_SHA256`) -> HKDF-SHA256 -> D2D client/server keys -> AES-256-CBC encrypt/decrypt keys + HMAC-SHA256 send/recv keys. Server and client swap encrypt/decrypt key pairs.
   - QuickShare intentionally suppresses the UKEY2 4-digit PIN in notifications and UI.
4. **Concurrency & Threading:**
   - All `NWConnection` socket reads/writes and connection state machines run on the serial `NearbyConnection.dispatchQueue` (`app.quickshare.queue`, QoS `.userInitiated`).
   - Delegate callbacks (`MainAppDelegate`, `ShareExtensionDelegate`, `onDevicesChanged`, `onOutgoingTransferEvent`) are dispatched to `DispatchQueue.main`.
   - `NSMenu` structure in `AppDelegate` must only be mutated while the menu is closed (`statusMenuIsOpen == false`) to prevent menu jumping; while open, only existing `TransferCard` views are updated in place.
5. **Sandboxing & Security:**
   - Both `QuickShare` and `ShareExtension` are App Sandboxed (`com.apple.security.app-sandbox`).
   - Custom received-files folders must be persisted as security-scoped bookmarks (`ReceivedFiles` in `Preferences.swift`) and kept open with `startAccessingSecurityScopedResource()`.
   - `FavouritesStore` matches on device display name (case-insensitive) because Nearby Share does not expose a stable per-device identifier on incoming connections.
6. **Code Style:**
   - Tabs for indentation across Swift and Objective-C files.
   - No emojis in `.md` files.
