import SwiftUI

/// Address and account of a NAS. Tries them out before saving.
struct NASServerForm: View {
    /// nil adds a new one.
    let server: NASServer?
    /// Gets the server's id and the path, if a whole address was pasted. Closes the form.
    let saved: (_ serverID: String, _ path: String) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var loader = FolderLoader()
    @State private var host = ""
    @State private var user = ""
    @State private var password = ""
    @State private var isFilled = false
    /// The fields are still the ones that did not work.
    @State private var hasFailed = false

    private var address: SMBAddress? { SMBAddress(host) }

    private var isTaken: Bool {
        guard let address, let known = settings.nas.server(host: address.host) else { return false }
        return known.id != server?.id
    }

    private var isTrying: Bool { loader.state == .loading }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("주소", text: $host).keyboardType(.URL)
                    TextField("계정", text: $user)
                    SecureField("비밀번호", text: $password)
                } footer: {
                    if isTaken {
                        Text("이미 접속한 NAS입니다. 계정은 설정에서 그 NAS를 눌러 바꾸세요.")
                    } else {
                        Text("주소 예: 192.168.0.10\n비밀번호는 이 iPhone의 Keychain에만 저장합니다.")
                    }
                }
                if isTrying {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("접속해 보는 중")
                    }
                }
                if hasFailed, case .failed(let message) = loader.state {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Button("그래도 저장", action: save)
                    } footer: {
                        Text("공유 폴더 목록을 주지 않는 NAS도 있습니다. 그때는 저장한 뒤에 폴더 이름을 직접 넣으세요.")
                    }
                }
                if let error = settings.error { Text(error).foregroundStyle(.red) }
            }
            .disabled(isTrying)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(server == nil ? "NAS 접속" : "접속 정보")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(server == nil ? "접속" : "저장", action: tryOut)
                        .disabled(address == nil || isTaken || isTrying)
                }
            }
        }
        .onAppear(perform: fill)
        .onChange(of: [host, user, password]) { hasFailed = false }
        .onChange(of: loader.state) { _, state in
            if state == .loaded { save() }
            if case .failed = state { hasFailed = true }
        }
    }

    private func fill() {
        guard !isFilled else { return }
        isFilled = true
        settings.error = nil
        guard let server else { return }
        host = server.host
        user = server.user
        password = settings.password(serverID: server.id)
    }

    private func tryOut() {
        guard var root = address else { return }
        root.path = "/"
        guard let url = root.url else {
            settings.error = "이 주소는 쓸 수 없습니다."
            return
        }
        settings.error = nil
        hasFailed = false
        loader.load(url, serverID: "", options: ServerSettings.smbOptions(user: user, password: password))
    }

    private func save() {
        guard let address,
              let id = settings.saveServer(server?.id, host: address.host, user: user, password: password) else { return }
        saved(id, address.path)
    }
}
