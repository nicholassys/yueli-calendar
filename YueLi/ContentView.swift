import SwiftUI
import WidgetKit

// MARK: - App version
// 月曆獨立 App（仿安卓桌面月曆 widget）：滿版月曆、農曆、節氣、台灣假日紅綠配色。
// 版號沿革：v1.0 月曆獨立版（自記帳 App v1.8 月曆頁拆出）→ v1.1 小工具版（WidgetKit 桌面月曆）→ v1.2 修年份逗號/小工具底部裁切/假日名縮短 → v1.3 小工具加 systemExtraLargePortrait 直式特大尺寸（iOS 27）→ v1.6 特大尺寸版（桌面顯示名稱改為「月曆」）→ v1.7 互動版（widget 翻月按鈕 AppIntents、特大尺寸字體放大、假日改抓 ruyut/TaiwanCalendar 線上資料）→ v1.10 假日名換行版（假日來源可切換 ruyut / imsyuan，選擇存 App Group 供 widget 共用、快取依來源分開）→ v1.11 五週版（依月份動態顯示 5 或 6 週）
let appVersion = "v1.17 診斷版 2026-12-31"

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
    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: resolvedGroupID) ?? .standard
    }
    // AltStore 重簽會把 App Group 改名為 group.xxx.<teamID>，寫死原名開不到共用儲存
    static var resolvedGroupID: String {
        let configured = "group.com.linlin.yueli"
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

    static var current: HolidaySource {
        get {
            guard let raw = sharedDefaults.string(forKey: selectionKey),
                  let source = HolidaySource(rawValue: raw) else { return .ruyut }
            return source
        }
        set { sharedDefaults.set(newValue.rawValue, forKey: selectionKey) }
    }
}

extension Date {
    var monthStart: Date { Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: self)) ?? self }
    func addingMonths(_ n: Int) -> Date { Calendar.current.date(byAdding: .month, value: n, to: self) ?? self }
}

// MARK: - 每日備註（點某一天輸入那天要幹嘛；存 App Group 供 widget 顯示）
enum DayNotes {
    static let storageKey = "dayNotes"
    static var defaults: UserDefaults { HolidaySource.sharedDefaults }
    static func load() -> [String: String] {
        var merged: [String: String] = [:]
        for suite in ["group.com.linlin.yueli", HolidaySource.resolvedGroupID] {
            if let dict = UserDefaults(suiteName: suite)?.dictionary(forKey: storageKey) as? [String: String] {
                merged.merge(dict) { _, new in new }
            }
        }
        if let dict = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] {
            merged.merge(dict) { old, _ in old }
        }
        return merged
    }
    static func save(_ notes: [String: String]) {
        defaults.set(notes, forKey: storageKey)
    }
}

struct ContentView: View {
    var body: some View {
        MonthCalendarView()
    }
}

