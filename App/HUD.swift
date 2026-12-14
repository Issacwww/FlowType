import AppKit

private final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// Resample the incoming RMS meter against wall time. The newest bar reacts
// immediately, even when the audio callback and the display run at different rates.
struct VoiceHistory {
    private var levels = [CGFloat](repeating: 0, count: 25)
    private var target: CGFloat = 0
    private var envelope: CGFloat = 0
    private var lastInput: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var phase: CGFloat = 0

    mutating func receive(_ value: Float, at now: TimeInterval) {
        target = value.isFinite ? CGFloat(min(1, max(0, value))) : 0
        lastInput = now
    }

    mutating func advance(to now: TimeInterval) {
        let dt = min(0.1, max(0, now - lastTick))
        lastTick = now
        if now - lastInput > 0.125 { target = 0 }
        let response = target > envelope ? 0.024 : 0.074
        envelope += (target - envelope) * (1 - exp(-dt / response))
        phase += dt / 0.055
        while phase >= 1 {
            levels.removeFirst()
            levels.append(envelope)
            phase -= 1
        }
    }

    func amplitude(_ index: Int, of count: Int, reduceMotion: Bool) -> CGFloat {
        if reduceMotion {
            // Fixed positions, no scrolling. The center remains a live level meter.
            let distance = abs(CGFloat(index * 2 + 1 - count)) / CGFloat(count)
            return envelope * (1 - 0.87 * distance)
        }
        let offset = levels.count - count + index
        let next = offset == levels.count - 1 ? envelope : levels[offset + 1]
        return levels[offset] + (next - levels[offset]) * phase
    }
}

private final class PillAction: NSButton {
    private let done: Bool
    var perform: (() -> Void)?
    var contrast = false { didSet { needsDisplay = true } }
    private var hovering = false
    private var area: NSTrackingArea?
    override var acceptsFirstResponder: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(done: Bool) {
        self.done = done
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        title = ""
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
        target = self
        action = #selector(invoke)
        // Cancel on mouse-down so a fast result cannot slip past the user
        // between the press and release of the button.
        if !done { sendAction(on: .leftMouseDown) }
        localize()
    }
    func localize() {
        toolTip = done ? L("完成并输入", "Finish and insert") : L("取消（Esc）", "Cancel (Esc)")
        setAccessibilityLabel(done ? L("完成录音", "Finish recording") : L("取消（Esc）", "Cancel (Esc)"))
    }
    required init?(coder: NSCoder) { nil }
    @objc private func invoke() {
        guard isEnabled, !isHidden else { return }
        perform?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let track = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                   owner: self, userInfo: nil)
        addTrackingArea(track)
        area = track
    }

    func resetHover() { hovering = false; needsDisplay = true }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { resetHover() }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted == true
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        let fill: CGFloat = done ? (pressed ? 0.76 : 1) : (pressed ? 0.40 : hovering ? 0.32 : 0.205)
        NSColor(white: fill, alpha: 1).setFill()
        circle.fill()
        if contrast || hovering {
            let outline = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.75, dy: 1.75))
            NSColor.white.withAlphaComponent(contrast ? 1 : 0.66).setStroke()
            outline.lineWidth = contrast ? 1.5 : 1
            outline.stroke()
        }
        let path = NSBezierPath()
        path.lineWidth = done ? 2.2 : 1.9
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        if done {
            path.move(to: NSPoint(x: 12.8, y: 18.8))
            path.line(to: NSPoint(x: 17.2, y: 14.6))
            path.line(to: NSPoint(x: 25.3, y: 23.8))
        } else {
            path.move(to: NSPoint(x: 14.5, y: 14.5))
            path.line(to: NSPoint(x: 23.5, y: 23.5))
            path.move(to: NSPoint(x: 14.5, y: 23.5))
            path.line(to: NSPoint(x: 23.5, y: 14.5))
        }
        (done ? NSColor.black : NSColor.white).setStroke()
        path.stroke()
    }
}

final class PillFace: NSView {
    enum Mode { case recording, tail, processing, message }
    static let size = CGSize(width: 236, height: 46)
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private let cancel = PillAction(done: false)
    private let done = PillAction(done: true)
    var history = VoiceHistory()
    var reduceMotion = false
    var contrast = false { didSet { cancel.contrast = contrast; done.contrast = contrast } }
    var opaqueBackground = false
    var translating = false
    var elapsed: TimeInterval = 0
    var label = ""
    var mode: Mode = .message {
        didSet {
            // The cancel target never moves or loses its hover across stages.
            cancel.isHidden = mode == .message
            cancel.isEnabled = !cancel.isHidden
            done.isHidden = mode != .recording
            done.isEnabled = !done.isHidden
            if cancel.isHidden { cancel.resetHover() }
            if done.isHidden { done.resetHover() }
            needsDisplay = true
        }
    }

