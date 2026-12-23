import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("주소/공유폴더", text: $settings.smbAddress).keyboardType(.URL)
                    TextField("계정", text: $settings.smbUser)
                    SecureField("비밀번호", text: $settings.smbPassword)
                } header: {
                    Text("NAS 폴더 (SMB)")
                } footer: {
                    Text("예: 192.168.0.10/video")
                }
                Section {
                    TextField("https://…", text: $settings.stashAddress).keyboardType(.URL)
                    SecureField("API 키 (로그인을 켠 경우)", text: $settings.stashAPIKey)
                } header: {
                    Text("Stash")
                } footer: {
                    Text("API 키는 Stash 설정 → 보안에서 만듭니다. 비밀번호와 키는 이 iPhone의 Keychain에만 저장합니다.")
                }
                if let error = settings.error { Text(error).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("연결 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        settings.save()
                        if settings.error == nil { dismiss() }
                    }
                }
            }
        }
    }
}
