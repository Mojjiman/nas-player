import SwiftUI

struct StashSettingsView: View {
    @EnvironmentObject private var settings: ServerSettings

    var body: some View {
        Form {
            Section {
                TextField("https://…", text: $settings.stashAddress).keyboardType(.URL)
                SecureField("API 키 (로그인을 켠 경우)", text: $settings.stashAPIKey)
                Button("Stash 설정 저장") { settings.saveStash() }
            } footer: {
                Text("API 키는 Stash 설정 → 보안에서 만듭니다. 키는 이 iPhone의 Keychain에만 저장합니다.")
            }
            if let error = settings.error { Text(error).foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Stash")
        .navigationBarTitleDisplayMode(.inline)
    }
}