    init(stop: @escaping () -> Void, discard: @escaping () -> Void) {
        super.init(frame: .init(origin: .zero, size: Self.size))
        cancel.frame.origin = CGPoint(x: 4, y: 4)
        done.frame.origin = CGPoint(x: Self.size.width - 42, y: 4)
        cancel.perform = discard
        done.perform = stop
        addSubview(cancel)
        addSubview(done)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { nil }

    static func clock(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    func localize() {
        cancel.localize()
        done.localize()
        needsDisplay = true
    }

    private func drawText(_ text: String, at x: CGFloat, font: NSFont, intensity: CGFloat = 1) {
        let style: [NSAttributedString.Key: Any] = [.font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(contrast ? 1 : intensity)]
        let size = (text as NSString).size(withAttributes: style)
        let origin = NSPoint(x: (x - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded())
        (text as NSString).draw(at: origin, withAttributes: style)
    }

    private func drawRecording() {
        var left: CGFloat = 51
        if translating {
            let badge = NSBezierPath(roundedRect: NSRect(x: left - 1, y: 13, width: 23, height: 20),
                                     xRadius: 5, yRadius: 5)
            NSColor.white.withAlphaComponent(0.16).setFill()
            badge.fill()
            drawText(L("英", "EN"), at: left + 10.5, font: .systemFont(ofSize: 11, weight: .semibold))
            left += 30
        }
        let timer = Self.clock(elapsed)
        let width = (timer as NSString).size(withAttributes: [.font: Self.timerFont]).width
        let edge = bounds.width - 50
        drawText(timer, at: edge - width / 2, font: Self.timerFont, intensity: 0.86)
        let count = min(24, max(2, Int((edge - width - 10 - left) / 4)))
        let bars = NSBezierPath()
        for i in 0..<count {
            let value = history.amplitude(i, of: count, reduceMotion: reduceMotion)
            let h = 3 + value * 24
            let rect = NSRect(x: left + CGFloat(i * 4), y: bounds.midY - h / 2, width: 2.5, height: h)
            bars.appendRoundedRect(rect, xRadius: 1.25, yRadius: 1.25)
        }
        NSColor.white.setFill()
        bars.fill()
    }

    private func drawProcessing() {
        let title = label.trimmingCharacters(in: CharacterSet(charactersIn: "… ."))
        let width = (title as NSString).size(withAttributes: [.font: Self.font]).width
        let center = NSPoint(x: bounds.midX - width / 2 - 5, y: bounds.midY)
        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))
        ring.lineWidth = 2
        NSColor.white.withAlphaComponent(contrast ? 0.5 : 0.21).setStroke()
        ring.stroke()
        let angle: CGFloat = reduceMotion ? 112 : 112 - (elapsed.truncatingRemainder(dividingBy: 1.12) / 1.12) * 360
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: 6, startAngle: angle, endAngle: angle - 114, clockwise: true)
        arc.lineWidth = 2
        arc.lineCapStyle = .round
        NSColor.white.setStroke()
        arc.stroke()
        drawText(title, at: bounds.midX + 12, font: Self.font)
    }

    private func drawEscapeHint() {
        // Only a keyboard hint. A second click where the checkmark was
        // should never discard an utterance already submitted.
        let x = done.frame.midX - 2
        let key = NSBezierPath(roundedRect: NSRect(x: x - 15, y: bounds.midY - 9, width: 30, height: 18),
                               xRadius: 5, yRadius: 5)
        NSColor.white.withAlphaComponent(contrast ? 1 : 0.32).setStroke()
        key.lineWidth = 1
        key.stroke()
        drawText("Esc", at: x, font: .systemFont(ofSize: 10.5, weight: .medium), intensity: 0.8)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
                                   xRadius: bounds.midY, yRadius: bounds.midY)
        NSColor(white: contrast ? 0 : 0.073, alpha: (opaqueBackground || contrast) ? 1 : 0.98).setFill()
        capsule.fill()
        NSColor.white.withAlphaComponent(contrast ? 0.98 : 0.18).setStroke()
        capsule.lineWidth = contrast ? 1.5 : 1
        capsule.stroke()
        switch mode {
        case .recording, .tail: drawRecording()
        case .processing: drawProcessing()
        case .message: drawText(label, at: bounds.midX, font: Self.font)
        }
        if mode == .tail || mode == .processing { drawEscapeHint() }
    }
}

