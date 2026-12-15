import Foundation

public struct TroubleCode: Hashable, Sendable {
    public let value: String

    public init?(_ input: String) {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let bytes = Array(code.utf8)
        guard bytes.count == 5, [80, 67, 66, 85].contains(bytes[0]),
              (48...51).contains(bytes[1]),
              UInt16(code.dropFirst(), radix: 16) != nil else { return nil }
        value = code
    }

    public var system: String {
        switch value.first {
        case "P": "Powertrain"
        case "C": "Chassis"
        case "B": "Body"
        default: "Network"
        }
    }

    public struct Interpretation: Equatable, Sendable {
        public let title: String
        public let meaning: String
        public let checks: [String]
    }

    public var interpretation: Interpretation? {
        switch value {
        case "P0300":
            misfire(title: "Random or multiple cylinder misfire",
                    meaning: "The engine computer detected uneven combustion without consistently identifying a single cylinder.")
        case "P0301"..."P0309", "P0310", "P0311", "P0312":
            misfire(title: "Cylinder \(value.suffix(2).drop(while: { $0 == "0" })) misfire",
                    meaning: "The engine computer detected repeated uneven combustion on this cylinder.")
        case "P0171", "P0174", "P0172", "P0175":
            fuelTrim
        case "P0420", "P0430":
            catalyst
        case "P0442", "P0455", "P0456":
            vaporLeak
        case "P0441":
            Interpretation(title: "Incorrect fuel vapor purge flow",
                           meaning: "The engine computer detected unexpected flow between the fuel vapor system and the intake.",
                           checks: ["Check purge hoses and connectors.", "Compare commanded purge with actual flow or pressure using the vehicle’s service procedure."])
        case "P0101", "P0102", "P0103":
            massAirFlow
        case "P0133":
            Interpretation(title: "Upstream oxygen sensor responds slowly",
                           meaning: "The engine computer detected a slow response from the upstream oxygen sensor on bank 1.",
                           checks: ["Check for leaks near the upstream sensor.", "Compare the sensor response with fuel trims and inspect the connector and wiring."])
        case "P0087":
            Interpretation(title: "Fuel pressure below target",
                           meaning: "The engine computer saw fuel rail or system pressure below its expected value.",
                           checks: ["Compare commanded and measured pressure under the conditions recorded in freeze-frame data, if available.", "Use the service procedure to check the pressure sensor and fuel supply."])
        default:
            nil
        }
    }

    private func misfire(title: String, meaning: String) -> Interpretation {
        Interpretation(title: title, meaning: meaning,
                       checks: ["Review related codes and freeze-frame data, if available, for engine load and temperature when it happened.",
                                "Check ignition, injector operation, and compression as applicable. A single-cylinder code helps focus those tests."])
    }

    private var fuelTrim: Interpretation {
        let lean = value == "P0171" || value == "P0174"
        let bank = value == "P0171" || value == "P0172" ? 1 : 2
        return Interpretation(
            title: "Fuel mixture too \(lean ? "lean" : "rich") on bank \(bank)",
            meaning: "The engine computer \(lean ? "added" : "removed") more fuel than its normal correction range allows on that bank.",
            checks: [
                "Compare short- and long-term fuel trims between banks at idle and under load.",
                lean ? "Check for unmetered intake air, inaccurate airflow readings, and low fuel pressure."
                     : "Check for excess fuel delivery, inaccurate airflow readings, or purge flow when the valve should be closed."
            ]
        )
    }

    private var catalyst: Interpretation {
        let bank = value == "P0420" ? 1 : 2
        return Interpretation(
            title: "Catalyst efficiency low on bank \(bank)",
            meaning: "The engine computer’s catalyst monitor found efficiency below the expected threshold on that bank.",
            checks: ["Review any misfire, fuel mixture, or oxygen sensor codes first.",
                     "Inspect for exhaust leaks and compare upstream and downstream sensor behavior using the service procedure."]
        )
    }

    private var vaporLeak: Interpretation {
        let sizes = ["P0442": "Small", "P0455": "Large", "P0456": "Very small"]
        return Interpretation(
            title: "\(sizes[value] ?? "Detected") fuel vapor leak",
            meaning: "The evaporative emissions monitor detected a sealing problem in the fuel vapor system.",
            checks: ["Inspect the fuel cap seal or capless filler and visible vapor hoses.",
                     "Check purge and vent operation using the vehicle’s leak-test procedure."]
        )
    }

    private var massAirFlow: Interpretation {
        let titles = ["P0101": "Mass airflow reading out of range",
                      "P0102": "Mass airflow signal low", "P0103": "Mass airflow signal high"]
        return Interpretation(
            title: titles[value] ?? "Mass airflow signal",
            meaning: "The engine computer detected an airflow signal outside the expected range or inconsistent with its airflow estimate.",
            checks: ["Inspect the intake duct, air filter, and sensor connector.",
                     "Compare airflow, engine load, and fuel-trim readings under the conditions that set the code."]
        )
    }
}
