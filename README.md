# itsytv-core

[![Tests](https://github.com/nickustinov/itsytv-core/actions/workflows/tests.yml/badge.svg)](https://github.com/nickustinov/itsytv-core/actions/workflows/tests.yml)
[![Swift 5.10](https://img.shields.io/badge/swift-5.10-orange.svg)](https://swift.org)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-brightgreen.svg)](https://www.apple.com/macos/sonoma/)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-blue.svg)](https://www.apple.com/ios/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Control an Apple TV from Swift over the local network. ItsytvCore implements Companion Link, AirPlay 2 and MediaRemote for [Itsytv on Mac](https://github.com/nickustinov/itsytv-macos), iPhone and iPad.

## What it does

- **Device discovery** – finds Apple TVs on the local network via Bonjour
- **Nearest Apple TV** – optionally matches Bluetooth signals to discovered devices and reports a clear nearest match
- **Pairing** – SRP-based pair-setup (PIN entry) and pair-verify with Keychain-backed credential storage
- **Remote control** – HID button commands (d-pad, select, menu, home, play/pause, volume)
- **Text input** – live keyboard input to Apple TV text fields
- **Now playing** – artwork, title, artist, progress, and playback state via MRP protobuf messages
- **Apps and links** – launch installed apps, fetch their icons and open links supported by the Apple TV app handling them
- **Profiles** – list and switch between Apple TV profiles
- **AirPlay 2 tunnel** – HAP-encrypted AirPlay control channel with MRP transport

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
│   ├── HAPChannel / HAPSession # HAP-encrypted TCP
├── MRP/
│   ├── MRPManager        # Now-playing state and media commands
│   └── Proto/Generated/  # Protobuf Swift code
├── Models/               # AppleTVDevice, NowPlayingState, HAPCredentials, MediaCommand
└── Utilities/            # AppIconFetcher, AppOrderStorage
```

## Usage

Clone this repository alongside your app and add the local package to your Swift package dependencies.

```swift
.package(path: "../itsytv-core")
```

```swift
import ItsytvCore

let manager = AppleTVManager()
manager.startScanning()
```

Keep the manager alive while scanning. Observe `discoveredDevices`, call `connect(to:)` with the selected TV and handle the PIN prompt on first use. Call `stopScanning()` when discovery is no longer needed.

### Optional proximity

Call `startListeningForNearest()` when the user wants automatic selection. The host app needs a Bluetooth usage description and, on sandboxed macOS, the Bluetooth entitlement. The first call can prompt for access. Use `nearestDeviceID` only when it has a value. It returns `nil` if there is no recent signal or the readings are too close to call. Call `stopListeningForNearest()` when finished.

### Links and profiles

On a connected manager, `openLink(_:completion:)` reports whether the TV accepted the link. The destination app decides where it opens. Read the available profiles from `profiles` and pass one of those values to `switchProfile(to:)`.

## Requirements

- Swift 5.10+
- macOS 14.0+ or iOS 17.0+

## Testing

```bash
swift test
```

## Used by

- [Itsytv for macOS](https://github.com/nickustinov/itsytv-macos) – open source menu bar remote (`brew install --cask itsytv`)
- [Itsytv for iOS and iPadOS](https://itsytv.app) – touch-screen Apple TV remote on the App Store

## License

MIT License (c) 2026 Nick Ustinov – see [LICENSE](LICENSE) for details.

## Acknowledgements

Protocol implementation informed by [pyatv](https://github.com/postlund/pyatv), the comprehensive Python library for Apple TV control.
