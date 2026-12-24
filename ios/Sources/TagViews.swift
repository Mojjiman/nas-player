import SwiftUI

enum TagStyle {
    /// The one colour that means "tag", in lists and in the player.
    static let accent = Color.orange
    static let cardRadius: CGFloat = 14
}

extension AnyTransition {
    static func sliding(from edge: Edge, reduced: Bool) -> AnyTransition {
        reduced ? AnyTransition.opacity : AnyTransition.move(edge: edge).combined(with: .opacity)
    }
}

/// What the user is doing to a tag in a list.
struct TagEditing: Equatable {
    var renaming: TagMoment?
    /// Just deleted; can be undone for a moment.
    var deleted: TagMoment?
}

/// The picture of a tag; until there is one, that of the video.
struct TagPicture: View {
    let moment: TagMoment
    let item: PlayItem?
    /// Place in the list; the topmost picture is fetched first.
    var order = 0
    @Binding var picture: UIImage?
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var tagPictures: TagPictureStore

    private struct Request: Equatable {
        let id: UUID
        let round: Int
        let canGrab: Bool
    }

    var body: some View {
        let canGrab = item.map { thumbnails.knownLengthMs(of: $0) > 0 } ?? false
        Color(.secondarySystemFill)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    Image(systemName: "bookmark").foregroundStyle(.tertiary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: Request(id: moment.id, round: tagPictures.round, canGrab: canGrab)) { await load() }
    }

    private func load() async {
        if let saved = await tagPictures.picture(for: moment.id) {
            picture = saved
            return
        }
        guard let item else { return }
        if picture == nil { picture = await thumbnails.storedScene(for: item.source) }
        if let found = await tagPictures.grab(moment.tag, of: item, with: thumbnails, order: order) {
            picture = found
        } else if picture == nil, !Task.isCancelled {
            picture = await thumbnails.scene(for: item, order: order)
        }
    }
}

struct TimeBadge: View {
    let tag: TimeTag

    var body: some View {
        Text(tag.timeText)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.black.opacity(0.6), in: .capsule)
            .padding(8)
    }
}

/// A tag as a picture with its time; tapping it plays from there.
struct MomentCard: View {
    let moment: TagMoment
    var order = 0
    /// Where the video is not already named above the card.
    var showsVideo = false
    let play: (PlayItem) -> Void
    @Binding var editing: TagEditing
    @EnvironmentObject private var settings: ServerSettings
    @State private var picture: UIImage?

