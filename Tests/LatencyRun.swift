import AppKit

// Compiled only in the instrumented build. The target must be our separate,
// foreground PasteTarget. No prompts, cloud, OCR or user history are required.
final class LatencyRun {
    static var testing = false
    var active: Bool { Self.testing }
    var stopNS: UInt64 = 0
    var audioMS = 0, asrMS = 0, readyMS = 0, inserted = 0
    private let folder = Files.url("latency-test")
    private var abort: (() -> Void)?
    private var deadline = Date.distantFuture
    private var timer: Timer?
    private var target: pid_t = -1
    func checkTarget() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return app.processIdentifier == target && app.executableURL?.lastPathComponent == "PasteTarget"
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }
    private func consume(_ name: String) -> Bool {
        guard exists(name) else { return false }
        do { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)); return true }
        catch { return false }
    }

    func connect(start: @escaping () -> Bool, stop: @escaping () -> Void, abort: @escaping () -> Void) {
        self.abort = abort
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.active {
                if Date() > self.deadline || !self.checkTarget() { self.fail("Focus lost or timeout"); return }
                if self.consume("stop") { stop() }
                return
            }
            guard self.consume("start") else { return }
            guard let pid = try? String(contentsOf: self.folder.appendingPathComponent("ready"), encoding: .utf8),
                  let target = pid_t(pid) else { self.fail("No ready target"); return }
            self.target = target
            self.stopNS = 0
            self.inserted = 0
            guard self.checkTarget() else { self.fail("Target is not active"); return }
            self.deadline = Date().addingTimeInterval(15)
            guard start() else { self.fail("Busy or not ready"); return }
            Self.testing = true
        }
    }

    func inputReady() {
        if active { try? Data().write(to: folder.appendingPathComponent("recording")) }
    }

    func fail(_ reason: String) {
        if active { abort?() }
        Self.testing = false
        try? Files.store(["error": reason], "latency-test/metrics.json")
    }

    func complete(pasted: Bool, text: String) {
        Self.testing = false
        let result = Files.dictionary("latency-test/result.json")
        guard pasted, stopNS != 0, let ns = result["ns"] as? UInt64, ns > stopNS,
              result["text"] as? String == text else { fail("Target did not confirm exact text"); return }
        let latency = Double(ns - stopNS) / 1e6
        let lower = text.lowercased()
        let matched = ["alex", "review", "api"].filter { lower.contains($0) }
        let mixed = text.range(of: "[一-龥]", options: .regularExpression) != nil && !matched.isEmpty
        try? Files.store(["end_ms": latency, "tail_ms": audioMS, "asr_ms": asrMS, "ready_ms": readyMS,
                          "ax_ms": inserted, "matched": matched, "mixed": mixed], "latency-test/metrics.json")
    }
}
