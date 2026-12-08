import Foundation

public struct TripSample: Codable, Identifiable, Sendable {
    public var id = UUID(); public var timestamp: Date; public var values: [SensorID: Double]
    public init(snapshot: VehicleSnapshot) { timestamp = snapshot.timestamp; values = snapshot.readings.mapValues(\.value) }
}

public enum TripCSV {
    public static func export(_ samples: [TripSample]) -> String {
        let sensors = SensorID.allCases
        let header = (["timestamp"] + sensors.map(\.rawValue)).joined(separator: ",")
        var lines = [header]
        for sample in samples {
            var fields = [ISO8601DateFormatter().string(from: sample.timestamp)]
            for sensor in sensors { fields.append(sample.values[sensor].map { String($0) } ?? "") }
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }
    public static func kineticEnergyJoules(massKilograms: Double, speedKilometersPerHour: Double) -> Double {
        let metersPerSecond = speedKilometersPerHour / 3.6
        return 0.5 * massKilograms * metersPerSecond * metersPerSecond
    }
}
