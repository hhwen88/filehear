import Combine
import Foundation

// MARK: - 收听画像

/// 本机收听画像。
///
/// 只做一件事：把「真正在朗读的秒数」按天、按小时累加，再算成用户能看懂的几组数字
/// （累计、今天、本周、已读完、连续天数、最近 7 天、常听时段）。
///
/// 边界：
/// * 全程不联网、不上报，数据只写在 `Application Support/FileHear/listening.json`；
/// * 只在播放器每秒 tick 时累加，暂停、锁屏但不朗读都不计入；
/// * 单日不足 60 秒不算「连续收听」，避免开一次 App 就把连续天数刷上去；
/// * 写入节流 15 秒一次，退到后台时再强制落盘，避免频繁写盘。
final class ListeningStats: ObservableObject {

    static let shared = ListeningStats()

    // MARK: 数据结构

    struct Snapshot: Codable {
        var totalSeconds: Double = 0
        /// "yyyy-MM-dd" → 秒
        var days: [String: Double] = [:]
        /// "0"…"23" → 秒
        var hours: [String: Double] = [:]
        /// 读完的文档 id，去重后即「已读完」数量
        var completed: [String] = []
        var updatedAt: Double = 0
    }

    struct DayValue: Identifiable {
        var id: String
        var date: Date
        var seconds: Double
    }

    enum Slot: String {
        case morning
        case afternoon
        case evening
        case night

        var title: String {
            switch self {
            case .morning: return L("listen.slot.morning")
            case .afternoon: return L("listen.slot.afternoon")
            case .evening: return L("listen.slot.evening")
            case .night: return L("listen.slot.night")
            }
        }
    }

    // MARK: 对外状态

    @Published private(set) var totalSeconds: Double = 0
    @Published private(set) var todaySeconds: Double = 0
    @Published private(set) var weekSeconds: Double = 0
    @Published private(set) var completedCount: Int = 0
    @Published private(set) var streakDays: Int = 0
    @Published private(set) var last7: [DayValue] = []
    @Published private(set) var bestSlot: Slot = .evening
    /// 有收听记录的那些天里，平均每天听多久。
    @Published private(set) var averageActiveDaySeconds: Double = 0

    // MARK: 内部

    private var snapshot = Snapshot()
    private var lastFlush = Date.distantPast
    /// 汇总节流：recompute 会一次性发布 8 个 @Published，每秒都算一次会让
    /// 正在看「收听画像 / 设置」的界面每秒重排一遍，也可能挤到主线程影响朗读。
    private var lastRecompute = Date.distantPast
    private let queue = DispatchQueue(label: "com.filehear.listeningstats", qos: .utility)

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("FileHear", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder.appendingPathComponent("listening.json")
    }

    private init() {
        load()
        recompute()
    }

    // MARK: 记录

    /// 播放器每秒调用一次。
    func add(seconds: Double = 1) {
        guard seconds > 0 else { return }
        let now = Date()
        snapshot.totalSeconds += seconds
        snapshot.days[Self.key(for: now), default: 0] += seconds
        let hour = String(Calendar.current.component(.hour, from: now))
        snapshot.hours[hour, default: 0] += seconds
        snapshot.updatedAt = now.timeIntervalSince1970

        if now.timeIntervalSince(lastRecompute) >= 5 {
            lastRecompute = now
            recompute()
        }
        if now.timeIntervalSince(lastFlush) >= 15 {
            flush()
        }
    }

    /// 一篇文档读到最末尾时调用（只记一次）。
    func markCompleted(documentID: String) {
        guard !documentID.isEmpty, !snapshot.completed.contains(documentID) else { return }
        snapshot.completed.append(documentID)
        snapshot.updatedAt = Date().timeIntervalSince1970
        flush()
        recompute()
    }

    /// 文档被删除时清掉「已读完」标记，避免计数里留下看不见的幽灵。
    func forgetDocument(_ documentID: String) {
        guard snapshot.completed.contains(documentID) else { return }
        snapshot.completed.removeAll { $0 == documentID }
        snapshot.updatedAt = Date().timeIntervalSince1970
        flush()
        recompute()
    }

    func flushIfNeeded() {
        flush()
    }

    // MARK: 汇总

    private func recompute() {
        lastRecompute = Date()
        let calendar = Calendar.current
        let now = Date()

        totalSeconds = snapshot.totalSeconds
        completedCount = snapshot.completed.count

        todaySeconds = snapshot.days[Self.key(for: now)] ?? 0

        var week: Double = 0
        if let interval = calendar.dateInterval(of: .weekOfYear, for: now) {
            for (key, value) in snapshot.days {
                guard let date = Self.date(from: key) else { continue }
                if interval.contains(date) { week += value }
            }
        }
        weekSeconds = week

        // 最近 7 天（今天在最右）
        var days: [DayValue] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let key = Self.key(for: date)
            days.append(DayValue(id: key, date: date, seconds: snapshot.days[key] ?? 0))
        }
        last7 = days

        // 连续收听：今天不足 1 分钟时从昨天往前数，避免「今天还没听」把记录清零
        let threshold: Double = 60
        var streak = 0
        var cursor = now
        if (snapshot.days[Self.key(for: now)] ?? 0) < threshold {
            cursor = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        }
        while true {
            let key = Self.key(for: cursor)
            guard (snapshot.days[key] ?? 0) >= threshold else { break }
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
            if streak > 3650 { break }
        }
        streakDays = streak

        // 常听时段
        var slotSeconds: [Slot: Double] = [.morning: 0, .afternoon: 0, .evening: 0, .night: 0]
        for (key, value) in snapshot.hours {
            guard let hour = Int(key) else { continue }
            slotSeconds[Self.slot(forHour: hour), default: 0] += value
        }
        bestSlot = slotSeconds.max { $0.value < $1.value }?.key ?? .evening

        let activeDays = snapshot.days.values.filter { $0 >= 1 }
        averageActiveDaySeconds = activeDays.isEmpty ? 0 : activeDays.reduce(0, +) / Double(activeDays.count)
    }

    private static func slot(forHour hour: Int) -> Slot {
        switch hour {
        case 5..<12: return .morning
        case 12..<18: return .afternoon
        case 18..<23: return .evening
        default: return .night
        }
    }

    private static func key(for date: Date) -> String {
        dayFormatter.string(from: date)
    }

    private static func date(from key: String) -> Date? {
        dayFormatter.date(from: key)
    }

    // MARK: 落盘

    private func load() {
        guard let data = try? Data(contentsOf: Self.storageURL) else { return }
        let decoder = JSONDecoder()
        guard let value = try? decoder.decode(Snapshot.self, from: data) else { return }
        snapshot = value
        lastFlush = Date()
    }

    private func flush() {
        lastFlush = Date()
        let value = snapshot
        let url = Self.storageURL
        queue.async {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}