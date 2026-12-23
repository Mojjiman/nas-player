import SwiftUI

/// One NAS: its account and its folders in the list.
struct NASServerView: View {
    let serverID: String
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var checker = ConnectionChecker()
    @State private var isChanging = false
    @State private var isAdding = false
    @State private var isLeaving = false
    @State private var editing: NASFolder?
    @State private var removing: NASFolder?

    private var server: NASServer? { settings.nas.server(serverID) }
    private var folders: [NASFolder] { settings.nas.folders(on: serverID) }

    var body: some View {
        Form {
            Section("접속") {
                LabeledContent("주소", value: server?.host ?? "")
                LabeledContent("계정", value: server.map { $0.user.isEmpty ? "없음" : $0.user } ?? "")
                Button("접속 정보 바꾸기", systemImage: "pencil") { isChanging = true }
            }
            Section {
                ForEach(folders) { folder in row(folder) }
                Button("폴더 추가", systemImage: "plus") { isAdding = true }
                if !folders.isEmpty {
                    Button("연결 확인", systemImage: "network") { checker.check(folders, settings) }
                        .disabled(checker.isRunning)
                }
            } header: {
                Text("폴더")
            } footer: {
                Text("여기에 있는 폴더만 폴더 탭에 나옵니다.")
            }
            Section {
                Button("NAS 접속 지우기", role: .destructive) { isLeaving = true }
                    .confirmationDialog("이 NAS 접속을 지울까요?", isPresented: $isLeaving, titleVisibility: .visible) {
                        Button("지우기", role: .destructive) {
                            settings.removeServer(serverID)
                            dismiss()
                        }
                    } message: {
                        Text("""
                            폴더 \(folders.count)개도 목록에서 빠집니다. NAS의 파일, 시간 태그, 시청 기록은 지워지지 않고, \
                            같은 주소로 다시 접속하면 이어집니다.
                            """)
                    }
            }
            if let error = settings.error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(server?.host ?? "NAS")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isChanging) {
            NASServerForm(server: server) { _, _ in isChanging = false }
        }
        .sheet(isPresented: $isAdding) { NASFolderSheet(serverID: serverID) }
        .sheet(item: $editing) { NASFolderForm(folder: $0) }
        .removeFolderDialog($removing)
    }

    private func row(_ folder: NASFolder) -> some View {
        Button { editing = folder } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).foregroundStyle(.primary)
                    Text(folder.path).font(.caption).foregroundStyle(.secondary)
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
            Button("빼기") { removing = folder }.tint(.red)
        }
    }
}

/// The order of all folders in the folder tab, whichever NAS they are on.
struct FolderOrderView: View {
    @EnvironmentObject private var settings: ServerSettings

    var body: some View {
        List {
            ForEach(settings.nas.folders) { folder in
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                    Text((settings.nas.server(folder.serverID)?.host ?? "") + folder.path)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onMove { settings.moveFolders(from: $0, to: $1) }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("폴더 순서")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Opens every folder once, one after the other.
final class ConnectionChecker: ObservableObject {
    @Published private(set) var results: [UUID: LoadState] = [:]
    @Published private(set) var isRunning = false
    private var loader: FolderLoader?

    func check(_ folders: [NASFolder], _ settings: ServerSettings) {
        guard !isRunning else { return }
        results = [:]
        isRunning = true
        next(folders[...], settings)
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
