import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var playback: PlaybackSettings
    @EnvironmentObject private var watched: HistoryStore
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var backups: BackupStore
    @State private var isConnecting = false
    @State private var confirmsHistory = false
    @State private var confirmsThumbnails = false

    var body: some View {
        Form {
            Section {
                ForEach(settings.nas.connected) { server in
                    NavigationLink { NASServerView(serverID: server.id) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.host)
                                Text(summary(server)).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "externaldrive.connected.to.line.below")
                        }
                    }
                }
                Button("NAS 접속 추가", systemImage: "plus") { isConnecting = true }
                if settings.nas.folders.count > 1 {
                    NavigationLink { FolderOrderView() } label: { Label("폴더 순서", systemImage: "arrow.up.arrow.down") }
                }
            } header: {
                Text("NAS")
            }
            Section {
                NavigationLink { StashSettingsView() } label: { Label("Stash", systemImage: "film.stack") }
            }
            Section {
                Picker("기본 재생 속도", selection: $playback.rate) {
                    ForEach(AppConfig.rateChoices, id: \.self) { Text(PlaybackSettings.rateText($0)).tag($0) }
                }
                Picker("건너뛰기 간격", selection: $playback.skipSeconds) {
                    ForEach(AppConfig.skipSecondsChoices, id: \.self) { Text("\($0)초").tag($0) }
                }
                Picker("꾹 누르는 동안 속도", selection: $playback.holdRate) {
                    ForEach(AppConfig.holdRateChoices, id: \.self) { Text(PlaybackSettings.rateText($0)).tag($0) }
                }
                Toggle("보던 곳부터 이어보기", isOn: $playback.resumes)
                Toggle("끝나면 폴더의 다음 영상 재생", isOn: $playback.playsNext)
                Toggle("재생할 때 가로로 돌리기", isOn: $playback.turnsToLandscape)
                Toggle("화면 가득 채워서 시작", isOn: $playback.fillsScreen)
            } header: {
                Text("재생")
            } footer: {
                Text("""
                    화면 왼쪽이나 오른쪽을 연달아 누르면 건너뛰기 간격만큼 움직입니다.
                    화면 왼쪽 절반을 위아래로 밀면 밝기가 바뀝니다.
                    재생 화면의 메뉴에서 바꾼 속도와 화면은 그 영상에만 적용됩니다.
                    """)
            }
            Section {
                NavigationLink { BackupView() } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("백업")
                            Text(backupState).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "externaldrive.badge.timemachine")
                    }
                }
            }
            Section("저장한 것") {
                Button("시청 기록 지우기", role: .destructive) { confirmsHistory = true }
                    .disabled(watched.history.videos.isEmpty)
                    .confirmationDialog(
                        "시청 기록과 이어보기 위치를 모두 지웁니다. 시간 태그는 남습니다.",
                        isPresented: $confirmsHistory, titleVisibility: .visible
                    ) {
                        Button("지우기", role: .destructive) { watched.change { $0.videos = [] } }
                    }
                Button("썸네일 지우기", role: .destructive) { confirmsThumbnails = true }
                    .confirmationDialog(
                        "저장한 썸네일을 지웁니다. 목록을 열면 다시 만듭니다.",
                        isPresented: $confirmsThumbnails, titleVisibility: .visible
                    ) {
                        Button("지우기", role: .destructive) { thumbnails.removeAll() }
                    }
            }
            Section {
                NavigationLink { DiagnosticsView() } label: { Label("진단", systemImage: "stethoscope") }
            }
        }
        .navigationTitle("설정")
        .sheet(isPresented: $isConnecting) { NASFolderSheet(connects: true) }
    }

    private var backupState: String {
        if let problem = backups.problems.values.first { return problem }
        guard let last = backups.done.values.map(\.date).max() else { return "아직 백업하지 않음" }
        return "마지막 백업 " + last.formatted(.relative(presentation: .named))
    }

    private func summary(_ server: NASServer) -> String {
        let folders = "폴더 \(settings.nas.folders(on: server.id).count)개"
        return server.user.isEmpty ? folders : server.user + " · " + folders
    }
}
