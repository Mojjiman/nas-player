import Photos
import UIKit

/// Puts what is on the screen into the photo library.
enum SceneSaver {
    enum Outcome {
        case saved, denied, failed

        var text: String {
            switch self {
            case .saved: return "사진 앱에 저장했습니다"
            case .denied: return "설정 앱에서 사진 추가를 허용해 주세요"
            case .failed: return "지금은 저장할 수 없습니다"
            }
        }

        var symbol: String { self == .saved ? "checkmark" : "exclamationmark.triangle" }
    }

    /// `visible` is the part to keep, as shares of the picture, and `aspect` the shape of the whole picture.
    @MainActor static func save(from model: PlayerModel, visible: CGRect, aspect: CGFloat) async -> Outcome {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("scene-\(UUID().uuidString).png")
        // First the picture: the question about the permission would let the video run on.
        guard await model.saveSnapshot(to: file, width: 0) else {
            AppLog.shared.add("화면 저장: 지금은 그림이 없음")
            return .failed
        }
        defer { remove(file) }
        let path = file.path
        let cut = await Task.detached { UIImage(contentsOfFile: path).flatMap { SceneSaver.crop($0, to: visible, aspect: aspect) } }.value
        guard let cut else {
            AppLog.shared.add("화면 저장: 그림을 풀지 못했습니다.")
            return .failed
        }
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard permission == .authorized || permission == .limited else { return .denied }
        do {
            try await add(cut)
            return .saved
        } catch {
            AppLog.shared.add("화면 저장 오류: \(error.localizedDescription)")
            return .failed
        }
    }

    /// Not on the main actor: Photos runs the changes on a queue of its own.
    private nonisolated static func add(_ picture: UIImage) async throws {
        try await PHPhotoLibrary.shared().performChanges { _ = PHAssetCreationRequest.creationRequestForAsset(from: picture) }
    }

    private static func remove(_ file: URL) {
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            AppLog.shared.add("임시 그림을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    private nonisolated static func crop(_ picture: UIImage, to visible: CGRect, aspect: CGFloat) -> UIImage? {
        guard let pixels = picture.cgImage, visible.width > 0, visible.height > 0 else { return nil }
        let width = CGFloat(pixels.width), height = CGFloat(pixels.height)
        // The shape chosen in the menu can be another one than that of the file.
        let stretch = aspect > 0 ? aspect / (width / height) : 1
        var size = CGSize(width: width * stretch * visible.width, height: height * visible.height)
        // Deeply zoomed only a few pixels are left.
        let growth = max(1, AppConfig.sceneLeastWidth / size.width)
        size = CGSize(width: (size.width * growth).rounded(), height: (size.height * growth).rounded())
        let whole = CGSize(width: size.width / visible.width, height: size.height / visible.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            picture.draw(in: CGRect(
                x: -visible.minX * whole.width, y: -visible.minY * whole.height, width: whole.width, height: whole.height))
        }
    }
}
