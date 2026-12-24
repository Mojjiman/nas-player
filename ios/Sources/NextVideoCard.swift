import SwiftUI

/// Shown when a video is over: the next one starts by itself unless the user says no.
struct NextVideoCard: View {
    let item: PlayItem
    let play: () -> Void
    let cancel: () -> Void
    @State private var secondsLeft = AppConfig.nextVideoDelay

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VideoThumbnail(item: item).tint(.blue).frame(width: 140)
                VStack(alignment: .leading, spacing: 4) {
                    Text("다음 영상 · \(secondsLeft)초")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(VideoName(item.title).title).font(.subheadline.weight(.medium)).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                button("취소", action: cancel).buttonStyle(.glass)
                button("바로 재생", action: play).buttonStyle(.glassProminent).tint(.blue)
            }
        }
        .padding(14)
        .frame(width: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .contentShape(.rect(cornerRadius: 24))
        .task {
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                secondsLeft -= 1
            }
            play()
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 32) }
    }
}
