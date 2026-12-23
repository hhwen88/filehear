import SwiftUI

// MARK: - 法律条款

enum LegalDocumentKind {
    case privacy
    case terms

    var titleKey: String {
        switch self {
        case .privacy: return "legal.privacy.title"
        case .terms: return "legal.terms.title"
        }
    }

    var fileStem: String {
        switch self {
        case .privacy: return "legal_privacy"
        case .terms: return "legal_terms"
        }
    }
}

struct LegalView: View {
    let kind: LegalDocumentKind

    /// 法律正文目前只有英文与简体中文两个审定版本。
    /// 其它界面语言不硬凑机器翻译（法律文本误译风险高），而是如实标注语言，避免"看起来全译了其实只有一种语言"的错觉。
    private var needsLanguageNote: Bool {
        let name = LanguageManager.shared.effectiveLocalizationName
        return name != "en" && name != "zh-Hans"
    }

    private var bodyText: String {
        let language = LanguageManager.shared.isChinese ? "zh" : "en"
        let name = "\(kind.fileStem)_\(language)"
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return L("legal.missing")
        }
        return text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L(kind.titleKey))
                    .font(.title2.weight(.bold))
                Text(L("legal.updated"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if needsLanguageNote {
                    Text(L("legal.languageNote"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text(bodyText)
                    .font(.footnote)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .navigationTitle(L(kind.titleKey))
        .navigationBarTitleDisplayMode(.inline)
    }
}