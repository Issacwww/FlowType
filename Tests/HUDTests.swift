// Draw into an in-memory bitmap. No NSPanel, event tap, microphone or user
// windows are used. An optional output argument saves the six-state fixture.
import AppKit

@main
struct HUDTests {
    static func main() throws {
        precondition(PillFace.clock(0) == "00:00")
        precondition(PillFace.clock(61.5) == "01:01")
        precondition(PillFace.clock(3602) == "60:02")

        L10n.apply("zh-Hans")
        var stops = 0, cancels = 0
        let face = PillFace(stop: { stops += 1 }, discard: { cancels += 1 })
        face.mode = .recording
        let buttons = face.subviews.compactMap { $0 as? NSButton }
        precondition(buttons.count == 2 && buttons.allSatisfy { !$0.isHidden && !$0.acceptsFirstResponder })
        for button in buttons {
            // Invoke the registered target directly, without a running NSApplication.
            _ = (button.target as? NSObject)?.perform(button.action, with: button)
            precondition(button.toolTip != nil)
        }
        precondition(stops == 1 && cancels == 1)
        let cancel = buttons[0], done = buttons[1]
        precondition(done.toolTip == "完成并输入")
        L10n.apply("en")
        face.localize()
        precondition(done.toolTip == "Finish and insert" && cancel.toolTip == "Cancel (Esc)")
        L10n.apply("zh-Hans")
        face.localize()
        let location = cancel.frame
        precondition(cancel.toolTip?.contains("Esc") == true)
        for stage in ["收尾中", "识别中…", "翻译中…", "润色中…"] {
            face.mode = stage == "收尾中" ? .tail : .processing
            face.label = stage
            precondition(cancel.frame == location && !cancel.isHidden && cancel.isEnabled)
            precondition(done.isHidden && !done.isEnabled)
            for button in buttons { _ = (button.target as? NSObject)?.perform(button.action, with: button) }
        }
        precondition(cancels == 5 && stops == 1)
        face.mode = .message
        precondition(buttons.allSatisfy { $0.isHidden && !$0.isEnabled })
        face.mode = .recording
        precondition(buttons.allSatisfy { !$0.isHidden && $0.isEnabled })
        for i in 1...58 {
            let time = Double(i) / 40
            let sample = Float(0.50 + 0.39 * sin(11 * time) + 0.2 * cos(29 * time))
            face.history.receive(sample, at: time)
            face.history.advance(to: time)
        }
        face.elapsed = 14.5
        let width = 276, height = 394
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        for row in 0..<6 {
            switch row {
            case 1:
                face.translating = true
            case 2:
                face.mode = .tail
            case 3:
                face.mode = .processing
                face.label = "润色中…"
            case 4:
                face.mode = .message
                face.label = "已复制到剪贴板"
            case 5:
                face.mode = .recording
                face.translating = false
                face.contrast = true
                face.reduceMotion = true
            default: break
            }
            NSGraphicsContext.saveGraphicsState()
            context.cgContext.translateBy(x: 20, y: CGFloat(338 - 64 * row))
            face.draw(face.bounds)
            for view in face.subviews where !view.isHidden {
                NSGraphicsContext.saveGraphicsState()
                context.cgContext.translateBy(x: view.frame.minX, y: view.frame.minY)
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        // Composite behind the transparent panel corners, as WindowServer does.
        precondition((image.colorAt(x: 41, y: 22)?.alphaComponent ?? 1) == 0)
        context.cgContext.setBlendMode(.destinationOver)
        context.cgContext.setFillColor(NSColor(white: 0.90, alpha: 1).cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        if CommandLine.arguments.count > 1 {
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        for i in 1...20 { face.history.advance(to: 2 + Double(i) / 10) }
        for i in 0..<21 { precondition(face.history.amplitude(i, of: 21, reduceMotion: false) < 0.001) }
        print("PASS HUD time, cancellation at every stage, waveform decay, offscreen rendering and accessibility styles")
    }
}
