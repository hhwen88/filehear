import LocalAuthentication
import SwiftUI

// MARK: - 应用锁

/// Face ID / 触控 ID / 设备密码解锁。
///
/// 只做了「挡住别人拿起手机翻书库」这一件事，**不加密任何数据、不做反调试**，
/// 页面上也如实这么写：这不是密码保险箱级别的保护，别把这份说明藏起来。
final class AppLock: ObservableObject {
    static let shared = AppLock()

    @Published private(set) var isLocked = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isAuthenticating = false

    private var context = LAContext()

    private init() {}

    /// 设备上是否真的有可用的生物识别（Face ID / 触控 ID）。
    /// 模拟器或没有录入面容的设备会返回 false，设置项据此置灰。
    var isBiometricAvailable: Bool {
        let probe = LAContext()
        var error: NSError?
        let ok = probe.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return ok && probe.biometryType != .none
    }

    var hasPasscodeFallback: Bool {
        let probe = LAContext()
        var error: NSError?
        return probe.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    var biometrySymbol: String {
        let probe = LAContext()
        var error: NSError?
        _ = probe.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch probe.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }

    var biometryName: String {
        let probe = LAContext()
        var error: NSError?
        _ = probe.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch probe.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return L("lock.passcode")
        }
    }

    /// 进后台就锁上；回到前台由根视图触发一次解锁。
    func lockIfNeeded() {
        guard AppSettings.shared.biometricLockEnabled else {
            isLocked = false
            return
        }
        guard isBiometricAvailable || hasPasscodeFallback else {
            isLocked = false
            return
        }
        // 新开一次上下文：LAContext 复用过多会直接失败，导致「明明面容正常却解不开」。
        context = LAContext()
        context.localizedCancelTitle = L("common.cancel")
        isLocked = true
        errorMessage = nil
    }

    /// 主动解锁：先生物识别，失败一次后允许回落到设备密码。
    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }

        let reason = L("lock.reason")
        let canBiometric = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)

        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            if ok {
                isLocked = false
                errorMessage = nil
            }
        } catch {
            // 生物识别不可用 / 被锁 / 没录入：退回设备密码，仍然在本地校验，不联网。
            if canBiometric == false || hasPasscodeFallback {
                do {
                    let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                    if ok {
                        isLocked = false
                        errorMessage = nil
                        return
                    }
                } catch {
                    errorMessage = message(for: error)
                    return
                }
            }
            errorMessage = message(for: error)
        }
    }

    private func message(for error: Error) -> String {
        guard let laError = error as? LAError else { return error.localizedDescription }
        switch laError.code {
        case .userCancel, .appCancel, .systemCancel:
            return L("lock.error.cancel")
        case .biometryNotAvailable:
            return L("lock.error.unavailable")
        case .biometryNotEnrolled:
            return L("lock.error.notEnrolled")
        case .biometryLockout:
            return L("lock.error.lockout")
        case .authenticationFailed:
            return L("lock.error.failed")
        default:
            return L("lock.error.generic")
        }
    }
}

// MARK: - 解锁遮罩

struct LockScreenView: View {
    @EnvironmentObject private var lock: AppLock

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(AppTheme.accent.opacity(0.12))
                        .frame(width: 84, height: 84)
                    Image(systemName: lock.biometrySymbol)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundColor(AppTheme.accent)
                }

                VStack(spacing: 6) {
                    Text(L("lock.title"))
                        .font(.title3.weight(.semibold))
                    Text(L("lock.subtitle"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let error = lock.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task { await lock.unlock() }
                } label: {
                    HStack(spacing: 8) {
                        if lock.isAuthenticating {
                            ProgressView().tint(.white)
                        }
                        Text(lock.isAuthenticating ? L("lock.unlocking") : L("lock.unlock"))
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AppTheme.accentGradient)
                    )
                    .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                .disabled(lock.isAuthenticating)
                .padding(.horizontal, 44)
            }
            .padding(24)
        }
    }
}