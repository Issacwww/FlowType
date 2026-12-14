// Build with Swift 6+ in Swift 5 compatibility mode. No microphone or system
// output access is made. The regular app bundle does not include this file.
import Foundation

@main
struct AudioTests {
    static func checkMicRoutes() {
        // Only synthetic UID/object-ID pairs. No Core Audio discovery or I/O.
        let builtIn = MicRoute(hardwareID: 1, source: MicSource(id: "builtin", name: "Mac"))
        let usb = MicRoute(hardwareID: 2, source: MicSource(id: "usb-a", name: "USB"))
        let other = MicRoute(hardwareID: 3, source: MicSource(id: "usb-b", name: "USB"))
        let reconnected = MicRoute(hardwareID: 4, source: usb.source)
        let all = [builtIn, usb, other]
        precondition(MicRoute.choose(all, uid: "", system: 1) == builtIn)
        precondition(MicRoute.choose(all, uid: "usb-b", system: 1) == other)
        precondition(MicRoute.choose(all, uid: "missing", system: 1) == builtIn)
        precondition(MicRoute.choose([], uid: "usb-a", system: nil) == nil)
        precondition(MicRoute.choose(all, uid: "usb-a", system: nil) == usb)
        // Changing the preference or the default does not interrupt an active take.
        precondition(MicRoute.choose(all, uid: "usb-b", system: 1, keep: usb) == usb)
        precondition(MicRoute.choose(all, uid: "", system: 3, keep: usb) == usb)
        precondition(MicRoute.choose([builtIn, other], uid: "usb-a", system: 1, keep: usb) == builtIn)
        precondition(MicRoute.choose([builtIn, reconnected], uid: "usb-a", system: 1) == reconnected)
        let reused = MicRoute(hardwareID: 2, source: other.source)
        precondition(MicRoute.choose([builtIn, reused], uid: "usb-a", system: 1, keep: usb) == builtIn)
    }

    static func fill(_ take: DictationTake, _ level: Float, _ count: Int) {
        Array(repeating: level, count: count).withUnsafeBufferPointer { take.append($0) }
    }

    static func checkRing() {
        let ring = MicrophoneRing()
        let input: [Float] = [1, 0, 2, 0, 3, 0]
        func submit() {
            input.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 3, stride: 2) }
        }
        submit()
        precondition(ring.meter == 0)
        ring.setMetering(true)
        submit()
        precondition(ring.meter == 1)
        ring.clearDeviceStatus()
        precondition(!ring.live && ring.meter == 0)
        ring.setMetering(false)
        precondition(ring.meter == 0)
        ring.arm(1)
        submit()
        ring.disarm(1)
        submit()
        ring.arm(2)
        ring.disarm(1)
        submit()
        var received: [Float] = []
        precondition(ring.drain(1) { p, n in received += UnsafeBufferPointer(start: p, count: n) })
        precondition(received == [1, 2, 3])
        received.removeAll()
        precondition(ring.drain(2) { p, n in received += UnsafeBufferPointer(start: p, count: n) })
        precondition(received == [1, 2, 3])

        for tag in 3...302 {
            ring.arm(tag)
            let block = [Float](repeating: Float(tag), count: 5_000)
            block.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count, stride: 1) }
            var frames = 0
            let success = ring.drain(tag) { p, n in
                precondition(UnsafeBufferPointer(start: p, count: n).allSatisfy { $0 == Float(tag) })
                frames += n
            }
            precondition(success && frames == 5_000)
        }
    }

    static func checkVAD() {
        let t = DictationTake(UUID(), 1)
        t.confirmed = true
        fill(t, 0.1, 320)
        t.stop(silenceMS: 50, tailSeconds: 0.3)
        fill(t, 0, 640)
        precondition(!t.finished)
        fill(t, 0.05, 160)
        fill(t, 0, 799)
        precondition(!t.finished)
        fill(t, 0, 513)
        precondition(t.finished)
        let data = t.popWAV(final: true)
        precondition(data.count == 44 + 2 * (320 + 640 + 160 + 800))
        precondition(data.prefix(4) == Data("RIFF".utf8))
        precondition(data[8..<16] == Data("WAVEfmt ".utf8))
        precondition(data[22..<28] == Data([1, 0, 128, 62, 0, 0]))
        precondition(data[34..<40] == Data([16, 0]) + Data("data".utf8))
        let speaking = DictationTake(UUID(), 2)
        speaking.stop(silenceMS: 50, tailSeconds: 0.3)
        fill(speaking, 0.2, 4_799)
        precondition(!speaking.finished)
        fill(speaking, 0.2, 1_000)
        precondition(speaking.finished)
        precondition(speaking.popWAV(final: true).count == 44 + 2 * 4_800)
        let immediate = DictationTake(UUID(), 3)
        immediate.stop(silenceMS: 50, tailSeconds: 0)
        precondition(immediate.finished && !immediate.hasSamples)
    }

    static func checkSplits() {
        let t = DictationTake(UUID(), 1)
        fill(t, 0.3, 88_000)
        fill(t, 0, 5_599)
        precondition(!t.canSplit)
        fill(t, 0, 1)
        precondition(!t.canSplit) // Option alone hasn't been confirmed.
        t.confirmed = true
        precondition(t.canSplit)
        precondition(t.popWAV(final: false).count == 44 + 2 * (88_000 + 5_600))
        precondition(!t.canSplit && t.index == 1)
        fill(t, -0.5, 96_000)
        fill(t, 0, 5_600)
        precondition(t.canSplit)
        let second = t.popWAV(final: false)
        precondition(second.count == 44 + 2 * (96_000 + 5_600) && t.index == 2)
        precondition(second[44] == 1 && second[45] == 192)
        t.stop(silenceMS: 50, tailSeconds: 0.3)
        fill(t, 0, 800)
        precondition(t.popWAV(final: true).count == 44)
    }

    static func checkResampling() {
        for rate in [8_000, 16_000, 44_100, 48_000, 96_000] {
            let converter = DictationResampler(rate: Double(rate))!
            let signal: [Float] = (0..<rate).map {
                0.5 * sin(2 * Float.pi * 440 * Float($0) / Float(rate))
            }
            for _ in 0..<2 {
                converter.reset()
                var converted: [Float] = []
                signal.withUnsafeBufferPointer { p in
                    for i in stride(from: 0, to: p.count, by: 512) {
                        let samples = converter.convert(p.baseAddress! + i, min(512, p.count - i))!
                        converted.append(contentsOf: samples)
                    }
                }
                var crossings = 0, armed = true
                // Ignore filter ringing around zero during converter priming.
                for sample in converted {
                    if sample < -0.1 { armed = true }
                    if sample > 0.1 && armed { crossings += 1; armed = false }
                }
                precondition(abs(converted.count - 16_000) < 100, "Duration changed at \(rate) Hz")
                precondition(abs(crossings - 440) < 6, "Pitch changed at \(rate) Hz")

            }
        }
    }

    static func main() {
        checkMicRoutes()
        checkRing()
        checkVAD()
        checkSplits()
        checkResampling()
        print("PASS microphone routes, audio ring, VAD, tail cap, split WAV, resampling at five rates")
    }
}
