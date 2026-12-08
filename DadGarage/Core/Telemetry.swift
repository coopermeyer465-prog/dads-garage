import Foundation

public enum DataQuality: String, Codable, Sendable { case measured, calculated, estimated, simulated, unavailable }

public enum SensorID: String, CaseIterable, Codable, Sendable {
    case speed, rpm, coolantTemperature, engineLoad, throttlePosition
    case intakeAirTemperature, fuelLevel, controlModuleVoltage, manifoldPressure, engineRuntime
    case shortFuelTrim1, longFuelTrim1, timingAdvance, massAirFlow
    case shortFuelTrim2, longFuelTrim2, oxygenB1S1, oxygenB1S2, oxygenB2S1, oxygenB2S2
    case ambientAirTemperature, engineOilTemperature, barometricPressure, engineFuelRate
}

public struct SensorReading: Identifiable, Codable, Equatable, Sendable {
    public var id: SensorID
    public var value: Double
    public var unit: String
    public var timestamp: Date
    public var quality: DataQuality
    public var source: String
    public var updateHz: Double
    public init(id: SensorID, value: Double, unit: String, timestamp: Date = .now, quality: DataQuality, source: String, updateHz: Double) {
        self.id = id; self.value = value; self.unit = unit; self.timestamp = timestamp
        self.quality = quality; self.source = source; self.updateHz = updateHz
    }
    public func isFresh(at now: Date = .now, timeout: TimeInterval = 3) -> Bool { now.timeIntervalSince(timestamp) <= timeout }
}

public struct VehicleSnapshot: Equatable, Sendable {
    public var readings: [SensorID: SensorReading]
    public var supportedPIDs: Set<UInt8> = []
    public var discoveryComplete = false
    public var rawPIDReplies: [UInt8: [[UInt8]]] = [:]
    public var unavailablePIDs: Set<UInt8> = []
    public var engineRunning: Bool
    public var checkEngineLight: Bool
    public var checkEngineLightReported = false
    public var isSimulated: Bool
    public var timestamp: Date
    public init(readings: [SensorID: SensorReading] = [:], engineRunning: Bool = false, checkEngineLight: Bool = false, isSimulated: Bool, timestamp: Date = .now) {
        self.readings = readings; self.engineRunning = engineRunning; self.checkEngineLight = checkEngineLight
        self.isSimulated = isSimulated; self.timestamp = timestamp
    }
}

@MainActor public protocol VehicleDataProviding: AnyObject {
    var latest: VehicleSnapshot { get }
    func start() async
    func stop() async
}

public struct PIDDefinition: Identifiable, Sendable {
    public let id: SensorID
    public let mode: UInt8
    public let pid: UInt8
    public let bytes: Int
    public let unit: String
    public let priority: Int
    public let preferredHz: Double
    public let decode: @Sendable ([UInt8]) throws -> Double
}

public enum PIDError: Error, Equatable { case malformed, negativeResponse, mismatchedPID, insufficientBytes }

