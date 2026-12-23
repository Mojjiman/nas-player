import SwiftUI

/// Adds a NAS folder or changes one.
struct NASFolderForm: View {
    /// nil adds a new one.
    let folder: NASFolder?
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var path = ""
    @State private var user = ""
    @State private var password = ""
    @State private var isBrowsing = false
    @State private var isFilled = false
    /// The server whose account is in the fields.
    @State private var accountServerID: String?

    /// The server field may also hold a whole pasted address.
    private var address: SMBAddress? {
        SMBAddress(host).flatMap { SMBAddress($0.host + $0.path + "/" + path) }
    }

    private var knownServer: NASServer? {
        address.flatMap { settings.nas.server(host: $0.host) }
    }

    private var sharedFolders: Int {
        guard let folder else { return 0 }
        return settings.nas.folders.filter { $0.serverID == folder.serverID && $0.id != folder.id }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("서버 주소", text: $host).keyboardType(.URL)
                    TextField("계정", text: $user)
                    SecureField("비밀번호", text: $password)
                } header: {
                    Text("서버")
                } footer: {
                    if sharedFolders > 0 {
                        Text("같은 서버의 다른 폴더 \(sharedFolders)개에도 함께 적용됩니다.")
                    } else if folder == nil, knownServer != nil {
                        Text("이미 연결한 서버라 그 계정을 넣어 두었습니다.")
                    } else {
                        Text("예: 192.168.0.10")
                    }
                }
                Section {
                    TextField("공유폴더/폴더", text: $path)
                    Button("폴더 고르기", systemImage: "folder") { isBrowsing = true }
                        .disabled(address == nil)
                } header: {
                    Text("폴더")
                }
                Section {
                    TextField(address.map(\.lastPart) ?? "이름", text: $name)
                } header: {
                    Text("이름 (선택)")
                }
                if let error = settings.error { Text(error).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(folder == nil ? "NAS 폴더 추가" : "NAS 폴더 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장", action: save).disabled(address == nil || address?.path == "/")
                }
            }
            .navigationDestination(isPresented: $isBrowsing) {
                if let address {
                    NASFolderBrowser(
                        start: address, options: ServerSettings.smbOptions(user: user, password: password)
                    ) { picked in
                        host = picked.host
                        path = String(picked.path.dropFirst())
                        isBrowsing = false
                    }
                }
            }
        }
        .onAppear(perform: fill)
        .onChange(of: host) { takeOverAccount() }
    }

    private func fill() {
        // Also called when coming back from the browser.
        guard !isFilled else { return }
        isFilled = true
        settings.error = nil
        if let folder, let server = settings.nas.server(folder.serverID) {
            name = folder.name
            host = server.host
            path = String(folder.path.dropFirst())
            user = server.user
            password = settings.password(serverID: server.id)
            accountServerID = server.id
        } else if let server = settings.nas.servers.first(where: { !$0.isRemoved }) {
            host = server.host
            takeOverAccount()
        }
    }

    private func takeOverAccount() {
        let server = knownServer
        guard server?.id != accountServerID else { return }
        if let server {
            user = server.user
            password = settings.password(serverID: server.id)
        } else {
            // While editing, an unknown address is the same server moved, so its account stays.
            guard folder == nil else { return }
            // One server's password must not be sent to another.
            user = ""
            password = ""
        }
        accountServerID = server?.id
    }

    private func save() {
        guard let address else { return }
        if settings.saveFolder(folder?.id, name: name, address: address, user: user, password: password) { dismiss() }
    }
}

/// Walks through the folders of a server and hands back the one on the screen.
struct NASFolderBrowser: View {
    let options: [String: Any]
    let pick: (SMBAddress) -> Void
    @State private var address: SMBAddress
    @State private var share = ""
    @StateObject private var loader = FolderLoader()

    init(start: SMBAddress, options: [String: Any], pick: @escaping (SMBAddress) -> Void) {
        self.options = options
        self.pick = pick
        _address = State(initialValue: start)
    }

    private var isServer: Bool { address.path == "/" }
    private var folders: [FolderEntry] { loader.entries.filter(\.isFolder) }
    private var listFailed: Bool { if case .failed = loader.state { return true } else { return false } }

    var body: some View {
        List {
            if !isServer {
                Button("상위 폴더", systemImage: "arrow.up") {
                    let parts = address.path.split(separator: "/").dropLast()
                    go(to: "/" + parts.joined(separator: "/"))
                }
            }
            if case .failed(let message) = loader.state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            // Whether VLC can list the shared folders depends on the server.
            if isServer, listFailed || (loader.state == .loaded && folders.isEmpty) {
                Section {
                    TextField("공유 폴더 이름", text: $share)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(openShare)
                    Button("열기", action: openShare).disabled(share.isEmpty)
                } footer: {
                    Text("이 서버의 공유 폴더 목록을 받지 못했습니다. 이름을 직접 넣으세요.")
                }
            }
            if loader.state == .loaded {
                ForEach(folders) { folder in
                    Button { go(to: folder.url.path) } label: {
                        Label(folder.name, systemImage: "folder.fill").foregroundStyle(.primary)
                    }
                }
                if !isServer, folders.isEmpty { Text("안에 다른 폴더가 없습니다.").foregroundStyle(.secondary) }
            }
        }
        .overlay { if loader.state == .loading { ProgressView() } }
        .navigationTitle(isServer ? address.host : address.lastPart)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("이 폴더 선택") { pick(address) }.disabled(isServer || loader.state != .loaded)
            }
        }
        .onAppear { if loader.state == .idle { load() } }
    }

    private func openShare() {
        let name = share.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { go(to: "/" + name) }
    }

    private func go(to path: String) {
        address.path = path
        load()
    }

    private func load() {
        guard let url = address.url else { return AppLog.shared.add("이 주소로는 폴더를 열 수 없습니다.") }
        loader.load(url, serverID: "", options: options)
    }
}
