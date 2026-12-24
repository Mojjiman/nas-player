import Foundation

enum AppConfig {
    static let keychainService = "local.nasplayer.secrets"
    static let maxLogLines = 500
    static let visibleLogLines = 200
    static let logFileName = "log.txt"
    static let folderParseTimeoutMilliseconds: Int32 = 20_000
    /// VLC already leaves out pictures and subtitles; recorders also leave logs beside the videos.
    static let hiddenFileExtensions: Set<String> = ["log"]
    /// Left out of the titles shown.
    static let videoExtensions: Set<String> = [
        "ts", "m2ts", "mts", "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "asf", "flv", "mpg", "mpeg", "vob", "3gp",
    ]
    /// VLC plays only after reading this much, at the start and after every jump. Gaps in the network are
    /// covered by the read-ahead below, and VLC raises this by itself when data comes too late.
    static let networkCachingMilliseconds = 500
    /// VLC's read-ahead (stream filter "prefetch"), in KiB: about 35 s of a 7.4 Mbit/s recording.
    static let readAheadKiB = 32_768
    /// For short looks into a file. VLC never makes the buffer smaller than one read, so that is set too.
    static let shortReadOptions = ["prefetch-buffer-size": 2048, "prefetch-read-size": 262_144]

    /// Playback is stuck when neither the time moves nor data arrives for this long.
    static let stallTime: TimeInterval = 6
    /// VLC pauses a moment after it was asked to; only then the sound can be turned off.
    static let soundOffDelay: TimeInterval = 0.5
    static let stallOpenTime: TimeInterval = 15
    /// The pictures go on but no sound has been played for this long.
    static let silenceTime: TimeInterval = 3
    /// How long VLC may take to pause before its sound is started again.
    static let revivePatience: TimeInterval = 2
    static let stallSampleGap: TimeInterval = 4
    /// From here on the waiting is shown, and everything else that reads from the NAS gives way.
    static let stallShownAfter: TimeInterval = 2
    /// Waits before opening the video again; after the last one it is up to the user.
    static let stallRetryGaps: [TimeInterval] = [0, 2, 5, 10]
    /// Playing this long makes up for earlier retries.
    static let stallForgivenAfter = 60
    static let brokenOffMs = 10_000.0
    static let stashPageSize = 50
    static let stashTimeout: TimeInterval = 15
    /// Not 1.0: too close to the end there is nothing left to play and no time arrives.
    static let lengthProbePositions = [0.99, 0.9]
    static let lengthProbeAfterMs: Int32 = 1500
    static let lengthProbeTimeout: TimeInterval = 8
    /// Time reports sooner than this after a jump can still be from before it.
    static let seekSettleTime: TimeInterval = 0.15
    static let seekToleranceMs: Int32 = 2000
    /// A finger that rests this long during a drag lets the video itself go there already.
    static let holdDelay: TimeInterval = 0.25
    /// With the quick pictures of `ScrubReader` a drag has many short rests, and each would cost a jump.
    static let holdDelayWhileReading: TimeInterval = 0.6
    /// Letting go this close to where the video already waits only starts it.
    static let holdToleranceMs: Int32 = 300
    /// A picture of the new place covers the video until its own is there, but not longer than this.
    static let coverPatience: TimeInterval = 1.5
    /// How far from the asked place that picture may be.
    static let coverToleranceMs: Int32 = 1500
    static let seekTries = 5
    static let statsInterval: TimeInterval = 1
    static let tagFileName = "tags.json"
    static let tagPicturesFolderName = "tag-pictures"
    static let tagPictureWidth: CGFloat = 640
    static let tagPicturesInMemory = 60
    /// Right after a jump the picture on the screen can still be from before it.
    static let tagPictureSettleTime: TimeInterval = 0.8
    /// VLC reports times a little apart, so a jump to a tag can seem to stop just before it.
    static let tagReachedMs: Int32 = 1500
    static let tagBackMs: Int32 = 3000
    static let tagToastTime: TimeInterval = 5
    /// Further away from a repeated stretch than this the user has gone somewhere else.
    static let repeatEarlyMs: Int32 = 20_000
    static let repeatLateMs: Int32 = 5_000
    /// So long the exact place of a tag is looked for; after that its time has to do.
    static let tagKeyPatience: TimeInterval = 1.5
    static let tagJumpNoteTime: TimeInterval = 1.5
    static let tagUndoTime: TimeInterval = 5
    static let commonTagNames = 8
    static let tagCardWidth: CGFloat = 200
    static let tagPanelWidth: CGFloat = 320
    /// Scrubbing this close to a mark (in points) shows the tag's name.
    static let tagMarkReach: CGFloat = 8
    static let controlsHideDelay: TimeInterval = 4

