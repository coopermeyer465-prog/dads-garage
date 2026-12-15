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
    private var lastFired: [UUID: Date] = [:]
    private var idleBeganAt: Date?
    public init() {}
    public mutating func reset() { previous = nil; lastFired.removeAll(); idleBeganAt = nil }
    public mutating func detect(current: VehicleSnapshot, rules: [EventRule], now: Date = .now, parkedOrSimulation: Bool, allowDrivingEffects: Bool = false) -> [EventRule] {
        defer { previous = current }
        guard parkedOrSimulation || allowDrivingEffects, now.timeIntervalSince(current.timestamp) <= 3, let old = previous else {
            idleBeganAt = nil
            return []
        }
        let rpm = current.readings[.rpm]?.value ?? 0
        let speed = current.readings[.speed]?.value ?? 0
        let oldSpeed = old.readings[.speed]?.value ?? 0

        func rate(_ id: SensorID) -> Double? {
            guard let reading = current.readings[id], let earlier = old.readings[id],
                  reading.isFresh(at: now), earlier.isFresh(at: now),
                  reading.timestamp > earlier.timestamp else { return nil }
            return (reading.value - earlier.value) / reading.timestamp.timeIntervalSince(earlier.timestamp)
        }

        let rpmRate = rate(.rpm)
        let speedRate = rate(.speed)
        let throttleRate = rate(.throttlePosition)
        let engineTransitionObserved = current.isSimulated || rpmRate != nil
        let isIdling = current.engineRunning && speed < 1 && rpm > 0 && rpm < 1_200
        if isIdling { idleBeganAt = idleBeganAt ?? now } else { idleBeganAt = nil }
        return rules.compactMap { rule in
            let drivingRule = rule.event == .acceleration || rule.event == .deceleration
            guard parkedOrSimulation || (allowDrivingEffects && drivingRule),
                  rule.enabled, !rule.assignedSound.isEmpty, now.timeIntervalSince(lastFired[rule.id] ?? .distantPast) >= rule.cooldown else { return nil }
            let fires: Bool = switch rule.event {
            case .engineStarted: engineTransitionObserved && !old.engineRunning && current.engineRunning
            case .engineStopped: engineTransitionObserved && old.engineRunning && !current.engineRunning
            case .revving: rpmRate.map { $0 >= rule.threshold } ?? false
            case .acceleration: speedRate.map { $0 >= rule.threshold } ?? false
            case .deceleration: speedRate.map { -$0 >= rule.threshold } ?? false
            case .speedCrossing: speedRate != nil && oldSpeed < rule.threshold && speed >= rule.threshold
            case .throttleChange: throttleRate.map { abs($0) >= rule.threshold } ?? false
            case .extendedIdle: idleBeganAt.map { now.timeIntervalSince($0) >= rule.threshold } ?? false
            }
            if fires { lastFired[rule.id] = now; return rule }
            return nil
        }
    }
}

