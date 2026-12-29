import Foundation
import CoreGraphics
import CryptoKit
import os.log

private let log = CoreLog(category: "Manager")

enum TouchMotionProfile {
    static let touchpadSize: Double = 1000
    static let center: Double = touchpadSize / 2
    static let defaultReferenceSize = CGSize(width: 200, height: 200)
    static let sampleInterval: TimeInterval = 1.0 / 60.0
    static let inertiaProjectionTime: CGFloat = 0.075
    static let inertiaMaxDistanceRatio: CGFloat = 0.9
    static let inertiaMinimumVelocity: CGFloat = 120
    static let inertiaSteps = 8

    static func sanitizeReferenceSize(_ referenceSize: CGSize) -> CGSize {
        CGSize(
            width: referenceSize.width > 0 ? referenceSize.width : defaultReferenceSize.width,
            height: referenceSize.height > 0 ? referenceSize.height : defaultReferenceSize.height
        )
    }

    static func virtualDelta(for pointDelta: CGPoint, referenceSize: CGSize) -> CGPoint {
        let reference = sanitizeReferenceSize(referenceSize)
        return CGPoint(
            x: pointDelta.x * CGFloat(touchpadSize) / reference.width,
            y: pointDelta.y * CGFloat(touchpadSize) / reference.height
        )
    }

    static func inertiaVirtualDeltas(for velocity: CGPoint, referenceSize: CGSize) -> [CGPoint] {
        guard hypot(velocity.x, velocity.y) >= inertiaMinimumVelocity else { return [] }

        let reference = sanitizeReferenceSize(referenceSize)
        let projectedPointDelta = CGPoint(
            x: clamp(
                velocity.x * inertiaProjectionTime,
                min: -reference.width * inertiaMaxDistanceRatio,
                max: reference.width * inertiaMaxDistanceRatio
            ),
            y: clamp(
                velocity.y * inertiaProjectionTime,
                min: -reference.height * inertiaMaxDistanceRatio,
                max: reference.height * inertiaMaxDistanceRatio
            )
        )

        var previous = CGPoint.zero
        var deltas: [CGPoint] = []
        deltas.reserveCapacity(inertiaSteps)

        for step in 1...inertiaSteps {
            let progress = CGFloat(step) / CGFloat(inertiaSteps)
            let eased = 1 - (1 - progress) * (1 - progress)
            let current = CGPoint(
                x: projectedPointDelta.x * eased,
                y: projectedPointDelta.y * eased
            )
            deltas.append(
                virtualDelta(
                    for: CGPoint(x: current.x - previous.x, y: current.y - previous.y),
                    referenceSize: reference
                )
            )
            previous = current
        }

        return deltas
    }

    private static func clamp(_ value: CGFloat, min minValue: CGFloat, max maxValue: CGFloat) -> CGFloat {
        Swift.max(minValue, Swift.min(maxValue, value))
    }
}

/// Orchestrates the full lifecycle of connecting to an Apple TV:
/// discovery -> pair-setup (if needed) -> pair-verify -> encrypted commands.
@Observable
public final class AppleTVManager {
    /// Use an app-group `UserDefaults` instance when the app and widget extension
    /// need to share the last connected device across processes.
    public static func configurePersistence(userDefaults: UserDefaults) {
        LastConnectedDeviceStorage.userDefaults = userDefaults
    }

    public var connectionStatus: ConnectionStatus = .disconnected
    public var discoveredDevices: [AppleTVDevice] = []
    public var connectedDeviceName: String?
    /// Apple TV `tvOS` version reported in the `_systemInfo` reply (e.g. "26.5.0").
    /// `nil` until the handshake completes. Drives empty-state messaging in
    /// the apps grid since tvOS 26.5 beta silently drops the app-list fetch.
    public var osVersion: String?
    public var isScanning = false
    public var installedApps: [(bundleID: String, name: String)] = []
    /// The profiles on the connected Apple TV.
    public private(set) var profiles: [AppleTVProfile] = []
    public var keyboardFocused = false
    public var mrpManager = MRPManager()
    public var keyboardBlinkButton: CompanionButton = .select
    public var keyboardBlinkCounter = 0
    public var keyboardToggleCounter = 0
    public func triggerKeyboardBlink(_ button: CompanionButton) {
        keyboardBlinkButton = button
        keyboardBlinkCounter &+= 1
    }

    public var connectedDeviceID: String? { connectedDevice?.id }

    private var connection: CompanionConnection?
    private var pairSetup: PairSetup?
    private var partialCredentials: HAPCredentials?
    private var currentCredentials: HAPCredentials?
    private var connectedDevice: AppleTVDevice?

    /// Text input session state — kept alive while connected.
    private var textInputSessionUUID: Data?
    private var sentText = ""
    private var pendingCompanionCommands: [() -> Void] = []
    private var mrpRetryCount = 0
    private static let maxMRPRetries = 3
    private var isReconnecting = false
    private var companionRetryCount = 0
    private static let maxCompanionRetries = 3
    private var connectionGeneration: UInt64 = 0
    private var usedFallbackCredentials = false

    private let discovery = DeviceDiscovery()

    public init() {}

    // MARK: - Discovery

    public func startScanning() {
        isScanning = true
        discovery.start { [weak self] devices in
            self?.discoveredDevices = devices
        }
    }

