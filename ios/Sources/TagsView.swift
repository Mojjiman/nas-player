import SwiftUI

/// Every tag of every video; tapping one plays the video from there.
struct TagsView: View {
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var store: TagStore
    @State private var search = ""
    @State private var renaming: TimeTag?
    @State private var missingSource = false

    private var videos: [TaggedVideo] {
        let sorted = store.library.videos.sorted { $0.updatedAt > $1.updatedAt }
        guard !search.isEmpty else { return sorted }
        return sorted.compactMap { video in
            if video.title.localizedCaseInsensitiveContains(search) { return video }
            var match = video
            match.tags = video.tags.filter { $0.name.localizedCaseInsensitiveContains(search) }
            return match.tags.isEmpty ? nil : match
        }
    }

    var body: some View {
        List {
            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            ForEach(videos) { video in
                Section(video.title) {
                    ForEach(video.tags) { tag in row(tag, in: video) }
                }
            }
        }
        .overlay {
            if store.library.videos.isEmpty {
                ContentUnavailableView(
                    "태그가 없습니다", systemImage: "bookmark",
                    description: Text("영상을 보다가 책갈피 버튼을 누르면 그 순간이 저장됩니다."))
            }
        }
        .searchable(text: $search, prompt: "태그나 영상 이름")
        .navigationTitle("시간 태그")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.library.videos.isEmpty {
                ShareLink(item: store.fileURL).accessibilityLabel("태그 파일 내보내기")
            }
        }
        .renameTagAlert($renaming)
        .alert("이 영상의 서버 주소가 설정에 없습니다.", isPresented: $missingSource) {}
    }

    private func row(_ tag: TimeTag, in video: TaggedVideo) -> some View {
        Button {
            if let item = settings.playItem(for: video, startMs: tag.ms) { play(item) } else { missingSource = true }
        } label: {
            HStack {
                Text(Clock.text(tag.ms)).monospacedDigit().foregroundStyle(.secondary)
                Text(tag.name.isEmpty ? "이름 없음" : tag.name)
                    .foregroundStyle(tag.name.isEmpty ? .secondary : .primary)
            }
        }
        .swipeActions {
            Button("삭제", role: .destructive) { store.change { $0.remove(tag.id) } }
            Button("이름") { renaming = tag }
        }
    }
}

private struct RenameTagAlert: ViewModifier {
    @Binding var tag: TimeTag?
    let done: () -> Void
    @EnvironmentObject private var store: TagStore
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("태그 이름", isPresented: Binding(get: { tag != nil }, set: { if !$0 { tag = nil } }), presenting: tag) { tag in
                TextField("이름", text: $name)
                Button("저장") {
                    store.change { $0.rename(tag.id, to: name) }
                    done()
                }
                Button("취소", role: .cancel) { done() }
            } message: { tag in
                Text(Clock.text(tag.ms))
            }
            .onChange(of: tag) { _, new in if let new { name = new.name } }
    }
}

extension View {
    func renameTagAlert(_ tag: Binding<TimeTag?>, done: @escaping () -> Void = {}) -> some View {
        modifier(RenameTagAlert(tag: tag, done: done))
    }
}

enum Clock {
    static func text(_ ms: Int32) -> String {
        let total = Int(max(0, ms)) / 1000
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}
