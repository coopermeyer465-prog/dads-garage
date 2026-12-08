import Foundation
import Observation

@MainActor @Observable final class AppModel {
    var snapshot = VehicleSnapshot(isSimulated: true)
    private(set) var connectionState: OBDCentral.State = .idle
    var history: [SensorID: [SensorReading]] = [:]
    var demoMode = true
    var darkMode = true
    var masterMute = false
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
                let rpm = next.readings[.rpm]
                let speed = next.readings[.speed]
                let parked = self.isParked && state == .connected && speed?.isFresh() == true && speed?.value == 0
                let audioAllowed = !self.masterMute && (self.demoMode || (parked && rpm?.isFresh() == true))
                if audioAllowed {
                    self.audio.update(rpm: next.readings[.rpm]?.value ?? 0, load: next.readings[.engineLoad]?.value ?? 0, profile: self.selectedEngineProfile)
                    let triggered = self.eventDetector.detect(current: next, rules: self.eventRules, parkedOrSimulation: true)
                    if let rule = triggered.first {
                        self.playAutomatically(rule)
                        self.lastAutomaticEvent = rule.event
                        self.lastAutomaticEventAt = .now
                    }
                } else {
                    self.eventDetector.reset()
                    self.audio.silence()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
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

    private func playAutomatically(_ rule: EventRule) {
        let imported = importedSounds.first(where: { $0.name == rule.assignedSound })?.url
        audio.playEvent(soundName: rule.assignedSound, importedURL: imported, volume: rule.volume, pitchSemitones: rule.pitch)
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

