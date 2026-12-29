# itsytv-core

[![Tests](https://github.com/nickustinov/itsytv-core/actions/workflows/tests.yml/badge.svg)](https://github.com/nickustinov/itsytv-core/actions/workflows/tests.yml)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg)](https://swift.org)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-brightgreen.svg)](https://www.apple.com/os/macos/)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-blue.svg)](https://www.apple.com/ios/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Use ItsytvCore to discover, pair with, and control an Apple TV from a Mac, iPhone, or iPad on the same local network. The package implements Companion Link, AirPlay 2, and MediaRemote.

## What it does

- **Device discovery** – finds Apple TVs on the local network via Bonjour
- **Nearest Apple TV** – optionally matches Bluetooth signals to discovered devices and reports a clear nearest match
- **Pairing** – SRP-based pair-setup (PIN entry) and pair-verify with Keychain-backed credential storage
- **Remote control** – HID button commands (d-pad, select, menu, home, play/pause, volume)
- **Text input** – live keyboard input to Apple TV text fields
- **Now playing** – artwork, title, artist, progress, and playback state via MRP protobuf messages
- **Apps and links** – launch installed apps, fetch their icons and open links in apps that support them
- **Profiles** – list and switch between Apple TV profiles
- **AirPlay 2 tunnel** – HAP-encrypted AirPlay control channel with MRP transport

## Getting started

Use a Swift 6 toolchain and target macOS 14+ or iOS 17+. The package manifest declares Swift tools 5.10, but several dependencies pinned in [Package.resolved](Package.resolved) require Swift 6.

### Add the package

Clone this repository alongside your app. These examples use `main`. The `1.0.0` tag predates proximity detection, links, and profiles.

In Xcode, add the local package and link the `ItsytvCore` product to your app target. If you use `Package.swift`, declare both the package and the product as shown here for a target named `Remote`.

```swift
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Remote",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [.package(path: "../itsytv-core")],
    targets: [
        .target(name: "Remote", dependencies: [
            .product(name: "ItsytvCore", package: "itsytv-core")
        ])
    ]
)
```

### Configure the host app

Add these entries to the app’s `Info.plist` so the system can request [local network access](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) and allow Bonjour discovery.

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>Find and control Apple TVs on your local network.</string>
<key>NSBonjourServices</key>
<array>
    <string>_companion-link._tcp</string>
</array>
```

For a sandboxed Mac app, enable **Outgoing Connections (Client)** under App Sandbox. Bluetooth is optional.

### Pair and send a command

Select a TV, then enter the PIN shown on its screen. The manager saves the pairing in the Keychain for future connections.

During pairing, the app sends its name to the Apple TV along with the Mac’s computer name or the label `iOS` on iPhone and iPad. For example, the paired device list can show `Itsytv (Living Room Mac)` or `Itsytv (iOS)`.

This SwiftUI view keeps the manager alive during discovery and pairing. It disconnects when the view disappears.

```swift
import SwiftUI
import ItsytvCore

struct RemoteView: View {
    @State private var manager = AppleTVManager()
    @State private var pin = ""

    var body: some View {
        VStack {
            switch manager.connectionStatus {
            case .disconnected:
                if manager.discoveredDevices.isEmpty {
                    ProgressView("Searching for Apple TVs…")
                } else {
                    List(manager.discoveredDevices) { tv in
                        Button(tv.name) { manager.connect(to: tv) }
                    }
                }
            case .connecting:
                ProgressView("Connecting…")
            case .pairing:
                SecureField("PIN on the Apple TV", text: $pin)
                Button("Pair") {
                    manager.submitPIN(pin)
                    pin = ""
                }
                .disabled(pin.isEmpty)
            case .connected:
                Button("Play / Pause") { manager.pressButton(.playPause) }
            case .localNetworkDenied:
                Text("Allow local network access in Settings.")
            case .error(let message):
                Text(message)
            }
            if manager.connectionStatus != .disconnected {
                Button(manager.connectionStatus == .connected ? "Disconnect" : "Back") {
                    pin = ""
                    manager.disconnect()
                    manager.refreshScanning()
                }
            }
        }
        .onAppear { manager.startScanning() }
        .onDisappear {
            manager.stopScanning()
            manager.disconnect()
        }
    }
}
```

### Optional proximity

Add `NSBluetoothAlwaysUsageDescription` to the app’s `Info.plist` and enable the Bluetooth entitlement for a sandboxed Mac app. While scanning for TVs, call `startListeningForNearest()` when the user requests proximity detection. The first call can prompt for Bluetooth access.

Match `nearestDeviceID` to a device in `discoveredDevices`. The value is `nil` when there’s no recent signal or the readings are too close to call. Your app decides whether to connect. Call `stopListeningForNearest()` when finished.

### Links and profiles

Once connected, call `openLink(_:completion:)` with a URL. The completion reports whether the TV accepted it. The receiving app decides what to show. To switch profiles, pass a value from `profiles` to `switchProfile(to:)`.

## Testing

On macOS, run the tests from the repository root.

```bash
swift test
```

## Architecture

```
Sources/ItsytvCore/
├── Discovery/            # Bonjour discovery and optional Bluetooth proximity
├── Protocol/
│   ├── AppleTVManager    # Orchestrator: discovery -> pairing -> session -> commands
│   ├── CompanionConnection / CompanionFrame  # TCP framing
│   ├── CompanionCommands # HID buttons, session start, app launching
│   ├── TextInputSession  # Live text input
│   ├── OPACK             # Apple's OPACK binary serialization
│   ├── BinaryPlist       # Binary plist with NSKeyedArchiver UIDs
│   └── TLV8              # TLV8 encoding for HomeKit-style pairing
├── Crypto/
│   ├── PairSetup         # SRP pair-setup flow (M1-M6)
│   ├── PairVerify        # Pair-verify flow (M1-M4)
│   ├── CompanionCrypto   # ChaCha20-Poly1305 session encryption
│   ├── CryptoHelpers     # Nonce padding, HKDF-SHA512
│   └── KeychainStorage   # Secure credential persistence
├── AirPlay/
│   ├── AirPlayControlChannel  # HTTP/RTSP with pair-verify and HAP encryption
│   ├── AirPlayPairVerify      # Pair-verify over AirPlay HTTP
│   ├── AirPlayMRPTunnel       # MRP transport over AirPlay 2
│   ├── DataStreamChannel      # MRP protobuf framing
│   └── HAPChannel / HAPSession # HAP-encrypted TCP
├── MRP/
│   ├── MRPManager        # Now-playing state and media commands
│   └── Proto/Generated/  # Protobuf Swift code
├── Models/               # AppleTVDevice, NowPlayingState, HAPCredentials, MediaCommand
└── Utilities/            # AppIconFetcher, AppOrderStorage
```

## Used by

- [Itsytv for macOS](https://github.com/nickustinov/itsytv-macos) – open source menu bar remote (`brew install --cask itsytv`)
- [Itsytv for iOS and iPadOS](https://itsytv.app) – touch-screen Apple TV remote on the App Store

## License

MIT License (c) 2026 Nick Ustinov – see [LICENSE](LICENSE) for details.

## Acknowledgements

Protocol implementation informed by [pyatv](https://github.com/postlund/pyatv), the comprehensive Python library for Apple TV control.
