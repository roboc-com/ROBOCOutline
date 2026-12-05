import SwiftUI

@MainActor
struct OutlineVersionHistoryView: View {
    @ObservedObject var session: OutlineDocumentSession
    let store: OutlineLocalDocumentStore
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [OutlineSavedVersion] = []
    @State private var selected: OutlineSavedVersion?
    @State private var preview: OutlineTextDocument?
    @State private var error: String?
    var body: some View {
        VStack(spacing: 12) {
            Text("Saved Versions").font(.headline)
            HSplitView {
                List(versions) { version in
                    Button {
                        selected = version; preview = nil
                        Task {
                            do {
                                let content = try await store.readVersion(version)
                                if selected == version { preview = content }
                            } catch { self.error = error.localizedDescription }
                        }
                    } label: { Text(version.date, style: .date) + Text(" ") + Text(version.date, style: .time) }
                    .buttonStyle(.plain)
                }.frame(minWidth: 180, idealWidth: 210)
                ScrollView {
                    if let preview {
                        Text(verbatim: OutlineTextViewProjection(visibleRows: OutlineDocumentModel(textDocument: preview).visibleRows(collapsedIDs: [])).string)
                            .font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    } else { Text("Select a Version").foregroundStyle(.secondary) }
                }.frame(minWidth: 300).padding()
            }
            if versions.isEmpty { Text("No Saved Versions").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Restore") { if let preview { session.restoreHistory(preview); dismiss() } }.disabled(preview == nil)
            }
        }.padding().frame(minWidth: 650, minHeight: 440)
        .task { do { versions = try await store.versions(documentID: session.id) } catch { self.error = error.localizedDescription } }
    }
}
