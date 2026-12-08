import Foundation
import DadGarageCore

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw VerificationFailure(message: message) }
}
struct VerificationFailure: Error { let message: String }

let rpm = StandardPIDs.definition(mode: 1, pid: 0x0C)!
try require(OBDParser.decode("SEARCHING...\r41 0C\r1A F8\r>", definition: rpm) == 1726, "RPM decoding")
let supported = try OBDParser.supportedPIDs("41 00 98 3B 80 13 >", basePID: 0)
try require(supported.contains(1) && supported.contains(4) && supported.contains(0x20), "PID discovery")
try require(OBDParser.diagnosticCodes("43 01 33 00 00 >", expectedMode: 3) == ["P0133"], "DTC decoding")
try require(TripCSV.kineticEnergyJoules(massKilograms: 1000, speedKilometersPerHour: 36) == 50_000, "kinetic energy")
var detector = EventDetector(); let rules = [EventRule(event: .engineStarted, threshold: 1)]
_ = detector.detect(current: .init(engineRunning: false, isSimulated: true), rules: rules, parkedOrSimulation: true)
let stale = VehicleSnapshot(engineRunning: true, isSimulated: true, timestamp: .now.addingTimeInterval(-5))
try require(detector.detect(current: stale, rules: rules, parkedOrSimulation: true).isEmpty, "stale-data safety")
let start = Date(); var brakingDetector = EventDetector(); let brakeRule = EventRule(event: .deceleration, threshold: 10)
let beforeBrake = VehicleSnapshot(readings: [.speed: .init(id: .speed, value: 60, unit: "km/h", timestamp: start, quality: .simulated, source: "verify", updateHz: 10)], engineRunning: true, isSimulated: true, timestamp: start)
let afterBrake = VehicleSnapshot(readings: [.speed: .init(id: .speed, value: 54, unit: "km/h", timestamp: start.addingTimeInterval(0.5), quality: .simulated, source: "verify", updateHz: 10)], engineRunning: true, isSimulated: true, timestamp: start.addingTimeInterval(0.5))
_ = brakingDetector.detect(current: beforeBrake, rules: [brakeRule], now: start, parkedOrSimulation: true)
try require(brakingDetector.detect(current: afterBrake, rules: [brakeRule], now: start.addingTimeInterval(0.5), parkedOrSimulation: true).first?.id == brakeRule.id, "hard-deceleration rate")
print("Core verification passed: parser, PID discovery, DTCs, physics, stale-data safety, and hard-deceleration events")
