import SwiftUI

// MARK: - 收听画像

/// 把本机累计的朗读时长摊开给用户看：累计 / 今天 / 本周 / 已读完 / 连续天数 / 最近 7 天 / 常听时段。
///
/// 刻意不写「统计」这类后台感的词，也不做任何上传或账号绑定：
/// 这一页的意义是让用户自己看见「这段时间我确实听完了几本书」。
struct ListeningProfileView: View {
    @StateObject private var stats = ListeningStats.shared
    @EnvironmentObject private var language: LanguageManager

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerCard
                tileRow
                weekCard
                insightCard
                Text(L("listen.footer"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 30)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: 顶部

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.system(size: 15, weight: .semibold))
                Text(L("listen.title"))
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundColor(.white.opacity(0.92))

            Text(L("listen.total"))
                .font(.caption)
                .foregroundColor(.white.opacity(0.72))

            Text(durationText(stats.totalSeconds))
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(L("listen.subtitle"))
                .font(.caption2)
                .foregroundColor(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(AppTheme.accentGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: 三块指标

    private var tileRow: some View {
        HStack(spacing: 10) {
            tile(title: L("listen.today"), value: durationText(stats.todaySeconds), icon: "sun.max")
            tile(title: L("listen.week"), value: durationText(stats.weekSeconds), icon: "calendar")
            tile(title: L("listen.done"), value: "\(stats.completedCount)", icon: "checkmark.seal")
        }
    }

    private func tile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(AppTheme.accent)
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    // MARK: 最近 7 天

    private var weekCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("listen.chart"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if stats.streakDays > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.caption2)
                        Text(L("listen.streak.days", stats.streakDays))
                            .font(.caption2)
                    }
                    .foregroundColor(.orange)
                }
            }

            if stats.totalSeconds < 1 {
                Text(L("listen.empty"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
            } else {
                chart
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private var chart: some View {
        let peak = max(stats.last7.map { $0.seconds }.max() ?? 0, 60)
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(stats.last7) { day in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(day.seconds > 0 ? AnyShapeStyle(AppTheme.accentGradient) : AnyShapeStyle(Color.secondary.opacity(0.18)))
                        .frame(height: barHeight(for: day.seconds, peak: peak))
                    Text(weekdayLabel(day.date))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 96, alignment: .bottom)
    }

    private func barHeight(for seconds: Double, peak: Double) -> CGFloat {
        guard seconds > 0 else { return 4 }
        let ratio = min(1.0, seconds / peak)
        return max(6, CGFloat(ratio) * 64)
    }

    private func weekdayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language.contentLanguageCode)
        formatter.setLocalizedDateFormatFromTemplate("EEEEE")
        return formatter.string(from: date)
    }

    // MARK: 洞察

    private var insightCard: some View {
        VStack(spacing: 0) {
            row(title: L("listen.avg"), value: durationText(stats.averageActiveDaySeconds))
            Divider().padding(.leading, 14)
            row(title: L("listen.best"), value: stats.bestSlot.title)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private func row(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }

    // MARK: 文案

    private func durationText(_ seconds: Double) -> String {
        let totalMinutes = Int((seconds / 60).rounded())
        if totalMinutes < 60 {
            return L("duration.minutes", totalMinutes)
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return L("duration.hoursMinutes", hours, minutes)
    }
}