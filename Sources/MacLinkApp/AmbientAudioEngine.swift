import AVFoundation
import Foundation

/// Procedural audio engine for MindFlow ambient soundscapes and Spatial Audio preview chimes.
@MainActor
final class AmbientAudioEngine: ObservableObject {
    @Published private(set) var playingTrack: String?
    @Published private(set) var isSpatialPreviewPlaying: Bool = false

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var previewStopTask: Task<Void, Never>?

    // Synthesis state captured on audio render thread via non-isolated helper class
    private final class SynthState: @unchecked Sendable {
        var mode: String = "Rain & Thunder"
        var phaseA: Double = 0
        var phaseB: Double = 0
        var lfoPhase: Double = 0
        var lpStateL: Float = 0
        var lpStateR: Float = 0
        var rngState: UInt32 = 0x12345678
        var spatialAngle: Double = 0
        var spatialEnv: Double = 0
        var isSpatialDemo: Bool = false

        func nextWhite() -> Float {
            rngState ^= rngState << 13
            rngState ^= rngState >> 17
            rngState ^= rngState << 5
            let normalized = Float(rngState & 0xFFFF) / 32768.0 - 1.0
            return normalized
        }
    }

    private var synth = SynthState()

    func toggleTrack(_ name: String) {
        if playingTrack == name {
            stop()
            return
        }
        start(track: name, spatialDemo: false)
    }

    func playSpatialDemo() {
        previewStopTask?.cancel()
        if isSpatialPreviewPlaying {
            stop()
            return
        }
        start(track: "Spatial Demo", spatialDemo: true)
        previewStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        previewStopTask?.cancel()
        previewStopTask = nil
        engine?.stop()
        if let sourceNode {
            engine?.detach(sourceNode)
        }
        sourceNode = nil
        engine = nil
        playingTrack = nil
        isSpatialPreviewPlaying = false
    }

    private func start(track: String, spatialDemo: Bool) {
        stop()

        let audioEngine = AVAudioEngine()
        let format = audioEngine.outputNode.inputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100.0

        let state = SynthState()
        state.mode = track
        state.isSpatialDemo = spatialDemo
        self.synth = state

        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let dt = 1.0 / sampleRate
            for frame in 0..<Int(frameCount) {
                let sampleL: Float
                let sampleR: Float

                if state.isSpatialDemo {
                    state.spatialAngle += dt * 1.4
                    state.spatialEnv = min(1.0, state.spatialEnv + dt * 2.0)
                    state.phaseA += dt * 329.63 // E4
                    state.phaseB += dt * 493.88 // B4
                    let shimmer = sin(2 * .pi * state.phaseA) * 0.14 + sin(2 * .pi * state.phaseB) * 0.08
                    let pan = 0.5 + 0.45 * sin(state.spatialAngle)
                    let mono = Float(shimmer * state.spatialEnv)
                    sampleL = mono * Float(1.0 - pan * 0.65)
                    sampleR = mono * Float(0.35 + pan * 0.65)
                } else {
                    let wL = state.nextWhite()
                    let wR = state.nextWhite()
                    state.lfoPhase += dt * 0.18

                    switch state.mode {
                    case "Ocean Waves":
                        let swell = Float(0.35 + 0.45 * (0.5 + 0.5 * sin(2 * .pi * state.lfoPhase)))
                        state.lpStateL = state.lpStateL * 0.96 + wL * 0.04
                        state.lpStateR = state.lpStateR * 0.96 + wR * 0.04
                        sampleL = state.lpStateL * swell * 0.42
                        sampleR = state.lpStateR * swell * 0.42

                    case "Forest Night":
                        state.lpStateL = state.lpStateL * 0.92 + wL * 0.08
                        state.lpStateR = state.lpStateR * 0.92 + wR * 0.08
                        state.phaseA += dt * 2800.0
                        let cricket = Float(max(0, sin(2 * .pi * state.lfoPhase * 4)) * sin(2 * .pi * state.phaseA)) * 0.012
                        sampleL = state.lpStateL * 0.16 + cricket
                        sampleR = state.lpStateR * 0.16 + cricket * 0.6

                    case "White Noise":
                        state.lpStateL = state.lpStateL * 0.45 + wL * 0.55
                        state.lpStateR = state.lpStateR * 0.45 + wR * 0.55
                        sampleL = state.lpStateL * 0.08
                        sampleR = state.lpStateR * 0.08

                    default: // "Rain & Thunder"
                        state.lpStateL = state.lpStateL * 0.84 + wL * 0.16
                        state.lpStateR = state.lpStateR * 0.84 + wR * 0.16
                        let thunderLfo = Float(max(0, sin(2 * .pi * state.lfoPhase * 0.35)))
                        sampleL = (state.lpStateL * 0.18) + (state.lpStateL * thunderLfo * 0.12)
                        sampleR = (state.lpStateR * 0.18) + (state.lpStateR * thunderLfo * 0.12)
                    }
                }

                for (ch, buf) in abl.enumerated() {
                    let ptr = buf.mData?.assumingMemoryBound(to: Float.self)
                    ptr?[frame] = (ch % 2 == 0) ? sampleL : sampleR
                }
            }
            return noErr
        }

        audioEngine.attach(node)
        audioEngine.connect(node, to: audioEngine.mainMixerNode, format: format)
        do {
            try audioEngine.start()
            self.engine = audioEngine
            self.sourceNode = node
            if spatialDemo {
                self.isSpatialPreviewPlaying = true
            } else {
                self.playingTrack = track
            }
        } catch {
            stop()
        }
    }
}
