import Foundation
import Observation

@MainActor @Observable final class AppModel {
    var snapshot = VehicleSnapshot(isSimulated: true)
    private(set) var connectionState: OBDCentral.State = .idle
    var history: [SensorID: [SensorReading]] = [:]
    var demoMode = true
    var darkMode = true
    var masterMute = false
    private(set) var automaticSoundStatus = "Demo mode"
    private var wasMuted = false
    var isParked = true
    var selectedTab = 0
    var selectedEngineProfile = EngineProfile.twoUZFE
    var importedSounds: [ImportedSound] = ImportedSound.loadAll()
    var lastAutomaticEvent: VehicleEvent?
    var lastAutomaticEventAt: Date?
    var eventRules = [
        EventRule(event: .engineStarted, threshold: 1, assignedSound: "Goofy Startup"),
        EventRule(event: .engineStopped, threshold: 1, assignedSound: "Comical Shutdown"),
        EventRule(event: .revving, threshold: 1_200, cooldown: 3, assignedSound: "Tiny Race Car"),
        EventRule(event: .acceleration, threshold: 8, cooldown: 4, assignedSound: "Cartoon Whoosh"),
        EventRule(event: .deceleration, threshold: 12, cooldown: 6, assignedSound: "Tire Squeal"),
        EventRule(event: .speedCrossing, threshold: 40, cooldown: 15, assignedSound: "Turbo Whistle"),
        EventRule(event: .throttleChange, threshold: 40, cooldown: 3, assignedSound: "Gear Change"),
        EventRule(event: .extendedIdle, threshold: 20, cooldown: 30, assignedSound: "Cartoon Feet")
    ]
    let simulation = SimulatedVehicleProvider()
    let bluetooth = OBDCentral()
    let audio = EngineAudioController()
    private var refreshTask: Task<Void, Never>?
    private var eventDetector = EventDetector()
    private var previousDemoMode = true

    init() {
        bluetooth.onReading = { [weak self] snapshot in
            guard let self, !self.demoMode else { return }
            self.updateAudio(for: snapshot, connection: self.bluetooth.state, now: .now)
        }
        refreshTask = Task { [weak self] in
            await self?.simulation.start()
            while !Task.isCancelled {
                guard let self else { return }
                if self.demoMode != self.previousDemoMode {
                    self.eventDetector.reset()
                    self.history.removeAll()
                    self.previousDemoMode = self.demoMode
                    if self.demoMode {
                        await self.bluetooth.stop()
                    } else {
                        await self.bluetooth.start()
                    }
                }
                let next = self.demoMode ? self.simulation.latest : self.bluetooth.latest
                let state = self.bluetooth.state
                if self.connectionState != state {
                    if !self.demoMode && state != .connected { self.history.removeAll() }
                    self.connectionState = state
                }
                if self.snapshot != next { self.snapshot = next }
                for reading in next.readings.values where self.history[reading.id]?.last?.timestamp != reading.timestamp {
                    self.history[reading.id, default: []].append(reading)
                    if self.history[reading.id]!.count > 180 { self.history[reading.id]!.removeFirst() }
                }
                self.updateAudio(for: next, connection: state, now: .now)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func updateAudio(for snapshot: VehicleSnapshot, connection: OBDCentral.State, now: Date) {
        let rpm = snapshot.readings[.rpm]
        let speed = snapshot.readings[.speed]
        let blocked: String?
        if masterMute {
            blocked = "Muted"
        } else if demoMode {
            blocked = nil
        } else if connection != .connected {
            blocked = "Waiting for adapter"
        } else if !isParked {
            blocked = "Turn on Parked to play live sounds"
        } else if speed?.isFresh(at: now) != true {
            blocked = "Waiting for vehicle speed"
        } else if speed?.value != 0 {
            blocked = "Paused while vehicle is moving"
        } else if rpm?.isFresh(at: now) != true {
            blocked = "Waiting for engine RPM"
        } else {
            blocked = nil
        }

        let status = blocked ?? (demoMode ? "Demo mode" : "Ready while parked")
        if status != automaticSoundStatus { automaticSoundStatus = status }
        if masterMute && !wasMuted { audio.stopSounds() }
        wasMuted = masterMute
        guard blocked == nil else {
            eventDetector.reset()
            audio.silence()
            audio.stopSounds(automaticOnly: true)
            return
        }

        let load = snapshot.readings[.engineLoad]
        // The render callback can expire its last live sample even if iOS pauses the main actor.
        let validUntil: ContinuousClock.Instant?
        if !demoMode, let rpm, let speed {
            let remaining = 3 - now.timeIntervalSince(min(rpm.timestamp, speed.timestamp))
            validUntil = .now.advanced(by: .seconds(max(0, remaining)))
        } else {
            validUntil = nil
        }
        audio.update(rpm: rpm?.value ?? 0, load: load?.isFresh(at: now) == true ? load?.value ?? 0 : 0,
                     profile: selectedEngineProfile, validUntil: validUntil)
        let triggered = eventDetector.detect(current: snapshot, rules: eventRules, now: now, parkedOrSimulation: true)
        if let rule = triggered.first, playAutomatically(rule) {
            lastAutomaticEvent = rule.event
            lastAutomaticEventAt = now
        }
    }

    var availableSoundNames: [String] { EngineAudioController.builtInSoundNames + importedSounds.map(\.name) }

    func importSound(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let folder = try ImportedSound.libraryFolder()
        let safeName = "\(UUID().uuidString)-\(sourceURL.lastPathComponent)"
        let destination = folder.appendingPathComponent(safeName)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        importedSounds.append(ImportedSound(name: sourceURL.deletingPathExtension().lastPathComponent, filename: safeName))
        ImportedSound.saveAll(importedSounds)
    }

    func preview(_ rule: EventRule) {
        let imported = importedSounds.first(where: { $0.name == rule.assignedSound })?.url
        audio.preview(soundName: rule.assignedSound, importedURL: imported, volume: rule.volume, pitchSemitones: rule.pitch)
    }

    private func playAutomatically(_ rule: EventRule) -> Bool {
        let imported = importedSounds.first(where: { $0.name == rule.assignedSound })?.url
        return audio.playEvent(soundName: rule.assignedSound, importedURL: imported, volume: rule.volume, pitchSemitones: rule.pitch)
    }
}

struct ImportedSound: Identifiable, Codable, Hashable {
    var id = UUID(); var name: String; var filename: String
    var url: URL? { try? Self.libraryFolder().appendingPathComponent(filename) }
    static func libraryFolder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("DadGarageSounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    static func loadAll() -> [Self] { guard let data = UserDefaults.standard.data(forKey: "importedSounds") else { return [] }; return (try? JSONDecoder().decode([Self].self, from: data)) ?? [] }
    static func saveAll(_ sounds: [Self]) { UserDefaults.standard.set(try? JSONEncoder().encode(sounds), forKey: "importedSounds") }
}

