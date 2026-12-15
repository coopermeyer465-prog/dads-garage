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
        let payloads = try payloads(in: response, mode: definition.mode, pid: definition.pid)
        guard let payload = payloads.first(where: { $0.count >= definition.bytes }) else {
            throw PIDError.insufficientBytes
        }
        return try definition.decode(Array(payload.prefix(definition.bytes)))
    }

    public static func payloads(in response: String, mode: UInt8, pid: UInt8?) throws -> [[UInt8]] {
        let service = mode + 0x40
        let sourceLines = response.uppercased().replacingOccurrences(of: "SEARCHING...", with: "")
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == ">" })
        var lines: [String] = []
        var numberedReply: String?
        for source in sourceLines {
            let line = source.trimmingCharacters(in: .whitespaces)
            if let colon = line.firstIndex(of: ":"), colon == line.index(after: line.startIndex),
               let frame = UInt8(line[..<colon], radix: 16) {
                let bytes = line[line.index(after: colon)...]
                if frame == 0 {
                    if let numberedReply { lines.append(numberedReply) }
                    numberedReply = String(bytes)
                } else if numberedReply != nil {
                    numberedReply?.append(" " + bytes)
                }
            } else {
                if let numberedReply { lines.append(numberedReply) }
                numberedReply = nil
                lines.append(line)
            }
        }
        if let numberedReply { lines.append(numberedReply) }
        var replies: [[UInt8]] = []
        var waitingForPayload = false
        var sawNegativeResponse = false
        for line in lines {
            if ["NO DATA", "UNABLE TO CONNECT", "STOPPED", "BUS ERROR", "?"].contains(where: line.contains) {
                sawNegativeResponse = true
                continue
            }
            let tokens = line.split(whereSeparator: \.isWhitespace)
            if tokens.isEmpty { continue }
            var bytes: [UInt8] = []
            var valid = true
            for token in tokens {
                // ELM327 may label output lines (e.g. "0:") or display a CAN header.
                if token.hasSuffix(":") { continue }
                if bytes.isEmpty && tokens.count > 1 {
                    if token.count == 3, UInt16(token, radix: 16) != nil { continue }
                    if token.count == 8, token.hasPrefix("18"), UInt32(token, radix: 16) != nil { continue }
                }
                guard token.count.isMultiple(of: 2) else { valid = false; break }
                var remaining = token[...]
                while !remaining.isEmpty {
                    guard let byte = UInt8(remaining.prefix(2), radix: 16) else { valid = false; break }
                    bytes.append(byte)
                    remaining = remaining.dropFirst(2)
                }
                if !valid { break }
            }
            guard valid, !bytes.isEmpty else { continue }
            let headerOffset = bytes[0] <= 0x0F ? 1 : 0
            let headerSize = pid == nil ? 1 : 2
            let dataStart = headerOffset + headerSize
            if bytes.count >= dataStart, bytes[headerOffset] == service {
                let matches = pid.map { bytes[headerOffset + 1] == $0 } ?? true
                waitingForPayload = matches && bytes.count == dataStart
                if matches && !waitingForPayload {
                    replies.append(Array(bytes.dropFirst(dataStart)))
                }
            } else if waitingForPayload {
                replies.append(bytes)
                waitingForPayload = false
            }
        }
        if !replies.isEmpty { return replies }
        throw sawNegativeResponse ? PIDError.negativeResponse : PIDError.mismatchedPID
    }

    public static func supportedPIDs(_ response: String, basePID: UInt8) throws -> Set<UInt8> {
        let masks = try payloads(in: response, mode: 1, pid: basePID).filter { $0.count >= 4 }
        guard !masks.isEmpty else { throw PIDError.insufficientBytes }
        let mask = masks.reduce(UInt32(0)) { union, payload in
            union | payload.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        return Set((1...32).compactMap { offset in
            let candidate = Int(basePID) + offset
            guard candidate <= 0xFF, mask & (UInt32(1) << UInt32(32 - offset)) != 0 else { return nil }
            return UInt8(candidate)
        })
    }

    public static func diagnosticCodes(_ response: String, expectedMode: UInt8, isCAN: Bool? = nil) throws -> [String] {
        let replies = try payloads(in: response, mode: expectedMode, pid: nil)
        let families = ["P", "C", "B", "U"]
        var codes = Set<String>()
        for reply in replies {
            let bytes: ArraySlice<UInt8>
            if isCAN ?? !reply.count.isMultiple(of: 2) {
                let length = Int(reply[0]) * 2
                guard reply.count >= length + 1 else { throw PIDError.insufficientBytes }
                bytes = reply.dropFirst().prefix(length)
            } else {
                guard reply.count.isMultiple(of: 2) else { throw PIDError.insufficientBytes }
                bytes = reply[...]
            }
            for index in stride(from: bytes.startIndex, to: bytes.endIndex, by: 2) {
                let a = bytes[index], b = bytes[index + 1]
                guard a != 0 || b != 0 else { continue }
                codes.insert("\(families[Int(a >> 6)])\((a >> 4) & 0x3)\(String(format: "%X%02X", Int(a & 0xF), Int(b)))")
            }
        }
        return codes.sorted()
    }

}

