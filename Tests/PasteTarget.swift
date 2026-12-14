import AppKit

// Standalone paste recipient. This process only observes its own NSTextView.
@main
final class PasteTarget: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private let directory: URL
    private var window: NSWindow!
    private var editor: NSTextView!
    private var ready = false
    private var observed = ""
    private var received = false

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: PasteTarget <temporary-directory>\n".utf8))
            exit(64)
        }
        umask(0o077)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let app = NSApplication.shared
        let target = PasteTarget(directory)
        app.setActivationPolicy(.regular)
        app.delegate = target
        withExtendedLifetime(target) { app.run() }
    }

    private init(_ directory: URL) { self.directory = directory }
    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let main = NSMenu(title: "PasteTarget")
        main.addItem(withTitle: "Quit PasteTarget", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: main.title, action: nil, keyEquivalent: "").submenu = main
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu

        let bounds = NSRect(x: 0, y: 0, width: 540, height: 190)
        window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "FlowType Paste Test"
        editor = NSTextView(frame: bounds)
        editor.isRichText = false
        editor.isEditable = true
        editor.isSelectable = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.textContainerInset = NSSize(width: 14, height: 14)
        editor.font = .systemFont(ofSize: 17)
        editor.autoresizingMask = [.width, .height]
        editor.delegate = self
        window.contentView = editor
        window.initialFirstResponder = editor
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        NSApp.activate(ignoringOtherApps: true)

        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { NSApp.terminate(nil) }
        poll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func poll() {
        let fm = FileManager.default
        if fm.fileExists(atPath: file("quit").path) {
            NSApp.terminate(nil)
            return
        }
        do {
            if fm.fileExists(atPath: file("reset").path) {
                editor.string = ""
                if fm.fileExists(atPath: file("result.json").path) { try fm.removeItem(at: file("result.json")) }
                received = false
                window.makeFirstResponder(editor)
                try fm.removeItem(at: file("reset"))
            }
            let diag = "active=\(NSApp.isActive) key=\(window.isKeyWindow) visible=\(window.isVisible) editor=\(window.firstResponder === editor) first=\(String(describing: window.firstResponder.map { type(of:$0) }))"
            if diag != observed {
                observed = diag
                try diag.write(to:file("target-state"), atomically:true, encoding:.utf8)
            }
            if !ready, NSApp.isActive, window.isKeyWindow, window.firstResponder === editor {
                let pid = String(ProcessInfo.processInfo.processIdentifier)
                try pid.write(to: file("ready"), atomically: true, encoding: .utf8)
                ready = true
            }
        } catch { fail(error) }
    }

    func textDidChange(_ notification: Notification) {
        let ns = DispatchTime.now().uptimeNanoseconds
        guard !received, notification.object as? NSTextView === editor, !editor.string.isEmpty else { return }
        received = true
        do {
            let result: [String: Any] = ["ns": ns, "text": editor.string]
            try JSONSerialization.data(withJSONObject: result).write(to: file("result.json"), options: .atomic)
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        FileHandle.standardError.write(Data("PasteTarget: \(error.localizedDescription)\n".utf8))
        NSApp.terminate(nil)
    }
}
