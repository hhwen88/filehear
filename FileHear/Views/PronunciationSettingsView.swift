import SwiftUI

// MARK: - 读音纠正

/// 说明必须先于功能：这不是「教会 App 正确拼音」，而是把送进合成器的文字换成等长同音写法。
/// 页面上把这句话写清楚，比让用户以为已经根治更负责。
struct PronunciationSettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var lexicon = PronunciationLexicon.shared

    @State private var source = ""
    @State private var spoken = ""
    @State private var errorKey: String?

    private var canAdd: Bool {
        !source.trimmingCharacters(in: .whitespaces).isEmpty
            && !spoken.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        List {
            Section {
                Toggle(L("pron.enabled"), isOn: $settings.pronunciationFixEnabled)
            } footer: {
                Text(L("pron.footer"))
            }

            if settings.pronunciationFixEnabled {
                Section {
                    ForEach(lexicon.visibleBuiltInEntries) { entry in
                        entryRow(entry) {
                            lexicon.hide(entry)
                            settings.selectionHaptic()
                        }
                    }
                } header: {
                    Text(L("pron.builtin"))
                } footer: {
                    Text(L("pron.builtin.footer"))
                }

                if !lexicon.custom.isEmpty {
                    Section(L("pron.custom")) {
                        ForEach(lexicon.custom) { entry in
                            HStack {
                                Text(entry.source)
                                Spacer()
                                Text(entry.spoken)
                                    .foregroundColor(.secondary)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    lexicon.remove(source: entry.source)
                                } label: {
                                    Label(L("common.delete"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if !lexicon.hiddenEntries.isEmpty {
                    Section(L("pron.hidden")) {
                        ForEach(lexicon.hiddenEntries) { entry in
                            HStack {
                                Text("\(entry.source) → \(entry.spoken)")
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button(L("pron.restore")) {
                                    lexicon.restore(entry.source)
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                            }
                        }
                    }
                }

                Section {
                    TextField(L("pron.source.placeholder"), text: $source)
                    TextField(L("pron.spoken.placeholder"), text: $spoken)

                    if let errorKey = errorKey {
                        Text(L(errorKey))
                            .font(.caption)
                            .foregroundColor(.red)
                    }

                    Button {
                        let result = lexicon.add(source: source, spoken: spoken)
                        if let result = result {
                            errorKey = result.messageKey
                        } else {
                            errorKey = nil
                            source = ""
                            spoken = ""
                            settings.selectionHaptic()
                        }
                    } label: {
                        Label(L("pron.add"), systemImage: "plus.circle.fill")
                    }
                    .disabled(!canAdd)
                } header: {
                    Text(L("pron.add.section"))
                } footer: {
                    Text(L("pron.add.footer"))
                }
            }
        }
        .navigationTitle(L("pron.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func entryRow(_ entry: PronunciationEntry, onHide: @escaping () -> Void) -> some View {
        HStack {
            Text(entry.source)
            Spacer()
            Text(entry.spoken)
                .foregroundColor(.secondary)
        }
        .swipeActions(edge: .trailing) {
            Button {
                onHide()
            } label: {
                Label(L("pron.hide"), systemImage: "eye.slash")
            }
            .tint(.orange)
        }
    }
}