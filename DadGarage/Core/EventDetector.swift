import Foundation

public enum VehicleEvent: String, Codable, CaseIterable, Sendable { case engineStarted, engineStopped, revving, acceleration, deceleration, speedCrossing, throttleChange, extendedIdle }

public struct EventRule: Identifiable, Codable, Sendable {
    public var id = UUID()
    public var event: VehicleEvent
    public var threshold: Double
    public var cooldown: TimeInterval
    public var enabled: Bool
    public var volume: Double
    public var pitch: Double
    public var assignedSound: String
    public init(event: VehicleEvent, threshold: Double, cooldown: TimeInterval = 5, enabled: Bool = true, volume: Double = 0.65, pitch: Double = 0, assignedSound: String = "Cartoon Whoosh") {
        self.event = event; self.threshold = threshold; self.cooldown = cooldown; self.enabled = enabled; self.volume = volume; self.pitch = pitch; self.assignedSound = assignedSound
    }
}

public struct EventDetector: Sendable {
    private var previous: VehicleSnapshot?
    private var lastFired: [VehicleEvent: Date] = [:]
    public init() {}
    public mutating func detect(current: VehicleSnapshot, rules: [EventRule], now: Date = .now, parkedOrSimulation: Bool) -> [VehicleEvent] {
        defer { previous = current }
        guard parkedOrSimulation, now.timeIntervalSince(current.timestamp) <= 3, let old = previous else { return [] }
        let rpm = current.readings[.rpm]?.value ?? 0, oldRPM = old.readings[.rpm]?.value ?? 0
        let speed = current.readings[.speed]?.value ?? 0, oldSpeed = old.readings[.speed]?.value ?? 0
        let throttle = current.readings[.throttlePosition]?.value ?? 0, oldThrottle = old.readings[.throttlePosition]?.value ?? 0
        return rules.compactMap { rule in
            guard rule.enabled, now.timeIntervalSince(lastFired[rule.event] ?? .distantPast) >= rule.cooldown else { return nil }
            let fires: Bool = switch rule.event {
            case .engineStarted: !old.engineRunning && current.engineRunning
            case .engineStopped: old.engineRunning && !current.engineRunning
            case .revving: rpm - oldRPM >= rule.threshold
            case .acceleration: speed - oldSpeed >= rule.threshold
            case .deceleration: oldSpeed - speed >= rule.threshold
            case .speedCrossing: oldSpeed < rule.threshold && speed >= rule.threshold
            case .throttleChange: abs(throttle - oldThrottle) >= rule.threshold
            case .extendedIdle: current.engineRunning && speed < 1 && rpm < max(rule.threshold, 1200)
            }
            if fires { lastFired[rule.event] = now; return rule.event }
            return nil
        }
    }
}

