import AVFoundation
import Foundation
import os

struct EngineProfile: Identifiable, Hashable, Sendable {
    var id: String { name }; var name: String; var cylinders: Int; var firingOrder: [Int]; var harmonicMix: [Double]; var pitchScale: Double
    static let twoUZFE = EngineProfile(name: "2UZ-FE V8", cylinders: 8, firingOrder: [1, 8, 4, 3, 6, 5, 7, 2], harmonicMix: [1, 0.38, 0.2, 0.11], pitchScale: 1)
    static let arcade = EngineProfile(name: "Arcade Car", cylinders: 6, firingOrder: [1, 4, 2, 5, 3, 6], harmonicMix: [1, 0.65, 0.32], pitchScale: 1.4)
    static let turbine = EngineProfile(name: "Turbine", cylinders: 12, firingOrder: Array(1...12), harmonicMix: [1, 0.18, 0.58], pitchScale: 2.2)
    static let profiles = [twoUZFE, arcade, turbine,
        EngineProfile(name: "V10", cylinders: 10, firingOrder: Array(1...10), harmonicMix: [1, 0.32, 0.16], pitchScale: 1),
        EngineProfile(name: "V12", cylinders: 12, firingOrder: Array(1...12), harmonicMix: [1, 0.28, 0.14], pitchScale: 1),
        EngineProfile(name: "Spaceship", cylinders: 8, firingOrder: Array(1...8), harmonicMix: [1, 0.8, 0.5], pitchScale: 2.8),
        EngineProfile(name: "Lawnmower", cylinders: 1, firingOrder: [1], harmonicMix: [1, 0.55, 0.25], pitchScale: 0.8)]
}

private struct EngineRenderSettings: Sendable {
    var rpm = 0.0
    var load = 0.0
    var profile = EngineProfile.twoUZFE
    var validUntil: ContinuousClock.Instant?
}

@MainActor final class EngineAudioController {
    static let builtInSoundNames = ["Cartoon Feet", "Cartoon Whoosh", "Tire Squeal", "Tiny Race Car", "Goofy Startup", "Comical Shutdown", "Retro Arcade", "Turbo Whistle", "Gear Change"]
    private let engine = AVAudioEngine(); private let source: AVAudioSourceNode
    private let previewPlayer = AVAudioPlayerNode()
    private var importedPlayer: AVAudioPlayer?
    private var eventPlaybackUntil: Date?
    private var nextStartAttempt = Date.distantPast
    private let renderSettings = OSAllocatedUnfairLock(initialState: EngineRenderSettings())

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        source = Self.makeRenderSource(format: format, settings: renderSettings)
        engine.attach(source); engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.attach(previewPlayer); engine.connect(previewPlayer, to: engine.mainMixerNode, format: format)
    }

    private func ensurePlayback() -> Bool {
        if engine.isRunning { return true }
        let now = Date()
        guard now >= nextStartAttempt else { return false }
        nextStartAttempt = now.addingTimeInterval(1)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try session.setActive(true)
            try engine.start()
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func makeRenderSource(
        format: AVAudioFormat,
        settings: OSAllocatedUnfairLock<EngineRenderSettings>
    ) -> AVAudioSourceNode {
        let sampleRate = format.sampleRate
        var current = EngineRenderSettings()
        var phase = 0.0
        var smoothedRPM = 0.0
        return AVAudioSourceNode(format: format) { isSilence, _, frameCount, audioBufferList in
            // Keep the previous settings when an update is in progress on the main actor.
            if let latest = settings.withLockIfAvailable({ $0 }) {
                current = latest
            }

            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let silent = current.rpm <= 0 || (current.validUntil.map { ContinuousClock.now >= $0 } ?? false)
            isSilence.pointee = ObjCBool(silent)
            let smoothing = 1 - exp(-Double(frameCount) / (sampleRate * 0.12))
            smoothedRPM += (current.rpm - smoothedRPM) * smoothing
            // Each cylinder in a four-stroke engine fires once per two crank revolutions.
            let firingHz = smoothedRPM / 60 * Double(current.profile.cylinders) / 2 * current.profile.pitchScale
            let phaseIncrement = 2 * Double.pi * firingHz / sampleRate
            let envelope = min(0.32, max(0, current.load / 100 * 0.24 + 0.035))

            for frame in 0..<Int(frameCount) {
                var sample: Float = 0
                if !silent {
                    phase += phaseIncrement
                    let harmonic = current.profile.harmonicMix.enumerated().reduce(0.0) { sum, partial in
                        sum + sin(phase * Double(partial.offset + 1)) * partial.element
                    }
                    sample = Float(tanh(harmonic * envelope))
                }
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }
    }

    func update(rpm: Double, load: Double, profile: EngineProfile, validUntil: ContinuousClock.Instant?) {
        if rpm > 0 { _ = ensurePlayback() }
        renderSettings.withLock {
            $0 = EngineRenderSettings(rpm: rpm, load: load, profile: profile, validUntil: validUntil)
        }
    }

    func silence() {
        renderSettings.withLock {
            $0.rpm = 0
            $0.load = 0
        }
    }
    var outputName: String { AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone" }

    func stopSounds(automaticOnly: Bool = false) {
        guard !automaticOnly || eventPlaybackUntil != nil else { return }
        previewPlayer.stop()
        importedPlayer?.stop()
        eventPlaybackUntil = nil
    }

    func preview(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double) {
        _ = play(soundName: soundName, importedURL: importedURL, volume: volume, pitchSemitones: pitchSemitones)
    }

    func playEvent(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double) -> Bool {
        guard Date() >= (eventPlaybackUntil ?? .distantPast),
              let duration = play(soundName: soundName, importedURL: importedURL, volume: volume,
                                  pitchSemitones: pitchSemitones) else { return false }
        eventPlaybackUntil = Date().addingTimeInterval(duration)
        return true
    }

    private func play(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double) -> TimeInterval? {
        guard volume > 0, ensurePlayback() else { return nil }
        stopSounds()
        if let importedURL, let player = try? AVAudioPlayer(contentsOf: importedURL) {
            importedPlayer = player
            player.volume = Float(min(max(volume, 0), 1))
            player.enableRate = true
            player.rate = Float(pow(2, pitchSemitones / 12)).clamped(to: 0.5...2)
            return player.play() ? player.duration / Double(player.rate) : nil
        }
        let sampleRate = 48_000.0, duration = 0.55
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate * duration)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        let base = 180.0 + Double(Self.builtInSoundNames.firstIndex(of: soundName) ?? 0) * 55
        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for frame in 0..<Int(buffer.frameLength) {
                let t = Double(frame) / sampleRate, envelope = max(0, 1 - t / duration)
                let sweep = base * (1 + t * (soundName.contains("Shutdown") ? -0.55 : 1.1)) * pow(2, pitchSemitones / 12)
                data[frame] = Float((sin(2 * .pi * sweep * t) + 0.32 * sin(4 * .pi * sweep * t)) * envelope * min(max(volume, 0), 0.8))
            }
        }
        previewPlayer.scheduleBuffer(buffer, at: nil); previewPlayer.play()
        return duration
    }
}

private extension Comparable { func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) } }

