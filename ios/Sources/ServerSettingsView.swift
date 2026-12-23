import SwiftUI

struct ServerSettingsView: View {
    @EnvironmentObject private var settings: ServerSettings
    @StateObject private var checker = ConnectionChecker()
    @State private var isAdding = false
    @State private var editing: NASFolder?
    @State private var removing: NASFolder?

    var body: some View {
        Form {
            Section {
                ForEach(settings.nas.folders) { folder in row(folder) }
                    .onMove { settings.moveFolders(from: $0, to: $1) }
                Button("NAS 폴더 추가", systemImage: "plus") { isAdding = true }
                if !settings.nas.folders.isEmpty {
                    Button("연결 확인", systemImage: "network") { checker.check(settings) }
                        .disabled(checker.isRunning)
                }
            } header: {
                Text("NAS 폴더 (SMB)")
            } footer: {
                Text("비밀번호는 이 iPhone의 Keychain에만 저장합니다.")
            }
            Section {
                TextField("https://…", text: $settings.stashAddress).keyboardType(.URL)
                SecureField("API 키 (로그인을 켠 경우)", text: $settings.stashAPIKey)
                Button("Stash 설정 저장") { settings.saveStash() }
            } header: {
                Text("Stash")
            } footer: {
                Text("API 키는 Stash 설정 → 보안에서 만듭니다. 키는 이 iPhone의 Keychain에만 저장합니다.")
            }
            if let error = settings.error { Text(error).foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("서버 연결")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if settings.nas.folders.count > 1 { EditButton() } }
        .sheet(isPresented: $isAdding) { NASFolderForm(folder: nil) }
        .sheet(item: $editing) { NASFolderForm(folder: $0) }
        .removeFolderDialog($removing)
    }

    private func row(_ folder: NASFolder) -> some View {
        Button { editing = folder } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).foregroundStyle(.primary)
                    Text((settings.nas.server(folder.serverID)?.host ?? "") + folder.path)
                        .font(.caption).foregroundStyle(.secondary)
                    if case .failed(let message) = checker.results[folder.id] {
                        Text(message).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 8)
                switch checker.results[folder.id] {
                case .loading: ProgressView()
                case .loaded:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("연결됨")
                case .failed:
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.orange).accessibilityLabel("연결 안 됨")
                default: EmptyView()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("삭제") { removing = folder }.tint(.red)
        }
    }
}

/// Opens every folder once, one after the other.
final class ConnectionChecker: ObservableObject {
    @Published private(set) var results: [UUID: LoadState] = [:]
    @Published private(set) var isRunning = false
    private var loader: FolderLoader?

    func check(_ settings: ServerSettings) {
        guard !isRunning else { return }
        results = [:]
        isRunning = true
        next(settings.nas.folders[...], settings)
    }

    private func next(_ rest: ArraySlice<NASFolder>, _ settings: ServerSettings) {
        guard let folder = rest.first else {
            isRunning = false
            loader = nil
            return
        }
        guard let entry = settings.entry(folder) else {
            results[folder.id] = .failed("주소가 올바르지 않습니다.")
            return next(rest.dropFirst(), settings)
        }
        results[folder.id] = .loading
        let loader = FolderLoader()
        self.loader = loader
        loader.load(entry.url, serverID: entry.serverID, options: settings.smbOptions(serverID: entry.serverID)) { [weak self] in
            self?.results[folder.id] = self?.loader?.state
            self?.next(rest.dropFirst(), settings)
        }
    }
}

private struct RemoveFolderDialog: ViewModifier {
    @Binding var folder: NASFolder?
    @EnvironmentObject private var settings: ServerSettings

    func body(content: Content) -> some View {
        content.confirmationDialog(
            folder.map { "‘\($0.name)’을 목록에서 뺄까요?" } ?? "",
            isPresented: Binding(get: { folder != nil }, set: { if !$0 { folder = nil } }),
            titleVisibility: .visible, presenting: folder
        ) { folder in
            Button("목록에서 빼기", role: .destructive) { settings.removeFolder(folder.id) }
        } message: { _ in
            Text("NAS의 파일, 시간 태그, 시청 기록은 지워지지 않습니다.")
        }
    }
}

extension View {
    func removeFolderDialog(_ folder: Binding<NASFolder?>) -> some View {
        modifier(RemoveFolderDialog(folder: folder))
    }
}
