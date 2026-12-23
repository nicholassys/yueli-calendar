import WidgetKit
import SwiftUI

// MARK: - 月曆小工具（仿安卓桌面月曆，systemLarge 近滿版）
struct YueLiEntry: TimelineEntry { let date: Date }

struct YueLiProvider: TimelineProvider {
    func placeholder(in context: Context) -> YueLiEntry { YueLiEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (YueLiEntry) -> Void) {
        completion(YueLiEntry(date: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<YueLiEntry>) -> Void) {
        let now = Date()
        let cal = Calendar.current
        let nextMidnight = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: now) ?? now)
        completion(Timeline(entries: [YueLiEntry(date: now)], policy: .after(nextMidnight)))
    }
}

struct YueLiWidgetView: View {
    var entry: YueLiEntry
    private var cal: Calendar { Calendar.current }
    private var shownMonth: Date {
        cal.date(from: cal.dateComponents([.year, .month], from: entry.date)) ?? entry.date
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                weekdayStrip
                grid(height: geo.size.height - 48)
            }
        }
        .containerBackground(Color.white, for: .widget)
    }
    private var header: some View {
        let c = cal.dateComponents([.year, .month], from: shownMonth)
        return HStack {
            Text(verbatim: String(c.year ?? 0) + "年" + String(c.month ?? 0) + "月")
                .font(.system(size: 17, weight: .medium)).foregroundStyle(.red)
            Spacer()
            Image(systemName: "chevron.left")
            Image(systemName: "chevron.right")
            Image(systemName: "circle")
            Image(systemName: "plus")
        }
        .font(.system(size: 13)).foregroundStyle(.gray)
        .padding(.horizontal, 10).frame(height: 30)
    }
    private var weekdayStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array("日一二三四五六"), id: \.self) { ch in
                Text(String(ch))
                    .font(.system(size: 11))
                    .foregroundStyle(ch == "日" ? Color.red : (ch == "六" ? Color.green : Color.black))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 18)
        .background(Color(white: 0.93))
    }
    private func grid(height: CGFloat) -> some View {
        let first = shownMonth
        let weekday = cal.component(.weekday, from: first)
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
                .frame(height: rowH)
            }
        }
        .frame(height: max(height, 0))
        .clipped()
    }
    private func cell(_ date: Date) -> some View {
        let inMonth = cal.isDate(date, equalTo: shownMonth, toGranularity: .month)
        let wd = cal.component(.weekday, from: date)
        let holiday = TaiwanCalendar.holidayName(date)
        let isToday = cal.isDate(date, inSameDayAs: entry.date)
        let bg: Color = isToday ? Color(red: 0.45, green: 0.95, blue: 0.25)
            : (holiday != nil || wd == 1) ? Color(red: 1.0, green: 0.90, blue: 0.90)
            : wd == 7 ? Color(red: 0.90, green: 0.98, blue: 0.82) : .white
        let numColor: Color = !inMonth ? .gray.opacity(0.45)
            : (holiday != nil || wd == 1) ? .red : wd == 7 ? .green : .black
        let label = TaiwanCalendar.cellLabel(date)
        return VStack(alignment: .leading, spacing: 1) {
            Text(label.text)
                .font(.system(size: 7.5))
                .foregroundStyle(!inMonth ? Color.gray.opacity(0.4) : label.color)
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            Text("\(cal.component(.day, from: date))")
                .font(.system(size: 12)).foregroundStyle(numColor)
        }
        .padding(2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .background(bg)
        .overlay(Rectangle().stroke(Color(white: 0.92), lineWidth: 0.5))
    }
}

@main
struct YueLiWidget: Widget {
    let kind = "YueLiWidget"
    // systemExtraLargePortrait 為 iOS 27 新增的直式特大尺寸（近滿版高），
    // 舊系統只提供 systemLarge / systemExtraLarge，靠 availability 條件加入。
    private var families: [WidgetFamily] {
        var list: [WidgetFamily] = [.systemLarge, .systemExtraLarge]
        if #available(iOS 27.0, *) {
            list.append(.systemExtraLargePortrait)
        }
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
    private static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    // 台灣國定假日（含補假；2027 補假為依慣例推估，官方公告為準）
    static let holidays: [String: String] = [
        // 2026
        "2026-1-1": "中華民國開國紀念日",
        "2026-2-14": "農曆春節假日", "2026-2-15": "農曆春節假日", "2026-2-16": "農曆除夕",
        "2026-2-17": "農曆春節", "2026-2-18": "農曆春節假日", "2026-2-19": "農曆春節假日",
        "2026-2-20": "農曆春節假日", "2026-2-21": "農曆春節假日", "2026-2-22": "農曆春節假日",
        "2026-2-27": "和平紀念日補假", "2026-2-28": "和平紀念日",
        "2026-4-3": "兒童節補假", "2026-4-4": "兒童節", "2026-4-5": "清明節", "2026-4-6": "清明節補假",
        "2026-5-1": "勞動節",
        "2026-6-19": "端午節",
        "2026-9-25": "中秋節", "2026-9-28": "教師節",
        "2026-10-9": "中華民國國慶日補假", "2026-10-10": "中華民國國慶日",
        "2026-10-25": "台灣光復節", "2026-10-26": "台灣光復節補假",
        "2026-12-25": "行憲紀念日",
        // 2027（補假推估）
        "2027-1-1": "中華民國開國紀念日",
        "2027-2-5": "農曆除夕", "2027-2-6": "農曆春節", "2027-2-7": "農曆春節假日",
        "2027-2-8": "農曆春節假日", "2027-2-9": "農曆春節假日", "2027-2-10": "農曆春節假日",
        "2027-2-11": "農曆春節假日",
        "2027-2-28": "和平紀念日", "2027-3-1": "和平紀念日補假",
        "2027-4-2": "兒童節補假", "2027-4-4": "兒童節", "2027-4-5": "清明節",
        "2027-4-30": "勞動節補假", "2027-5-1": "勞動節",
        "2027-6-9": "端午節",
        "2027-9-15": "中秋節", "2027-9-28": "教師節",
        "2027-10-10": "中華民國國慶日", "2027-10-11": "中華民國國慶日補假",
        "2027-10-25": "台灣光復節",
        "2027-12-24": "行憲紀念日補假", "2027-12-25": "行憲紀念日",
    ]
    static func holidayName(_ d: Date) -> String? { holidays[key(d)] }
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
    static func cellLabel(_ d: Date) -> (text: String, color: Color) {
        if let h = holidayName(d) {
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
