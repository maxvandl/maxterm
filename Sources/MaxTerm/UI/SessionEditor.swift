import SwiftUI

// MARK: - Session editor

struct SessionEditor: View {
    @State var draft: SavedSession
    let groups: [String]
    let onSave: (SavedSession) -> Void
    let onCancel: () -> Void
    @State private var port = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session").font(.headline)
            Form {
                TextField("Name", text: $draft.name)
                TextField("Group", text: $draft.group)
                TextField("Host", text: $draft.target.host)
                TextField("User", text: Binding(get: { draft.target.user ?? "" }, set: { draft.target.user = $0.isEmpty ? nil : $0 }))
                TextField("Port", text: $port)
                TextField("Identity file", text: Binding(get: { draft.target.identityFile ?? "" },
                                                         set: { draft.target.identityFile = $0.isEmpty ? nil : $0 }))
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    var s = draft
                    s.target.port = Int(port)
                    if s.name.isEmpty { s.name = s.target.host }
                    if s.group.isEmpty { s.group = "Default" }
                    onSave(s)
                }
                .keyboardShortcut(.defaultAction).disabled(draft.target.host.isEmpty)
            }
        }
        .padding(16).frame(width: 380)
        .onAppear { port = draft.target.port.map(String.init) ?? "" }
    }
}
