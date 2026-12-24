import AVFoundation
import Foundation

// MARK: - 音频会话

/// 全局音频会话配置。
///
/// 关键点（PRD 2.5）：
/// 1. 只在真正开始播放时才 `setActive(true)`，避免冷启动就抢走用户正在听的播客；
/// 2. `.playback` + `.spokenAudio` 让系统把本 App 当作「朗读类长音频」，
///    锁屏、耳机、控制中心都能持续出声；
/// 3. 不注册任何 `.mixWithOthers`，避免与其它播放器出现「双流同响」；
/// 4. 不指定 `policy: .longFormAudio`：这个路由策略是给有声书/播客点播用的，
///    与端侧语音合成叠加时，真机上出现过起音延迟与句间卡顿，去掉后回归系统默认。
enum AudioSessionManager {

    static func configure() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        // 不要再设 `setPreferredSampleRate`：系统语音音色本身多是 22.05 kHz，
        // 强行把会话钉在 48 kHz 会让每次合成都走一遍重采样，部分机型上表现为
        // 个别字词「发虚 / 不连贯」。交给系统按音源原生采样率处理最稳。
    }

    static func activate() {
        configure()
        try? AVAudioSession.sharedInstance().setActive(true, options: [])
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}