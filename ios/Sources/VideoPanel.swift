import SwiftUI

/// The other videos in the folder of the one being watched. Tapping one plays it instead.
struct VideoPanel: View {
    @ObservedObject var folder: FolderLoader
    let item: PlayItem
    let play: (PlayItem) -> Void
    let close: () -> Void
    @EnvironmentObject private var playback: PlaybackSettings
    @EnvironmentObject private var watched: HistoryStore
    /// In the chosen order. Kept: the player draws this again with every change of the time, and a video must
    /// not disappear from the list while it is being looked at.
    @State private var entries: [FolderEntry] = []

    private var folderURL: URL { item.url.deletingLastPathComponent() }

    private func arrange() {
        entries = playback.listRules.arranged(folder.entries, history: watched.history, current: item.source)
    }

    var body: some View {
        let videos = entries.map { $0.playItem(options: item.options) }
        let current = videos.firstIndex { $0.source == item.source }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(folderURL.lastPathComponent).font(.headline).lineLimit(1)
                Text("\(videos.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).padding(.leading, 6)
                Spacer(minLength: 8)
                step("backward.end.fill", "이전 영상", to: current.map { $0 - 1 }, of: videos)
                step("forward.end.fill", "다음 영상", to: current.map { $0 + 1 }, of: videos)
                VideoListMenu()
                Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("영상 목록 닫기")
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .padding(.top, 6)
            ScrollViewReader { list in
                List {
                    ForEach(Array(videos.enumerated()), id: \.element.source) { place, video in
                        VideoPanelRow(
                            item: video, order: abs(place - (current ?? 0)), isCurrent: place == current,
                            choose: { if place == current { close() } else { play(video) } })
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .overlay { state(isEmpty: videos.isEmpty) }
                .onAppear { list.scrollTo(item.source, anchor: .center) }
                .onChange(of: entries) { list.scrollTo(item.source, anchor: .center) }
            }
        }
        .onAppear {
            if folder.isLoaded(folderURL) { arrange() } else { load() }
        }
        .onChange(of: folder.state) { _, state in
            if state == .loaded { arrange() }
        }
        .onChange(of: playback.listRules) { arrange() }
    }

    private func load() { folder.load(folderURL, serverID: item.source.serverID, options: item.options) }

    @ViewBuilder private func state(isEmpty: Bool) -> some View {
        switch folder.state {
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("다시 시도", action: load).buttonStyle(.glass)
            }
            .padding()
        case .loaded:
            if isEmpty { Text("다른 영상이 없습니다").font(.subheadline).foregroundStyle(.secondary) }
        case .idle, .loading:
            ProgressView()
        }
    }

    private func step(_ symbol: String, _ label: String, to place: Int?, of videos: [PlayItem]) -> some View {
        let video = place.flatMap { videos.indices.contains($0) ? videos[$0] : nil }
        return Button { if let video { play(video) } } label: {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(video == nil)
        .opacity(video == nil ? 0.35 : 1)
        .accessibilityLabel(label)
    }
}

private struct VideoPanelRow: View {
    let item: PlayItem
    let order: Int
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        let name = VideoName(item.title)
        Button(action: choose) {
            HStack(spacing: 12) {
                VideoThumbnail(item: item, order: order)
                    // The player's white tint would hide how far it was watched.
                    .tint(.blue)
                    .frame(width: 120)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    if isCurrent {
                        Label("재생 중", systemImage: "play.fill").font(.caption.weight(.semibold))
                    } else if let detail = name.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .background(.white.opacity(isCurrent ? 0.18 : 0), in: .rect(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}