    static let defaultSkipSeconds = 10
    /// SF Symbols has a numbered arrow for each of these.
    static let skipSecondsChoices = [5, 10, 15, 30, 60]
    static let rateChoices = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    /// Playing speed while a finger rests on the picture.
    static let defaultHoldRate = 2.0
    static let holdRateChoices = [1.5, 2, 2.5, 3, 4]
    /// Longer than a slow swipe needs to get going.
    static let holdPressTime: TimeInterval = 0.45
    /// Tapping twice within this share of the width from the left or right edge skips; between them it zooms.
    static let tapSideShare = 0.35
    /// Each further tap within this time skips once more.
    static let tapSeriesGap: TimeInterval = 0.8
    /// Swiping on the picture: up to the slow speed (points per second) one screen width is `swipeSlowMs`,
    /// from the fast speed on it is this share of the video, but at least `swipeFastLeastMs`.
    static let swipeSlowSpeed = 100.0
    static let swipeFastSpeed = 1500.0
    static let swipeSlowMs = 60_000.0
    static let swipeFastShare = 0.5
    static let swipeFastLeastMs = 180_000.0
    static let swipeSmoothing: TimeInterval = 0.08
    /// Resting this close to the edge keeps moving, by this share of the video per second.
    static let swipeEdge = 30.0
    static let swipeEdgeShare = 0.02
    static let swipeHoldInterval: TimeInterval = 1.0 / 30

    /// Together longer than the player takes to open.
    static let turnDelay: TimeInterval = 0.25
    static let turnTries = 6

    /// Practically without a limit: there a full HD picture shows about 20 of its pixels side by side.
    static let maxZoom: CGFloat = 100
    /// A saved scene is at least this many pixels wide.
    static let sceneLeastWidth: CGFloat = 1280
    static let sceneNoteTime: TimeInterval = 2
    /// The next video starts by itself after this many seconds.
    static let nextVideoDelay = 5
    /// How long the scale stays on the screen after pinching.
    static let zoomNoteTime: TimeInterval = 0.8
    /// Points from the darkest to the brightest screen.
    static let brightnessReach = 280.0
    /// A drag for the brightness does not begin this close to the upper or lower edge.
    static let brightnessEdge = 44.0
    static let brightnessNoteTime: TimeInterval = 0.8
    /// Letting go this close to the fitting or the filling size snaps to it.
    static let zoomSnap: CGFloat = 0.1

    /// The bar's glass is slimmer than the 44 points a finger needs; this much more can be touched on each side.
    static let barHeight: CGFloat = 34
    static let barReach: CGFloat = 5
    static let seekBarHeight: CGFloat = 4
    static let seekBarDragHeight: CGFloat = 9
    /// A drag that starts this close to the position moves it from where it is.
    static let seekBarGrip: CGFloat = 30
    static let seekBarStepMs = 30_000.0
    /// Pulling the finger this far up from the bar gives up the jump; coming back this near takes it up again.
    static let cancelReach = 80.0
    static let cancelReturn = 60.0
    /// The first part of the way up shows nothing yet, so that a slanting drag does not flicker.
    static let cancelSlack = 16.0
    static let cancelGlideTime: TimeInterval = 0.4

