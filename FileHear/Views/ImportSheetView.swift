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

    /// 拍照识别要回到书库页弹全屏相机（相机视图与识别结果复核都在那边），这里只负责通知。
    var onScan: () -> Void

    @State private var isPasting = false
    /// 「从其他 App 导入」的步骤默认展开：折叠着等于把最需要说明的一页藏起来。
    @State private var otherExpanded = true
    /// 文件选择器由**本页自己**弹出，而不是先关掉自己再让书库页弹。
    /// 之前的写法（dismiss + 延迟回调）只要时序差一点，用户看到的就是「点了没反应」。
    @State private var showImporter = false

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
                        showImporter = true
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
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onScan() }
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
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: FHDocumentFormat.importableContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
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

    /// 「从其他 App 导入」是一张**可点开/收起**的说明卡，不是一个点不动的静态块。
    ///
    /// iOS 的沙盒不允许本 App 去翻别的 App 的文件，这一步只能由用户在来源 App 里发起
    /// （共享 / 用其他应用打开）。所以这里只写通用机制，并把微信、QQ、邮件作为例子，
    /// 而不是把入口写成「微信 / QQ / 邮件」——海外用户用的是 WhatsApp、Telegram、Gmail。
    private var externalCard: some View {
        Button {
            settings.selectionHaptic()
            withAnimation(.easeInOut(duration: 0.18)) { otherExpanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    iconBlock("square.and.arrow.down.on.square")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("import.sheet.other"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.leading)
                        Text(L("import.sheet.other.hint"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                        .rotationEffect(.degrees(otherExpanded ? 180 : 0))
                        .padding(.top, 6)
                }

                if otherExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                        step(index: 1, text: L("import.sheet.other.step1"))
                        step(index: 2, text: L("import.sheet.other.step2"))
                        step(index: 3, text: L("import.sheet.other.step3"))
                    }
                    .padding(.leading, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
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
        .accessibilityHint(L("import.sheet.other.step1"))
    }

    private func iconBlock(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(AppTheme.accent)
            .frame(width: 38, height: 38)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(AppTheme.accent.opacity(0.1))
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

    // MARK: 文件选择

    /// 选完文件就关掉本页，把进度让给书库页的导入遮罩（那里才有进度条与状态文案）。
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            // 先把导入任务挂起来，再关本页：文件选择器给的 URL 是安全作用域资源，
            // 任务越早开始，越不容易在模态关闭后丢掉访问权。
            Task { @MainActor in
                for url in urls {
                    await library.importFile(at: url)
                }
            }
            dismiss()
        case .failure(let error):
            library.banner = .failure(error.localizedDescription)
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