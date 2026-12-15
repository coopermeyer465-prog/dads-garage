import Foundation

@MainActor public final class SimulatedVehicleProvider: VehicleDataProviding {
    public private(set) var latest = VehicleSnapshot(isSimulated: true)
    public var targetRPM = 750.0
    public var targetSpeed = 0.0
    public var coolant = 82.0
    public var throttle = 8.0
    private var task: Task<Void, Never>?

    public func setEngine(running: Bool) { latest.engineRunning = running; targetRPM = running ? 750 : 0 }
    public func setCheckEngine(_ enabled: Bool) { latest.checkEngineLight = enabled }
    public func start() async {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(); try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
    public func stop() async { task?.cancel(); task = nil }
    private func tick() {
        let now = Date(), oldRPM = latest.readings[.rpm]?.value ?? 0, oldSpeed = latest.readings[.speed]?.value ?? 0
        let rpm = oldRPM + (targetRPM - oldRPM) * 0.18, speed = oldSpeed + (targetSpeed - oldSpeed) * 0.10
        let values: [(SensorID, Double, String)] = [
            (.rpm, latest.engineRunning ? rpm : 0, "rpm"), (.speed, speed, "km/h"), (.coolantTemperature, coolant, "°C"),
            (.engineLoad, min(100, 12 + throttle * 0.75), "%"), (.throttlePosition, throttle, "%"),
            (.intakeAirTemperature, 24, "°C"), (.fuelLevel, 68, "%"), (.controlModuleVoltage, latest.engineRunning ? 14.1 : 12.4, "V"),
            (.manifoldPressure, 32 + throttle * 0.5, "kPa"), (.engineRuntime, latest.engineRunning ? (latest.readings[.engineRuntime]?.value ?? 0) + 0.1 : 0, "s")
        ]
        latest.readings = Dictionary(uniqueKeysWithValues: values.map { ($0.0, SensorReading(id: $0.0, value: $0.1, unit: $0.2, timestamp: now, quality: .simulated, source: "Virtual test bench", updateHz: 10)) })
        latest.timestamp = now
    }
}

