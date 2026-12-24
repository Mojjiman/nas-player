import MobileVLCKit

extension VLCMediaPlayer {
    /// Stopping waits for whatever the player is stuck in, and so does every question to it until then.
    /// So it is stopped elsewhere, and nobody may ask it anything after this.
    ///
    /// The last one to let go of a player also waits for it. On the main thread that froze the app for good: a new
    /// player needs the main thread to get its picture on the screen. A player that never stops is therefore kept.
    func retire(then done: @escaping () -> Void = {}) {
        delegate = nil
        // VLC does not hold on to the view it draws into.
        let canvas = drawable
        DispatchQueue.global(qos: .utility).async {
            self.stopAndWait()
            DispatchQueue.main.async {
                self.drawable = nil
                withExtendedLifetime(canvas) {}
                done()
            }
        }
    }

    private func stopAndWait() {
        // VLCKit has this in all its versions, but not in a public header.
        let handle = Selector(("libVLCMediaPlayer"))
        guard responds(to: handle), let player = perform(handle)?.toOpaque() else { return stop() }
        libvlc_media_player_stop(player)
    }
}
