import SwiftUI

// MARK: - App 入口

@main
struct FileHearApp: App {
    @StateObject private var library: LibraryStore = .shared
    @StateObject private var settings: AppSettings = .shared
    @StateObject private var language: LanguageManager = .shared
    @StateObject private var player: PlaybackController = .shared

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 音频会话只在真正播放时才 activate，这里仅设置类别与模式。
        AudioSessionManager.configure()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // 语言变更时重建整棵视图树：大量视图只用全局 L() 取值，
                // 不观察 LanguageManager，单靠 EnvironmentObject 无法刷新。
                .id(language.language)
                .tint(AppTheme.accent)
                .environmentObject(library)
                .environmentObject(settings)
                .environmentObject(language)
                .environmentObject(player)
                .onOpenURL { url in
                    // 从微信、邮件、文件 App 里「用 FileHear 打开」都走这里。
                    // 只接受本地文件 URL；自定义 scheme 里没有可导入的内容，直接忽略。
                    guard url.isFileURL else { return }
                    library.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        library.saveNow()
                        // 收听画像的写入是节流的：退到后台时强制落盘，
                        // 避免用户直接杀进程丢掉最后十几秒。
                        ListeningStats.shared.flushIfNeeded()
                        AppLock.shared.lockIfNeeded()
                    default:
                        break
                    }
                }
        }
    }
}