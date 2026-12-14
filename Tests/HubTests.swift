import AppKit
import SwiftUI
import SQLite3

#if FLOWTYPE_PREVIEW
@main struct HubTests {
    @MainActor static func render<V: View>(_ screen: V, as name: String, size: CGSize? = nil, dark: Bool = false) throws {
        let host = NSHostingController(rootView: screen)
        host.sizingOptions = size == nil ? [.preferredContentSize, .intrinsicContentSize] : []
        let win = HubWindow(contentViewController: host)
        win.styleMask = [.closable, .titled, .fullSizeContentView]
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.setContentSize(size ?? host.view.fittingSize)
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.23))
        let v = host.view
        v.layoutSubtreeIfNeeded()
        guard let bitmap = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { fatalError("Missing surface") }
        v.cacheDisplay(in: v.bounds, to:bitmap)
        let png = try bitmap.representation(using: .png, properties: [:]).unwrap()
        precondition(png.count > 5000 && v.bounds.width > 450)
        try png.write(to: URL(fileURLWithPath: ".build/hub-\(name).png"))
        win.orderOut(nil)
    }
    @MainActor static func main() throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        app.finishLaunching()
        try FileManager.default.createDirectory(at: Files.home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: Files.home) }
        let model = HubModel(Preferences())
        precondition(model.prefs.vocabulary.isEmpty)
        precondition(L10n.resolve("system", preferred: ["en-US", "zh-Hans-FI"]) == "en")
        precondition(L10n.resolve("system", preferred: ["zh_CN", "en"]) == "zh-Hans")
        precondition(L10n.resolve("system", preferred: ["fi", "zh-TW"]) == "zh-Hans")
        precondition(L10n.resolve("zh-Hans", preferred: ["en"]) == "zh-Hans")
        precondition(L10n.resolve("en", preferred: ["zh_CN"]) == "en")
        precondition(L10n.resolve("system", preferred: []) == "en")
        var prefs = model.prefs
        prefs.language = "zh-Hans"
        prefs.microphone = "demo"
        prefs.vocabulary = ["FlowType", "SwiftUI", "Apple Silicon"]
        prefs.dual = true
        try model.commit(prefs)
        precondition(Preferences() == prefs)
        model.ready = true; model.online = true
        model.devices = [MicSource(id: "demo", name: "USB Microphone")]
        model.mic = ""
        model.level = { 0.6 }
        model.notes = LearningNotes(["hotwords":["Qwen", "FlowType"], "preferences":["中英文之间留空格"], "samples":3, "edits":1])
        var db: OpaquePointer?
        precondition(sqlite3_open(Files.url("history.sqlite3").path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, """
            CREATE TABLE history(id TEXT,created REAL,raw TEXT,output TEXT,final TEXT,mode TEXT,status TEXT,
                                 asr_ms INTEGER,total_ms INTEGER,ax_confirmed INTEGER,audio_ms INTEGER);
            INSERT INTO history VALUES('1',\(Date().timeIntervalSince1970-40),'明天下午三点开会','明天下午三点开会。','明天下午四点开会。','dictate','ok',192,278,1,3450);
            INSERT INTO history VALUES('2',\(Date().timeIntervalSince1970-145),'今天测试一下 FlowType。','今天测试一下 FlowType。',NULL,'dictate','offline',171,254,1,3690);
            INSERT INTO history VALUES('3',\(Date().timeIntervalSince1970-86400),'周一见','See you on Monday.',NULL,'translate','ok',165,509,1,1120);
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        model.summary = try model.store.summary()
        precondition(model.summary.count == 3 && model.summary.medianMS == 278)
        precondition(model.summary.audioMS == 8260 && model.summary.charactersPerMinute != nil)
        precondition(Overview.duration(0).0 == "—" && Overview.duration(3680000).1 == "小时 1 分")
        for code in ["zh-Hans", "en"] {
            prefs.language = code
            try model.commit(prefs)
            precondition(L10n.code == code && Preferences().language == code)
            precondition(model.notes.words == ["Qwen", "FlowType"])
            precondition(model.notes.preferences.first == L("中英文之间留空格", "Add spaces between Chinese and English."))
            precondition(HubPage.activity.title == L("历史记录", "History"))
            model.page = .overview
            let prefix = code == "en" ? "en-" : ""
            let normal = CGSize(width: 1170, height: 775)
            try render(HubView(model: model), as: prefix + "home", size: normal)
            model.prefs.appearance = "dark"
            try render(HubView(model: model), as: prefix + "dark", size: CGSize(width: 925, height: 630), dark: true)
            model.prefs.appearance = "system"
            model.page = .activity
            try render(HubView(model: model), as: prefix + "history", size: normal)
            model.page = .lexicon
            try render(HubView(model: model), as: prefix + "terms", size: normal)
            for option in OptionsTab.allCases {
                model.optionTab = option
                try render(OptionsView(model: model), as: prefix + "\(option)")
            }
            try render(AddWords(model: model), as: prefix + "add")
        }
        prefs.language = "zh-Hans"
        try model.commit(prefs)
        precondition(!L10n.english && HubPage.lexicon.title == "词典")
        print("PASS language switch, isolated preferences, home, dark mode, library, dictionary, new terms and four settings pages")
    }
}
private extension Optional {
    func unwrap() throws -> Wrapped {
        guard let self else { throw CocoaError(.fileReadUnknown) }
        return self
    }
}
#endif