/// Discovers and polls read-only SAE J1979 service 01 parameters.
public struct Mode01Poller: Sendable {
    public private(set) var snapshot = VehicleSnapshot(isSimulated: false)
    public private(set) var discoveryPID: UInt8? = 0
    private static let liveAudioPIDs: Set<UInt8> = [0x0C, 0x0D]
    private var pollDue: [UInt8: Date] = [:]
    private var consecutiveAudioReads = 0

    public init() {}

    @discardableResult
    public mutating func receiveSupport(_ response: String, for base: UInt8, now: Date = .now) -> Bool {
        guard discoveryPID == base else { return false }
        guard let pids = try? OBDParser.supportedPIDs(response, basePID: base) else {
            return false
        }

        let nextBase = Int(base) + 0x20
        if let next = UInt8(exactly: nextBase), pids.contains(next) {
            discoveryPID = next
        } else {
            discoveryPID = nil
            snapshot.discoveryComplete = true
        }

        for pid in pids where pid % 0x20 != 0 {
            snapshot.supportedPIDs.insert(pid)
            pollDue[pid] = now
        }
        return true
    }

    public mutating func finishDiscovery() {
        discoveryPID = nil
    }

    public mutating func nextReading(now: Date = .now) -> UInt8? {
        guard discoveryPID == nil else { return nil }
        let due = pollDue.filter { $0.value <= now }.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key < rhs.key
        }
        // Reserve time for other sensors even if the bus cannot meet the requested audio update rate.
        let preferAudio = consecutiveAudioReads < 2
        guard let next = due.first(where: { Self.liveAudioPIDs.contains($0.key) == preferAudio }) ?? due.first else {
            return nil
        }
        if Self.liveAudioPIDs.contains(next.key) {
            consecutiveAudioReads = min(consecutiveAudioReads + 1, 2)
        } else {
            consecutiveAudioReads = 0
        }

        let frequency = StandardPIDs.definition(mode: 1, pid: next.key)?.preferredHz ?? 0.25
        pollDue[next.key] = now.addingTimeInterval(1 / frequency)
        return next.key
    }

    public mutating func receiveReading(_ response: String, for pid: UInt8, now: Date = .now) {
        guard snapshot.supportedPIDs.contains(pid) else { return }
        let definition = StandardPIDs.definition(mode: 1, pid: pid)
        guard let payloads = try? OBDParser.payloads(in: response, mode: 1, pid: pid) else {
            snapshot.rawPIDReplies.removeValue(forKey: pid)
            snapshot.unavailablePIDs.insert(pid)
            if let definition { snapshot.readings.removeValue(forKey: definition.id) }
            if pid == 0x01 { snapshot.checkEngineLightReported = false }
            if pid == 0x0C { snapshot.engineRunning = false }
            return
        }

        snapshot.timestamp = now
        snapshot.rawPIDReplies[pid] = payloads
        snapshot.unavailablePIDs.remove(pid)
        if pid == 0x01 {
            let states = payloads.compactMap(\.first)
            snapshot.checkEngineLightReported = !states.isEmpty
            snapshot.checkEngineLight = states.contains { ($0 & 0x80) != 0 }
        }
        guard let definition else { return }
        guard let payload = payloads.first(where: { $0.count >= definition.bytes }),
              let value = try? definition.decode(Array(payload.prefix(definition.bytes))) else {
            snapshot.readings.removeValue(forKey: definition.id)
            if definition.id == .rpm { snapshot.engineRunning = false }
            return
        }

        let elapsed = snapshot.readings[definition.id].map { now.timeIntervalSince($0.timestamp) } ?? 0
        snapshot.readings[definition.id] = SensorReading(
            id: definition.id, value: value, unit: definition.unit, timestamp: now,
            quality: .measured, source: "SAE OBD-II", updateHz: elapsed > 0 ? 1 / elapsed : 0
        )
        if definition.id == .rpm { snapshot.engineRunning = value > 0 }
    }
}
