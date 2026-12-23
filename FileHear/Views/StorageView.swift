import Foundation
import SwiftUI

// MARK: - 存储占用

struct StorageView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var showDeleteAllConfirm = false

    var body: some View {
        List {
            Section {
                HStack {
                    Label(L("storage.total"), systemImage: "internaldrive")
                    Spacer()
                    Text(library.storageDescription)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Label(L("storage.documents"), systemImage: "books.vertical")
                    Spacer()
                    Text("\(library.documents.count)")
                        .foregroundColor(.secondary)
                }
            } footer: {
                Text(L("storage.footer"))
            }

            if !library.documents.isEmpty {
                Section(L("storage.list")) {
                    ForEach(library.documents) { item in
                        HStack(spacing: 10) {
                            FormatBadge(format: item.format, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(sizeText(item.byteSize))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button(role: .destructive) {
                                library.delete(id: item.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDeleteAllConfirm = true
                    } label: {
                        Text(L("library.deleteAll"))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("settings.storage"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { library.refreshStorage() }
        .confirmationDialog(
            L("library.deleteAll.confirm"),
            isPresented: $showDeleteAllConfirm,
            titleVisibility: .visible
        ) {
            Button(L("common.delete"), role: .destructive) { library.deleteAll() }
            Button(L("common.cancel"), role: .cancel) {}
        }
    }

    private func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }
}