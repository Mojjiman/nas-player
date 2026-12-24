import SwiftUI

/// Changes the name or the place of a folder in the list.
struct NASFolderForm: View {
    let folder: NASFolder
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var path: String

    init(folder: NASFolder) {
        self.folder = folder
        _name = State(initialValue: folder.name)
        _path = State(initialValue: String(folder.path.dropFirst()))
    }

    /// Without doubled slashes and invisible marks.
    private var address: SMBAddress? { SMBAddress("nas/" + path) }

    private var isTaken: Bool {
        guard let address, address.path != folder.path else { return false }
        return settings.nas.contains(path: address.path, serverID: folder.serverID)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("이름") { TextField(address?.lastPart ?? "이름", text: $name) }
                Section {
                    TextField("공유폴더/폴더", text: $path)
                } header: {
                    Text("위치")
                } footer: {
                    if isTaken {
                        Text("이미 목록에 있는 폴더입니다.")
                    } else if let server = settings.nas.server(folder.serverID) {
                        Text("NAS ‘\(server.host)’ 안의 위치입니다.")
                    }
                }
                if let error = settings.error { Text(error).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("폴더 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장", action: save).disabled(address == nil || address?.path == "/" || isTaken)
                }
            }
        }
        .onAppear { settings.error = nil }
    }

    private func save() {
        guard let address else { return }
        if settings.changeFolder(folder.id, name: name, path: address.path) { dismiss() }
    }
}
