import Foundation

public enum OBDParser {
    public static func hexBytes(from response: String) throws -> [UInt8] {
        let cleaned = response.uppercased()
            .replacingOccurrences(of: "SEARCHING...", with: "")
            .replacingOccurrences(of: ">", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        if cleaned.contains("NO DATA") || cleaned.contains("UNABLE TO CONNECT") || cleaned.contains("?") { throw PIDError.negativeResponse }
        let tokens = cleaned.split(whereSeparator: { $0 == " " || $0 == ":" })
        let bytes = tokens.compactMap { UInt8($0, radix: 16) }
        guard !bytes.isEmpty else { throw PIDError.malformed }
        return bytes
    }

    public static func decode(_ response: String, definition: PIDDefinition) throws -> Double {
        let bytes = try hexBytes(from: response)
        guard let header = bytes.indices.first(where: { bytes[$0] == definition.mode + 0x40 && $0 + 1 < bytes.count && bytes[$0 + 1] == definition.pid }) else { throw PIDError.mismatchedPID }
        let start = header + 2
        guard bytes.count >= start + definition.bytes else { throw PIDError.insufficientBytes }
        return try definition.decode(Array(bytes[start..<(start + definition.bytes)]))
    }

    public static func supportedPIDs(_ response: String, basePID: UInt8) throws -> Set<UInt8> {
        let bytes = try hexBytes(from: response)
        guard let header = bytes.indices.first(where: { bytes[$0] == 0x41 && $0 + 5 < bytes.count && bytes[$0 + 1] == basePID }) else { throw PIDError.mismatchedPID }
        let mask = bytes[(header + 2)...(header + 5)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return Set((1...32).compactMap { offset in (mask & (UInt32(1) << UInt32(32 - offset))) != 0 ? basePID + UInt8(offset) : nil })
    }

    public static func diagnosticCodes(_ response: String, expectedMode: UInt8) throws -> [String] {
        let bytes = try hexBytes(from: response)
        guard let i = bytes.firstIndex(of: expectedMode + 0x40) else { throw PIDError.mismatchedPID }
        let payload = Array(bytes.dropFirst(i + 1))
        let families = ["P", "C", "B", "U"]
        return stride(from: 0, to: payload.count - 1, by: 2).compactMap { index in
            let a = payload[index], b = payload[index + 1]
            guard a != 0 || b != 0 else { return nil }
            return "\(families[Int(a >> 6)])\((a >> 4) & 0x3)\(a & 0xF)\(b >> 4)\(b & 0xF)"
        }
    }
}

