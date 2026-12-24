import MobileVLCKit
import SwiftUI

@main
struct NasPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = ServerSettings()
    @StateObject private var playback = PlaybackSettings()
    @StateObject private var tags = TagStore()
    @StateObject private var watched = HistoryStore()
    @StateObject private var thumbnails = ThumbnailStore()
    @StateObject private var folderChoices = FolderChoiceStore()
    @StateObject private var tagPictures = TagPictureStore()
    @StateObject private var newVideos = NewVideoStore()

    init() {
        VLCLibrary.shared().loggers = [VLCLogBridge()]
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(playback)
                .environmentObject(tags)
                .environmentObject(watched)
                .environmentObject(thumbnails)
                .environmentObject(folderChoices)
                .environmentObject(tagPictures)
                .environmentObject(newVideos)
        }
    }
}

struct RootView: View {
    private enum Page { case home, folders, tags, settings }

    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var tags: TagStore
    @EnvironmentObject private var tagPictures: TagPictureStore
    @State private var page = Page.home
    @State private var playing: PlayItem?

    var body: some View {
        TabView(selection: $page) {
            Tab("홈", systemImage: "house.fill", value: Page.home) {
                NavigationStack { HomeView(play: play) { page = .settings } }
            }
            Tab("폴더", systemImage: "folder.fill", value: Page.folders) {
                NavigationStack { SourcesView(play: play) }
            }
            Tab("태그", systemImage: "bookmark.fill", value: Page.tags) {
                NavigationStack { TagsView(play: play) { page = .folders } }
            }
            Tab("설정", systemImage: "gearshape.fill", value: Page.settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // Pictures of tags whose file could not be read are not orphans.
        .task { if tags.error == nil { tagPictures.removeOrphans(keeping: tags.library) } }
        .fullScreenCover(item: $playing) { PlayerScreen(first: $0) }
        // The network belongs to the video while one plays.
        .onChange(of: playing == nil) { _, isIdle in
            thumbnails.leavesLengths = !isIdle
            thumbnails.isPaused = !isIdle
        }
    }

    private func play(_ item: PlayItem) { playing = item }
}
