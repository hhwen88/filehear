import SwiftUI
import UIKit

// MARK: - 首次启动引导

struct OnboardingView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0

    private struct Page {
        let icon: String
        let titleKey: String
        let bodyKey: String
    }

    private let pages: [Page] = [
        Page(icon: "airplane", titleKey: "onboarding.page1.title", bodyKey: "onboarding.page1.body"),
        Page(icon: "text.cursor", titleKey: "onboarding.page2.title", bodyKey: "onboarding.page2.body"),
        Page(icon: "doc.on.doc", titleKey: "onboarding.page3.title", bodyKey: "onboarding.page3.body")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(L("onboarding.skip")) {
                    finish()
                }
                .font(.subheadline)
                .foregroundColor(.secondary)
                .padding(.trailing, 20)
                .padding(.top, 8)
            }

            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    VStack(spacing: 22) {
                        Spacer(minLength: 12)
                        ZStack {
                            Circle()
                                .fill(AppTheme.accent.opacity(0.12))
                                .frame(width: 132, height: 132)
                            Image(systemName: pages[index].icon)
                                .font(.system(size: 54, weight: .light))
                                .foregroundColor(AppTheme.accent)
                        }
                        Text(L(pages[index].titleKey))
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Text(L(pages[index].bodyKey))
                            .font(.body)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                            .padding(.horizontal, 32)
                        Spacer()
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))

            VStack(spacing: 10) {
                BigActionButton(
                    title: page == pages.count - 1 ? L("onboarding.start") : L("onboarding.next"),
                    systemImage: page == pages.count - 1 ? "waveform" : "arrow.right"
                ) {
                    if page == pages.count - 1 {
                        finish()
                    } else {
                        withAnimation { page += 1 }
                    }
                }
                if page < pages.count - 1 {
                    Button(L("onboarding.skip")) { finish() }
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private func finish() {
        settings.hasCompletedOnboarding = true
        dismiss()
    }
}