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
                    library.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        library.saveNow()
                    }
                }
        }
    }
}