    /// After resting on the seek bar this long, a finger moves the position in small steps, as long as it
    /// stays this near (in points). Ten points are about one key frame.
    static let fineDelay: TimeInterval = 0.3
    /// No finger is quite still.
    static let fineJitter = 1.5
    static let fineReach = 70.0
    static let fineMsPerPoint = 100.0

    /// Recordings whose pictures the app reads and decodes by itself during a drag.
    static let transportStreamExtensions: Set<String> = ["ts", "m2ts", "mts", "m2t"]
    static let shareTimeout: TimeInterval = 3
    static let scrubChunk = 524_288
    /// The next key frame should be within this many bytes: more than five seconds of 8 Mbit/s.
    static let scrubReach = 6_291_456
    static let scrubChunksMemory = 25_165_824
    static let scrubPicturesMemory = 50_331_648
    static let scrubPictureWidth = 1280
    /// Chunks read ahead in the direction of the finger.
    static let scrubAhead = 3
    static let scrubTries = 3
    /// The list of pictures in an MP4 or MKV file: five hours of it are a few megabytes.
    static let scrubIndexLimit = 33_554_432
    static let scrubFrameLimit = 16_777_216
    /// Parts of the file looked at while searching for that list.
    static let scrubPartsLimit = 64
    static let scrubFailures = 2
    /// Found this much before or after the wanted time, a picture is looked for again.
    static let scrubEarlyMs: Int32 = 1500
    static let scrubLateMs: Int32 = 6000
    /// This far off, the times in the stream do not run through and are of no use.
    static let scrubLostMs: Int32 = 30_000

    /// Stepping through single pictures: at least so much of the recording is read before and behind the place.
    static let stepReachMs: Int32 = 2000
    static let stepLeastMs: Int32 = 1000
    static let stepFarthestMs: Int32 = 15_000
    static let stepTries = 6
    /// Pictures this close to the last one read may lack a neighbour that comes later in the file: half a second.
    static let stepSettleTicks: Int64 = 45_000
    static let stepReadLimit = 33_554_432
    /// Unpacked pictures kept around the one shown.
    static let stepMemory = 100_663_296
    static let stepPictures = 4...24
    static let stepBehind = 2
    /// Taps that came faster than the pictures.
    static let stepBacklog = 4
    /// Pictures looked at when some cannot be decoded.
    static let stepSkips = 5
    /// How much one second counts against a difference in the picture (0...255).
    static let stepTimeWeight = 0.5
    /// After stepping further than this, playing goes on from the picture shown and not from where it stopped.
    static let stepAwayMs: Int32 = 1000

    static let previewWidth: CGFloat = 224
    static let previewCachingMilliseconds = 150
    static let previewCheckInterval: TimeInterval = 0.1
    /// VLC counts shown pictures only about every 0.25 s, so right after a jump the count still
    /// grows by pictures from before it.
    static let previewCountDelay: TimeInterval = 0.3
    /// A jump that has shown nothing for this long gives way to the next one. Decoding can only start
    /// at the next key frame, so with less patience some videos would never show anything.
    static let previewPatience: TimeInterval = 1.5
    /// Longer than `seekSettleTime`: a stale time would send the preview to a wrong place.
    static let previewSettleTime: TimeInterval = 0.4
    static let previewTries = 3
    /// A jump shorter than this cannot be told from normal playback by the time VLC reports.
    static let previewShortJumpMs: Int32 = 5000
    static let previewWarmTimeout: TimeInterval = 5
    /// VLC can stop delivering pictures without reporting an error. After this long without one the
    /// preview is opened again: for a resting finger, for a moving one, and for a player that never started.
    static let previewStuckTime: TimeInterval = 2.5
    static let previewStuckMovingTime: TimeInterval = 4
    static let previewOpenTimeout: TimeInterval = 4
    static let previewReopens = 3
    /// Playing at the right place for this long counts as showing it, whatever VLC's counter says.
    static let previewLandedTime: TimeInterval = 0.7
    /// Decoding in software. Leaving out deblocking and the pictures no other one needs keeps it cheap.
    static let previewSoftwareOptions = [
        ":codec=avcodec,none", ":avcodec-hw=none", ":avcodec-skiploopfilter=3", ":avcodec-skip-frame=1",
    ]
    /// With the controls hidden for this long the preview gives its connection back.
    static let previewIdleTime: TimeInterval = 60
    /// A knob that rests this long gets a still picture.
    static let previewHoldTime: TimeInterval = 0.6
    /// After a jump VLC waits, at playing speed, for the next key frame. Playing faster shortens that.
    static let previewRate: Float = 2

