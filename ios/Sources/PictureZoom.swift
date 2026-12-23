import CoreGraphics

/// Where the picture sits on the screen. Scale 1 shows all of it, as VLC draws it.
struct PictureZoom: Equatable {
    var scale: CGFloat = 1
    var offset = CGSize.zero

    var isFit: Bool { scale == 1 }
}

/// Zoom limits for one screen size and one picture shape. Plain numbers, so it can be tested without a phone.
struct PictureFrame: Equatable {
    var screen: CGSize
    /// Width divided by height; 0 while unknown.
    var aspect: CGFloat

    /// Size of the whole picture at scale 1.
    var fitted: CGSize {
        guard aspect > 0, screen.width > 0, screen.height > 0 else { return screen }
        let width = min(screen.width, screen.height * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    /// The scale that leaves no black bars.
    var fillScale: CGFloat {
        guard fitted.width > 0, fitted.height > 0 else { return 1 }
        return max(1, screen.width / fitted.width, screen.height / fitted.height)
    }

    /// How far the picture can move before its edge comes inside the screen.
    func reach(at scale: CGFloat) -> CGSize {
        CGSize(
            width: max(0, (fitted.width * scale - screen.width) / 2),
            height: max(0, (fitted.height * scale - screen.height) / 2))
    }

    func clamped(_ zoom: PictureZoom) -> PictureZoom {
        let scale = min(max(zoom.scale, 1), max(AppConfig.maxZoom, fillScale))
        let reach = self.reach(at: scale)
        return PictureZoom(
            scale: scale,
            offset: CGSize(
                width: min(max(zoom.offset.width, -reach.width), reach.width),
                height: min(max(zoom.offset.height, -reach.height), reach.height)))
    }

    /// Scales around `anchor` (screen coordinates), so the spot between the fingers stays there.
    func pinched(_ zoom: PictureZoom, by factor: CGFloat, at anchor: CGPoint, moved: CGSize) -> PictureZoom {
        let scale = clamped(PictureZoom(scale: zoom.scale * factor)).scale
        let change = scale / zoom.scale
        let x = anchor.x - screen.width / 2
        let y = anchor.y - screen.height / 2
        return clamped(PictureZoom(
            scale: scale,
            offset: CGSize(
                width: x - (x - zoom.offset.width) * change + moved.width,
                height: y - (y - zoom.offset.height) * change + moved.height)))
    }

    /// The part of the picture inside the screen, as shares of its width and height.
    func visible(_ zoom: PictureZoom) -> CGRect {
        let size = CGSize(width: fitted.width * zoom.scale, height: fitted.height * zoom.scale)
        guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let left = (screen.width - size.width) / 2 + zoom.offset.width
        let top = (screen.height - size.height) / 2 + zoom.offset.height
        let picture = CGRect(origin: CGPoint(x: left, y: top), size: size)
        let seen = picture.intersection(CGRect(origin: .zero, size: screen))
        return CGRect(
            x: (seen.minX - left) / size.width, y: (seen.minY - top) / size.height,
            width: seen.width / size.width, height: seen.height / size.height)
    }

    /// Called when the fingers leave the screen.
    func snapped(_ zoom: PictureZoom) -> PictureZoom {
        if abs(zoom.scale / fillScale - 1) < AppConfig.zoomSnap, fillScale > 1 + AppConfig.zoomSnap {
            return clamped(PictureZoom(scale: fillScale, offset: zoom.offset))
        }
        return zoom.scale < 1 + AppConfig.zoomSnap ? PictureZoom() : clamped(zoom)
    }
}