public enum StandardPIDs {
    public static let definitions: [PIDDefinition] = [
        .init(id: .rpm, mode: 0x01, pid: 0x0C, bytes: 2, unit: "rpm", priority: 100, preferredHz: 4) { (Double($0[0]) * 256 + Double($0[1])) / 4 },
        .init(id: .speed, mode: 0x01, pid: 0x0D, bytes: 1, unit: "km/h", priority: 95, preferredHz: 4) { Double($0[0]) },
        .init(id: .engineLoad, mode: 0x01, pid: 0x04, bytes: 1, unit: "%", priority: 80, preferredHz: 2) { Double($0[0]) * 100 / 255 },
        .init(id: .throttlePosition, mode: 0x01, pid: 0x11, bytes: 1, unit: "%", priority: 80, preferredHz: 2) { Double($0[0]) * 100 / 255 },
        .init(id: .shortFuelTrim1, mode: 0x01, pid: 0x06, bytes: 1, unit: "%", priority: 45, preferredHz: 1) { Double($0[0]) / 1.28 - 100 },
        .init(id: .longFuelTrim1, mode: 0x01, pid: 0x07, bytes: 1, unit: "%", priority: 25, preferredHz: 0.5) { Double($0[0]) / 1.28 - 100 },
        .init(id: .shortFuelTrim2, mode: 0x01, pid: 0x08, bytes: 1, unit: "%", priority: 45, preferredHz: 1) { Double($0[0]) / 1.28 - 100 },
        .init(id: .longFuelTrim2, mode: 0x01, pid: 0x09, bytes: 1, unit: "%", priority: 25, preferredHz: 0.5) { Double($0[0]) / 1.28 - 100 },
        .init(id: .timingAdvance, mode: 0x01, pid: 0x0E, bytes: 1, unit: "°", priority: 50, preferredHz: 1) { Double($0[0]) / 2 - 64 },
        .init(id: .massAirFlow, mode: 0x01, pid: 0x10, bytes: 2, unit: "g/s", priority: 50, preferredHz: 1) { (Double($0[0]) * 256 + Double($0[1])) / 100 },
        .init(id: .oxygenB1S1, mode: 0x01, pid: 0x14, bytes: 2, unit: "V", priority: 35, preferredHz: 1) { Double($0[0]) / 200 },
        .init(id: .oxygenB1S2, mode: 0x01, pid: 0x15, bytes: 2, unit: "V", priority: 25, preferredHz: 0.5) { Double($0[0]) / 200 },
        .init(id: .oxygenB2S1, mode: 0x01, pid: 0x18, bytes: 2, unit: "V", priority: 35, preferredHz: 1) { Double($0[0]) / 200 },
        .init(id: .oxygenB2S2, mode: 0x01, pid: 0x19, bytes: 2, unit: "V", priority: 25, preferredHz: 0.5) { Double($0[0]) / 200 },
        .init(id: .coolantTemperature, mode: 0x01, pid: 0x05, bytes: 1, unit: "°C", priority: 30, preferredHz: 0.5) { Double($0[0]) - 40 },
        .init(id: .intakeAirTemperature, mode: 0x01, pid: 0x0F, bytes: 1, unit: "°C", priority: 20, preferredHz: 0.25) { Double($0[0]) - 40 },
        .init(id: .manifoldPressure, mode: 0x01, pid: 0x0B, bytes: 1, unit: "kPa", priority: 50, preferredHz: 1) { Double($0[0]) },
        .init(id: .engineRuntime, mode: 0x01, pid: 0x1F, bytes: 2, unit: "s", priority: 10, preferredHz: 0.2) { Double(Int($0[0]) * 256 + Int($0[1])) },
        .init(id: .fuelLevel, mode: 0x01, pid: 0x2F, bytes: 1, unit: "%", priority: 20, preferredHz: 0.5) { Double($0[0]) * 100 / 255 },
        .init(id: .barometricPressure, mode: 0x01, pid: 0x33, bytes: 1, unit: "kPa", priority: 15, preferredHz: 0.2) { Double($0[0]) },
        .init(id: .controlModuleVoltage, mode: 0x01, pid: 0x42, bytes: 2, unit: "V", priority: 15, preferredHz: 0.2) { (Double($0[0]) * 256 + Double($0[1])) / 1000 },
        .init(id: .ambientAirTemperature, mode: 0x01, pid: 0x46, bytes: 1, unit: "°C", priority: 15, preferredHz: 0.2) { Double($0[0]) - 40 },
        .init(id: .engineOilTemperature, mode: 0x01, pid: 0x5C, bytes: 1, unit: "°C", priority: 20, preferredHz: 0.5) { Double($0[0]) - 40 },
        .init(id: .engineFuelRate, mode: 0x01, pid: 0x5E, bytes: 2, unit: "L/h", priority: 20, preferredHz: 0.5) { (Double($0[0]) * 256 + Double($0[1])) * 0.05 }
    ]

    public static func definition(mode: UInt8, pid: UInt8) -> PIDDefinition? { definitions.first { $0.mode == mode && $0.pid == pid } }
}

