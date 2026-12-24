import SwiftUI
import UIKit

// MARK: - 导入方式选择

/// 「+」号的落地页：把四种导入方式摊开，而不是一点就直接弹系统文件选择器。
///
/// 为什么需要这一页：从微信、QQ、邮件收到的文件并不在「文件」App 里，
/// 用户看到文件选择器只会觉得「我的文件呢」。这里把「文件」「其它 App」「粘贴文本」「拍照」
/// 四条路并列写清楚，每条都给出下一步该怎么点。
struct ImportSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings

    /// 交给书库页去弹系统文件选择器（sheet 先关掉，避免两个模态打架）。
    var onPickFiles: () -> Void
    var onScan: () -> Void

    @State private var isPasting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    card(
                        icon: "folder",
                        title: L("import.sheet.files"),
                        hint: L("import.sheet.files.hint"),
                        showsChevron: true
                    ) {
                        settings.selectionHaptic()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onPickFiles() }
                    }

                    externalCard

                    card(
                        icon: "doc.on.clipboard",
                        title: L("import.sheet.paste"),
                        hint: L("import.sheet.paste.hint"),
                        showsChevron: true
                    ) {
                        pasteFromClipboard()
                    }

                    card(
                        icon: "doc.viewfinder",
                        title: L("library.scan"),
                        hint: L("import.sheet.scan.hint"),
                        showsChevron: true
                    ) {
                        settings.selectionHaptic()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onScan() }
                    }

                    Text(L("import.sheet.footer"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.top, 6)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 26)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(L("import.sheet.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("common.done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 卡片

    private func card(
        icon: String,
        title: String,
        hint: String,
        showsChevron: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(AppTheme.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AppTheme.accent.opacity(0.1))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(hint)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                        .padding(.top, 6)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
        }
        .buttonStyle(.plain)
    }

    /// 「从微信导入」不是点一下就能完成的事：文件在微信自己的沙盒里，
    /// 只能由用户在微信里主动「用其他应用打开」交给 FileHear。
    /// 所以这里写清楚三步，而不是给一个点不动的假按钮。
    private var externalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(AppTheme.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AppTheme.accent.opacity(0.1))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("import.sheet.other"))
                        .font(.subheadline.weight(.semibold))
                    Text(L("import.sheet.other.hint"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                step(index: 1, text: L("import.sheet.other.step1"))
                step(index: 2, text: L("import.sheet.other.step2"))
                step(index: 3, text: L("import.sheet.other.step3"))
            }
            .padding(.leading, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private func step(index: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index)")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(AppTheme.accent)
                .frame(width: 16, height: 16)
                .background(Circle().fill(AppTheme.accent.opacity(0.12)))
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 粘贴

    private func pasteFromClipboard() {
        guard !isPasting else { return }
        let text = UIPasteboard.general.string ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            library.banner = .failure(L("import.paste.empty"))
            return
        }
        isPasting = true
        settings.selectionHaptic()
        Task { @MainActor in
            await library.importPlainText(text)
            isPasting = false
            dismiss()
        }
    }
}