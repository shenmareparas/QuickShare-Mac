<p align="center">
  <img src="docs/AppIcon.png" width="96" height="96" alt="QuickShare App Icon">
</p>

<h1 align="center">QuickShare for macOS</h1>

<p align="center">
  <strong>Google Quick Share (Nearby Share) for macOS — built for Apple Silicon &amp; Liquid Glass.</strong>
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#building-from-source">Building</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#troubleshooting">Troubleshooting</a> ·
  <a href="#license">License</a>
</p>

Exchange files, clipboard text, and links with Android devices on your local Wi-Fi network from a native macOS menu bar app. Derived from the public-domain [NearDrop](https://github.com/grishka/NearDrop) protocol core, QuickShare adds a PIN-free AirDrop-style accept flow, a floating Liquid Glass progress HUD, direct clipboard and custom URL scheme handling, transfer history, and two-way sharing from the menu bar or Finder.

---

## QuickShare vs. NearDrop

| Capability | NearDrop | QuickShare |
| --- | --- | --- |
| **Incoming text & OTPs** | Saves a `.txt` file | Copies directly to the clipboard |
| **Incoming links** | Opens in browser | Opens in browser or registered app (e.g., `spotify:`) |
| **Consent & PIN** | Notification with 4-digit PIN | PIN-free AirDrop-style **Decline** / **Accept** |
| **Transfer progress** | Single notification bar | Floating Liquid Glass HUD with native `NSProgressIndicator`, per-file bars in menu, and live menu bar rate |
| **Completion actions** | Basic notification | **Show in Finder** and **Open** directly from the notification |
| **Trusted devices** | Not supported | Favourites auto-accept silently (plus optional global auto-accept) |
| **Sending files** | Finder Share extension only | Finder Share extension **or** menu bar drag-and-drop / file picker |
| **Sending clipboard** | Not supported | One-click clipboard sharing (auto-detects URLs vs. plain text) |
| **Transfer history** | Not supported | Last 10 transfers persisted across restarts |
| **Launch at login** | Not supported | Native `SMAppService` toggle in Preferences |
| **QR code discovery** | Supported | Supported (for Samsung and other Android devices) |

---

## Features

### Receiving
- **AirDrop-Style Consent & Notifications:** Incoming transfers present a floating Liquid Glass prompt with side-by-side **Decline** / **Accept** buttons (no out-of-band PIN prompt or dropdown menu) that transitions directly into the live progress bar on accept. Completed file transfers offer **Show in Finder** and **Open** notification actions.
- **Native Floating Progress HUD:** Active sending and receiving transfers appear in a non-activating Liquid Glass panel in the top-right corner of the primary display with a native AppKit `NSProgressIndicator` bar, byte counts, speed/ETA, and a **Cancel** button (automatically hidden while the menu bar popover is open).
- **Direct Clipboard & App Link Routing:** Plain text and OTPs are copied straight to `NSPasteboard.general` without touching disk. Web links (`http://`, `https://`) and non-`file` custom app URL schemes with an installed macOS handler (such as `spotify:`) open directly in their registered app.
- **Trusted Favourites & Auto-Accept:** Devices added to Favourites in Preferences auto-accept silently with no consent prompt. An optional global auto-accept toggle is also available.
- **Custom Destination Folder:** Choose any destination folder in **Preferences -> Storage** (persisted via security-scoped bookmarks, falling back to **Downloads** if unavailable).

### Sending
- **Liquid Glass Menu Bar Popover:** Switch between **Send** and **History** with a native segmented control, toggle **Visible** / **Hidden** status from the header, drag and drop files onto the popover, pick files, pair via **QR Code**, or send your current clipboard in one click to any discovered Android device.
- **Finder Share Extension:** Right-click any file in Finder -> **Share -> QuickShare** (automatically launches QuickShare in the background if it is not already running).
- **Live Per-File Progress & Cancellation:** Track multi-file transfers with per-file progress rows, smoothed Mbps rates, time remaining, and one-click cancellation from the menu bar, popover, or HUD.

### General
- **Transfer History:** Keeps the last 10 sent and received items (`UserDefaults`). Click any entry to re-copy text, reopen a link, or reveal a file in Finder.
- **Network Visibility Toggle:** Hide your Mac from nearby devices at any time while retaining the ability to send files and clipboard snippets out.
- **Sandboxed & Native:** App Sandboxed (`com.apple.security.app-sandbox`), `LSUIElement` menu bar app with no Dock icon, and optional Launch at Login (`SMAppService`).

---

## Installation

1. Download the latest **`QuickShare-<version>.dmg`** from [Releases](../../releases).
2. Open the DMG and drag **QuickShare.app** into **Applications**.
3. Because the release is ad-hoc signed and **not notarized**, macOS Gatekeeper blocks the initial launch:
   - **Right-click `QuickShare.app` -> Open** and confirm (macOS remembers this for future launches), **or**
   - Run in Terminal:
     ```sh
     xattr -dr com.apple.quarantine /Applications/QuickShare.app
     ```
4. **Finder Share Extension:** Ensure the Xcode-built `QuickShare.app` is in `/Applications`, launch it once so LaunchServices registers the extension, and enable **QuickShare** under **System Settings -> General -> Login Items & Extensions -> Sharing**.

---

## Requirements

- **macOS 27.0** or later (Apple Silicon or Intel via Xcode; Apple Silicon via Command Line Tools)
- Mac and Android device on the **same Wi-Fi / LAN**
- **Xcode** (for `make` / `make xcode`, universal binaries, `ShareExtension.appex`, and `NotificationExtension.appex`) or **Xcode Command Line Tools** (for `make app` / `swift build`)

---

## Building from Source

```sh
# Full Xcode build (default target: builds QuickShare.app + ShareExtension + NotificationExtension)
make

# Build and launch without Xcode (Command Line Tools only, arm64)
make run

# Build distributable .dmg and .zip into build/
make package

# Build only the QuickShareKit protocol library via SwiftPM
swift build

# Run QuickShareKit loopback transfer & framing tests
swift test -c release --disable-sandbox

# Regenerate menu bar template icons from scripts/assets/Quickshare.svg
make icons

# Clean build artifacts
make clean
```

### Dual Build Notes
- **`make xcode`** (default `make` target): Builds all 20 targets in `QuickShare.xcodeproj`, including `ShareExtension.appex` and `NotificationExtension.appex`, and supports universal binaries.
- **`make app`** (`scripts/build-app-without-xcode.sh`): Compiles `QuickShareKit` via SwiftPM and links `QuickShare/` directly with `xcrun swiftc` + `clang`. Produces an arm64-only `build/QuickShare.app` without app extensions.

---

## Making Your Android Device Visible

Android devices only advertise over mDNS after receiving a Bluetooth LE beacon that third-party macOS apps cannot broadcast. Initiate discovery from the Android side:

- **Android / Samsung / Pixel devices:** Open **Quick Share -> Receive** (or **Google Files -> Quick Share**), or click **QR Code** in QuickShare's menu bar popover or Finder Share extension and scan it with your Android camera.

---

## Troubleshooting

**Android doesn't see my Mac:**
1. **Same network:** Confirm both devices are on the same SSID and subnet (not a guest network or Wi-Fi vs. separate Ethernet VLAN).
2. **Visibility enabled:** Check **Visible** in the menu bar popover header and **Visible to other devices** in Preferences.
3. **Local Network permission:** Enable **QuickShare** under **System Settings -> Privacy & Security -> Local Network**. Without it, macOS silently blocks Bonjour traffic.
4. **AP / Client isolation:** Public, hotel, or guest routers often block peer-to-peer mDNS traffic between clients.
5. **VPNs & Firewalls:** Disable active VPNs or allow QuickShare in the macOS firewall.
6. **Verify Bonjour advertisement from Terminal:**
   ```sh
   dns-sd -B _FC9F5ED42C8A._tcp
   ```
   A healthy visible Mac prints one active instance.

**Text or OTP rejected as "attachment type not supported":**
Android classifies shared text as plain text, URLs, phone numbers, addresses, or unclassified sensitive text (such as OTPs). QuickShare accepts all of these, routing non-links directly to `NSPasteboard.general`, and always includes a `textTitle` on outgoing text shares.

---

## Architecture

```text
Makefile                          Build, run, package, and icon targets
Package.swift                     Standalone SwiftPM manifest for QuickShareKit
QuickShare.xcodeproj/             Xcode project (QuickShare, ShareExtension, NotificationExtension, QuickShareKit)
QuickShare/                       macOS menu bar host app
  App/                            main.swift, AppDelegate, bridging header
  Features/                       MenuBarPopoverView, Preferences, TransferProgress, TransferProgressHUD
  Stores/                         PopoverViewModel, FavouritesStore
  Services/                       HistoryStore, TransferNotificationManager
  Resources/                      AppIcon.icon, Assets.xcassets, Info.plist, MainMenu.xib, entitlements, NDNotificationCenterHackery
QuickShareKit/                    Nearby Share protocol, UKEY2/HKDF/AES-CBC/HMAC-SHA256 crypto, Bonjour, Protobuf
ShareExtension/                   Finder Share Extension (ShareViewController, ShareExtensionView)
NotificationExtension/            UNNotificationContentExtension for expanded transfer notifications
scripts/                          CLT build, DMG/ZIP packaging, and menu bar icon generation scripts
docs/                             Protocol specification (PROTOCOL.md) and UI/icon assets
```

---

## Limitations

These constraints come from the Nearby Share protocol and macOS platform APIs:

- **Wi-Fi LAN only:** Wi-Fi Direct, Bluetooth, and Wi-Fi Aware transports used between mobile devices are not exposed to third-party macOS apps.
- **LAN-wide visibility:** When visible, your Mac is discoverable by any device on the same LAN. Disable visibility when not in use.
- **Name-based favourites:** Nearby Share does not expose a stable cryptographic device ID on incoming connections; Favourites match by display name as a convenience, not a security boundary.

---

## License

- **QuickShare app (`QuickShare/`, `ShareExtension/`, `NotificationExtension/`):** Licensed under the [MIT License](LICENSE).
- **Protocol core (`QuickShareKit/`):** Derived from the public-domain [NearDrop](https://github.com/grishka/NearDrop) project. See [NOTICE.md](NOTICE.md) for full attribution and third-party notices.
