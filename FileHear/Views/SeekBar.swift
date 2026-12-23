import SwiftUI
import UIKit

// MARK: - 可拖动进度条

/// 播放条与播放面板共用的进度条。
///
/// 交互取舍：
/// * `minimumDistance: 0` 的拖拽手势同时覆盖「点一下跳过去」和「按住拖」，
///   不需要用户先精确点到那个小圆点；
/// * 拖动过程中只更新本地 `draggingValue`，松手才真正 `seek`，
///   避免每一帧都打断合成器（那会让声音一顿一顿的）；
/// * 高度给到 24pt，视觉上是细线，但手指有足够命中区。
struct SeekBar: View {
    /// 当前章节内进度 0…1。
    var progress: Double
    var isEnabled: Bool = true
    var showsTime: Bool = false
    var elapsed: Double = 0
    var total: Double = 0
    var onSeek: (Double) -> Void

    @State private var draggingValue: Double?

    private var value: Double {
        let raw = draggingValue ?? progress
        return min(1, max(0, raw.isFinite ? raw : 0))
    }

    private var isDragging: Bool { draggingValue != nil }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 4)
                    Capsule()
                        .fill(AppTheme.accentGradient)
                        .frame(width: max(2, width * value), height: 4)
                    Circle()
                        .fill(Color.white)
                        .frame(width: isDragging ? 16 : 11, height: isDragging ? 16 : 11)
                        .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                        .overlay(
                            Circle().stroke(AppTheme.accent.opacity(0.9), lineWidth: 1.5)
                        )
                        .offset(x: max(0, min(width - (isDragging ? 16 : 11), width * value - (isDragging ? 8 : 5.5))))
                        .animation(.easeOut(duration: 0.12), value: isDragging)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard isEnabled else { return }
                            draggingValue = min(1, max(0, gesture.location.x / width))
                        }
                        .onEnded { gesture in
                            guard isEnabled else { return }
                            let target = min(1, max(0, gesture.location.x / width))
                            draggingValue = nil
                            AppSettings.shared.haptic(.light)
                            onSeek(target)
                        }
                )
                .opacity(isEnabled ? 1 : 0.45)
            }
            .frame(height: 24)

            if showsTime {
                HStack {
                    Text(Self.timeLabel(elapsed))
                    Spacer()
                    Text(Self.timeLabel(total))
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(.secondary)
            }
        }
    }

    static func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}