import SwiftUI

struct HomeView: View {
    let play: (PlayItem) -> Void
    let openSettings: () -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var tags: TagStore
    @EnvironmentObject private var watched: HistoryStore

    private var unfinished: [WatchedVideo] {
        Array(watched.history.unfinished.prefix(AppConfig.homeRowLimit))
    }

    /// The rest of what was opened: a video shown under "이어보기" is not repeated.
    private var recent: [WatchedVideo] {
        Array(watched.history.videos.filter { $0.resumeMs == nil }.prefix(AppConfig.homeRowLimit))
    }

    private var tagged: [TaggedVideo] {
        Array(tags.library.videos.sorted { $0.updatedAt > $1.updatedAt }.prefix(AppConfig.homeRowLimit))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !unfinished.isEmpty { shelf("이어보기", unfinished, width: 280) }
                if !tagged.isEmpty { taggedSection }
                if !recent.isEmpty { shelf("최근에 연 영상", recent, width: 200) }
            }
            .padding(.vertical)
        }
        .overlay { if unfinished.isEmpty, tagged.isEmpty, recent.isEmpty { emptyNote } }
        .navigationTitle("홈")
    }

    @ViewBuilder private var emptyNote: some View {
        if settings.hasNoSource {
            ContentUnavailableView {
                Label("연결된 서버가 없습니다", systemImage: "externaldrive.badge.questionmark")
            } description: {
                Text("설정에서 NAS나 Stash 주소를 넣으세요.")
            } actions: {
                Button("설정 열기", action: openSettings).buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView(
                "아직 본 영상이 없습니다", systemImage: "play.rectangle",
                description: Text("폴더에서 영상을 열면 여기에 나옵니다."))
        }
    }

    private func shelf(_ title: String, _ videos: [WatchedVideo], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(videos) { video in card(video).frame(width: width) }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder private func card(_ video: WatchedVideo) -> some View {
        if let item = settings.playItem(source: video.source, title: video.title, lengthMs: video.lengthMs) {
            Button { play(item) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    VideoThumbnail(item: item)
                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if let resumeMs = video.resumeMs {
                        Text("\(Clock.text(resumeMs))부터").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { WatchedVideoMenu(item: item, play: play) }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MissingVideo()
                missingText(video.title, video.source)
            }
            .contextMenu {
                Button("시청 기록에서 지우기", systemImage: "trash", role: .destructive) {
                    watched.change { $0.remove(video.source) }
                }
            }
        }
    }

    private func missingText(_ title: String, _ source: VideoSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(settings.missingConnection(of: source)).font(.caption).foregroundStyle(.orange)
        }
    }

    private var taggedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("최근 태그").font(.title2.bold()).padding(.horizontal)
            ForEach(tagged) { video in
                if let item = settings.playItem(source: video.source, title: video.title, lengthMs: video.lengthMs) {
                    taggedRow(video, item)
                } else {
                    HStack(spacing: 12) {
                        MissingVideo().frame(width: 128)
                        missingText(video.title, video.source)
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private func taggedRow(_ video: TaggedVideo, _ item: PlayItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { play(item) } label: {
                HStack(spacing: 12) {
                    VideoThumbnail(item: item).frame(width: 128)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                        Text("태그 \(video.tags.count)개").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(video.tags) { tag in
                        Button {
                            var tagged = item
                            tagged.start = .at(ms: tag.ms)
                            play(tagged)
                        } label: {
                            TagLabel(tag: tag)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.bottom, 4)
    }
}
