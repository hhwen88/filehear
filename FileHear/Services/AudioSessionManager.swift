import AVFoundation
import Foundation

// MARK: - 音频会话

/// 全局音频会话配置。
///
/// 关键点（PRD 2.5）：
/// 1. 只在真正开始播放时才 `setActive(true)`，避免冷启动就抢走用户正在听的播客；
/// 2. `.playback` + `.spokenAudio` + `.longFormAudio` 让系统把本 App 当作「长篇朗读」，
///    锁屏、耳机、控制中心都能持续出声；
/// 3. 不注册任何 `.mixWithOthers`，避免与其它播放器出现「双流同响」。
enum AudioSessionManager {

    static func configure() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
        } catch {
            // 部分老系统不支持 longFormAudio 路由策略，退化为标准 playback。
            try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        }
        // 高音质音色（enhanced / premium）多为 22.05–48 kHz，固定 48 kHz 采集/播放链，
        // 避免系统按 44.1 kHz 二次重采样带来的轻微发闷。
        try? session.setPreferredSampleRate(48_000)
    }

    static func activate() {
        configure()
        try? AVAudioSession.sharedInstance().setActive(true, options: [])
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}