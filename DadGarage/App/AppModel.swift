import Foundation
import Observation

@MainActor @Observable final class AppModel {
    var snapshot = VehicleSnapshot(isSimulated: true)
    var history: [SensorID: [SensorReading]] = [:]
    var demoMode = true
    var darkMode = true
    var masterMute = false
    var isParked = true
    var selectedTab = 0
    var selectedEngineProfile = EngineProfile.twoUZFE
    var importedSounds: [ImportedSound] = ImportedSound.loadAll()
    var eventRules = [
        EventRule(event: .engineStarted, threshold: 1), EventRule(event: .revving, threshold: 700, cooldown: 3),
        EventRule(event: .speedCrossing, threshold: 25, cooldown: 10), EventRule(event: .engineStopped, threshold: 1)
    ]
    let simulation = SimulatedVehicleProvider()
    let bluetooth = OBDCentral()
    let audio = EngineAudioController()
    private var refreshTask: Task<Void, Never>?

    init() {
        refreshTask = Task { [weak self] in
            await self?.simulation.start()
            while !Task.isCancelled {
                guard let self else { return }
                let next = self.demoMode ? self.simulation.latest : self.bluetooth.latest
                self.snapshot = next
                for reading in next.readings.values {
                    self.history[reading.id, default: []].append(reading)
                    if self.history[reading.id]!.count > 180 { self.history[reading.id]!.removeFirst() }
                }
                if !self.masterMute && (self.demoMode || self.isParked) { self.audio.update(rpm: next.readings[.rpm]?.value ?? 0, load: next.readings[.engineLoad]?.value ?? 0, profile: self.selectedEngineProfile) }
                else { self.audio.silence() }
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

