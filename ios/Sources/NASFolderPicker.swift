import SwiftUI

/// From nothing to folders in the list: the connection if there is none yet, then the folders.
struct NASFolderSheet: View {
    /// Asks for a new NAS although there is one already.
    private let connects: Bool
    @State private var serverID: String?
    @State private var start = "/"
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss

    init(serverID: String? = nil, connects: Bool = false) {
        self.connects = connects
        _serverID = State(initialValue: serverID)
    }

    var body: some View {
        let servers = settings.nas.connected
        if let id = serverID ?? (servers.count == 1 && !connects ? servers[0].id : nil) {
            NASFolderPicker(serverID: id, start: start)
        } else if connects || servers.isEmpty {
            NASServerForm(server: nil) { id, path in
                start = path
                serverID = id
            }
        } else {
            NavigationStack {
                List(servers) { server in
                    Button { serverID = server.id } label: {
                        Label(server.host, systemImage: "externaldrive.connected.to.line.below").foregroundStyle(.primary)
                    }
                }
                .navigationTitle("어느 NAS의 폴더인가요?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                }
            }
        }
    }
}

/// Walks through the folders of a NAS and ticks off those that shall be in the list.
struct NASFolderPicker: View {
    let serverID: String
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    /// The folders gone into, by their paths.
    @State private var way: [String]
    /// In the order of choosing.
    @State private var picked: [String] = []

    init(serverID: String, start: String) {
        self.serverID = serverID
        _way = State(initialValue: start == "/" ? [] : [start])
    }

    var body: some View {
        NavigationStack(path: $way) {
            level("/").navigationDestination(for: String.self, destination: level)
        }
        .interactiveDismissDisabled(!picked.isEmpty)
        .onAppear { settings.error = nil }
    }

    private func level(_ path: String) -> some View {
        NASFolderLevel(path: path, serverID: serverID, picked: $picked) { way.append($0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "추가" : "\(picked.count)개 추가", action: add).disabled(picked.isEmpty)
                }
                if path == "/" {
                    ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                }
            }
    }

    private func add() {
        if settings.addFolders(picked, serverID: serverID) { dismiss() }
    }
}

private struct NASFolderLevel: View {
    let path: String
    let serverID: String
    @Binding var picked: [String]
    let open: (String) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @StateObject private var loader = FolderLoader()
    @State private var share = ""

    private var isServer: Bool { path == "/" }
    private var folders: [FolderEntry] { loader.entries.filter(\.isFolder) }
    private var hasFailed: Bool { if case .failed = loader.state { return true } else { return false } }

    private var title: String {
        path.split(separator: "/").last.map(String.init) ?? settings.nas.server(serverID)?.host ?? ""
    }

    var body: some View {
        List {
            if let error = settings.error { Text(error).foregroundStyle(.red) }
            if case .failed(let message) = loader.state {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("다시 시도", action: load)
                } footer: {
                    if !isServer { Text("이 계정에 권한이 없는 폴더일 수도 있습니다.") }
                }
            }
            // Whether VLC can list the shared folders depends on the server.
            if isServer, hasFailed || (loader.state == .loaded && folders.isEmpty) {
                Section {
                    TextField("공유 폴더 이름", text: $share)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(openShare)
                    Button("열기", action: openShare).disabled(share.isEmpty)
                } footer: {
                    Text("이 NAS의 공유 폴더 목록을 받지 못했습니다. 이름을 직접 넣으세요.")
                }
            }
            if loader.state == .loaded {
                if !isServer {
                    Section {
                        HStack(spacing: 14) {
                            tick(path, name: title)
                            Text("이 폴더 전체")
                        }
                    }
                }
                Section {
                    ForEach(folders) { row($0) }
                    if !isServer, folders.isEmpty { Text("안에 다른 폴더가 없습니다.").foregroundStyle(.secondary) }
                } footer: {
                    if !folders.isEmpty { Text("동그라미를 누르면 고르고, 이름을 누르면 안으로 들어갑니다.") }
                }
            }
        }
        .overlay { if loader.state == .loading { ProgressView() } }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if loader.state == .idle { load() } }
    }

    private func row(_ folder: FolderEntry) -> some View {
        HStack(spacing: 14) {
            tick(folder.url.path, name: folder.name)
            Button { open(folder.url.path) } label: {
                HStack {
                    Label(folder.name, systemImage: "folder.fill").foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            // With the usual style a tap anywhere in the row would press both buttons.
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder private func tick(_ path: String, name: String) -> some View {
        if settings.nas.contains(path: path, serverID: serverID) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2).foregroundStyle(.tertiary)
                .accessibilityLabel("\(name), 이미 목록에 있음")
        } else {
            let isPicked = picked.contains(path)
            Button {
                if isPicked { picked.removeAll { $0 == path } } else { picked.append(path) }
            } label: {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isPicked ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 32, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(name) 고르기")
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
    }

    private func openShare() {
        // "share/folder" works as well.
        if let address = SMBAddress("nas/" + share), address.path != "/" { open(address.path) }
    }

    private func load() {
        guard let url = settings.url(path: path, serverID: serverID) else {
            settings.error = "이 주소로는 폴더를 열 수 없습니다."
            return
        }
        loader.load(url, serverID: serverID, options: settings.smbOptions(serverID: serverID))
    }
}
