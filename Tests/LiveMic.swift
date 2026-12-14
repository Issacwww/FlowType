// Opt-in signed audio lifecycle test. Never part of the production app.
// Does not activate a window, play sounds, transcribe, save or transmit audio.
import AVFoundation
import CoreAudio
import Foundation

@main
struct LiveMic {
    static func inputActive() throws -> Bool {
        let processes = try AudioHardwareSystem.shared.processes
        for process in processes where (try? process.pid) == getpid() {
            if try process.isRunningInput { return true }
        }
        return false
    }
    static func ensure(_ ok: Bool, _ why: String) throws {
        if !ok { throw NSError(domain: "LiveMic", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
    }
    static func until(_ condition: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(4)
        while try !condition() {
            try ensure(Date() < deadline, "Timed out waiting for the audio device.")
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
    }
    static func main() {
        do { try run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }
    static func run() throws {
        try ensure(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, "No existing microphone access")
        let m = AudioCapture()
        defer { m.shutdown() }
        var started: UUID?
        var ended = 0, released = 0
        m.onReady = { started = $0 }
        m.onStopped = { _ in ended += 1 }
        m.onReleased = { released += 1 }
        m.preferInput("")
        m.setMetering(true)
        _ = AudioCapture.inputs()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        try ensure(!inputActive() && !m.receiving, "Mic started in idle/preferences")
        print("PASS idle with device list and meter enabled. Core Audio input off.")
        for i in 0..<3 {
            let id = UUID()
            let t0 = DispatchTime.now()
            m.begin(id, mute: false)
            try until { started == id }
            try until { try inputActive() && m.receiving }
            let startTime = (DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
            let stop = DispatchTime.now()
            if i == 1 { m.cancel(id) }
            else { m.finish(id, silenceMS: 50, tailSeconds: 0.3) }
            try until { try !inputActive() && !m.receiving && released == i + 1 }
            print("PASS", i == 1 ? "cancel" : "finish", "ready_ms", startTime,
                  "stop_to_idle_ms", (DispatchTime.now().uptimeNanoseconds - stop.uptimeNanoseconds) / 1_000_000)
        }
        try ensure(ended == 2, "Wrong number of end events")
        for _ in 0..<10 {
            let id = UUID()
            m.begin(id, mute: false)
            m.cancel(id)
        }
        // Exceed the previous three-second idle maintenance interval.
        RunLoop.main.run(until: Date().addingTimeInterval(3.5))
        try ensure(!inputActive() && !m.receiving && m.activeInputName == nil, "Input reopened during idle")
        print("PASS rapid cancels, no idle restart and no active input route")
    }
}
