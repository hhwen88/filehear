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