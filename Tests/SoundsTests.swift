import AVFoundation
import Foundation

@main
struct SoundsTests {
    static func main() throws {
        for cue in Cue.allCases {
            let sound = cue.pcm()
            precondition(sound.first == 0 && sound.last == 0)
            precondition(sound.map { abs(Int($0)) }.max()! < 12_000)
            let player = try AVAudioPlayer(data: cue.wav(), fileTypeHint: AVFileType.wav.rawValue)
            precondition(abs(player.duration - cue.duration) < 0.0001)
            precondition(player.numberOfChannels == 1)
            func frequency(from start: Double) -> Double {
                let base = Int(start * 48_000)
                let size = 1200
                let marks = (base..<(base+size)).filter { sound[$0] < 0 && sound[$0+1] >= 0 }
                precondition(marks.count > 6)
                return 48_000 * Double(marks.count-1) / Double(marks.last! - marks.first!)
            }
            let a = frequency(from: 0.006), b = frequency(from: 0.079)
            precondition(cue == .start ? b-a > 220 : a-b > 220)
            if let dir = CommandLine.arguments.dropFirst().first {
                try cue.wav().write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(cue).wav"))
            }
        }
        print("PASS start/finish pitch, envelope, peak, duration and native WAV decoding")
    }
}