    static let historyFileName = "history.json"
    static let maxHistory = 200
    static let backupFolderName = "Cue 백업"
    /// After the last change.
    static let backupDelay: TimeInterval = 5
    static let backupTimeout: TimeInterval = 10
    /// The settings in UserDefaults that go into a backup.
    static let backupSettingKeys = [
        "playbackRate", "skipSeconds", "holdRate", "resumePlayback", "playsNext", "videoOrder", "hidesWatched",
        "turnsToLandscape", "fillScreen", "tagLayout", "tagOrder", "showsRemainingTime",
    ]
    static let progressSaveIntervalMs: Int32 = 10_000
    static let resumeAfterMs: Int32 = 15_000
    /// Stopping in the last part counts as having seen the video.
    static let finishedShare = 0.97
    static let homeRowLimit = 12
    /// Recordings from the last days are new until they are opened.
    static let newVideoDays = 14
    static let newVideosKept = 60
    static let newVideosFileName = "new-videos.json"
    static let newVideosFreshTime: TimeInterval = 600
    /// Subfolders looked into, over all folders.
    static let newVideoFolders = 60
    /// Behind every picture in the queue.
    static let newVideosOrder = 10_000

    /// The poster beside a recording ("X.ts" has "X.jpg") is three scenes on top of each other. A card shows
    /// the middle one large and the others beside it. The cuts stay a little inside the scenes, because
    /// JPEG bleeds the colour of the gaps.
    static let posterSuffix = ".jpg"
    static let posterSize = CGSize(width: 1000, height: 1500)
    static let cardSize = CGSize(width: 840, height: 472)
    /// The large scene comes first.
    static let cardScenes = [
        (crop: CGRect(x: 210, y: 504, width: 580, height: 492), tile: CGRect(x: 0, y: 0, width: 556, height: 472)),
        (crop: CGRect(x: 207, y: 2, width: 586, height: 492), tile: CGRect(x: 562, y: 0, width: 278, height: 232)),
        (crop: CGRect(x: 207, y: 1006, width: 586, height: 492), tile: CGRect(x: 562, y: 238, width: 278, height: 234)),
    ]
    /// Grey of the gaps in a card, 0 is black.
    static let cardGapWhite: CGFloat = 0.11
    /// The second choice: these often have a blurred strip on one side.
    static let fanartSuffix = "-fanart.jpg"
    static let quickTasksAtOnce = 3
    static let pictureCopyTimeout: TimeInterval = 5
    static let thumbnailFolderName = "thumbnails"
    static let thumbnailLengthsFileName = "lengths.json"
    static let folderPicksFileName = "folders.json"
    /// Videos looked at for a picture beside them, before a frame of the newest one is taken.
    static let folderVideoTries = 4
    /// Subfolders looked into when a folder holds no video itself.
    static let folderDepthTries = 4
    static let folderCardWidth: CGFloat = 200
    static let folderColumns = 2
    static let folderSheetCardWidth: CGFloat = 150
    static let folderChoicesFileName = "folder-pictures.json"
    static let folderPhotosFolderName = "folder-pictures"
    static let folderPhotoWidth: CGFloat = 800
    static let thumbnailSize = CGSize(width: 480, height: 270)
    /// Not VLC's default 0.3: only for that value it seeks by time, which fails on MPEG-TS.
    static let thumbnailPosition: Float = 0.2
    static let thumbnailQuality: CGFloat = 0.8
    static let thumbnailsInMemory = 60
    /// Changes when pictures are made in another way; those with another ending are deleted.
    static let thumbnailFileEnding = "-2.jpg"
}
