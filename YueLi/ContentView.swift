import SwiftUI

// MARK: - App version
// 月曆獨立 App（仿安卓桌面月曆 widget）：滿版月曆、農曆、節氣、台灣假日紅綠配色。
// 版號沿革：v1.0 月曆獨立版（自記帳 App v1.8 月曆頁拆出）→ v1.1 小工具版（WidgetKit 桌面月曆）→ v1.2 修年份逗號/小工具底部裁切/假日名縮短 → v1.3 小工具加 systemExtraLargePortrait 直式特大尺寸（iOS 27）→ v1.6 特大尺寸版（桌面顯示名稱改為「月曆」）→ v1.7 互動版（widget 翻月按鈕 AppIntents、特大尺寸字體放大、假日改抓 ruyut/TaiwanCalendar 線上資料）
let appVersion = "v1.7 互動版 2026-12-23"

extension Date {
    var monthStart: Date { Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: self)) ?? self }
    func addingMonths(_ n: Int) -> Date { Calendar.current.date(byAdding: .month, value: n, to: self) ?? self }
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
    private var cal: Calendar { Calendar.current }
    private var shownMonth: Date { Date().monthStart.addingMonths(monthOffset) }
    private var title: String {
        let c = cal.dateComponents([.year, .month], from: shownMonth)
        let base = String(c.year ?? 0) + "年" + String(c.month ?? 0) + "月"
        if monthOffset == 0 { return base }
        return base + " (\(monthOffset > 0 ? "+" : "")\(monthOffset)月)"
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                weekdayStrip
                grid(height: geo.size.height - 92)
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .padding(6)
        }
        .background(Color(white: 0.92))
        .task { await loadRemoteHolidays() }
        .gesture(DragGesture(minimumDistance: 40).onEnded { v in
            if v.translation.width < -40 { monthOffset += 1 }
            else if v.translation.width > 40 { monthOffset -= 1 }
        })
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

    // 線上假日（ruyut/TaiwanCalendar via jsDelivr）；無內建表，失敗用上次成功快取，再不行就不標假日；快取與 widget 共用 App Group
    private func loadRemoteHolidays() async {
        struct RemoteDay: Decodable { let date: String; let isHoliday: Bool; let description: String }
        let defaults = UserDefaults(suiteName: "group.com.linlin.yueli") ?? .standard
        let thisYear = cal.component(.year, from: Date())
        var holidays: [String: String] = [:]
        var makeup: Set<String> = []
        for year in [thisYear - 1, thisYear, thisYear + 1] {
            let cacheKey = "holidayCache_\(year)"
            let dateKey = "holidayCacheDate_\(year)"
            var data: Data? = nil
            if let cached = defaults.data(forKey: cacheKey),
               let at = defaults.object(forKey: dateKey) as? Date,
               Date().timeIntervalSince(at) < 7 * 24 * 3600 {
                data = cached
            } else if let url = URL(string: "https://cdn.jsdelivr.net/gh/ruyut/TaiwanCalendar/data/\(year).json") {
                var req = URLRequest(url: url); req.timeoutInterval = 5
                if let (d, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200 {
                    data = d
                    defaults.set(d, forKey: cacheKey)
                    defaults.set(Date(), forKey: dateKey)
                } else {
                    data = defaults.data(forKey: cacheKey)
                }
            }
            guard let data, let days = try? JSONDecoder().decode([RemoteDay].self, from: data) else { continue }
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
        remoteHolidays = holidays
        makeupDays = makeup
    }
    private func grid(height: CGFloat) -> some View {
        let first = shownMonth
        let weekday = cal.component(.weekday, from: first) // 1=Sun
        let start = cal.date(byAdding: .day, value: -(weekday - 1), to: first) ?? first
        let days = (0..<42).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let rowH = max(height, 0) / 6
        return VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { row in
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
            Spacer(minLength: 0)
            Text("\(cal.component(.day, from: date))")
                .font(.system(size: 17)).foregroundStyle(numColor)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(bg)
        .overlay(Rectangle().stroke(Color(white: 0.92), lineWidth: 0.5))
    }
}

enum TaiwanCalendar {
    static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    // 假日資料一律來自網路（ruyut/TaiwanCalendar），無內建假日表；抓不到就不標假日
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
