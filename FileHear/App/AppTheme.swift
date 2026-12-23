import SwiftUI
import UIKit

// MARK: - 主题

enum AppTheme {
    /// 品牌主色：接近「声波靛蓝」，与 App Icon 一致。
    static let accent = Color(red: 0.16, green: 0.36, blue: 0.82)
    static let accentDeep = Color(red: 0.09, green: 0.20, blue: 0.55)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.22, green: 0.45, blue: 0.95), accentDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static let cornerRadius: CGFloat = 18
    static let playerBarHeight: CGFloat = 108
}

// MARK: - 阅读配色

/// 阅读区配色（同时提供 UIColor 给 UIKit 文本视图）。
struct ReaderPalette {
    var uiBackground: UIColor
    var uiText: UIColor
    var uiSecondaryText: UIColor
    var uiSegmentHighlight: UIColor
    var uiWordHighlight: UIColor
    var uiWordText: UIColor

    var background: Color { Color(uiColor: uiBackground) }
    var text: Color { Color(uiColor: uiText) }
    var secondaryText: Color { Color(uiColor: uiSecondaryText) }

    static func make(highContrast: Bool) -> ReaderPalette {
        if highContrast {
            let yellow = UIColor(red: 1.0, green: 0.84, blue: 0.16, alpha: 1.0)
            return ReaderPalette(
                uiBackground: .black,
                uiText: .white,
                uiSecondaryText: UIColor(white: 0.78, alpha: 1.0),
                uiSegmentHighlight: yellow.withAlphaComponent(0.18),
                uiWordHighlight: yellow,
                uiWordText: .black
            )
        }
        let accent = UIColor(red: 0.16, green: 0.36, blue: 0.82, alpha: 1.0)
        return ReaderPalette(
            uiBackground: UIColor.systemBackground,
            uiText: UIColor.label,
            uiSecondaryText: UIColor.secondaryLabel,
            uiSegmentHighlight: accent.withAlphaComponent(0.08),
            uiWordHighlight: accent.withAlphaComponent(0.26),
            uiWordText: UIColor.label
        )
    }
}

// MARK: - 通用组件

/// 格式徽标：PDF / EPUB / DOCX / TXT / MD / HTML
struct FormatBadge: View {
    let format: FHDocumentFormat
    var size: CGFloat = 44

    private var color: Color {
        Color(hex: format.badgeColorHex)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(color.opacity(0.14))
            .frame(width: size, height: size)
            .overlay(
                Text(format.displayName)
                    .font(.system(size: size * 0.26, weight: .heavy, design: .rounded))
                    .foregroundColor(color)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(.horizontal, 3)
            )
    }
}

extension Color {
    init(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        var number: UInt64 = 0
        Scanner(string: value).scanHexInt64(&number)
        let r = Double((number & 0xFF0000) >> 16) / 255.0
        let g = Double((number & 0x00FF00) >> 8) / 255.0
        let b = Double(number & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

/// 大号主按钮（无障碍场景下点击区域足够大）。
struct BigActionButton: View {
    let title: String
    let systemImage: String
    var filled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .foregroundColor(filled ? .white : AppTheme.accent)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(filled ? AnyShapeStyle(AppTheme.accentGradient) : AnyShapeStyle(Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(filled ? Color.clear : AppTheme.accent.opacity(0.5), lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

/// 顶部浮动提示条（导入成功 / 失败）。
struct BannerView: View {
    let message: BannerMessage

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(message.isError ? .orange : .green)
            Text(message.text)
                .font(.subheadline)
                .foregroundColor(.primary)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
                .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
        )
        .padding(.horizontal, 16)
    }
}

/// 空状态。
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 52, weight: .light))
                .foregroundColor(AppTheme.accent.opacity(0.7))
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}