    public func refreshScanning() {
        discovery.refresh()
    }

    /// Returns all resolved Bonjour services (including filtered ones) for debugging.
    public func debugDiscoveryDump() -> [[String: Any]] {
        discovery.allResolvedServices()
    }

    public func stopScanning() {
        isScanning = false
        discovery.stop()
    }

    // MARK: - Nearest Apple TV

    private let beacons = BeaconListener()

    /// Listens for the Bluetooth signals Apple TVs send, so `nearestDeviceID` is known. The first
    /// call asks the user for Bluetooth access.
    public func startListeningForNearest() {
        beacons.start()
    }

    /// The user hasn't answered the question for Bluetooth access yet, so listening asks it – or it's
    /// on the screen right now.
    public var listeningAsksForAccess: Bool {
        BeaconListener.accessIsUndecided
    }

    /// Stops listening and forgets what was heard.
    public func stopListeningForNearest() {
        beacons.stop()
    }

    /// The discovered Apple TV with a clearly stronger signal than the others; nil when it's too
    /// close to call, or nothing was heard lately.
    public var nearestDeviceID: String? {
        beacons.nearest(among: discovery.deviceIDsBySignalSource)
    }

    /// Goes up with every button, swipe and app the user sends, so an app can tell whether the
    /// remote is in use.
    public private(set) var inputCount = 0

    // MARK: - Connection

    public func connect(to device: AppleTVDevice) {
        connect(to: device, preservingPendingCommands: false)
    }

    @discardableResult
    public func connectToLastConnectedDevice() -> Bool {
        guard let device = LastConnectedDeviceStorage.load() else { return false }
        connect(to: device, preservingPendingCommands: false)
        return true
    }

    /// Device ID of the most recently connected Apple TV (persisted across
    /// launches), or `nil` if none has ever connected.
    public var lastConnectedDeviceID: String? {
        LastConnectedDeviceStorage.load()?.id
    }

    /// Sends an immediate keep-alive probe when connected so a socket that died
    /// while the app was suspended is detected right away instead of waiting for
    /// the next periodic keep-alive tick.
    public func checkConnection() {
        guard connectionStatus == .connected else { return }
        connection?.sendKeepAlive()
    }