    var body: some View {
        let video = moment.video
        let item = settings.playItem(
            source: video.source, title: video.title, lengthMs: video.lengthMs, start: .at(ms: moment.tag.ms))
        Button { if let item { play(item) } } label: {
            VStack(alignment: .leading, spacing: 4) {
                TagPicture(moment: moment, item: item, order: order, picture: $picture)
                    .overlay(alignment: .bottomLeading) { TimeBadge(tag: moment.tag) }
                    .clipShape(.rect(cornerRadius: TagStyle.cardRadius))
                    .padding(.bottom, 2)
                if !moment.tag.name.isEmpty {
                    Text(moment.tag.name).font(.subheadline.weight(.medium)).lineLimit(2)
                }
                if showsVideo {
                    Text(VideoName(video.title).title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if item == nil {
                        Text(settings.missingConnection(of: video.source)).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .contextMenu {
            if let item {
                Button("여기부터 재생", systemImage: "play.fill") { play(item) }
                if let range = RangeRepeat(moment.tag) {
                    Button("구간 반복", systemImage: "repeat") {
                        var repeated = item
                        repeated.repeats = range
                        play(repeated)
                    }
                }
            }
            TagMenuItems(moment: moment, editing: $editing)
        } preview: {
            Color(.secondarySystemFill)
                .overlay { if let picture { Image(uiImage: picture).resizable().scaledToFill() } }
                .overlay(alignment: .bottomLeading) { TimeBadge(tag: moment.tag) }
                .frame(width: 320, height: 180)
        }
    }
}

struct CardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reducesMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

struct TagMenuItems: View {
    let moment: TagMoment
    /// Where the video is, while it plays.
    var positionMs: Int32?
    @Binding var editing: TagEditing
    @EnvironmentObject private var store: TagStore

    var body: some View {
        Button("이름 바꾸기", systemImage: "pencil") { editing.renaming = moment }
        if let positionMs, moment.tag.canEnd(atMs: positionMs) {
            Button("지금 시간까지 구간으로", systemImage: "arrow.right.to.line") {
                store.change { _ = $0.setEnd(moment.id, toMs: positionMs) }
            }
        }
        if moment.tag.endMs != nil {
            Button("구간 끝 지우기", systemImage: "bookmark") { store.change { _ = $0.setEnd(moment.id, toMs: nil) } }
        }
        Button("삭제", systemImage: "trash", role: .destructive) {
            store.change { $0.remove(moment.id) }
            editing.deleted = moment
        }
    }
}

struct ToastAction {
    let title: String
    let act: () -> Void
}

/// Floats over a screen for a moment and offers one or two things to do.
struct GlassToast<Picture: View>: View {
    let text: String
    let action: String
    var isEnabled = true
    let act: () -> Void
    var second: ToastAction?
    @ViewBuilder let picture: Picture

    var body: some View {
        HStack(spacing: 12) {
            picture
            Text(text).font(.subheadline.weight(.medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 0) {
                button(action, act).disabled(!isEnabled).opacity(isEnabled ? 1 : 0.4)
                if let second { button(second.title, second.act) }
            }
            .fixedSize()
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .contain)
    }

    private func button(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TagStyle.accent)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TagEditingViews: ViewModifier {
    @Binding var editing: TagEditing
    @EnvironmentObject private var store: TagStore
    @EnvironmentObject private var tagPictures: TagPictureStore
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing.renaming) { TagNameSheet(moment: $0) }
            .overlay(alignment: .bottom) {
                if let deleted = editing.deleted {
                    GlassToast(text: "\(Clock.text(deleted.tag.ms)) 태그를 지웠습니다", action: "되돌리기") {
                        store.change { $0.restore(deleted) }
                        editing.deleted = nil
                    } picture: {
                        Image(systemName: "trash").foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 12)
                    .transition(.sliding(from: .bottom, reduced: reducesMotion))
                }
            }
            .animation(.snappy, value: editing.deleted)
            .task(id: editing.deleted) {
                guard editing.deleted != nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.tagUndoTime))
                guard !Task.isCancelled else { return }
                editing.deleted = nil
                tagPictures.removeOrphans(keeping: store.library)
            }
    }
}

extension View {
    /// The sheet for naming a tag and the way back after deleting one.
    func tagEditing(_ editing: Binding<TagEditing>) -> some View {
        modifier(TagEditingViews(editing: editing))
    }
}

struct TagNameSheet: View {
    let moment: TagMoment
    @EnvironmentObject private var store: TagStore
    @EnvironmentObject private var settings: ServerSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var name = ""
    @State private var picture: UIImage?
    @FocusState private var isTyping: Bool

    private var item: PlayItem? {
        settings.playItem(source: moment.video.source, title: moment.video.title, lengthMs: moment.video.lengthMs)
    }

    var body: some View {
        // In landscape the keyboard leaves room for one row only.
        let layout = heightClass == .compact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            : AnyLayout(VStackLayout(spacing: 16))
        let common = store.library.commonNames(AppConfig.commonTagNames)
        NavigationStack {
            ScrollView {
                layout {
                    TagPicture(moment: moment, item: item, picture: $picture)
                        .overlay(alignment: .bottomLeading) { TimeBadge(tag: moment.tag) }
                        .clipShape(.rect(cornerRadius: TagStyle.cardRadius))
                        .frame(maxWidth: heightClass == .compact ? 160 : 260)
                    VStack(alignment: .leading, spacing: 14) {
                        TextField("이름", text: $name)
                            .font(.title3)
                            .focused($isTyping)
                            .submitLabel(.done)
                            .onSubmit { save(name) }
                            .padding(14)
                            .background(Color(.secondarySystemFill), in: .rect(cornerRadius: TagStyle.cardRadius))
                        if !common.isEmpty { names(common) }
                    }
                }
                .padding(16)
            }
            .navigationTitle("태그 이름")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { save(name) } }
            }
        }
        .tint(TagStyle.accent)
        .presentationDetents([.medium, .large])
        .onAppear {
            name = moment.tag.name
            isTyping = true
        }
    }

    private func names(_ common: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("자주 쓴 이름").font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(common, id: \.self) { name in
                        Button { save(name) } label: {
                            Text(name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TagStyle.accent)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(TagStyle.accent.opacity(0.15), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func save(_ name: String) {
        store.change { $0.rename(moment.id, to: name) }
        dismiss()
    }
}

/// The tags of the video being watched. Jumping keeps it open.
struct TagPanel: View {
    let moments: [TagMoment]
    let item: PlayItem
    let positionMs: Int32
    /// The tag whose stretch is being repeated.
    let repeatedID: UUID?
    let seek: (Int32) -> Void
    /// Begins or ends the repeating.
    let repeats: (TimeTag) -> Void
    let close: () -> Void
    @State private var editing = TagEditing()

    var body: some View {
        let tags = moments.map(\.tag)
        let current = tags.current(at: positionMs)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("태그").font(.headline)
                Text("\(tags.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).padding(.leading, 6)
                Spacer()
                jump("backward.end.fill", "이전 태그", to: tags.previous(before: positionMs))
                jump("forward.end.fill", "다음 태그", to: tags.next(after: positionMs))
                Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("태그 목록 닫기")
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .padding(.top, 6)
            ScrollViewReader { list in
                List {
                    ForEach(Array(moments.enumerated()), id: \.element.id) { order, moment in
                        TagPanelRow(
                            moment: moment, item: item, order: order, isCurrent: moment.id == current?.id,
                            isRepeated: moment.id == repeatedID, positionMs: positionMs, seek: seek, repeats: repeats,
                            editing: $editing)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .overlay {
                    if moments.isEmpty { Text("태그가 없습니다").font(.subheadline).foregroundStyle(.secondary) }
                }
                .onAppear { if let current { list.scrollTo(current.id, anchor: .center) } }
            }
        }
        .tagEditing($editing)
    }

    private func jump(_ symbol: String, _ label: String, to tag: TimeTag?) -> some View {
        Button { if let tag { seek(tag.ms) } } label: {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(tag == nil)
        .opacity(tag == nil ? 0.35 : 1)
        .accessibilityLabel(label)
    }
}

private struct TagPanelRow: View {
    let moment: TagMoment
    let item: PlayItem
    let order: Int
    let isCurrent: Bool
    let isRepeated: Bool
    let positionMs: Int32
    let seek: (Int32) -> Void
    let repeats: (TimeTag) -> Void
    @Binding var editing: TagEditing
    @EnvironmentObject private var store: TagStore
    @State private var picture: UIImage?

    var body: some View {
        Button { seek(moment.tag.ms) } label: {
            HStack(spacing: 12) {
                TagPicture(moment: moment, item: item, order: order, picture: $picture)
                    .frame(width: 104)
                    .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    if !moment.tag.name.isEmpty { Text(moment.tag.name).font(.subheadline.weight(.medium)).lineLimit(2) }
                    Text(moment.tag.timeText)
                        .font(.subheadline.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isCurrent ? AnyShapeStyle(TagStyle.accent) : AnyShapeStyle(.secondary))
                }
                Spacer(minLength: 0)
                if moment.tag.endMs != nil {
                    Button { repeats(moment.tag) } label: {
                        Image(systemName: "repeat")
                            .foregroundStyle(isRepeated ? AnyShapeStyle(TagStyle.accent) : AnyShapeStyle(.secondary))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isRepeated ? "구간 반복 끝내기" : "구간 반복")
                }
            }
            .padding(6)
            .background(isCurrent ? TagStyle.accent.opacity(0.18) : .clear, in: .rect(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityActions {
            if moment.tag.endMs != nil {
                Button(isRepeated ? "구간 반복 끝내기" : "구간 반복") { repeats(moment.tag) }
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions {
            Button("삭제", systemImage: "trash", role: .destructive) {
                store.change { $0.remove(moment.id) }
                editing.deleted = moment
            }
            Button("이름", systemImage: "pencil") { editing.renaming = moment }.tint(.gray)
        }
        .contextMenu { TagMenuItems(moment: moment, positionMs: positionMs, editing: $editing) }
    }
}
