import SwiftUI
import UIKit

// MARK: - 根视图

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var language: LanguageManager
    @StateObject private var lock = AppLock.shared

    @State private var showOnboarding = false
    @State private var didConfigure = false

    var body: some View {
        TabView {
            LibraryView()
                .tabItem {
                    Label(L("tab.library"), systemImage: "books.vertical.fill")
                }

            SettingsView()
                .tabItem {
                    Label(L("tab.settings"), systemImage: "gearshape.fill")
                }
        }
        .tint(AppTheme.accent)
        .environmentObject(lock)
        .overlay {
            if lock.isLocked {
                LockScreenView()
                    .environmentObject(lock)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: lock.isLocked)
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView()
                .environmentObject(settings)
        }
        .onAppear {
            configureOnce()
            if !settings.hasCompletedOnboarding {
                showOnboarding = true
            }
            lock.lockIfNeeded()
            if lock.isLocked {
                Task { await lock.unlock() }
            }
        }
        .onChange(of: settings.biometricLockEnabled) { _, enabled in
            if !enabled { return }
            lock.lockIfNeeded()
        }
        .onChange(of: settings.keepScreenAwake) { _, _ in applyIdleTimer() }
        .onChange(of: player.isPlaying) { _, _ in applyIdleTimer() }
    }

    private func configureOnce() {
        guard !didConfigure else { return }
        didConfigure = true

        AudioSessionManager.configure()

        // 播放器只负责「报位置」，持久化交给书库；闭包内显式切回主线程，
        // 避免任何情况下把 @Published 写到后台线程。
        player.onProgressChanged = { documentID, chapterIndex, segmentIndex in
            let value = FHProgress(
                chapterIndex: chapterIndex,
                segmentIndex: segmentIndex,
                charOffsetInChapter: 0,
                updatedAt: Date()
            )
            Task { @MainActor in
                LibraryStore.shared.saveProgress(value, for: documentID)
            }
        }

        applyIdleTimer()
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake && player.isPlaying
    }
}