final class Pill {
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    private let panel = PillPanel(contentRect: .init(origin: .zero, size: PillFace.size),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private lazy var face = PillFace(stop: { [weak self] in
        self?.finishing()
        self?.onStop?()
    }, discard: { [weak self] in self?.onCancel?() })
    private var timer: Timer?
    private var dismissal: DispatchWorkItem?
    private var transition: DispatchWorkItem?
    private var start: TimeInterval = 0
    private var nextLabel: TimeInterval = 0
    private var appearanceObserver: NSObjectProtocol?
    private var now: TimeInterval { Double(DispatchTime.now().uptimeNanoseconds) * 1e-9 }

    init() {
        panel.level = .statusBar
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.contentView = face
        preferences()
        appearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.preferences() }
        // Warm both button cells, the timer font and the panel backing offscreen.
        face.mode = .recording
        panel.display()
    }

    deinit {
        if let appearanceObserver { NSWorkspace.shared.notificationCenter.removeObserver(appearanceObserver) }
        timer?.invalidate()
    }

    private func preferences() {
        let workspace = NSWorkspace.shared
        face.contrast = workspace.accessibilityDisplayShouldIncreaseContrast
        face.opaqueBackground = workspace.accessibilityDisplayShouldReduceTransparency
        face.reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
        face.needsDisplay = true
        if panel.isVisible { animate() }
    }

    private func animate() {
        timer?.invalidate()
        guard face.mode == .recording || (face.mode == .processing && !face.reduceMotion) else { return }
        let clock = Timer(timeInterval: face.reduceMotion ? 1/12 : 1/40, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = self.now
            self.face.elapsed = t - self.start
            if self.face.mode == .recording { self.face.history.advance(to: t) }
            self.face.needsDisplay = true
        }
        clock.tolerance = 0.003
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
    }

    func meter(_ value: Float) {
        guard face.mode == .recording else { return }
        face.history.receive(value, at: now)
    }

    func localize() { face.localize() }

    func starting() {
        dismissal?.cancel()
        nextLabel = 0
        process(L("开启麦克风…", "Starting mic…"))
    }

    private func place(width: CGFloat) {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let frame = NSRect(x: (screen.midX - width / 2).rounded(), y: screen.minY + 28,
                           width: width, height: PillFace.size.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        panel.orderFrontRegardless()
    }

    // Keep the last recording frame during a short VAD tail. Fast ASR and
    // polishing updates coalesce, but a long wait still has immediate feedback.
    func finishing() {
        guard panel.isVisible, face.mode == .recording else { return }
        face.mode = .tail
        face.setAccessibilityLabel(L("收尾中", "Finishing"))
        panel.ignoresMouseEvents = false
        timer?.invalidate()
        nextLabel = now + 0.125
        process(L("收尾中", "Finishing"))
    }

    private func process(_ label: String) {
        transition?.cancel()
        let delay = nextLabel - now
        if delay > 0 {
            let job = DispatchWorkItem { [weak self] in self?.process(label) }
            transition = job
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: job)
            return
        }
        let refresh = face.mode != .processing
        face.mode = .processing
        face.label = label
        face.setAccessibilityLabel(label)
        nextLabel = now + 0.165
        panel.ignoresMouseEvents = false
        if !panel.isVisible || panel.frame.width != PillFace.size.width { place(width: PillFace.size.width) }
        if refresh { start = now; face.elapsed = 0; animate() }
    }

    func show(_ label: String, recording: Bool = false, translating: Bool = false, seconds: Double? = nil) {
        dismissal?.cancel()
        transition?.cancel()
        if !recording && seconds == nil {
            if face.mode == .recording && panel.isVisible { finishing() }
            process(label)
            return
        }
        nextLabel = 0
        face.label = label
        face.setAccessibilityLabel(label)
        panel.ignoresMouseEvents = !recording
        face.elapsed = 0
        var width = PillFace.size.width
        if recording {
            start = now
            face.mode = .recording
            face.translating = translating
            face.history = VoiceHistory()
        } else {
            face.mode = .message
            let measured = (label as NSString).size(withAttributes: [.font: PillFace.font]).width
            width = max(width, ceil(measured) + 40)
        }
        animate()
        place(width: width)
        if let seconds {
            let job = DispatchWorkItem { [weak self] in self?.hide() }
            dismissal = job
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: job)
        }
    }

    func hide() {
        dismissal?.cancel()
        transition?.cancel()
        timer?.invalidate()
        nextLabel = 0
        face.mode = .message
        panel.orderOut(nil)
    }
}
