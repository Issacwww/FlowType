import AVFoundation
import Foundation

// Two short, gently pitched notes. Generate once in memory, with no asset
// lookup, decoder setup or audio device initialization on the event-tap thread.
enum Cue: CaseIterable {
    case start, finish

    private static let rate = 48_000
    var duration: Double { self == .start ? 0.122 : 0.144 }

    func pcm() -> [Int16] {
        let frequencies: [Double] = self == .start ? [587.33, 880] : [783.99, 523.25]
        let spacing = self == .start ? 0.040 : 0.046
        let n = Int((Double(Self.rate) * duration).rounded())
        var frames = [Int16]()
        frames.reserveCapacity(n)
        for i in 0..<n {
            let time = Double(i) / Double(Self.rate)
            var mix = 0.0
            for (index, frequency) in frequencies.enumerated() {
                let t = time - Double(index) * spacing
                let length = index == 0 ? spacing * 1.65 : duration - spacing
                guard t >= 0, t < length else { continue }
                let attack = min(1, t / 0.004)
                let decay = 0.5 + 0.5 * cos(Double.pi * t / length)
                let envelope = attack * attack * (3 - 2 * attack) * decay
                let phase = 2 * Double.pi * frequency * t
                let body = sin(phase) + 0.10 * sin(phase * 2) * exp(-50 * t)
                mix += (index == 0 ? 0.77 : 1.0) * body * envelope
            }
            frames.append(Int16((mix * 7200).rounded()))
        }
        return frames
    }

    func wav() -> Data {
        let frames = pcm()
        let size = frames.count * 2
        var data = Data(capacity: 44 + size)
        func put<T: FixedWidthInteger>(_ x: T) {
            var n = x.littleEndian
            withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        put(UInt32(36 + size))
        data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(Self.rate)); put(UInt32(Self.rate * 2))
        put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(UInt32(size))
        frames.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

final class InteractionSounds {
    private let queue = DispatchQueue(label: "FlowType.cues", qos: .userInitiated)
    private var tones: [Cue:Data] = [:]
    private var activePlayer: AVAudioPlayer?
    private var previewEnd: DispatchWorkItem?

    init() {
        queue.async {
            // Cache bytes only. Do not prepare an output device on login.
            for cue in Cue.allCases { self.tones[cue] = cue.wav() }
        }
    }

    // Release the player after the cue, including when a preview is interrupted.
    private func playNow(_ cue: Cue, volume: Double) -> Bool {
        activePlayer?.stop()
        activePlayer = nil
        guard let data = tones[cue] else { return false }
        for _ in 0...1 {
            guard let player = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue) else { continue }
            player.volume = Float(min(1, max(0, volume)))
            if player.play() {
                activePlayer = player
                queue.asyncAfter(deadline: .now() + cue.duration + 0.4) { [weak self, weak player] in
                    if self?.activePlayer === player { self?.activePlayer = nil }
                }
                return true
            }
        }
        return false
    }

    func play(_ cue: Cue, volume: Double, started: @escaping (Bool) -> Void) {
        queue.async {
            self.previewEnd?.cancel()
            self.previewEnd = nil
            let ok = self.playNow(cue, volume: volume)
            DispatchQueue.main.async { started(ok) }
        }
    }

    func preview(volume: Double) {
        queue.async {
            self.previewEnd?.cancel()
            _ = self.playNow(.start, volume: volume)
            let end = DispatchWorkItem { [weak self] in _ = self?.playNow(.finish, volume: volume) }
            self.previewEnd = end
            self.queue.asyncAfter(deadline: .now() + .milliseconds(520), execute: end)
        }
    }
}
