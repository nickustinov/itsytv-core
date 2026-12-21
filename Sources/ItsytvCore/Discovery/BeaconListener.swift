import CoreBluetooth
import Foundation

private let log = CoreLog(category: "Nearest")

/// Listens for the Bluetooth signals of Apple TVs in short rounds, so the radio rests most of the
/// time.
///
/// macOS hands apps the Apple TV's beacon, with its address. iOS removes everything Apple's devices
/// put in there, but fills in the names of the ones it knows, and an Apple TV's name is also its
/// Bonjour name.
@Observable
final class BeaconListener: NSObject {
    /// An Apple TV in the room is heard 3–6 times a second.
    private static let roundLength: TimeInterval = 4
    private static let pauseLength: TimeInterval = 11

    private var central: CBCentralManager?
    private var timer: Timer?
    @ObservationIgnored private var readings = BeaconReadings()
    private var isRunning = false
    private(set) var isScanning = false

    static var accessIsUndecided: Bool { CBCentralManager.authorization == .notDetermined }

    /// The first call asks the user for Bluetooth access.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        if let central {
            if central.state == .poweredOn { startRound() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        endListening()
    }

    func nearest(among appleTVs: [String: String]) -> String? {
        let now = Date()
        log.info("Strengths: \(readings.strengths(at: now).filter { appleTVs[$0.key] != nil })")
        return readings.nearest(among: appleTVs, at: now)
    }

    private func startRound() {
        guard let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        schedule(after: Self.roundLength) { $0.finishRound() }
    }

    private func finishRound() {
        central?.stopScan()
        isScanning = false
        readings.finishRound(at: Date())
        schedule(after: Self.pauseLength) { $0.startRound() }
    }

    private func endListening() {
        timer?.invalidate()
        timer = nil
        if central?.state == .poweredOn { central?.stopScan() }
        isScanning = false
        readings = BeaconReadings()
    }

    /// In the common modes, so rounds go on while a menu is open.
    private func schedule(after delay: TimeInterval, _ action: @escaping (BeaconListener) -> Void) {
        timer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            action(self)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

extension BeaconListener: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log.info("Bluetooth state \(central.state.rawValue), access \(CBCentralManager.authorization.rawValue)")
        guard isRunning else { return }
        if central.state == .poweredOn {
            startRound()
        } else {
            endListening()
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let beacon = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
            .flatMap(AirPlayBeacon.init(manufacturerData:))
        guard let source = beacon?.address ?? peripheral.name else { return }
        readings.heard(source, rssi: RSSI.intValue)
    }
}