    private func connect(
        to device: AppleTVDevice,
        preservingPendingCommands: Bool,
        credentials: HAPCredentials? = nil,
        allowFallbackCredentials: Bool = true
    ) {
        disconnect(clearPendingCommands: !preservingPendingCommands)
        let generation = connectionGeneration
        connectionStatus = .connecting
        self.connectedDevice = device
        self.connectedDeviceName = device.name
        LastConnectedDeviceStorage.save(device)

        let conn = CompanionConnection()
        self.connection = conn

        conn.onDisconnect = { [weak self, weak conn] error in
            DispatchQueue.main.async {
                guard let self, self.connectionGeneration == generation, self.connection === conn else { return }
                self.handleCompanionDisconnect(error: error, generation: generation)
            }
        }

        conn.onFrame = { [weak self, weak conn] frame in
            guard let self, let conn, self.connection === conn else { return }
            self.handleFrame(frame)
        }

        conn.onLocalNetworkDenied = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.connectionGeneration == generation else { return }
                self.connectionStatus = .localNetworkDenied
            }
        }

        // Check for stored credentials (exact device ID first, then Bonjour collision fallback).
        // If Keychain is temporarily unavailable (device still locked, OSStatus -25308),
        // abort cleanly instead of treating the Apple TV as unpaired and prompting for a PIN.
        // A pairing this build can never read (saved by a differently signed build) pairs
        // again; saving the new pairing deletes the old item first.
        let resolvedCredentials: HAPCredentials?
        if let credentials {
            resolvedCredentials = credentials
            usedFallbackCredentials = false
        } else {
            switch KeychainStorage.loadResult(for: device.id, allowNameFallback: false) {
            case .loaded(let exact):
                resolvedCredentials = exact
                usedFallbackCredentials = false
            case .unavailable(let status):
                log.warning("Keychain unavailable for \(device.id) (OSStatus \(status)) – aborting connect instead of re-pairing")
                disconnect(clearPendingCommands: !preservingPendingCommands)
                return
            case .unreadable(let status):
                log.warning("Saved pairing for \(device.id) can't be read (OSStatus \(status)) – pairing again")
                resolvedCredentials = nil
                usedFallbackCredentials = false
            case .notFound:
                if allowFallbackCredentials {
                    switch KeychainStorage.loadResult(for: device.id, allowNameFallback: true) {
                    case .loaded(let fallback):
                        resolvedCredentials = fallback
                        usedFallbackCredentials = true
                    case .unavailable(let status):
                        log.warning("Keychain unavailable during fallback for \(device.id) (OSStatus \(status)) – aborting connect instead of re-pairing")
                        disconnect(clearPendingCommands: !preservingPendingCommands)
                        return
                    case .unreadable, .notFound:
                        resolvedCredentials = nil
                        usedFallbackCredentials = false
                    }
                } else {
                    resolvedCredentials = nil
                    usedFallbackCredentials = false
                }
            }
        }

        let startSession: () -> Void
        if let credentials = resolvedCredentials {
            // Already paired – do pair-verify when connection is ready
            self.currentCredentials = credentials
            startSession = { [weak self] in
                self?.startPairVerify(credentials: credentials)
            }
        } else {
            // Need to pair first. The status stays `.connecting` until the Apple TV answers M1
            // (M2, when it shows the PIN) – a PIN prompt before that could wait forever.
            startSession = { [weak self] in
                guard let self, let conn = self.connection else { return }
                let setup = PairSetup(connection: conn)
                self.pairSetup = setup
                let m1Frame = setup.startPairing()
                conn.send(frame: m1Frame)
            }
        }

        conn.onConnect = { [weak self] in
            // Ready after a local network denial means the user allowed access in the meantime.
            DispatchQueue.main.async {
                guard let self, self.connectionGeneration == generation else { return }
                if self.connectionStatus == .localNetworkDenied {
                    self.connectionStatus = .connecting
                }
            }
            startSession()
        }
        conn.connectToService(name: device.name)
    }

    public func disconnect() {
        disconnect(clearPendingCommands: true)
    }

    private func disconnect(clearPendingCommands: Bool) {
        connectionGeneration &+= 1
        connection?.stopTextInput()
        mrpManager.disconnect()
        connection?.disconnect()
        connection = nil
        connectionStatus = .disconnected
        connectedDeviceName = nil
        connectedDevice = nil
        currentCredentials = nil
        usedFallbackCredentials = false
        textInputSessionUUID = nil
        keyboardFocused = false
        sentText = ""
        mrpRetryCount = 0
        companionRetryCount = 0
        isReconnecting = false
        installedApps = []
        profiles = []
        osVersion = nil
        if clearPendingCommands {
            pendingCompanionCommands.removeAll()
        }
    }

    // MARK: - Pairing

    public func submitPIN(_ pin: String) {
        guard let pairSetup, let connection else { return }

        // We should have received M2 by now (stored in pendingM2)
        guard let m2 = pendingM2 else {
            connectionStatus = .error("No challenge received from Apple TV")
            return
        }

        do {
            let m3Frame = try pairSetup.processChallengeAndProve(m2Frame: m2, pin: pin)
            connection.send(frame: m3Frame)
        } catch {
            DispatchQueue.main.async {
                self.connectionStatus = .error(error.localizedDescription)
            }
        }
    }

    // MARK: - Commands

    /// Toggle mute on/off via MRP HID event.
    /// Works with soundbars/receivers connected via HDMI-CEC.
    public func toggleMute() {
        mrpManager.toggleMute()
    }

    public func pressButton(_ button: CompanionButton, action: InputAction = .click) {
        performOrQueueCompanionCommand { [weak self] in
            guard let self else { return }
            switch action {
            case .click:
                let hold: TimeInterval = button == .siri ? 1.0 : 0.05
                self.connection?.pressButton(button, holdDuration: hold)
            case .doubleClick:
                self.connection?.doubleTapButton(button)
            case .hold:
                self.connection?.holdButton(button)
            }
        }
    }

    /// Button currently held down from the keyboard (between `pressDown` and `release`).
    public private(set) var heldButton: CompanionButton?

    /// Real press-and-hold: the button goes down now and stays down until `release`,
    /// so the Apple TV itself decides between a click and a hold – like the Siri Remote.
    public func pressDown(_ button: CompanionButton) {
        heldButton = button
        performOrQueueCompanionCommand { [weak self] in
            self?.connection?.sendButtonDown(button)
        }
    }

    public func release(_ button: CompanionButton) {
        if heldButton == button { heldButton = nil }
        performOrQueueCompanionCommand { [weak self] in
            self?.connection?.sendButtonUp(button)
        }
    }

    /// Send a touchpad swipe in the given direction, scaled by travel fraction (0–1).
    public func swipe(_ direction: SwipeDirection, fraction: CGFloat = 0.5) {
        performOrQueueCompanionCommand { [weak self] in
            guard let self else { return }
            let center: Int64 = 500
            // Short swipe ~80 units (single item), full-pad swipe ~400 units
            let distance = Int64(80 + 320 * min(1, max(0, fraction)))
            let (endX, endY): (Int64, Int64) = switch direction {
            case .up:    (center, center - distance)
            case .down:  (center, center + distance)
            case .left:  (center - distance, center)
            case .right: (center + distance, center)
            }
            self.connection?.sendSwipe(startX: center, startY: center, endX: endX, endY: endY, durationMs: 150)
        }
    }

    // MARK: - Real-time touch streaming

    private var touchLastNormalizedDx: CGFloat = 0
    private var touchLastNormalizedDy: CGFloat = 0
    private var touchLastTranslation: CGPoint = .zero
    private var touchReferenceSize: CGSize = TouchMotionProfile.defaultReferenceSize
    private var touchVirtualX: Double = TouchMotionProfile.center
    private var touchVirtualY: Double = TouchMotionProfile.center
    private var touchLastSendTime: TimeInterval = 0
    private var touchSequenceID: UInt64 = 0
    private var touchIsActive = false

    /// Begin a touch at the center of the virtual touchpad.
    public func touchBegan() {
        touchBegan(referenceSize: TouchMotionProfile.defaultReferenceSize)
    }

    /// Begin a touch using the provided reference touch surface size in points.
    public func touchBegan(referenceSize: CGSize) {
        inputCount &+= 1
        touchSequenceID &+= 1

        if touchIsActive {
            finishTouch()
        }

        touchReferenceSize = TouchMotionProfile.sanitizeReferenceSize(referenceSize)
        touchLastNormalizedDx = 0
        touchLastNormalizedDy = 0
        touchLastTranslation = .zero
        touchVirtualX = TouchMotionProfile.center
        touchVirtualY = TouchMotionProfile.center
        touchLastSendTime = 0
        touchIsActive = true
        connection?.sendTouchEvent(
            x: Int64(TouchMotionProfile.center),
            y: Int64(TouchMotionProfile.center),
            phase: .press
        )
    }

    /// Stream a touch move. `translation` is the cumulative drag offset in points.
    public func touchMoved(translation: CGPoint) {
        guard touchIsActive else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - touchLastSendTime >= TouchMotionProfile.sampleInterval else { return }
        touchLastSendTime = now

        applyTouchTranslation(translation)
    }

    /// Compatibility overload for clients that still send cumulative normalized offsets.
    public func touchMoved(dx: CGFloat, dy: CGFloat) {
        guard touchIsActive else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - touchLastSendTime >= TouchMotionProfile.sampleInterval else { return }
        touchLastSendTime = now

        applyNormalizedTouchTranslation(dx: dx, dy: dy)
    }

    /// End the touch at the current position, preserving the last finger movement and velocity.
    public func touchEnded(translation: CGPoint, velocity: CGPoint) {
        guard touchIsActive else { return }

        applyTouchTranslation(translation)

        let inertiaDeltas = TouchMotionProfile.inertiaVirtualDeltas(
            for: velocity,
            referenceSize: touchReferenceSize
        )
        guard !inertiaDeltas.isEmpty else {
            finishTouch()
            return
        }

        let sequenceID = touchSequenceID
        continueTouchInertia(with: inertiaDeltas, index: 0, sequenceID: sequenceID)
    }

    public func touchEnded(dx: CGFloat, dy: CGFloat) {
        guard touchIsActive else { return }
        applyNormalizedTouchTranslation(dx: dx, dy: dy)
        finishTouch()
    }

    public func launchApp(bundleID: String) {
        performOrQueueCompanionCommand { [weak self] in
            self?.connection?.launchApp(bundleID: bundleID)
        }
    }

    /// Open a link on the Apple TV, such as one shared from a streaming app: the matching app opens
    /// it there.
    /// - Parameter completion: Called on the main queue with whether an app took the link.
    public func openLink(_ link: URL, completion: ((Bool) -> Void)? = nil) {
        let link = SharedLink.forAppleTV(link)
        performOrQueueCompanionCommand { [weak self] in
            self?.connection?.openLink(link) { response in
                let opened = CompanionConnection.launched(response)
                log.info("Link \(opened ? "opened" : "refused"): \(link.absoluteString)")
                DispatchQueue.main.async { completion?(opened) }
            }
        }
    }

    /// Update the Apple TV text field to match `newText`.
    ///
    /// Sends only the diff: appends new characters when typing forward,
    /// or clears and re-types when characters are deleted (backspace).
    public func updateRemoteText(_ newText: String) {
        guard let connection else { return }

        let ensureSession: (@escaping (Data) -> Void) -> Void = { [weak self] handler in
            if let uuid = self?.textInputSessionUUID {
                handler(uuid)
                return
            }
            connection.stopTextInput { _ in
                connection.startTextInput { response in
                    guard let content = response["_c"],
                          let tiData = content["_tiD"]?.dataValue,
                          let result = try? TextInputSession.decodeStartResponse(tiData) else {
                        log.debug("No active text field")
                        return
                    }
                    self?.textInputSessionUUID = result.sessionUUID
                    handler(result.sessionUUID)
                }
            }
        }

        ensureSession { [weak self] uuid in
            guard let self else { return }
            if newText.hasPrefix(self.sentText) {
                // Typed forward — send only the new characters
                let added = String(newText.dropFirst(self.sentText.count))
                if !added.isEmpty {
                    connection.sendTextInputEvent(added, sessionUUID: uuid)
                }
            } else {
                // Backspace or edit — atomic clear + replace in one event
                connection.replaceTextInputEvent(newText, sessionUUID: uuid)
            }
            self.sentText = newText
        }
    }

    /// Reset local text tracking (call when closing keyboard).
    public func resetTextInputState() {
        sentText = ""
    }

    private func applyTouchTranslation(_ translation: CGPoint) {
        let pointDelta = CGPoint(
            x: translation.x - touchLastTranslation.x,
            y: translation.y - touchLastTranslation.y
        )
        guard pointDelta != .zero else { return }

        touchLastTranslation = translation
        applyVirtualDelta(TouchMotionProfile.virtualDelta(for: pointDelta, referenceSize: touchReferenceSize))
    }

    private func applyNormalizedTouchTranslation(dx: CGFloat, dy: CGFloat) {
        let deltaDx = Double(dx - touchLastNormalizedDx) * TouchMotionProfile.center
        let deltaDy = Double(dy - touchLastNormalizedDy) * TouchMotionProfile.center
        guard deltaDx != 0 || deltaDy != 0 else { return }

        touchLastNormalizedDx = dx
        touchLastNormalizedDy = dy
        applyVirtualDelta(CGPoint(x: CGFloat(deltaDx), y: CGFloat(deltaDy)))
    }

    private func applyVirtualDelta(_ virtualDelta: CGPoint) {
        guard touchIsActive else { return }

        var remainingX = Double(virtualDelta.x)
        var remainingY = Double(virtualDelta.y)

        while abs(remainingX) > .ulpOfOne || abs(remainingY) > .ulpOfOne {
            let targetX = touchVirtualX + remainingX
            let targetY = touchVirtualY + remainingY

            if isWithinTouchBounds(x: targetX, y: targetY) {
                touchVirtualX = targetX
                touchVirtualY = targetY
                connection?.sendTouchEvent(
                    x: Int64(touchVirtualX.rounded()),
                    y: Int64(touchVirtualY.rounded()),
                    phase: .hold
                )
                return
            }

            let fraction = min(
                fractionToBoundary(current: touchVirtualX, delta: remainingX),
                fractionToBoundary(current: touchVirtualY, delta: remainingY)
            )
            let clampedFraction = Swift.max(0, Swift.min(1, fraction))

            touchVirtualX = clampTouchCoordinate(touchVirtualX + remainingX * clampedFraction)
            touchVirtualY = clampTouchCoordinate(touchVirtualY + remainingY * clampedFraction)
            connection?.sendTouchEvent(
                x: Int64(touchVirtualX.rounded()),
                y: Int64(touchVirtualY.rounded()),
                phase: .release
            )

            remainingX *= 1 - clampedFraction
            remainingY *= 1 - clampedFraction
            touchVirtualX = TouchMotionProfile.center
            touchVirtualY = TouchMotionProfile.center
            connection?.sendTouchEvent(
                x: Int64(TouchMotionProfile.center),
                y: Int64(TouchMotionProfile.center),
                phase: .press
            )
        }
    }

    private func continueTouchInertia(with deltas: [CGPoint], index: Int, sequenceID: UInt64) {
        guard index < deltas.count else {
            finishTouch()
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + TouchMotionProfile.sampleInterval) { [weak self] in
            guard let self else { return }
            guard self.touchIsActive, self.touchSequenceID == sequenceID else { return }

            self.applyVirtualDelta(deltas[index])
            self.continueTouchInertia(with: deltas, index: index + 1, sequenceID: sequenceID)
        }
    }

    private func finishTouch() {
        guard touchIsActive else { return }

        connection?.sendTouchEvent(
            x: Int64(touchVirtualX.rounded()),
            y: Int64(touchVirtualY.rounded()),
            phase: .release
        )
        touchIsActive = false
    }

    private func isWithinTouchBounds(x: Double, y: Double) -> Bool {
        (0...TouchMotionProfile.touchpadSize).contains(x) &&
        (0...TouchMotionProfile.touchpadSize).contains(y)
    }

    private func fractionToBoundary(current: Double, delta: Double) -> Double {
        guard delta != 0 else { return .infinity }
        if delta > 0 {
            return (TouchMotionProfile.touchpadSize - current) / delta
        }
        return -current / delta
    }

    private func clampTouchCoordinate(_ value: Double) -> Double {
        Swift.max(0, Swift.min(TouchMotionProfile.touchpadSize, value))
    }

    // MARK: - Frame handling

    private var pendingM2: CompanionFrame?
    private var pendingPairVerify: PairVerify?

    private func handleFrame(_ frame: CompanionFrame) {
        log.debug("Frame received: type=\(String(describing: frame.type)) payload=\(frame.payload.count) bytes")
        switch frame.type {
        case .pairSetupNext:
            handlePairSetupResponse(frame)
        case .pairVerifyNext:
            handlePairVerifyResponse(frame)
        case .opackEncrypted, .opackUnencrypted:
            handleOPACKMessage(frame)
        default:
            break
        }
    }

    private func handlePairSetupResponse(_ frame: CompanionFrame) {
        guard let pairSetup else { return }

        // Determine which step based on TLV seqNo
        let opack: OPACK.Value
        do {
            opack = try OPACK.unpack(frame.payload)
        } catch {
            log.error("Failed to unpack pair-setup response: \(error.localizedDescription)")
            return
        }
        guard let pd = opack["_pd"]?.dataValue else { return }
        let tlv = TLV8.decode(pd)
        guard let seqData = TLV8.find(.seqNo, in: tlv), let seq = seqData.first else { return }

        switch seq {
        case 0x02: // M2: got salt + server public key, need PIN
            pendingM2 = frame
            DispatchQueue.main.async {
                self.connectionStatus = .pairing
            }

        case 0x04: // M4: got server proof, send M5
            do {
                let (m5Frame, partialCreds) = try pairSetup.verifyAndExchangeIdentity(m4Frame: frame)
                self.partialCredentials = partialCreds
                connection?.send(frame: m5Frame)
            } catch {
                log.error("Pair-setup M4/M5 failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.connectionStatus = .error(error.localizedDescription)
                }
            }

        case 0x06: // M6: got server identity, pairing complete
            do {
                guard let partial = partialCredentials else { return }
                let credentials = try pairSetup.processServerIdentity(m6Frame: frame, partialCredentials: partial)
                log.info("Pair-setup complete — serverID: \(credentials.serverID)")

                if let deviceID = connectedDeviceID {
                    do {
                        try KeychainStorage.save(credentials: credentials, for: deviceID)
                    } catch {
                        log.error("Failed to save credentials: \(error.localizedDescription)")
                    }
                }

                // tvOS 27 ignores pair-verify on the pair-setup connection and
                // only closes it ~30 s later, so verify on a fresh connection
                // (as pyatv does).
                guard let device = connectedDevice else { return }
                DispatchQueue.main.async {
                    self.connect(to: device, preservingPendingCommands: true, credentials: credentials)
                }
            } catch {
                log.error("Pair-setup M6 failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.connectionStatus = .error(error.localizedDescription)
                }
            }

        default:
            break
        }
    }

    private func startPairVerify(credentials: HAPCredentials) {
        guard let connection else { return }
        let verify = PairVerify(credentials: credentials)
        self.pendingPairVerify = verify
        let m1 = verify.startVerify()
        connection.send(frame: m1)
    }

    private func handlePairVerifyResponse(_ frame: CompanionFrame) {
        guard let verify = pendingPairVerify else { return }

        let opack: OPACK.Value
        do {
            opack = try OPACK.unpack(frame.payload)
        } catch {
            log.error("Failed to unpack pair-verify response: \(error.localizedDescription)")
            return
        }
        guard let pd = opack["_pd"]?.dataValue else { return }
        let tlv = TLV8.decode(pd)
        guard let seqData = TLV8.find(.seqNo, in: tlv), let seq = seqData.first else { return }

        switch seq {
        case 0x02: // M2: got server ephemeral + encrypted proof
            do {
                let m3Frame = try verify.processAndProve(m2Frame: frame)
                connection?.send(frame: m3Frame)
            } catch {
                log.error("Pair-verify M2 failed: \(error.localizedDescription)")

                // Identity mismatch means the Apple TV was factory-reset or replaced,
                // or a Bonjour fallback matched a different Apple TV sharing the same base name.
                if let device = connectedDevice, case .identityMismatch = error as? PairVerify.Error {
                    if usedFallbackCredentials {
                        log.info("Identity mismatch on Bonjour fallback for \(device.id) – pairing fresh without deleting other device credentials")
                    } else {
                        log.info("Identity mismatch for \(device.id) – deleting stale credentials and re-pairing")
                        KeychainStorage.delete(for: device.id)
                    }
                    DispatchQueue.main.async {
                        self.connect(to: device, preservingPendingCommands: false, allowFallbackCredentials: false)
                    }
                    return
                }

                if isReconnecting {
                    log.info("Pair-verify failed during reconnect – retrying")
                    let generation = connectionGeneration
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.connectionGeneration == generation else { return }
                        self.connection?.disconnect()
                        self.connection = nil
                        if self.companionRetryCount < Self.maxCompanionRetries {
                            self.companionRetryCount += 1
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                                guard let self, self.connectionGeneration == generation else { return }
                                self.reconnectCompanion(generation: generation)
                            }
                        } else {
                            log.warning("Companion reconnect retries exhausted")
                            self.companionRetryCount = 0
                            self.isReconnecting = false
                            if self.connectionStatus == .connecting {
                                self.connectionStatus = .error(error.localizedDescription)
                            }
                        }
                    }
                } else {
                    let message: String
                    if error is CryptoKit.CryptoKitError {
                        message = "Pairing credentials are invalid – try unpairing and pairing again"
                    } else {
                        message = error.localizedDescription
                    }
                    DispatchQueue.main.async {
                        self.connectionGeneration &+= 1
                        self.connection?.disconnect()
                        self.connection = nil
                        self.currentCredentials = nil
                        self.connectionStatus = .error(message)
                    }
                }
            }

        case 0x04: // M4: verify complete, enable encryption
            do {
                try verify.verifyM4(frame)
            } catch {
                log.error("Pair-verify M4 failed: \(error.localizedDescription)")
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    self.connectionGeneration &+= 1
                    self.connection?.disconnect()
                    self.connection = nil
                    self.currentCredentials = nil
                    self.isReconnecting = false
                    self.companionRetryCount = 0
                    self.connectionStatus = .error(message)
                }
                return
            }

            if let crypto = verify.deriveTransportKeys() {
                connection?.enableEncryption(crypto)
                isReconnecting = false
                companionRetryCount = 0
                log.info("Pair-verify complete, encrypted session established")
                self.startSession()
            } else {
                log.error("Failed to derive transport keys")
                DispatchQueue.main.async {
                    self.connectionStatus = .error("Failed to derive session keys")
                }
            }

        default:
            break
        }
    }

    private func startSession() {
        fetchOSVersion()
        startCompanionSession()
        startMRPViaTunnel()
    }

    /// Fire-and-forget `_systemInfo` to read the device's `_osV`. We don't
    /// gate session start on this — the version is informational only, used
    /// by the UI to surface a tvOS-26.5-beta-specific empty state.
    private func fetchOSVersion() {
        guard let credentials = currentCredentials else { return }
        connection?.sendSystemInfo(
            clientID: credentials.clientID,
            clientPublicKey: credentials.clientLTPK,
            deviceModel: Self.hardwareModel
        ) { [weak self] response in
            guard let osV = response["_c"]?["_osV"]?.stringValue else { return }
            log.info("Apple TV osVersion=\(osV)")
            DispatchQueue.main.async { self?.osVersion = osV }
        }
    }

    /// iPhone hardware identifier (e.g. "iPhone17,1"). Sent in `_systemInfo`
    /// as the `model` field; tvOS uses it for client-side display only.
    private static var hardwareModel: String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "iPhone17,1" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    private func startCompanionSession() {
        connection?.startSession { [weak self] sid in
            if let sid {
                log.info("Session ready, SID=0x\(String(sid, radix: 16))")
            } else {
                log.warning("Session start failed, attempting fetchApps anyway")
            }
            self?.connection?.startKeepAlive()
            self?.connection?.startTouchSession()
            // The initial response also covers a field that was already focused.
            if let connection = self?.connection {
                connection.startTextInput { [weak self, weak connection] response in
                    guard let connection else { return }
                    self?.reportKeyboardFocus(response["_c"], from: connection)
                }
            }
            // tvOS 26.5+ silently drops FetchLaunchableApplicationsEvent
            // unless we register a TV-remote-control session first. On older
            // tvOS the device replies harmlessly or ignores it — the 2 s
            // timeout below makes sure we still proceed in either case.
            let generation = self?.connectionGeneration
            var didProceed = false
            let proceed: () -> Void = { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.connectionGeneration == generation, !didProceed else { return }
                    didProceed = true
                    self.connectionStatus = .connected
                    self.discovery.pause()
                    self.flushPendingCompanionCommands()
                    self.fetchApps()
                    self.fetchProfiles()
                }
            }
            self?.connection?.startTVRCSession { proceed() }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) {
                proceed()
            }
        }
    }

    private func handleCompanionDisconnect(error: Swift.Error?, generation: UInt64) {
        guard connectionGeneration == generation else { return }

        if connectionStatus == .connected || (connectionStatus == .connecting && currentCredentials != nil) {
            connection?.stopKeepAlive()
            connection?.stopTextInput()
            connection = nil
            textInputSessionUUID = nil
            keyboardFocused = false
            sentText = ""

            if companionRetryCount < Self.maxCompanionRetries {
                companionRetryCount += 1
                isReconnecting = true
                log.info("Companion link closed while session active – retrying (\(companionRetryCount)/\(Self.maxCompanionRetries))")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.connectionGeneration == generation else { return }
                    self.reconnectCompanion(generation: generation)
                }
            } else {
                log.warning("Companion reconnect retries exhausted")
                companionRetryCount = 0
                isReconnecting = false
                if connectionStatus == .connecting {
                    if let error {
                        connectionStatus = .error(error.localizedDescription)
                    } else {
                        connectionStatus = .disconnected
                    }
                    connectedDeviceName = nil
                    connectedDevice = nil
                    currentCredentials = nil
                }
            }
            return
        }

        if let error {
            connectionStatus = .error(error.localizedDescription)
        } else {
            connectionStatus = .disconnected
        }
        connectedDeviceName = nil
        connectedDevice = nil
    }

    private func reconnectCompanion(generation: UInt64) {
        guard connectionGeneration == generation else { return }
        guard let device = connectedDevice, let credentials = currentCredentials else {
            log.warning("Cannot reconnect companion: no device or credentials")
            return
        }

        isReconnecting = true
        log.info("Reconnecting companion link to \(device.name)")
        let conn = CompanionConnection()
        self.connection = conn

        conn.onDisconnect = { [weak self, weak conn] error in
            DispatchQueue.main.async {
                guard let self, self.connectionGeneration == generation, self.connection === conn else { return }
                self.handleCompanionDisconnect(error: error, generation: generation)
            }
        }

        conn.onFrame = { [weak self, weak conn] frame in
            guard let self, let conn, self.connection === conn else { return }
            self.handleFrame(frame)
        }

        conn.onConnect = { [weak self] in
            self?.startPairVerify(credentials: credentials)
        }
        conn.connectToService(name: device.name)
    }

    private func performOrQueueCompanionCommand(_ command: @escaping () -> Void) {
        inputCount &+= 1
        if connectionStatus == .connected, connection != nil {
            command()
            return
        }

        pendingCompanionCommands.append(command)
        guard ensureCompanionConnectionForPendingCommands() else {
            log.warning("Dropping queued command: no saved device available")
            pendingCompanionCommands.removeAll()
            return
        }
    }

    private func ensureCompanionConnectionForPendingCommands() -> Bool {
        if connectionStatus == .connected, connection != nil {
            return true
        }
        // A connection is under way – a denied one keeps waiting for local network access.
        if connectionStatus == .connecting || connectionStatus == .pairing || connectionStatus == .localNetworkDenied {
            return true
        }

        guard let device = connectedDevice ?? LastConnectedDeviceStorage.load() else {
            return false
        }

        connect(to: device, preservingPendingCommands: true)
        return true
    }

    private func flushPendingCompanionCommands() {
        guard !pendingCompanionCommands.isEmpty else { return }

        let commands = pendingCompanionCommands
        pendingCompanionCommands.removeAll()
        for command in commands {
            command()
        }
    }

    private func startMRPViaTunnel() {
        guard !mrpManager.isConnected else { return }
        guard let device = connectedDevice, !device.host.isEmpty, let creds = currentCredentials else {
            log.warning("Cannot start MRP: no device host or credentials")
            return
        }

        // AirPlay runs on port 7000 on the same host as companion-link
        let airplayPort: UInt16 = 7000
        let attempt = mrpRetryCount + 1
        log.info("Starting MRP via AirPlay tunnel: \(device.host):\(airplayPort) (attempt \(attempt))")
        mrpManager.onDisconnect = { [weak self] error in
            guard let self else { return }
            if self.connectionStatus == .connected {
                if self.mrpRetryCount < Self.maxMRPRetries {
                    self.mrpRetryCount += 1
                    log.info("MRP tunnel lost — retrying (\(self.mrpRetryCount)/\(Self.maxMRPRetries))")
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                        self?.startMRPViaTunnel()
                    }
                } else {
                    log.info("MRP tunnel lost — max retries reached, disconnecting")
                    self.mrpRetryCount = 0
                    self.connectionStatus = .disconnected
                    self.connectedDeviceName = nil
                    self.connectedDevice = nil
                }
            }
        }
        mrpManager.onReady = { [weak self] in
            self?.mrpRetryCount = 0
        }
        mrpManager.onKeyboardFocusChange = { [weak self] focused in
            DispatchQueue.main.async {
                self?.keyboardFocused = focused
            }
        }
        mrpManager.connect(host: device.host, port: airplayPort, credentials: creds)
    }

    public func fetchApps() {
        connection?.fetchApps { [weak self] apps in
            DispatchQueue.main.async {
                self?.installedApps = apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
    }

    // MARK: - Profiles

    private func fetchProfiles() {
        connection?.fetchProfiles { [weak self] profiles in
            log.info("Profiles: \(profiles.count)")
            DispatchQueue.main.async { self?.profiles = profiles }
        }
    }

    public func switchProfile(to profile: AppleTVProfile) {
        performOrQueueCompanionCommand { [weak self] in
            self?.connection?.switchProfile(to: profile) { response in
                log.info("Switch profile reply: \(response)")
            }
        }
    }

    // MARK: - App ordering

    public var orderedGridItems: [AppGridItem] {
        let saved = connectedDeviceID.flatMap { AppOrderStorage.load(deviceID: $0) }
        return AppOrderStorage.applyOrder(
            savedItems: saved,
            apps: installedApps,
            builtInBundleIDs: BuiltInApps.bundleIDs
        )
    }

    /// Legacy flat ordering (for callers not yet migrated).
    public var orderedApps: [(bundleID: String, name: String)] {
        let savedOrder = connectedDeviceID.flatMap { AppOrderStorage.loadFlat(deviceID: $0) }
        return AppOrderStorage.applyOrder(
            savedOrder: savedOrder,
            apps: installedApps,
            builtInBundleIDs: BuiltInApps.bundleIDs
        )
    }

    public func saveGridItems(_ items: [AppGridItem]) {
        guard let deviceID = connectedDeviceID else { return }
        AppOrderStorage.save(deviceID: deviceID, items: AppOrderStorage.toDTO(items))
    }

    public func saveAppOrder(_ bundleIDs: [String]) {
        guard let deviceID = connectedDeviceID else { return }
        AppOrderStorage.save(deviceID: deviceID, order: bundleIDs)
    }


    private func reportKeyboardFocus(_ content: OPACK.Value?, from source: CompanionConnection) {
        let inputData = content?["_tiD"]?.dataValue
        let sessionID = inputData.flatMap { data in
            (try? TextInputSession.decodeStartResponse(data))?.sessionUUID
        }
        let isFocused = inputData != nil

        DispatchQueue.main.async { [weak self, weak source] in
            guard let self, let source, self.connection === source else { return }
            if self.textInputSessionUUID != sessionID || !isFocused {
                self.sentText = ""
            }
            self.textInputSessionUUID = sessionID
            self.keyboardFocused = isFocused
        }
    }

    private func handleOPACKMessage(_ frame: CompanionFrame) {
        let message: OPACK.Value
        do {
            message = try OPACK.unpack(frame.payload)
        } catch {
            log.warning("Failed to unpack OPACK payload (\(frame.payload.count) bytes): \(error.localizedDescription)")
            return
        }
        let type = message["_t"]?.intValue
        let keys = message.dictValue?.map { String(describing: $0.key) } ?? []
        log.debug("OPACK message: _t=\(type ?? -1) keys=\(keys)")

        switch type {
        case CompanionMessageType.event.rawValue:
            let eventName = message["_i"]?.stringValue
            log.debug("Event: \(eventName ?? "?")")
            if let connection {
                if eventName == "_tiStarted" {
                    reportKeyboardFocus(message["_c"], from: connection)
                } else if eventName == "_tiStopped" {
                    reportKeyboardFocus(nil, from: connection)
                }
            }

        case CompanionMessageType.response.rawValue:
            let xid = message["_x"]?.intValue ?? -1
            connection?.dispatchResponse(xid: xid, message: message)

        default:
            log.debug("Unhandled OPACK message type: \(type ?? -1)")
        }
    }
}
