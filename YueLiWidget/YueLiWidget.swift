import WidgetKit
import SwiftUI
import AppIntents

// MARK: - 共用儲存（App Group；AltStore 免費簽名若未核發 App Group，退回 widget 自己的 defaults，翻月仍可運作）
enum YueLiShared {
    static let suiteName = "group.com.linlin.yueli"
    static var defaults: UserDefaults { UserDefaults(suiteName: resolvedGroupID) ?? .standard }
    // AltStore 重簽會把 App Group 改名為 group.xxx.<teamID>，寫死原名開不到共用儲存
    static var resolvedGroupID: String {
        let configured = suiteName
        var candidates = [configured]
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates += alt.filter { $0.hasPrefix(configured) }
        }
        if let bundleID = Bundle.main.bundleIdentifier,
           let team = bundleID.split(separator: ".").last {
            candidates.append("\(configured).\(team)")
        }
        return candidates.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        } ?? configured
    }
    static var monthOffset: Int {
        get { defaults.integer(forKey: "monthOffset") }
        set { defaults.set(newValue, forKey: "monthOffset") }
    }
}

// MARK: - 假日資料來源（主 App 與 widget 各複製一份，改版時兩邊同步）
// 兩來源 JSON 格式相同：[{date:"20261225", week, isHoliday, description}]
// （imsyuan 另有 lunar 欄位，Decodable 會自動忽略未宣告的欄位）
enum HolidaySource: String, CaseIterable, Identifiable {
    case ruyut
    case imsyuan
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .ruyut: return "ruyut TaiwanCalendar"
        case .imsyuan: return "imsyuan taiwan-holidays"
        }
    }
    var shortName: String {
        switch self {
        case .ruyut: return "ruyut"
        case .imsyuan: return "imsyuan"
        }
    }
    var urlTemplate: String {
        switch self {
        case .ruyut: return "https://cdn.jsdelivr.net/gh/ruyut/TaiwanCalendar/data/{year}.json"
        case .imsyuan: return "https://cdn.jsdelivr.net/gh/imsyuan/taiwan-holidays/data/{year}.json"
        }
    }
    func url(year: Int) -> URL? {
        URL(string: urlTemplate.replacingOccurrences(of: "{year}", with: String(year)))
    }
    // 快取依來源+年份分開，切換來源不會用到另一來源的舊資料
    func cacheKey(year: Int) -> String { "holidayCache_\(id)_\(year)" }
    func cacheDateKey(year: Int) -> String { "holidayCacheDate_\(id)_\(year)" }

    // 選擇存 App Group defaults（主 App 寫、widget 讀）；App Group 未核發時退回 standard
    static let selectionKey = "holidaySource"
    static var sharedDefaults: UserDefaults { YueLiShared.defaults }
    static var current: HolidaySource {
        get {
            guard let raw = sharedDefaults.string(forKey: selectionKey),
                  let source = HolidaySource(rawValue: raw) else { return .ruyut }
            return source
        }
        set { sharedDefaults.set(newValue.rawValue, forKey: selectionKey) }
    }
}

