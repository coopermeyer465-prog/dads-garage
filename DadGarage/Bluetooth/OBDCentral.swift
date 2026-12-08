import CoreBluetooth
import Foundation

@MainActor final class OBDCentral: NSObject, VehicleDataProviding, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum State: String { case idle = "Not connected", scanning = "Searching", connecting = "Connecting", initializing = "Initializing", connected = "Connected", failed = "Needs attention" }
    private(set) var latest = VehicleSnapshot(isSimulated: false)
    private(set) var state: State = .idle
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var incoming = ""
    private var commandQueue: [String] = []
    private var commandInFlight = false
    private var timeoutTask: Task<Void, Never>?
    private let rememberedKey = "rememberedOBDPeripheral"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "DadGarage.OBD.Central"])
    }
    func start() async { scan() }
    func stop() async { if let peripheral { central.cancelPeripheralConnection(peripheral) }; state = .idle }
    func scan() {
        guard central.state == .poweredOn else { return }
        state = .scanning
        // The manufacturer does not publish UUIDs. Scan broadly in foreground, then discover and validate
        // a writable + notifiable serial pair instead of hard-coding community-reported UUIDs.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) { if central.state == .poweredOn { scan() } else { state = .failed } }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first { connect(restored) }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let remembered = UserDefaults.standard.string(forKey: rememberedKey)
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "").uppercased()
        guard peripheral.identifier.uuidString == remembered || name.contains("VEEPEAK") || name.contains("OBD") else { return }
        central.stopScan(); connect(peripheral)
    }
    private func connect(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral; peripheral.delegate = self; state = .connecting; central.connect(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: rememberedKey)
        state = .initializing; peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { state = .failed; scheduleReconnect() }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        latest = VehicleSnapshot(isSimulated: false); state = .idle; if !isReconnecting { scheduleReconnect() }
    }
    private func scheduleReconnect() { Task { try? await Task.sleep(for: .seconds(2)); self.scan() } }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) { peripheral.services?.forEach { peripheral.discoverCharacteristics(nil, for: $0) } }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) { notifyCharacteristic = characteristic; peripheral.setNotifyValue(true, for: characteristic) }
            if characteristic.properties.contains(.writeWithoutResponse) || characteristic.properties.contains(.write) { writeCharacteristic = characteristic }
        }
        if writeCharacteristic != nil && notifyCharacteristic != nil { initializeELM() }
    }
    private func initializeELM() {
        enqueue(["ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATSP0", "0100", "0120", "0140"])
    }
    func enqueue(_ commands: [String]) { commandQueue.append(contentsOf: commands); sendNext() }
    private func sendNext() {
        guard !commandInFlight, let peripheral, let characteristic = writeCharacteristic, !commandQueue.isEmpty else { return }
        commandInFlight = true; incoming = ""; let command = commandQueue.removeFirst() + "\r"
        let type: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Data(command.utf8), for: characteristic, type: type)
        timeoutTask?.cancel(); timeoutTask = Task { try? await Task.sleep(for: .seconds(3)); self.finishResponse(timedOut: true) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, let chunk = String(data: data, encoding: .utf8) else { return }
        incoming += chunk
        if incoming.contains(">") { finishResponse(timedOut: false) }
    }
    private func finishResponse(timedOut: Bool) {
        timeoutTask?.cancel(); commandInFlight = false
        if timedOut { state = .failed } else { state = .connected }
        sendNext()
    }
}

