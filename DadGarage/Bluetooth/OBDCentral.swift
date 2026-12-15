import CoreBluetooth
import Foundation

@MainActor final class OBDCentral: NSObject, VehicleDataProviding, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum State: String {
        case idle = "Not connected"
        case scanning = "Searching for OBD adapter"
        case connecting = "Connecting to adapter"
        case initializing = "Setting up adapter"
        case discovering = "Discovering vehicle sensors"
        case connected = "Receiving vehicle data"
        case bluetoothUnavailable = "Bluetooth unavailable"
        case failed = "Couldn’t communicate with the adapter"
        case noVehicleResponse = "Adapter connected. Turn the ignition on and retry."
    }

    private enum Request {
        case setup(String)
        case support(UInt8)
        case reading(UInt8)
        case protocolNumber
        case storedCodes

        var command: String {
            switch self {
            case .setup(let command): return command
            case .protocolNumber: return "ATDPN"
            case .storedCodes: return "03"
            case .support(let pid), .reading(let pid): return String(format: "01%02X", Int(pid))
            }
        }
    }

    enum CodeScan: Equatable {
        case idle, reading, results([String]), noResponse
    }

    private(set) var codeScan: CodeScan = .idle
    private var readProtocolNumber = false
    private var isCAN: Bool?
    private var scanCodesRequested = false
    private var autoScanRequested = false

    func scanStoredCodes() {
        guard state == .connected, codeScan != .reading else { return }
        scanCodesRequested = true
        codeScan = .reading
    }

    var latest: VehicleSnapshot { poller.snapshot }
    var onReading: ((VehicleSnapshot) -> Void)?
    private(set) var state: State = .idle
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var pendingServices: Set<CBService> = []
    private var serialPairs: [(write: CBCharacteristic, notify: CBCharacteristic)] = []
    private var serialPair: (write: CBCharacteristic, notify: CBCharacteristic)?
    private var awaitingSubscription = false
    private var poller = Mode01Poller()
    private var setupCommands: [String] = []
    private var pendingRequest: Request?
    private var incoming = ""
    private var work: Task<Void, Never>?
    private var active = false
    private var attempts = 0
    private let rememberedKey = "rememberedOBDPeripheral"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func start() async { scan() }

    func stop() async {
        active = false
        stopConnection()
        state = .idle
    }

    func scan() {
        guard ![.scanning, .connecting, .initializing, .discovering, .connected].contains(state) else { return }
        active = true
        beginScan()
    }

    private func beginScan() {
        stopConnection()
        guard central.state == .poweredOn else {
            state = .bluetoothUnavailable
            return
        }
        state = .scanning
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        schedule(after: .seconds(15)) { $0.fail(.failed) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard active else { return }
        if central.state == .poweredOn {
            if state == .bluetoothUnavailable { beginScan() }
        } else {
            stopConnection()
            state = .bluetoothUnavailable
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard state == .scanning else { return }
        let remembered = UserDefaults.standard.string(forKey: rememberedKey)
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "").uppercased()
        guard peripheral.identifier.uuidString == remembered || ["VEEPEAK", "OBD", "VLINK", "ELM327", "CARISTA"].contains(where: name.contains) else { return }
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        state = .connecting
        central.connect(peripheral)
        schedule(after: .seconds(12)) { $0.fail(.failed) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral, state == .connecting else { return }
        state = .initializing
        peripheral.discoverServices(nil)
        schedule(after: .seconds(8)) { $0.fail(.failed) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        fail(.failed)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        stopConnection()
        state = .idle
        if active {
            schedule(after: .seconds(2)) { $0.beginScan() }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral, state == .initializing else { return }
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            fail(.failed)
            return
        }
        pendingServices = Set(services)
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, pendingServices.remove(service) != nil else { return }
        if error == nil, let characteristics = service.characteristics {
            let writers = characteristics.filter { !$0.properties.intersection([.write, .writeWithoutResponse]).isEmpty }
            let receivers = characteristics.filter { !$0.properties.intersection([.notify, .indicate]).isEmpty }
            serialPairs += writers.flatMap { writer in receivers.map { (writer, $0) } }
        }
        if pendingServices.isEmpty { tryNextSerialPair() }
    }

    private func tryNextSerialPair() {
        guard let peripheral else { return }
        let previousReceiver = serialPair?.notify
        guard !serialPairs.isEmpty else {
            fail(.failed)
            return
        }

        // Try a dedicated TX/RX pair before a combined characteristic.
        if let index = serialPairs.firstIndex(where: { $0.write !== $0.notify }) {
            serialPair = serialPairs.remove(at: index)
        } else {
            serialPair = serialPairs.removeFirst()
        }
        guard let serialPair else { return }
        pendingRequest = nil
        incoming = ""
        setupCommands = ["ATZ", "ATE0", "ATL0", "ATS1", "ATH0", "ATSP0"]
        if let previousReceiver, previousReceiver !== serialPair.notify {
            peripheral.setNotifyValue(false, for: previousReceiver)
        }
        if serialPair.notify.isNotifying && previousReceiver === serialPair.notify {
            awaitingSubscription = false
            sendNext()
            return
        }
        awaitingSubscription = true
        peripheral.setNotifyValue(true, for: serialPair.notify)
        schedule(after: .seconds(5)) { $0.tryNextSerialPair() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === serialPair?.notify,
              state == .initializing, awaitingSubscription else { return }
        if error == nil && characteristic.isNotifying {
            awaitingSubscription = false
            sendNext()
        } else if error != nil {
            tryNextSerialPair()
        }
    }

    private func sendNext() {
        guard pendingRequest == nil, let peripheral, let serialPair else { return }
        let type: CBCharacteristicWriteType = serialPair.write.properties.contains(.write) ? .withResponse : .withoutResponse
        if type == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
            schedule(after: .milliseconds(120)) { $0.sendNext() }
            return
        }

        let request: Request
        if !setupCommands.isEmpty {
            request = .setup(setupCommands.removeFirst())
        } else if let pid = poller.discoveryPID {
            state = .discovering
            request = .support(pid)
        } else if readProtocolNumber {
            request = .protocolNumber
            readProtocolNumber = false
        } else if scanCodesRequested {
            scanCodesRequested = false
            request = .storedCodes
        } else if let pid = poller.nextReading() {
            request = .reading(pid)
        } else {
            schedule(after: .milliseconds(120)) { $0.sendNext() }
            return
        }

        pendingRequest = request
        incoming = ""
        let timeout: Duration = request.command == "0100" ? .seconds(25) : .seconds(5)
        schedule(after: timeout) { connection in
            if case .setup = request {
                connection.tryNextSerialPair()
            } else {
                // A late response cannot be mistaken for the next command.
                connection.fail(request.command == "0100" ? .noVehicleResponse : .failed)
            }
        }
        peripheral.writeValue(Data((request.command + "\r").utf8), for: serialPair.write, type: type)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === serialPair?.write, error != nil else { return }
        if state == .initializing { tryNextSerialPair() } else { fail(.failed) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === serialPair?.notify,
              error == nil, let request = pendingRequest, let data = characteristic.value,
              let chunk = String(data: data, encoding: .ascii) else { return }
        incoming += chunk
        guard incoming.utf8.count <= 8192 else { fail(.failed); return }
        guard let prompt = incoming.firstIndex(of: ">") else { return }

        work?.cancel()
        pendingRequest = nil
        let response = String(incoming[..<prompt])
        switch request {
        case .setup(let command):
            let text = response.uppercased()
            let accepted = command == "ATZ" ? text.contains("ELM") || text.contains("OBD") || text.contains("STN") : text.contains("OK")
            guard accepted else { tryNextSerialPair(); return }
        case .support(let pid):
            if !poller.receiveSupport(response, for: pid) {
                attempts += 1
                if attempts < 3 {
                    schedule(after: .seconds(1)) { $0.sendNext() }
                    return
                }
                if pid == 0 { fail(.noVehicleResponse); return }
                poller.finishDiscovery()
            }
            attempts = 0
            if poller.discoveryPID == nil {
                state = .connected
                readProtocolNumber = true
                UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: rememberedKey)
            }
        case .protocolNumber:
            let value = response.split(whereSeparator: \.isWhitespace).last?.uppercased()
            if let value {
                let protocolID = value.count == 2 && value.hasPrefix("A") ? String(value.dropFirst()) : value
                if let number = UInt8(protocolID, radix: 16), number != 0 {
                    isCAN = (6...9).contains(number)
                }
            }
        case .storedCodes:
            if let codes = try? OBDParser.diagnosticCodes(response, expectedMode: 3, isCAN: isCAN) {
                codeScan = .results(codes)
            } else if response.uppercased().contains("NO DATA"),
                      let monitorReplies = poller.snapshot.rawPIDReplies[1],
                      monitorReplies.allSatisfy({ $0.first == 0 }) {
                codeScan = .results([])
            } else {
                codeScan = .noResponse
            }
        case .reading(let pid):
            poller.receiveReading(response, for: pid)
            if pid == 1, poller.snapshot.checkEngineLightReported {
                if !poller.snapshot.checkEngineLight { autoScanRequested = false }
                if poller.snapshot.checkEngineLight && !autoScanRequested {
                    autoScanRequested = true
                    if codeScan != .reading { scanStoredCodes() }
                }
            }
            onReading?(poller.snapshot)
        }
        schedule(after: .milliseconds(120)) { $0.sendNext() }
    }

    private func schedule(after delay: Duration, action: @escaping @MainActor (OBDCentral) -> Void) {
        work?.cancel()
        work = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    private func fail(_ failure: State) {
        stopConnection()
        state = failure
    }

    private func stopConnection() {
        work?.cancel()
        work = nil
        if central.state == .poweredOn {
            central.stopScan()
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
        }
        peripheral?.delegate = nil
        peripheral = nil
        pendingRequest = nil
        incoming = ""
        pendingServices.removeAll()
        serialPairs.removeAll()
        serialPair = nil
        awaitingSubscription = false
        setupCommands.removeAll()
        poller = Mode01Poller()
        attempts = 0
        codeScan = .idle
        isCAN = nil
        readProtocolNumber = false
        scanCodesRequested = false
        autoScanRequested = false
    }
}