// MARK: - 互動按鈕 Intents（iOS 17+，在 widget 內直接執行，不開 App）
struct PrevMonthIntent: AppIntent {
    static var title: LocalizedStringResource = "上個月"
    func perform() async throws -> some IntentResult {
        YueLiShared.monthOffset = max(YueLiShared.monthOffset - 1, -120)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
struct NextMonthIntent: AppIntent {
    static var title: LocalizedStringResource = "下個月"
    func perform() async throws -> some IntentResult {
        YueLiShared.monthOffset = min(YueLiShared.monthOffset + 1, 120)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - 線上假日資料（所選 HolidaySource，jsDelivr CDN；無內建表，失敗用該來源上次成功快取，再不行就不標假日）
struct RemoteDay: Decodable {
    let date: String
    let isHoliday: Bool
    let description: String
}
enum HolidayFetcher {
    // 回傳 (假日表, 補班日集合)，全部來自網路資料或其快取
    static func mergedHolidays(years: [Int], source: HolidaySource) async -> (holidays: [String: String], makeup: Set<String>) {
        var holidays: [String: String] = [:]
        var makeup: Set<String> = []
        for year in years {
            guard let days = await fetchYear(year, source: source) else { continue }
            for d in days where d.date.count == 8 {
                let y = String(d.date.prefix(4))
                let m = Int(d.date.dropFirst(4).prefix(2)) ?? 0
                let day = Int(d.date.suffix(2)) ?? 0
                let key = "\(y)-\(m)-\(day)"
                if d.description.contains("補行上班") || d.description.contains("補班") {
                    makeup.insert(key)
                } else if d.isHoliday && !d.description.isEmpty {
                    holidays[key] = d.description
                }
            }
        }
        return (holidays, makeup)
    }
    private static func fetchYear(_ year: Int, source: HolidaySource) async -> [RemoteDay]? {
        let cacheKey = source.cacheKey(year: year)
        let dateKey = source.cacheDateKey(year: year)
        let defaults = YueLiShared.defaults
        let cached = defaults.data(forKey: cacheKey)
        let cachedAt = defaults.object(forKey: dateKey) as? Date
        // 快取 7 天內直接用
        if let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < 7 * 24 * 3600,
           let days = try? JSONDecoder().decode([RemoteDay].self, from: cached) {
            return days
        }
        guard let url = source.url(year: year) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        if let (data, response) = try? await URLSession.shared.data(for: req),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let days = try? JSONDecoder().decode([RemoteDay].self, from: data) {
            defaults.set(data, forKey: cacheKey)
            defaults.set(Date(), forKey: dateKey)
            return days
        }
        // 抓取失敗用舊快取；ruyut 另相容 v1.7 以前未分來源的舊快取 key
        if let cached, let days = try? JSONDecoder().decode([RemoteDay].self, from: cached) { return days }
        if source == .ruyut,
           let legacy = defaults.data(forKey: "holidayCache_\(year)"),
           let days = try? JSONDecoder().decode([RemoteDay].self, from: legacy) { return days }
        return nil
    }
    // 同步版（placeholder/snapshot 用）：只讀快取，不上網
    static func cachedHolidays(years: [Int], source: HolidaySource) -> (holidays: [String: String], makeup: Set<String>) {
        var holidays: [String: String] = [:]
        var makeup: Set<String> = []
        for year in years {
            // ruyut 相容 v1.7 以前未分來源的舊快取 key
            let data = YueLiShared.defaults.data(forKey: source.cacheKey(year: year))
                ?? (source == .ruyut ? YueLiShared.defaults.data(forKey: "holidayCache_\(year)") : nil)
            guard let data,
                  let days = try? JSONDecoder().decode([RemoteDay].self, from: data) else { continue }
            for d in days where d.date.count == 8 {
                let m = Int(d.date.dropFirst(4).prefix(2)) ?? 0
                let day = Int(d.date.suffix(2)) ?? 0
                let key = "\(year)-\(m)-\(day)"
                if d.description.contains("補行上班") || d.description.contains("補班") {
                    makeup.insert(key)
                } else if d.isHoliday && !d.description.isEmpty {
                    holidays[key] = d.description
                }
            }
        }
        return (holidays, makeup)
    }
}

// MARK: - 月曆小工具（仿安卓桌面月曆，systemLarge / 直式特大近滿版）
struct YueLiEntry: TimelineEntry {
    let date: Date
    let monthOffset: Int
    let holidays: [String: String]
    let makeup: Set<String>
    let notes: [String: String]
}
enum DayNotes {
    static func load() -> [String: String] {
        YueLiShared.defaults.dictionary(forKey: "dayNotes") as? [String: String] ?? [:]
    }
}

struct YueLiProvider: TimelineProvider {
    private func yearsNeeded(offset: Int) -> [Int] {
        let cal = Calendar.current
        let base = cal.date(byAdding: .month, value: offset, to: Date()) ?? Date()
        let y = cal.component(.year, from: base)
        return [y - 1, y, y + 1]
    }
    private func makeEntry(holidays: [String: String], makeup: Set<String>) -> YueLiEntry {
        YueLiEntry(date: Date(), monthOffset: YueLiShared.monthOffset, holidays: holidays, makeup: makeup, notes: DayNotes.load())
    }
    func placeholder(in context: Context) -> YueLiEntry {
        let r = HolidayFetcher.cachedHolidays(years: yearsNeeded(offset: YueLiShared.monthOffset), source: HolidaySource.current)
        return makeEntry(holidays: r.holidays, makeup: r.makeup)
    }
    func getSnapshot(in context: Context, completion: @escaping (YueLiEntry) -> Void) {
        let r = HolidayFetcher.cachedHolidays(years: yearsNeeded(offset: YueLiShared.monthOffset), source: HolidaySource.current)
        completion(makeEntry(holidays: r.holidays, makeup: r.makeup))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<YueLiEntry>) -> Void) {
        let offset = YueLiShared.monthOffset
        let years = yearsNeeded(offset: offset)
        let source = HolidaySource.current
        Task {
            let r = await HolidayFetcher.mergedHolidays(years: years, source: source)
            let now = Date()
            let cal = Calendar.current
            let nextMidnight = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: now) ?? now)
            let entry = YueLiEntry(date: now, monthOffset: offset, holidays: r.holidays, makeup: r.makeup, notes: DayNotes.load())
            completion(Timeline(entries: [entry], policy: .after(nextMidnight)))
        }
    }
}

struct YueLiWidgetView: View {
    var entry: YueLiEntry
    @Environment(\.widgetFamily) private var family
    private var cal: Calendar { Calendar.current }
    private var isXL: Bool {
        if #available(iOS 27.0, *) { return family == .systemExtraLargePortrait }
        return false
    }
    private var titleSize: CGFloat { isXL ? 24 : 17 }
    private var headerH: CGFloat { isXL ? 44 : 30 }
    private var stripH: CGFloat { isXL ? 24 : 18 }
    private var stripSize: CGFloat { isXL ? 15 : 11 }
    private var labelSize: CGFloat { isXL ? 14 : 9 }
    private var dateSize: CGFloat { isXL ? 16 : 11 }
    private var iconSize: CGFloat { isXL ? 20 : 13 }
    private var shownMonth: Date {
        let base = cal.date(from: cal.dateComponents([.year, .month], from: entry.date)) ?? entry.date
        return cal.date(byAdding: .month, value: entry.monthOffset, to: base) ?? base
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                weekdayStrip
                grid(height: geo.size.height - headerH - stripH)
            }
        }
        .containerBackground(Color.white, for: .widget)
    }
    private var header: some View {
        let c = cal.dateComponents([.year, .month], from: shownMonth)
        var title = String(c.year ?? 0) + "年" + String(c.month ?? 0) + "月"
        if entry.monthOffset != 0 {
            title += " (\(entry.monthOffset > 0 ? "+" : "")\(entry.monthOffset)月)"
        }
        return HStack(spacing: isXL ? 6 : 2) {
            Text(verbatim: title)
                .font(.system(size: titleSize, weight: .medium)).foregroundStyle(.red)
            Spacer()
            Button(intent: PrevMonthIntent()) {
                Image(systemName: "chevron.left").frame(width: 40, height: headerH)
            }
            Button(intent: NextMonthIntent()) {
                Image(systemName: "chevron.right").frame(width: 40, height: headerH)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: iconSize)).foregroundStyle(.gray)
        .padding(.horizontal, 10).frame(height: headerH)
    }
    private var weekdayStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array("日一二三四五六"), id: \.self) { ch in
                Text(String(ch))
                    .font(.system(size: stripSize))
                    .foregroundStyle(ch == "日" ? Color.red : (ch == "六" ? Color.green : Color.black))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: stripH)
        .background(Color(white: 0.93))
    }
    private func grid(height: CGFloat) -> some View {
        let first = shownMonth
        let weekday = cal.component(.weekday, from: first)
        let start = cal.date(byAdding: .day, value: -(weekday - 1), to: first) ?? first
        let leadingBlanks = weekday - 1
        let daysInMonth = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let rows = min(6, max(5, (leadingBlanks + daysInMonth + 6) / 7))
        let days = (0..<(rows * 7)).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let rowH = max(height, 0) / CGFloat(rows)
        return VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { col in
                        cell(days[row * 7 + col]).frame(height: rowH)
                    }
                }
                .frame(height: rowH)
            }
        }
        .frame(height: max(height, 0))
        .clipped()
    }
    private func cell(_ date: Date) -> some View {
        let inMonth = cal.isDate(date, equalTo: shownMonth, toGranularity: .month)
        let wd = cal.component(.weekday, from: date)
        let key = TaiwanCalendar.key(date)
        let holiday = entry.holidays[key]
        let isMakeup = entry.makeup.contains(key)
        let isToday = cal.isDate(date, inSameDayAs: entry.date)
        let bg: Color = isToday ? Color(red: 0.45, green: 0.95, blue: 0.25)
            : isMakeup ? Color(red: 1.0, green: 0.95, blue: 0.80)
            : (holiday != nil || wd == 1) ? Color(red: 1.0, green: 0.90, blue: 0.90)
            : wd == 7 ? Color(red: 0.90, green: 0.98, blue: 0.82) : .white
        let numColor: Color = !inMonth ? .gray.opacity(0.45)
            : isMakeup ? .black
            : (holiday != nil || wd == 1) ? .red : wd == 7 ? .green : .black
        let label = TaiwanCalendar.cellLabel(date, holidays: entry.holidays, makeup: entry.makeup)
        return Link(destination: URL(string: "yueli://day/\(key)")!) {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.text)
                .font(.system(size: labelSize))
                .foregroundStyle(!inMonth ? Color.gray.opacity(0.4) : label.color)
                .lineLimit(2).minimumScaleFactor(0.75)
            if let note = entry.notes[key], !note.isEmpty {
                Text(note)
                    .font(.system(size: labelSize, weight: .semibold))
                    .foregroundStyle(Color.blue)
                    .lineLimit(2).minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
            Text("\(cal.component(.day, from: date))")
                .font(.system(size: dateSize)).foregroundStyle(numColor)
        }
        .padding(isXL ? 4 : 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .background(bg)
        .overlay(Rectangle().stroke(Color(white: 0.92), lineWidth: 0.5))
        }
    }
}

