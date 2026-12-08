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
let combined = try OBDParser.supportedPIDs("7E8 06 41 00 00 18 00 01\r7E9 06 41 00 80 00 00 00\r>", basePID: 0)
try require(combined == [1, 12, 13, 32], "support masks from multiple controllers")
try require(OBDParser.payloads(in: "00B\r0: 41 A6 00 11 22 33\r1: 44 55 66 77 88\r>", mode: 1, pid: 0xA6)
            == [[0, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]], "multiline PID response")
try require(OBDParser.decode("410C1AF8\r>", definition: rpm) == 1726, "unspaced adapter response")

let discoveryTime = Date()
var poller = Mode01Poller()
try require(poller.receiveSupport("41 00 80 18 00 01", for: 0, now: discoveryTime), "initial discovery page")
try require(poller.discoveryPID == 0x20, "follow advertised support page")
try require(poller.receiveSupport("41 20 00 02 00 01", for: 0x20, now: discoveryTime), "read a second page")
try require(poller.receiveSupport("41 40 00 00 00 01", for: 0x40, now: discoveryTime), "discover even an otherwise empty page")
try require(poller.receiveSupport("41 60 80 00 00 00", for: 0x60, now: discoveryTime), "read an extended standard page")
try require(poller.discoveryPID == nil && poller.snapshot.discoveryComplete, "stop at the last advertised page")
try require(poller.snapshot.supportedPIDs == [1, 12, 13, 0x2F, 0x61], "only advertised data PIDs are included")
let scheduled = (0..<5).compactMap { _ in poller.nextReading(now: discoveryTime) }
try require(Set(scheduled) == poller.snapshot.supportedPIDs, "each reported PID is polled, including raw-only data")
poller.receiveReading("41 0C 1A F8", for: 0x0C, now: discoveryTime)
poller.receiveReading("41 2F FF", for: 0x2F, now: discoveryTime)
poller.receiveReading("41 61 80", for: 0x61, now: discoveryTime)
try require(poller.snapshot.readings[.rpm]?.value == 1726 && poller.snapshot.engineRunning, "live decoded RPM")
try require(poller.snapshot.readings[.fuelLevel]?.value == 100, "live decoded fuel level")
try require(poller.snapshot.rawPIDReplies[0x61] == [[0x80]], "raw data for unrecognized decoder")
poller.receiveReading("NO DATA", for: 0x0C, now: discoveryTime)
try require(poller.snapshot.readings[.rpm] == nil && !poller.snapshot.engineRunning
            && poller.snapshot.unavailablePIDs.contains(0x0C), "expired reading is removed when the ECU gives no data")
var partial = Mode01Poller()
try require(partial.receiveSupport("41 00 00 18 00 01", for: 0, now: discoveryTime), "partial vehicle responds")
try require(!partial.receiveSupport("NO DATA", for: 0x20, now: discoveryTime), "missing advertised support page")
partial.finishDiscovery()
try require(!partial.snapshot.discoveryComplete && partial.nextReading(now: discoveryTime) != nil, "partial discovery keeps confirmed PIDs")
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
print("Core verification passed: parser, multi-controller PID discovery and live polling, DTCs, physics, stale-data safety, and hard-deceleration events")
