import Foundation
import Combine

@MainActor final class AppModel: ObservableObject {
    @Published var snapshot = VehicleSnapshot(isSimulated: false)
    @Published private(set) var connectionState: OBDCentral.State = .idle
    @Published var history: [SensorID: [SensorReading]] = [:]
    @Published var darkMode = UserDefaults.standard.object(forKey: "garageDarkMode") as? Bool ?? true {
        didSet { UserDefaults.standard.set(darkMode, forKey: "garageDarkMode") }
    }
    @Published var masterMute = UserDefaults.standard.bool(forKey: "garageMasterMute") {
        didSet { UserDefaults.standard.set(masterMute, forKey: "garageMasterMute") }
    }
    @Published var engineToneEnabled = UserDefaults.standard.object(forKey: "garageEngineToneEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(engineToneEnabled, forKey: "garageEngineToneEnabled") }
    }
    @Published private(set) var automaticSoundStatus = "Waiting for adapter"
    @Published private(set) var codeScan: OBDCentral.CodeScan = .idle
    private var wasMuted = false
    @Published var isParked = UserDefaults.standard.object(forKey: "garageParked") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isParked, forKey: "garageParked") }
    }
    @Published var drivingSounds = UserDefaults.standard.bool(forKey: "garageDrivingSounds") {
        didSet { UserDefaults.standard.set(drivingSounds, forKey: "garageDrivingSounds") }
    }
    @Published var selectedTab = 0
    @Published var selectedEngineProfile = EngineProfile.profiles.first {
        $0.id == UserDefaults.standard.string(forKey: "garageEngineProfile")
    } ?? .twoUZFE {
        didSet { UserDefaults.standard.set(selectedEngineProfile.id, forKey: "garageEngineProfile") }
    }
    @Published var importedSounds: [ImportedSound] = ImportedSound.loadAll()
    @Published var lastAutomaticEvent: VehicleEvent?
    @Published var lastAutomaticEventAt: Date?
    @Published var eventRules = AppModel.loadEventRules() {
        didSet {
            if let data = try? JSONEncoder().encode(eventRules) {
                UserDefaults.standard.set(data, forKey: "garageEventRules")
            }
        }
    }

    private static func loadEventRules() -> [EventRule] {
        if let data = UserDefaults.standard.data(forKey: "garageEventRules"),
           let saved = try? JSONDecoder().decode([EventRule].self, from: data) {
            return saved
        }
        return [
            EventRule(event: .engineStarted, threshold: 1, assignedSound: "Goofy Startup"),
            EventRule(event: .engineStopped, threshold: 1, assignedSound: "Comical Shutdown"),
            EventRule(event: .revving, threshold: 1_200, cooldown: 3, assignedSound: "Tiny Race Car"),
            EventRule(event: .acceleration, threshold: 12, cooldown: 6, assignedSound: "Cartoon Whoosh"),
            EventRule(event: .deceleration, threshold: 15, cooldown: 6, assignedSound: "Tire Squeal"),
            EventRule(event: .speedCrossing, threshold: 40, cooldown: 15, assignedSound: "Turbo Whistle"),
            EventRule(event: .throttleChange, threshold: 40, cooldown: 3, assignedSound: "Gear Change"),
            EventRule(event: .extendedIdle, threshold: 20, cooldown: 30, assignedSound: "Cartoon Feet")
        ]
    }
    let bluetooth = OBDCentral()
    let audio = EngineAudioController()
    private var refreshTask: Task<Void, Never>?
    private var eventDetector = EventDetector()

    init() {
        bluetooth.onReading = { [weak self] snapshot in
            guard let self else { return }
            self.updateAudio(for: snapshot, connection: self.bluetooth.state, now: .now)
        }
        refreshTask = Task { [weak self] in
            await self?.bluetooth.start()
            while !Task.isCancelled {
                guard let self else { return }
                let next = self.bluetooth.latest
                let codeScan = self.bluetooth.codeScan
                if self.codeScan != codeScan { self.codeScan = codeScan }
                let state = self.bluetooth.state
                if self.connectionState != state {
                    if state != .connected { self.history.removeAll() }
                    self.connectionState = state
                }
                if self.snapshot != next { self.snapshot = next }
                for reading in next.readings.values where self.history[reading.id]?.last?.timestamp != reading.timestamp {
                    self.history[reading.id, default: []].append(reading)
                    if self.history[reading.id]!.count > 180 { self.history[reading.id]!.removeFirst() }
                }
                self.updateAudio(for: next, connection: state, now: .now)
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func updateAudio(for snapshot: VehicleSnapshot, connection: OBDCentral.State, now: Date) {
        let rpm = snapshot.readings[.rpm]
        let speed = snapshot.readings[.speed]
        let speedFresh = speed?.isFresh(at: now) == true
        let parked = isParked && speedFresh && speed?.value == 0
        let drivingEffectsAvailable = drivingSounds && speedFresh
        let blocked: String?
        if masterMute {
            blocked = "Muted"
        } else if connection != .connected {
            blocked = "Waiting for adapter"
        } else if !speedFresh {
            blocked = "Waiting for vehicle speed"
        } else if !parked && !drivingEffectsAvailable {
            blocked = speed?.value == 0 ? "Turn on Parked to play live sounds" : "Paused while vehicle is moving"
        } else if parked && rpm?.isFresh(at: now) != true && !drivingSounds {
            blocked = "Waiting for engine RPM"
        } else {
            blocked = nil
        }

        let status = blocked ?? (parked ? "Ready while parked" : "Driving effects enabled")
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
        let validUntil: TimeInterval?
        if let rpm, let speed {
            let remaining = 3 - now.timeIntervalSince(min(rpm.timestamp, speed.timestamp))
            validUntil = EngineAudioController.monotonicTime + max(0, remaining)
        } else {
            validUntil = nil
        }
        let playEngine = engineToneEnabled && parked && rpm?.isFresh(at: now) == true
        audio.update(rpm: playEngine ? rpm?.value ?? 0 : 0, load: load?.isFresh(at: now) == true ? load?.value ?? 0 : 0,
                     profile: selectedEngineProfile, validUntil: validUntil)

        let canPlayParkedRules = parked && rpm?.isFresh(at: now) == true
        let triggered = eventDetector.detect(current: snapshot, rules: eventRules, now: now,
                                             parkedOrSimulation: canPlayParkedRules, allowDrivingEffects: drivingSounds)
        if let rule = triggered.first, playAutomatically(rule, moving: !parked || (drivingSounds && (rule.event == .acceleration || rule.event == .deceleration))) {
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

    func removeSound(_ sound: ImportedSound) throws {
        if let url = sound.url, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        importedSounds.removeAll { $0.id == sound.id }
        ImportedSound.saveAll(importedSounds)
        if !importedSounds.contains(where: { $0.name == sound.name }) {
            for index in eventRules.indices where eventRules[index].assignedSound == sound.name {
                eventRules[index].assignedSound = ""
            }
        }
        audio.stopSounds()
    }

    func preview(_ rule: EventRule) {
        guard !masterMute, !rule.assignedSound.isEmpty else { return }
        let imported = importedSounds.first(where: { $0.name == rule.assignedSound })?.url
        audio.preview(soundName: rule.assignedSound, importedURL: imported, volume: rule.volume, pitchSemitones: rule.pitch)
    }

    private func playAutomatically(_ rule: EventRule, moving: Bool) -> Bool {
        guard !rule.assignedSound.isEmpty else { return false }
        let imported = importedSounds.first(where: { $0.name == rule.assignedSound })?.url
        let volume = moving ? min(rule.volume, 0.35) : rule.volume
        return audio.playEvent(soundName: rule.assignedSound, importedURL: imported, volume: volume, pitchSemitones: rule.pitch)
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

