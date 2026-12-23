import SwiftUI

// MARK: - 底部播放条

/// 阅读页常驻播放条。承载最高频的四件事：
/// 播放/暂停、上一句/下一句、语速、定时停止；展开后进入完整播放面板。
struct PlayerBar: View {
    let document: FHDocument?
    let chapterIndex: Int
    let onStart: () -> Void

    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var settings: AppSettings

    @State private var showSheet = false

    private var loaded: Bool {
        guard let document = document else { return false }
        return player.isLoaded(document: document.id) && player.chapterIndex == chapterIndex
    }

    private var title: String {
        if loaded, !player.chapterTitle.isEmpty { return player.chapterTitle }
        return document?.chapter(at: chapterIndex)?.title ?? ""
    }

    private var statusText: String {
        guard loaded else { return L("player.hint.tapPlay") }
        return L("player.status", chapterIndex + 1, max(1, player.chapterCount),
                 player.segmentIndex + 1, max(1, player.segmentCount))
    }

    private var progress: Double {
        loaded ? player.chapterProgress : 0
    }

    private var isPlaying: Bool {
        loaded && player.isPlaying
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(AppTheme.accentGradient)
                        .frame(width: max(2, geometry.size.width * progress))
                }
            }
            .frame(height: 3.5)
            .padding(.horizontal, 16)

            HStack(spacing: 10) {
                Button {
                    showSheet = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundColor(.primary)
                        Text(statusText)
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    settings.haptic()
                    if loaded { player.previousSegment() } else { onStart() }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 52, height: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("player.previous"))

                Button {
                    settings.haptic(.medium)
                    if loaded {
                        player.togglePlayPause()
                    } else {
                        onStart()
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(AppTheme.accentGradient)
                            .frame(width: 56, height: 56)
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? L("player.pause") : L("player.play"))

                Button {
                    settings.haptic()
                    if loaded { player.nextSegment() } else { onStart() }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 52, height: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("player.next"))

                Button {
                    showSheet = true
                } label: {
                    Text(settings.speedLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(Color.primary.opacity(0.08))
                        )
                        .foregroundColor(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("player.speed"))
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider().opacity(0.5)
        }
        .sheet(isPresented: $showSheet) {
            PlayerSheet(document: document, chapterIndex: chapterIndex, onStart: onStart)
                .environmentObject(player)
                .environmentObject(settings)
        }
    }
}