@main
struct YueLiWidget: Widget {
    let kind = "YueLiWidget"
    // systemExtraLargePortrait 為 iOS 27 新增的直式特大尺寸（近滿版高），
    // 舊系統只提供 systemLarge / systemExtraLarge，靠 availability 條件加入。
    private var families: [WidgetFamily] {
        var list: [WidgetFamily] = [.systemLarge, .systemExtraLarge]
        if #available(iOS 27.0, *) { list.append(.systemExtraLargePortrait) }
        return list
    }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: YueLiProvider()) { entry in
            YueLiWidgetView(entry: entry)
        }
        .configurationDisplayName("月曆")
        .description("仿安卓桌面月曆：農曆、節氣、台灣假日紅綠配色")
        .supportedFamilies(families)
        .contentMarginsDisabled()
    }
}

// MARK: - 台灣曆法資料（與主 App ContentView.swift 同步複製）
enum TaiwanCalendar {
    static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    // 假日資料一律來自網路（所選 HolidaySource），無內建假日表；抓不到就不標假日
    // 24 節氣（標準近似日期）
    static let solarTerms: [String: String] = [
        "2026-1-5": "小寒", "2026-1-20": "大寒", "2026-2-4": "立春", "2026-2-18": "雨水",
        "2026-3-5": "驚蟄", "2026-3-20": "春分", "2026-4-5": "清明", "2026-4-20": "穀雨",
        "2026-5-5": "立夏", "2026-5-21": "小滿", "2026-6-5": "芒種", "2026-6-21": "夏至",
        "2026-7-7": "小暑", "2026-7-23": "大暑", "2026-8-7": "立秋", "2026-8-23": "處暑",
        "2026-9-7": "白露", "2026-9-23": "秋分", "2026-10-8": "寒露", "2026-10-23": "霜降",
        "2026-11-7": "立冬", "2026-11-22": "小雪", "2026-12-7": "大雪", "2026-12-22": "冬至",
        "2027-1-5": "小寒", "2027-1-20": "大寒", "2027-2-4": "立春", "2027-2-19": "雨水",
        "2027-3-6": "驚蟄", "2027-3-21": "春分", "2027-4-5": "清明", "2027-4-20": "穀雨",
        "2027-5-6": "立夏", "2027-5-21": "小滿", "2027-6-6": "芒種", "2027-6-21": "夏至",
        "2027-7-7": "小暑", "2027-7-23": "大暑", "2027-8-8": "立秋", "2027-8-23": "處暑",
        "2027-9-8": "白露", "2027-9-23": "秋分", "2027-10-8": "寒露", "2027-10-23": "霜降",
        "2027-11-7": "立冬", "2027-11-22": "小雪", "2027-12-7": "大雪", "2027-12-22": "冬至",
    ]
    static let lunarDayNames = ["初一","初二","初三","初四","初五","初六","初七","初八","初九","初十",
        "十一","十二","十三","十四","十五","十六","十七","十八","十九","二十",
        "廿一","廿二","廿三","廿四","廿五","廿六","廿七","廿八","廿九","三十"]
    static let lunarMonthNames = ["正月","二月","三月","四月","五月","六月",
        "七月","八月","九月","十月","十一月","臘月"]
    static func cellLabel(_ d: Date, holidays: [String: String], makeup: Set<String>) -> (text: String, color: Color) {
        if makeup.contains(key(d)) { return ("補班", .orange) }
        if let h = holidays[key(d)] {
            let short = h
                .replacingOccurrences(of: "中華民國開國紀念日", with: "開國紀念日")
                .replacingOccurrences(of: "中華民國國慶日", with: "國慶日")
                .replacingOccurrences(of: "農曆春節假日", with: "春節假日")
                .replacingOccurrences(of: "台灣光復節", with: "光復節")
            return (short, .red)
        }
        let c = Calendar.current.dateComponents([.month, .day, .weekday], from: d)
        if c.month == 12 && c.day == 24 { return ("平安夜", .green) }
        if c.month == 2 && c.day == 4 { return ("農民節", .green) }
        if let t = solarTerms[key(d)] { return (t, .green) }
        let lunar = Calendar(identifier: .chinese).dateComponents([.month, .day], from: d)
        let lm = lunar.month ?? 1, ld = lunar.day ?? 1
        // 農曆節日（綠字）
        let lunarFestivals: [String: String] = [
            "1-7": "人日", "1-9": "天公生", "1-15": "元宵節", "5-5": "端午節",
            "7-7": "七夕", "7-15": "中元節", "8-15": "中秋節", "9-9": "重陽節",
            "12-16": "尾牙", "12-24": "祭灶節",
        ]
        if let f = lunarFestivals["\(lm)-\(ld)"] { return (f, .green) }
        if ld == 1 { return (lunarMonthNames[min(max(lm - 1, 0), 11)], .gray) }
        let name = lunarDayNames[min(max(ld - 1, 0), 29)]
        let color: Color = c.weekday == 1 ? .red : c.weekday == 7 ? .green : .gray
        return (name, color)
    }
}

