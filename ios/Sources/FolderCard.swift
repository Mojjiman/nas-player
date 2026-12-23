import PhotosUI
import SwiftUI

/// A folder as a 16:9 picture with its name, like Infuse shows a series.
struct FolderCard: View {
    let folder: FolderEntry
    let order: Int
    let open: () -> Void
    let choosePicture: () -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var folderChoices: FolderChoiceStore
    @State private var picture: UIImage?

    private struct Request: Equatable {
        let path: String
        let choice: FolderChoice?
        let round: Int
    }

    private var path: String { folder.url.path }

    var body: some View {
        let choice = folderChoices.choice(for: path)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                Color(.secondarySystemFill)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let picture {
                            Image(uiImage: picture).resizable().scaledToFill()
                        } else {
                            Image(systemName: "folder.fill").font(.largeTitle).foregroundStyle(.tertiary)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                Label(folder.name, systemImage: "folder.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("폴더 그림 고르기", systemImage: "photo", action: choosePicture)
            if choice != nil {
                Button("자동으로 고르기", systemImage: "wand.and.stars") { folderChoices.choose(nil, for: path) }
            }
        }
        .task(id: Request(path: path, choice: choice, round: thumbnails.round)) { await load(choice) }
    }

    private func load(_ choice: FolderChoice?) async {
        let chosen: UIImage?
        switch choice {
        case .photo(let file):
            chosen = await folderChoices.photo(file)
        case .video(let path, let title):
            let item = settings.playItem(source: .smb(path: path), title: title, lengthMs: 0)
            if let item { chosen = await thumbnails.picture(for: item, order: order) } else { chosen = nil }
        case nil:
            chosen = nil
        }
        guard !Task.isCancelled else { return }
        if let chosen {
            picture = chosen
            return
        }
        // Also when the chosen video is gone; the choice itself stays.
        await thumbnails.folderPicture(for: folder, settings: settings, order: order) { next in
            if !Task.isCancelled { picture = next }
        }
    }
}

/// Opened by a long press on a folder.
struct FolderPictureSheet: View {
    let folder: FolderEntry
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var folderChoices: FolderChoiceStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var loader = FolderLoader()
    @State private var photo: PhotosPickerItem?
    @State private var photoFailed = false

    private var path: String { folder.url.path }
    private var videos: [FolderEntry] { NewestFirst.sorted(loader.entries.filter { !$0.isFolder }, name: \.name) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            Label("사진에서 고르기", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                        }
                        Button {
                            folderChoices.choose(nil, for: path)
                            dismiss()
                        } label: {
                            Label("자동으로 고르기", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.glass)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    if case .failed(let message) = loader.state {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if loader.state == .loading { ProgressView() }
                    if loader.state == .loaded, videos.isEmpty {
                        Text("이 폴더에 바로 들어 있는 영상이 없습니다.").foregroundStyle(.secondary)
                    }
                    grid
                }
                .padding()
            }
            .navigationTitle(folder.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
            }
        }
        .onAppear { loader.load(folder.url, options: settings.smbOptions) }
        .onChange(of: photo) { _, new in
            guard let new else { return }
            Task { await use(new) }
        }
        .alert("이 사진은 쓸 수 없습니다.", isPresented: $photoFailed) {}
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AppConfig.folderSheetCardWidth), spacing: 12)], spacing: 16) {
            ForEach(Array(videos.enumerated()), id: \.element.id) { order, video in
                Button {
                    folderChoices.choose(.video(path: video.url.path, title: video.name), for: path)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        VideoThumbnail(item: video.playItem(options: settings.smbOptions), order: order)
                        Text(video.name).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func use(_ item: PhotosPickerItem) async {
        do {
            if let data = try await item.loadTransferable(type: Data.self),
               await folderChoices.choosePhoto(data, for: path) {
                dismiss()
                return
            }
        } catch {
            AppLog.shared.add("사진을 가져오지 못했습니다: \(error.localizedDescription)")
        }
        photo = nil
        photoFailed = true
    }
}
