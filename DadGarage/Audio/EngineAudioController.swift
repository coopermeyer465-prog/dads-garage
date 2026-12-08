import AVFoundation
import Foundation

struct EngineProfile: Identifiable, Hashable {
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

@MainActor final class EngineAudioController {
    static let builtInSoundNames = ["Cartoon Feet", "Cartoon Whoosh", "Tire Squeal", "Tiny Race Car", "Goofy Startup", "Comical Shutdown", "Retro Arcade", "Turbo Whistle", "Gear Change"]
    private let engine = AVAudioEngine(); private let source: AVAudioSourceNode
    private let previewPlayer = AVAudioPlayerNode()
    private var importedPlayer: AVAudioPlayer?
    private var eventIsPlaying = false
    private var phase = 0.0; private var smoothedRPM = 0.0; private var targetRPM = 0.0; private var targetLoad = 0.0; private var profile = EngineProfile.twoUZFE
    init() {
        var render: AVAudioSourceNode!
        render = AVAudioSourceNode { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let sampleRate = 48_000.0
            self.smoothedRPM += (self.targetRPM - self.smoothedRPM) * 0.008
            // Four-stroke: each cylinder fires once per two crank revolutions.
            let firingHz = max(0, self.smoothedRPM / 60 * Double(self.profile.cylinders) / 2) * self.profile.pitchScale
            for frame in 0..<Int(frameCount) {
                self.phase += 2 * .pi * firingHz / sampleRate
                let envelope = min(0.32, max(0, self.targetLoad / 100 * 0.24 + 0.035))
                let sample = self.profile.harmonicMix.enumerated().reduce(0.0) { $0 + sin(self.phase * Double($1.offset + 1)) * $1.element } * envelope
                for buffer in buffers { buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = Float(tanh(sample)) }
            }
            return noErr
        }
        source = render
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        engine.attach(source); engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.attach(previewPlayer); engine.connect(previewPlayer, to: engine.mainMixerNode, format: format)
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers, .allowBluetoothA2DP, .duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
    }
    func update(rpm: Double, load: Double, profile: EngineProfile) { targetRPM = rpm; targetLoad = load; self.profile = profile }
    func silence() { targetRPM = 0; targetLoad = 0 }
    var outputName: String { AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone" }

    func preview(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double) {
        play(soundName: soundName, importedURL: importedURL, volume: volume, pitchSemitones: pitchSemitones, automatic: false)
    }

    func playEvent(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double) {
        guard !eventIsPlaying else { return }
        eventIsPlaying = true
        play(soundName: soundName, importedURL: importedURL, volume: volume, pitchSemitones: pitchSemitones, automatic: true)
    }

    private func play(soundName: String, importedURL: URL?, volume: Double, pitchSemitones: Double, automatic: Bool) {
        previewPlayer.stop(); importedPlayer?.stop()
        if let importedURL, let player = try? AVAudioPlayer(contentsOf: importedURL) {
            importedPlayer = player; player.volume = Float(min(max(volume, 0), 1)); player.enableRate = true
            player.rate = Float(pow(2, pitchSemitones / 12)).clamped(to: 0.5...2); player.play()
            if automatic { Task { try? await Task.sleep(for: .seconds(min(player.duration / Double(player.rate), 4))); self.eventIsPlaying = false } }
            return
        }
        let sampleRate = 48_000.0, duration = 0.55
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate * duration)) else { return }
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
        if automatic { Task { try? await Task.sleep(for: .seconds(duration)); self.eventIsPlaying = false } }
    }
}

private extension Comparable { func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) } }

