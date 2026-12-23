// Checks of the parts that need neither a phone nor VLC. The build server runs them:
//   see "Check logic" in .github/workflows/ios.yml
import CoreGraphics
import Foundation

var failures = 0
func check(_ isRight: Bool, _ what: String) {
    if !isRight {
        failures += 1
        print("틀림: \(what)")
    }
}
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

// 16:9 on a wider phone screen: bars left and right.
let wide = PictureFrame(screen: CGSize(width: 874, height: 402), aspect: 16.0 / 9)
check(near(wide.fitted.height, 402), "맞춤 높이")
check(near(wide.fillScale, 874 / (402 * 16.0 / 9)), "채우기 배율")
check(near(wide.reach(at: wide.fillScale).width, 0), "채우면 옆으로는 움직일 곳이 없다")
check(wide.reach(at: wide.fillScale).height > 0, "채우면 위아래로는 움직인다")
let tall = PictureFrame(screen: CGSize(width: 402, height: 874), aspect: 16.0 / 9)
check(near(tall.fitted.width, 402) && tall.fillScale > 3, "세로 화면")
check(PictureFrame(screen: CGSize(width: 402, height: 874), aspect: 0).fillScale == 1, "비율을 모를 때")

let middle = CGPoint(x: 437, y: 201)
check(wide.pinched(PictureZoom(), by: 2, at: middle, moved: .zero) == PictureZoom(scale: 2), "가운데 확대")
let corner = CGPoint(x: 537, y: 251)
let zoomed = wide.pinched(PictureZoom(), by: 2, at: corner, moved: .zero)
check(near(zoomed.offset.width, -100) && near(zoomed.offset.height, -50), "손가락 자리가 그대로 있다")
check(wide.pinched(PictureZoom(), by: 100, at: middle, moved: .zero).scale == AppConfig.maxZoom, "최대 배율")
check(wide.clamped(PictureZoom(scale: 2, offset: CGSize(width: 9999, height: 0))).offset.width < 400, "가장자리")
check(wide.snapped(PictureZoom(scale: 1.05)).isFit, "맞춤으로 붙기")
check(wide.snapped(PictureZoom(scale: wide.fillScale * 1.05)).scale == wide.fillScale, "채우기로 붙기")
check(wide.snapped(PictureZoom(scale: 2)).scale == 2, "그 밖의 배율은 그대로")

var history = WatchHistory()
let first = VideoSource.smb(path: "/a.ts"), second = VideoSource.stash(id: "1")
history.opened(first, title: "a")
history.watched(first, toMs: 600_000, lengthMs: 3_600_000)
history.opened(second, title: "b")
check(history.videos.map(\.title) == ["b", "a"], "새로 연 것이 앞")
check(history.unfinished.map(\.title) == ["a"], "이어볼 것")
history.opened(first, title: "a")
check(history.video(for: first)?.resumeMs == 600_000 && history.videos.count == 2, "다시 열어도 위치가 남는다")
history.watched(first, toMs: 3_590_000, lengthMs: 3_600_000)
check(history.unfinished.isEmpty, "끝까지 보면 이어보기에서 빠진다")
history.watched(first, toMs: 5_000, lengthMs: 3_600_000)
check(history.unfinished.isEmpty, "조금 보다 만 것은 이어보기에 없다")
for n in 0..<(AppConfig.maxHistory + 5) { history.opened(.stash(id: "x\(n)"), title: "\(n)") }
check(history.videos.count == AppConfig.maxHistory, "기록 개수 제한")
do {
    let copy = try JSONDecoder().decode(WatchHistory.self, from: JSONEncoder().encode(history))
    check(copy.videos.map(\.source) == history.videos.map(\.source), "저장하고 읽기")
    // A file written by 0.1.0 has to stay readable.
    let old = #"{"version":1,"videos":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","source":{"smb":{"path":"/a.ts"}},"title":"a","lengthMs":10,"tags":[],"updatedAt":0}]}"#
    check(try JSONDecoder().decode(TagLibrary.self, from: Data(old.utf8)).videos.count == 1, "0.1.0의 태그 파일")
} catch {
    check(false, "JSON: \(error)")
}

let map = TimeMap(lengthMs: 100_000)
check(abs(map.position(forMs: 25_000) - 0.25) < 0.0001, "시간을 위치로")

func picture(_ video: String) -> String? {
    URL(string: video).flatMap { PlayItem.pictureURL(beside: $0, suffix: AppConfig.fanartSuffix) }?.absoluteString
}
check(picture("smb://host/a/b.ts") == "smb://host/a/b-fanart.jpg", "영상 옆 그림")
check(picture("smb://host/a.b/c%20%231.2.mkv") == "smb://host/a.b/c%20%231.2-fanart.jpg", "이름의 특수 문자는 그대로")
check(picture("smb://host/%EA%B0%80/%E1%84%80%E1%85%A1.ts") == "smb://host/%EA%B0%80/%E1%84%80%E1%85%A1-fanart.jpg", "한글 이름은 그대로")
check(picture("smb://host/a.b/c") == nil, "확장자가 없을 때")

check(CGRect(origin: .zero, size: AppConfig.posterSize).contains(AppConfig.posterScene), "자를 자리는 그림 안")

if failures > 0 { exit(1) }
print("모두 맞음")