// MARK: - 月曆（仿安卓桌面月曆 widget）
struct MonthCalendarView: View {
    @State private var monthOffset = 0
    @State private var remoteHolidays: [String: String] = [:]
    @State private var makeupDays: Set<String> = []
    @State private var holidaySource: HolidaySource = HolidaySource.current
    @State private var lastFetchAt: Date? = nil
    @State private var fetchStatus = "尚未抓取"
    @State private var isFetching = false
    @State private var dayNotes: [String: String] = DayNotes.load()
    @State private var editingDate: Date? = nil
    @State private var editingText = ""
    private var cal: Calendar { Calendar.current }
    private var shownMonth: Date { Date().monthStart.addingMonths(monthOffset) }
    private var title: String {
        let c = cal.dateComponents([.year, .month], from: shownMonth)
        let base = String(c.year ?? 0) + "年" + String(c.month ?? 0) + "月"
        if monthOffset == 0 { return base }
        return base + " (\(monthOffset > 0 ? "+" : "")\(monthOffset)月)"
    }
    private let settingsHeight: CGFloat = 104
    var body: some View {
        GeometryReader { geo in
            // 外層 padding 6*2 + 間距 6 + 設定區高度，剩下給月曆卡片
            let calendarHeight = max(geo.size.height - settingsHeight - 18, 0)
            VStack(spacing: 6) {
                VStack(spacing: 0) {
                    header
                    weekdayStrip
                    grid(height: calendarHeight - 92)
                }
                .frame(height: calendarHeight)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                .gesture(DragGesture(minimumDistance: 40).onEnded { v in
                    if v.translation.width < -40 { monthOffset += 1 }
                    else if v.translation.width > 40 { monthOffset -= 1 }
                })
                settingsArea
                    .frame(height: settingsHeight)
            }
            .padding(6)
        }
        .background(Color(white: 0.92))
        .task {
            // 開啟就把合併後的備註寫回共用區，桌面才讀得到舊備註
            DayNotes.save(dayNotes)
            WidgetCenter.shared.reloadAllTimelines()
            await loadRemoteHolidays()
        }
        .onOpenURL { url in
            // 桌面小工具點某一天：yueli://day/2027-1-5
            guard url.scheme == "yueli", url.host == "day" else { return }
            let parts = url.lastPathComponent.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return }
            let now = cal.dateComponents([.year, .month], from: Date())
            let target = cal.dateComponents([.year, .month], from: date)
            monthOffset = ((target.year ?? 0) - (now.year ?? 0)) * 12 + ((target.month ?? 0) - (now.month ?? 0))
            openEditor(date)
        }
        .sheet(isPresented: Binding(
            get: { editingDate != nil },
            set: { if !$0 { editingDate = nil } }
        )) {
            editorSheet
        }
    }
    private func openEditor(_ date: Date) {
        editingText = dayNotes[TaiwanCalendar.key(date)] ?? ""
        editingDate = date
    }
    private var editorSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let date = editingDate {
                let c = cal.dateComponents([.year, .month, .day, .weekday], from: date)
                let wdNames = ["日", "一", "二", "三", "四", "五", "六"]
                Text("\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日（星期\(wdNames[max(0, min(6, (c.weekday ?? 1) - 1))])）")
                    .font(.system(size: 20, weight: .semibold))
                if let h = remoteHolidays[TaiwanCalendar.key(date)] {
                    Text(h).font(.system(size: 14)).foregroundStyle(.red)
                }
            }
            Text("這天要幹嘛").font(.system(size: 14)).foregroundStyle(.gray)
            TextEditor(text: $editingText)
                .font(.system(size: 17))
                .frame(minHeight: 110)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.85)))
            HStack(spacing: 12) {
                Button("刪除備註", role: .destructive) {
                    if let date = editingDate {
                        dayNotes.removeValue(forKey: TaiwanCalendar.key(date))
                        DayNotes.save(dayNotes)
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                    editingDate = nil
                }
                Spacer()
                Button("取消") { editingDate = nil }
                Button("儲存") {
                    if let date = editingDate {
                        let text = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if text.isEmpty {
                            dayNotes.removeValue(forKey: TaiwanCalendar.key(date))
                        } else {
                            dayNotes[TaiwanCalendar.key(date)] = text
                        }
                        DayNotes.save(dayNotes)
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                    editingDate = nil
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .padding(20)
        .presentationDetents([.medium])
    }
    // MARK: - 假日來源設定區（月曆下方）
    private var sourceBinding: Binding<HolidaySource> {
        Binding(
            get: { holidaySource },
            set: { newSource in
                guard newSource != holidaySource, !isFetching else { return }
                holidaySource = newSource
                HolidaySource.current = newSource
                Task {
                    await loadRemoteHolidays(forceRefresh: true)
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        )
    }
    private var lastFetchText: String {
        guard let lastFetchAt else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_TW")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: lastFetchAt)
    }
    private var settingsArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("目前來源：\(holidaySource.displayName)")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(appVersion)
                    .font(.system(size: 11)).foregroundStyle(.gray)
            }
            Picker("假日來源", selection: sourceBinding) {
                ForEach(HolidaySource.allCases) { source in
                    Text(source.shortName).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isFetching)
            HStack(spacing: 6) {
                Text("上次抓取：\(lastFetchText)")
                Spacer()
                if isFetching { ProgressView().controlSize(.small) }
                Text("狀態：\(isFetching ? "抓取中…" : fetchStatus)")
            }
            .font(.system(size: 12)).foregroundStyle(.gray)
            Text("共用區：\(HolidaySource.resolvedGroupID) \(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HolidaySource.resolvedGroupID) != nil ? "通" : "不通") 備註\(dayNotes.count)筆")
                .font(.system(size: 11)).foregroundStyle(.blue)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
    private var header: some View {
        HStack {
            Text(verbatim: title).font(.system(size: 22, weight: .medium)).foregroundStyle(.red)
            Spacer()
            Button { monthOffset -= 1 } label: { Image(systemName: "chevron.left") }
            Button { monthOffset += 1 } label: { Image(systemName: "chevron.right") }
        }
        .font(.system(size: 18)).foregroundStyle(.gray)
        .padding(.horizontal, 14).frame(height: 52)
    }
    private var weekdayStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array("日一二三四五六"), id: \.self) { ch in
                Text(String(ch))
                    .font(.system(size: 14))
                    .foregroundStyle(ch == "日" ? Color.red : (ch == "六" ? Color.green : Color.black))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 28)
        .background(Color(white: 0.93))
    }

    // 線上假日（所選來源 via jsDelivr）；無內建表，失敗用該來源上次成功快取，再不行就不標假日；快取與 widget 共用 App Group
    private enum FetchOutcome { case network, cache, failed }
    private struct YearFetch {
        let days: [RemoteDay]?
        let outcome: FetchOutcome
        let at: Date
    }
    private struct RemoteDay: Decodable { let date: String; let isHoliday: Bool; let description: String }

    private func fetchYear(_ year: Int, source: HolidaySource, forceRefresh: Bool) async -> YearFetch {
        let defaults = HolidaySource.sharedDefaults
        let cacheKey = source.cacheKey(year: year)
        let dateKey = source.cacheDateKey(year: year)
        let cached = defaults.data(forKey: cacheKey)
        let cachedAt = defaults.object(forKey: dateKey) as? Date
        func decode(_ data: Data?) -> [RemoteDay]? {
            guard let data else { return nil }
            return try? JSONDecoder().decode([RemoteDay].self, from: data)
        }
        // 快取 7 天內直接用（切換來源時 forceRefresh 跳過，強制重抓）
        if !forceRefresh, let cachedAt, Date().timeIntervalSince(cachedAt) < 7 * 24 * 3600,
           let days = decode(cached) {
            return YearFetch(days: days, outcome: .cache, at: cachedAt)
        }
        if let url = source.url(year: year) {
            var req = URLRequest(url: url); req.timeoutInterval = 5
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let days = decode(data) {
                let now = Date()
                defaults.set(data, forKey: cacheKey)
                defaults.set(now, forKey: dateKey)
                return YearFetch(days: days, outcome: .network, at: now)
            }
        }
        // 抓取失敗用舊快取；ruyut 另相容 v1.7 以前未分來源的舊快取 key
        if let days = decode(cached) {
            return YearFetch(days: days, outcome: .cache, at: cachedAt ?? Date())
        }
        if source == .ruyut, let days = decode(defaults.data(forKey: "holidayCache_\(year)")) {
            let legacyAt = defaults.object(forKey: "holidayCacheDate_\(year)") as? Date
            return YearFetch(days: days, outcome: .cache, at: legacyAt ?? Date())
        }
        return YearFetch(days: nil, outcome: .failed, at: Date())
    }

    private func loadRemoteHolidays(forceRefresh: Bool = false) async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        let source = holidaySource
        let thisYear = cal.component(.year, from: Date())
        let years = [thisYear - 1, thisYear, thisYear + 1]
        // 三個年份平行抓，離線時不用逐年等逾時
        let results = await withTaskGroup(of: YearFetch.self) { group in
            for year in years {
                group.addTask { await fetchYear(year, source: source, forceRefresh: forceRefresh) }
            }
            var collected: [YearFetch] = []
            for await result in group { collected.append(result) }
            return collected
        }
        // 抓取期間來源若已被改掉（理論上 Picker 已停用），丟棄舊結果避免蓋掉新來源
        guard source == holidaySource else { return }
        var holidays: [String: String] = [:]
        var makeup: Set<String> = []
        for result in results {
            for d in result.days ?? [] where d.date.count == 8 {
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
        remoteHolidays = holidays
        makeupDays = makeup
        let networkCount = results.filter { $0.outcome == .network }.count
        let cacheCount = results.filter { $0.outcome == .cache }.count
        let failedCount = results.filter { $0.outcome == .failed }.count
        if networkCount > 0 && failedCount == 0 && cacheCount == 0 {
            fetchStatus = "成功"
        } else if networkCount > 0 && failedCount == 0 {
            fetchStatus = "成功（部分快取）"
        } else if networkCount > 0 {
            fetchStatus = "成功（部分失敗）"
        } else if cacheCount > 0 && failedCount == 0 {
            fetchStatus = "快取"
        } else if cacheCount > 0 {
            fetchStatus = "快取（部分失敗）"
        } else {
            fetchStatus = "失敗"
        }
        // 顯示資料時間：有抓到/用到資料時取最新一筆的時間，全失敗則顯示嘗試時間
        let dataTimes = results.filter { $0.outcome != .failed }.map { $0.at }
        lastFetchAt = dataTimes.max() ?? results.map { $0.at }.max()
    }
    private func grid(height: CGFloat) -> some View {
        let first = shownMonth
        let weekday = cal.component(.weekday, from: first) // 1=Sun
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
            }
        }
    }
    private func cell(_ date: Date) -> some View {
        let inMonth = cal.isDate(date, equalTo: shownMonth, toGranularity: .month)
        let wd = cal.component(.weekday, from: date)
        let holiday = remoteHolidays[TaiwanCalendar.key(date)]
        let isToday = cal.isDateInToday(date)
        let isMakeup = makeupDays.contains(TaiwanCalendar.key(date))
        let bg: Color = isToday ? Color(red: 0.45, green: 0.95, blue: 0.25)
            : isMakeup ? Color(red: 1.0, green: 0.95, blue: 0.80)
            : (holiday != nil || wd == 1) ? Color(red: 1.0, green: 0.90, blue: 0.90)
            : wd == 7 ? Color(red: 0.90, green: 0.98, blue: 0.82) : .white
        let numColor: Color = !inMonth ? .gray.opacity(0.45)
            : (holiday != nil || wd == 1) ? .red : wd == 7 ? .green : .black
        let label = TaiwanCalendar.cellLabel(date, holidays: remoteHolidays, makeup: makeupDays)
        return VStack(alignment: .leading, spacing: 2) {
            Text(label.text)
                .font(.system(size: 12))
                .foregroundStyle(!inMonth ? Color.gray.opacity(0.4) : label.color)
                .lineLimit(2).minimumScaleFactor(0.7)
            if let note = dayNotes[TaiwanCalendar.key(date)], !note.isEmpty {
                Text(note)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.blue)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            Text("\(cal.component(.day, from: date))")
                .font(.system(size: 15)).foregroundStyle(numColor)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(bg)
        .overlay(Rectangle().stroke(Color(white: 0.92), lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture { openEditor(date) }
    }
}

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
        if let h = holidays[key(d)] { return (h, .red) }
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

