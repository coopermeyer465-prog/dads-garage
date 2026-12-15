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
try require(OBDParser.diagnosticCodes("43 01 71 00 00\r43 03 01 00 00\r>", expectedMode: 3, isCAN: false)
            == ["P0171", "P0301"], "legacy stored codes from separate controllers")
try require(OBDParser.diagnosticCodes("43 02 01 71 03 01 00\r43 01 03 01\r>", expectedMode: 3, isCAN: true)
            == ["P0171", "P0301"], "CAN counts, padding, and duplicate codes")
try require(OBDParser.diagnosticCodes("00B\r0: 43 04 01 71 03 01\r1: 04 20 04 30\r>", expectedMode: 3, isCAN: true)
            == ["P0171", "P0301", "P0420", "P0430"], "multi-frame CAN stored codes")
try require(OBDParser.diagnosticCodes("43 00", expectedMode: 3, isCAN: true).isEmpty, "zero-code CAN reply")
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
var busyBus = Mode01Poller()
try require(busyBus.receiveSupport("41 00 FF FF FF FE", for: 0, now: discoveryTime), "busy bus discovery")
let polls = (0..<100).compactMap { index -> (Int, UInt8)? in
    let now = discoveryTime.addingTimeInterval(Double(index) * 0.5)
    return busyBus.nextReading(now: now).map { (index, $0) }
}
for pid: UInt8 in [0x0C, 0x0D] {
    let slots = polls.filter { $0.1 == pid }.map { $0.0 }
    try require(slots.count > 20 && zip(slots, slots.dropFirst()).allSatisfy { $1 - $0 <= 3 },
                "audio telemetry stays fresh on a busy bus")
}
try require(Set(polls.map { $0.1 }) == busyBus.snapshot.supportedPIDs,
            "audio priority still polls the other sensors")

var liveDetector = EventDetector()
let revRule = EventRule(event: .revving, threshold: 1200)
func liveRPM(_ value: Double, received: Double, snapshot: Double) -> VehicleSnapshot {
    let reading = SensorReading(id: .rpm, value: value, unit: "rpm",
                                timestamp: start.addingTimeInterval(received), quality: .measured,
                                source: "verify", updateHz: 1)
    return VehicleSnapshot(readings: [.rpm: reading], engineRunning: true, isSimulated: false,
                           timestamp: start.addingTimeInterval(snapshot))
}
_ = liveDetector.detect(current: liveRPM(800, received: 0, snapshot: 0), rules: [revRule], now: start, parkedOrSimulation: true)
_ = liveDetector.detect(current: liveRPM(800, received: 0, snapshot: 0.95), rules: [revRule],
                        now: start.addingTimeInterval(0.95), parkedOrSimulation: true)
try require(liveDetector.detect(current: liveRPM(1000, received: 1, snapshot: 1), rules: [revRule],
                               now: start.addingTimeInterval(1), parkedOrSimulation: true).isEmpty,
            "unrelated replies cannot shorten the RPM measurement interval")
try require(liveDetector.detect(current: liveRPM(1800, received: 1.5, snapshot: 1.5), rules: [revRule],
                               now: start.addingTimeInterval(1.5), parkedOrSimulation: true).first?.id == revRule.id,
            "live rev sound triggers on a measured RPM rise")
try require(TroubleCode(" p0308 ")?.interpretation?.title == "Cylinder 8 misfire", "normalized cylinder-specific interpretation")
try require(TroubleCode("P0174")?.interpretation?.title == "Fuel mixture too lean on bank 2", "bank-specific interpretation")
try require(TroubleCode("P0455")?.interpretation?.title == "Large fuel vapor leak", "EVAP leak-size interpretation")
try require(TroubleCode("P1999")?.interpretation == nil && TroubleCode("P1999")?.system == "Powertrain",
            "unmapped codes keep their system and exact identifier")
try require(TroubleCode("P030") == nil && TroubleCode("P03GG") == nil, "reject malformed code input")
var drivingDetector = EventDetector()
_ = drivingDetector.detect(current: beforeBrake, rules: [brakeRule], now: start, parkedOrSimulation: false)
try require(drivingDetector.detect(current: afterBrake, rules: [brakeRule], now: start.addingTimeInterval(0.5),
                                  parkedOrSimulation: false).isEmpty, "driving sounds require opt-in")
drivingDetector.reset()
_ = drivingDetector.detect(current: beforeBrake, rules: [brakeRule], now: start,
                           parkedOrSimulation: false, allowDrivingEffects: true)
try require(drivingDetector.detect(current: afterBrake, rules: [brakeRule], now: start.addingTimeInterval(0.5),
                                  parkedOrSimulation: false, allowDrivingEffects: true).first?.id == brakeRule.id,
            "opted-in braking effects use the measured speed change")
print("Core verification passed: parser, multi-controller PID discovery and live polling, DTCs, physics, stale-data safety, and hard-deceleration events")
