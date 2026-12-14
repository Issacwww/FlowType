import SwiftUI

private struct InsightsBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [.flowBlue.opacity(0.048), .flowBlue.opacity(0.012), .clear],
                           startPoint: .top, endPoint: .bottom)
            Canvas { canvas, size in
                var path = Path()
                for x in stride(from: 4.0, to: size.width, by: 9) {
                    for y in stride(from: 4.0, to: size.height, by: 9) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 1.1, height: 1.1))
                    }
                }
                canvas.fill(path, with: .color(.primary.opacity(0.09)))
            }
        }.mask(LinearGradient(colors: [.clear, .white, .white, .clear],
                              startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
    }
}

private struct Tile: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.045)))
            .shadow(color: .black.opacity(0.048), radius: 11, y: 3)
    }
}

private struct ActivityMap: View {
    let daily: [Date: Int]
    @Environment(\.locale) private var locale
    @State private var hoveredDay: Date?
    private let weeks = 25
    private func dictations(_ count: Int) -> String {
        let value = count.formatted(.number.locale(locale))
        return L("\(value) 次听写", count == 1 ? "1 dictation" : "\(value) dictations")
    }
    private var dateHint: String? {
        guard let day = hoveredDay else { return nil }
        let date = day.formatted(.dateTime.month(.abbreviated).day().locale(locale))
        return "\(date)  ·  \(dictations(daily[day, default: 0]))"
    }
    private var days: [Date] {
        let c = Calendar.current
        let now = c.startOfDay(for: Date())
        let weekday = (c.component(.weekday, from: now) + 5) % 7
        return (0..<(7 * weeks)).compactMap { c.date(byAdding: .day, value: $0 - weekday - 7 * (weeks - 1), to: now) }
    }
    private func tint(_ count: Int) -> Color {
        switch count {
        case 0: return Color.primary.opacity(0.037)
        case 1...2: return .flowBlue.opacity(0.20)
        case 3...6: return .flowBlue.opacity(0.40)
        case 7...14: return .flowBlue.opacity(0.64)
        default: return .flowBlue
        }
    }
    var body: some View {
        let dates = days
        let now = Date()
        let cal = Calendar.current
        let weekdays = L10n.english ? ["Mon", "Wed", "Fri", "Sun"] : ["一", "三", "五", "日"]
        let gutter: CGFloat = L10n.english ? 31 : 22
        let total = dates.reduce(0) { $0 + daily[$1, default: 0] }
        VStack(spacing: 5) {
            GeometryReader { frame in
                let w = max(4, (frame.size.width - gutter) / CGFloat(weeks))
                let h: CGFloat = 17
                let side = min(13, w - 3)
                Canvas { ctx, size in
                    for (i, name) in weekdays.enumerated() {
                        let label = Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
                        ctx.draw(label, at: CGPoint(x: 0, y: (CGFloat(i * 2) + 0.5) * h), anchor: .leading)
                    }
                    var last = -3
                    for (n,date) in dates.enumerated() {
                        let x = gutter + w * (CGFloat(n/7) + 0.5)
                        let y = h * (CGFloat(n%7) + 0.5)
                        let r = CGRect(x: x-side/2, y: y-side/2, width: side, height: side)
                        let box = Path(roundedRect: r, cornerRadius: 3)
                        if date <= now {
                            ctx.fill(box, with: .color(tint(daily[date, default: 0])))
                            if cal.isDateInToday(date) {
                                ctx.stroke(box, with: .color(.flowBlue), lineWidth: 1.1)
                            }
                        }
                        if n % 7 == 0 && cal.component(.day, from: date) <= 7 && n/7-last >= 3 {
                            let month = date.formatted(.dateTime.month(.abbreviated).locale(locale))
                            ctx.draw(Text(month).font(.system(size: 10)).foregroundStyle(.secondary),
                                     at: CGPoint(x: min(x, size.width - 14), y: 132))
                            last = n/7
                        }
                    }
                }.onContinuousHover { point in
                    guard case .active(let p) = point, p.x >= gutter, p.y >= 0, p.y < 7*h else {
                        hoveredDay = nil
                        return
                    }
                    let n = Int((p.x - gutter) / w) * 7 + Int(p.y / h)
                    hoveredDay = dates.indices.contains(n) && dates[n] <= now ? dates[n] : nil
                }
            }.frame(height: 145)
            HStack(spacing: 5) {
                Text(dateHint ?? L("近 25 周", "Last 25 weeks")).lineLimit(1).minimumScaleFactor(0.85)
                Spacer()
                Text(L("少", "Less"))
                ForEach([0,1,3,7,15], id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(tint(i)).frame(width: 11, height: 11)
                }
                Text(L("多", "More"))
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(L("近 25 周的听写活动", "Dictation activity over the last 25 weeks"))
            .accessibilityValue(dateHint ?? dictations(total))
    }
}

struct Overview: View {
    @ObservedObject var model: HubModel
    private var stats: DictationSummary { model.summary }
    static func duration(_ milliseconds: Int) -> (String, String) {
        guard milliseconds > 0 else { return ("—", L("秒", "sec")) }
        let seconds = max(1, milliseconds / 1000)
        if seconds < 60 { return (String(seconds), L("秒", "sec")) }
        if seconds < 3600 {
            return (String(seconds / 60), L("分 \(seconds % 60) 秒", "min \(seconds % 60) sec"))
        }
        let minutes = seconds / 60 % 60
        return (String(seconds / 3600), L("小时 \(minutes) 分", "hr \(minutes) min"))
    }

    private func number(_ value: Int) -> String {
        value.formatted(.number.locale(L10n.locale))
    }
    private func dayUnit(_ count: Int) -> String { L("天", count == 1 ? "day" : "days") }
    private var vocabularySummary: String {
        let custom = model.prefs.vocabulary.count
        let recent = model.notes.words.count
        let customText = custom == 1 ? "1 custom term" : "\(number(custom)) custom terms"
        let recentText = recent == 1 ? "1 recent term" : "\(number(recent)) recent terms"
        return L("\(number(custom)) 个手动词条  ·  \(number(recent)) 个近期热词", "\(customText)  ·  \(recentText)")
    }
    private func metric(_ value: String, _ unit: String, _ title: String, compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: compact ? 21 : 25, weight: .semibold)).monospacedDigit()
                Text(unit).font(.system(size: 12, weight: .medium))
            }.lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value == "—" ? L("暂无数据", "No data") : "\(value) \(unit)")
    }

    private func shortcut(_ label: String, _ keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            Keycaps(keys: keys)
        }.accessibilityElement(children: .combine)
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    Text(L("快捷键", "Shortcuts")).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button { model.setup() } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.plain).help(L("设置快捷键", "Shortcut settings"))
                        .accessibilityLabel(L("设置快捷键", "Shortcut settings"))
                }
                shortcut(L("语音输入", "Dictate"), [model.primary])
                shortcut(model.cloud ? L("翻译为英文", "Translate to English") : L("翻译 · 需配置模型", "Translate · Model required"),
                         [model.primary, L("左 Shift", "Left Shift")])
                shortcut(L("取消", "Cancel"), ["Esc"])
                shortcut(L("重贴上次结果", "Paste last result"), ["⌃", "⌘", "V"])
            }.padding(18).background(Color.panelTint, in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 10) {
                Label(L("麦克风", "Microphone"), systemImage: "mic").font(.system(size: 13, weight: .semibold))
                Text(model.mic.isEmpty ? L("待机 · 按需开启", "Idle · Starts on demand") : model.mic)
                    .lineLimit(2).truncationMode(.middle)
                    .foregroundStyle(.secondary).font(.system(size: 12))
                Button(L("音频设置", "Audio settings")) { model.setup(.audio) }.controlSize(.small)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.panelTint, in: RoundedRectangle(cornerRadius: 16)).padding(.top, 16)
        }.frame(width: L10n.english ? 198 : 181)
    }

    private var tiles: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(L("洞察", "Insights")).font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { model.page = .activity } label: {
                    Label(HubPage.activity.title, systemImage: "clock.arrow.circlepath")
                }.controlSize(.small)
            }.padding(.bottom, 2)
            if model.unavailable {
                Button(L("暂时无法读取本地记录，点此重试", "Can’t load local history. Try again")) {
                    model.refresh()
                }.buttonStyle(.link)
            }
            HStack(spacing: 13) {
                metric(number(stats.characters), L("字", "chars"), L("口述字数", "Characters dictated")).modifier(Tile())
                metric(stats.medianMS.map(number) ?? "—", L("毫秒", "ms"),
                       L("停录到输入 · 中位数", "Median input delay")).modifier(Tile())
                    .help(L("仅统计最近 100 次由输入框确认的实际延迟，暂无样本时显示横线。",
                            "Time from stopping to insertion for the last 100 confirmed pastes. A dash means no confirmed pastes yet."))
            }
            HStack(spacing: 13) {
                metric(stats.charactersPerMinute.map(number) ?? "—", L("字 / 分钟", "chars/min"),
                       L("平均口述速度", "Average speed")).modifier(Tile())
                    .help(L("根据有时长记录的识别原稿计算。", "Based on raw transcripts with a recorded duration."))
                let duration = Self.duration(stats.audioMS)
                metric(duration.0, duration.1, L("总口述时间", "Total dictation time")).modifier(Tile())
                    .help(L("从这个版本开始累计时长。不会为统计保留音频。",
                            "Includes time recorded since this version. FlowType doesn’t store audio for statistics."))
            }
            VStack(spacing: 18) {
                HStack(spacing: 10) {
                    metric(number(stats.activeDays), dayUnit(stats.activeDays), L("活跃天数", "Active days"), compact: true)
                    metric(number(stats.currentStreak), dayUnit(stats.currentStreak), L("当前连续天数", "Current streak"), compact: true)
                    metric(number(stats.longestStreak), dayUnit(stats.longestStreak), L("最长连续天数", "Longest streak"), compact: true)
                }
                ActivityMap(daily: stats.daily)
            }.modifier(Tile())
            HStack(spacing: 12) {
                Image(systemName: "signature").font(.system(size: 20)).foregroundStyle(Color.flowBlue)
                    .frame(width: 38, height: 38).background(Color.flowBlue.opacity(0.08), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("个性化", "Personalization")).font(.system(size: 15, weight: .semibold))
                    Text(vocabularySummary)
                        .foregroundStyle(.secondary).font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(L("查看报告", "View report")) { model.setup(.personal) }.controlSize(.small).fixedSize()
            }.modifier(Tile())
        }.background(InsightsBackdrop().padding(-25))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text(L("说话就能打字", "Type with your voice")).font(.system(size: 39, weight: .bold)).tracking(-1)
                    .accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: L10n.english ? 28 : 36) {
                    tiles
                    shortcuts
                }
            }.frame(maxWidth: 1040, alignment: .leading).padding(.horizontal, 51)
                .padding(.top, 42).padding(.bottom, 36).frame(maxWidth: .infinity)
        }.scrollIndicators(.automatic)
    }
}
