import MobileVLCKit
import SwiftUI

@main
struct NasPlayerApp: App {
    @StateObject private var settings = ServerSettings()
    @StateObject private var tags = TagStore()

    init() {
        VLCLibrary.shared().loggers = [VLCLogBridge()]
    }

    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(settings).environmentObject(tags)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var tags: TagStore
    @State private var showSettings = false
    @State private var playing: PlayItem?

    var body: some View {
        NavigationStack {
            List {
                Section("영상") {
                    if let root = settings.smbRoot {
                        NavigationLink {
                            FolderView(url: root, title: "NAS 폴더") { playing = $0 }
                        } label: {
                            Label("NAS 폴더", systemImage: "externaldrive.connected.to.line.below")
                        }
                    }
                    if let root = settings.stashRoot {
                        NavigationLink {
                            StashView(client: StashClient(root: root, apiKey: settings.stashAPIKey)) { playing = $0 }
                        } label: {
                            Label("Stash", systemImage: "film.stack")
                        }
                    }
                    if settings.smbRoot == nil, settings.stashRoot == nil {
                        Text("오른쪽 위 설정에서 NAS나 Stash 주소를 넣으세요.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    NavigationLink {
                        TagsView { playing = $0 }
                    } label: {
                        Label("시간 태그", systemImage: "bookmark").badge(tags.library.tagCount)
                    }
                }
                Section {
                    NavigationLink { DiagnosticsView() } label: { Label("진단", systemImage: "stethoscope") }
                }
            }
            .navigationTitle("NAS Player")
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("연결 설정")
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .fullScreenCover(item: $playing) { PlayerView(item: $0) }
    }
}
