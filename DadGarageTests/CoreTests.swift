import XCTest
@testable import DadGarageCore

final class CoreTests: XCTestCase {
    func testRPMParsingWithFragmentedWhitespace() throws {
        let pid = try XCTUnwrap(StandardPIDs.definition(mode: 1, pid: 0x0C))
        XCTAssertEqual(try OBDParser.decode("SEARCHING...\r41 0C\r1A F8\r>", definition: pid), 1726, accuracy: 0.001)
    }
    func testSupportedPIDMask() throws {
        let supported = try OBDParser.supportedPIDs("41 00 98 3B 80 13 >", basePID: 0)
        XCTAssertTrue(supported.contains(1)); XCTAssertTrue(supported.contains(4)); XCTAssertTrue(supported.contains(0x20))
    }
    func testDTCParsing() throws { XCTAssertEqual(try OBDParser.diagnosticCodes("43 01 33 00 00 >", expectedMode: 3), ["P0133"]) }
    func testKineticEnergy() { XCTAssertEqual(TripCSV.kineticEnergyJoules(massKilograms: 1000, speedKilometersPerHour: 36), 50_000, accuracy: 0.01) }
    func testStaleDataCannotTriggerAudioEvent() {
        var detector = EventDetector(); let rules = [EventRule(event: .engineStarted, threshold: 1)]
        _ = detector.detect(current: .init(engineRunning: false, isSimulated: true), rules: rules, parkedOrSimulation: true)
        let stale = VehicleSnapshot(engineRunning: true, isSimulated: true, timestamp: .now.addingTimeInterval(-5))
        XCTAssertTrue(detector.detect(current: stale, rules: rules, parkedOrSimulation: true).isEmpty)
    }
    func testHardDecelerationUsesRateAndReturnsMatchingRule() {
        var detector = EventDetector(); let rule = EventRule(event: .deceleration, threshold: 10)
        let start = Date()
        let old = VehicleSnapshot(readings: [.speed: .init(id: .speed, value: 60, unit: "km/h", timestamp: start, quality: .simulated, source: "test", updateHz: 10)], engineRunning: true, isSimulated: true, timestamp: start)
        let current = VehicleSnapshot(readings: [.speed: .init(id: .speed, value: 54, unit: "km/h", timestamp: start.addingTimeInterval(0.5), quality: .simulated, source: "test", updateHz: 10)], engineRunning: true, isSimulated: true, timestamp: start.addingTimeInterval(0.5))
        _ = detector.detect(current: old, rules: [rule], now: start, parkedOrSimulation: true)
        XCTAssertEqual(detector.detect(current: current, rules: [rule], now: start.addingTimeInterval(0.5), parkedOrSimulation: true).first?.id, rule.id)
    }
}

