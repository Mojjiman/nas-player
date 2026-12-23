import SwiftUI

/// 16:9 picture of a video with its length and how far it was watched.
struct VideoThumbnail: View {
    let item: PlayItem
    var showsLength = true
    /// Place in the list; the topmost picture is fetched first.
    var order = 0
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var watched: HistoryStore
    @State private var picture: UIImage?

    private struct Request: Equatable {
        let source: VideoSource
        let round: Int
    }

    private var lengthMs: Int32 {
        item.knownLengthMs > 0 ? item.knownLengthMs : thumbnails.lengthMs(for: item.source)
    }

    var body: some View {
        let progress = watched.history.video(for: item.source)?.progress ?? 0
        Color(.secondarySystemFill)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").font(.title2).foregroundStyle(.tertiary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsLength, lengthMs > 0 {
                    Text(Clock.text(lengthMs))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.65), in: .rect(cornerRadius: 5))
                        .padding(6)
                        .padding(.bottom, progress > 0 ? 4 : 0)
                }
            }
            .overlay(alignment: .bottom) {
                if progress > 0 {
                    GeometryReader { area in
                        Rectangle().fill(.black.opacity(0.5))
                        Rectangle().fill(.tint).frame(width: area.size.width * progress)
                    }
                    .frame(height: 4)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityHidden(true)
            .task(id: Request(source: item.source, round: thumbnails.round)) {
                let next = await thumbnails.picture(for: item, order: order)
                guard !Task.isCancelled else { return }
                picture = next ?? picture
                await thumbnails.measureLength(of: item, order: order)
            }
    }
}

struct VideoRow: View {
    let item: PlayItem
    var detail: String?
    var order = 0
    let play: (PlayItem) -> Void

    var body: some View {
        Button { play(item) } label: {
            HStack(spacing: 12) {
                VideoThumbnail(item: item, order: order).frame(width: 140)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(3)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { WatchedVideoMenu(item: item, play: play) }
    }
}

/// Long press on a video in a list.
struct WatchedVideoMenu: View {
    let item: PlayItem
    let play: (PlayItem) -> Void
    @EnvironmentObject private var watched: HistoryStore
    @EnvironmentObject private var folderChoices: FolderChoiceStore

    var body: some View {
        Button("처음부터 재생", systemImage: "arrow.counterclockwise") {
            var fromStart = item
            fromStart.start = .beginning
            play(fromStart)
        }
        if case .smb(let path, _) = item.source {
            Button("폴더 그림으로 쓰기", systemImage: "photo") {
                let parent = FolderEntry(
                    url: item.url.deletingLastPathComponent(), name: "", isFolder: true, serverID: item.source.serverID)
                folderChoices.choose(.video(path: path, title: item.title), for: parent.folderKey)
            }
        }
        if watched.history.video(for: item.source) != nil {
            Button("시청 기록에서 지우기", systemImage: "trash", role: .destructive) {
                watched.change { $0.remove(item.source) }
            }
        }
    }
}

struct TagLabel: View {
    let tag: TimeTag

    var body: some View {
        HStack(spacing: 6) {
            Text(Clock.text(tag.ms)).monospacedDigit()
            if !tag.name.isEmpty { Text(tag.name).bold() }
        }
        .font(.footnote)
    }
}

/// Takes the place of a video whose server is no longer set up.
struct MissingVideo: View {
    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { Image(systemName: "externaldrive.badge.xmark").font(.title2).foregroundStyle(.tertiary) }
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}
