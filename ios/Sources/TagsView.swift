import SwiftUI

/// Every tag of every video, as pictures.
struct TagsView: View {
    private enum Arrangement: String, CaseIterable {
        case videos = "영상별"
        case moments = "모든 순간"
    }

    let play: (PlayItem) -> Void
    let openFolders: () -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var store: TagStore
    @AppStorage("tagLayout") private var arrangement = Arrangement.videos
    @AppStorage("tagOrder") private var order = TagOrder.newest
    @State private var search = ""
    @State private var editing = TagEditing()
    @State private var width: CGFloat = 0

    private var isEmpty: Bool { store.library.videos.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(.horizontal, 16)
                }
                switch arrangement {
                case .videos: groups
                case .moments: grid
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !isEmpty {
                Picker("보기", selection: $arrangement.animation(.snappy)) {
                    ForEach(Arrangement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(4)
                .glassEffect(.regular, in: .capsule)
                .frame(maxWidth: 360)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
        }
        .overlay {
            if isEmpty {
                ContentUnavailableView {
                    Label("태그가 없습니다", systemImage: "bookmark")
                } description: {
                    Text("영상을 보다가 책갈피 버튼을 누르면 그 순간이 그림으로 저장됩니다.")
                } actions: {
                    Button("폴더 열기", action: openFolders).buttonStyle(.glassProminent)
                }
            } else if !search.isEmpty, store.library.moments(order, search: search).isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: "태그나 영상 이름")
        .navigationTitle("태그")
        .toolbar {
            if !isEmpty {
                Menu("정렬과 내보내기", systemImage: "arrow.up.arrow.down") {
                    Picker("정렬", selection: $order.animation(.snappy)) {
                        ForEach(TagOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                    ShareLink(item: store.fileURL) { Label("태그 파일 내보내기", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .tagEditing($editing)
    }

    private var grid: some View {
        LazyVGrid(columns: FolderGrid.columns(width: width), alignment: .leading, spacing: FolderGrid.rowSpacing) {
            ForEach(Array(store.library.moments(order, search: search).enumerated()), id: \.element.id) { place, moment in
                MomentCard(moment: moment, order: place, showsVideo: true, play: play, editing: $editing)
            }
        }
        .padding(.horizontal, 16)
    }

    private var groups: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            ForEach(Array(store.library.groups(order, search: search).enumerated()), id: \.element.id) { place, group in
                VStack(alignment: .leading, spacing: 12) {
                    header(group, place)
                    MomentShelf(moments: group.moments, order: place, play: play, editing: $editing)
                }
            }
        }
    }

    @ViewBuilder private func header(_ group: TagGroup, _ place: Int) -> some View {
        let video = group.video
        let name = VideoName(video.title)
        let item = settings.playItem(source: video.source, title: video.title, lengthMs: video.lengthMs)
        let label = HStack(spacing: 12) {
            if let item {
                VideoThumbnail(item: item, showsLength: false, order: place).frame(width: 96)
            } else {
                MissingVideo().frame(width: 96)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                if let detail = name.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                if item == nil {
                    Text(settings.missingConnection(of: video.source)).font(.caption).foregroundStyle(.orange)
                } else {
                    Text("태그 \(group.moments.count)개").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 16)
        if let item {
            Button { play(item) } label: { label }
                .buttonStyle(CardPressStyle())
                .contextMenu { WatchedVideoMenu(item: item, play: play) }
        } else {
            label
        }
    }
}

/// Tags side by side.
struct MomentShelf: View {
    let moments: [TagMoment]
    /// Place of the shelf on its page.
    var order = 0
    var showsVideo = false
    let play: (PlayItem) -> Void
    @Binding var editing: TagEditing

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(moments) { moment in
                    MomentCard(moment: moment, order: order, showsVideo: showsVideo, play: play, editing: $editing)
                        .frame(width: AppConfig.tagCardWidth)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

enum Clock {
    static func text(_ ms: Int32) -> String {
        let total = Int(max(0, ms)) / 1000
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}
