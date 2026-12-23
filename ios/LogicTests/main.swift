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

check(NewestFirst.date(in: "방송 20261203_2115.ts") == "20261203211500", "날짜와 시각")
check(NewestFirst.date(in: "20261203_211530 a.ts") == "20261203211530", "초까지")
check(NewestFirst.date(in: "a_20261203.mkv") == "20261203000000", "날짜만")
check(NewestFirst.date(in: "a 20261399.ts") == nil && NewestFirst.date(in: "123456789012.ts") == nil, "날짜가 아닌 숫자")
let names = ["z.ts", "b 20260101.ts", "a 20261203_0900.ts", "part 2.ts", "c 20261203_2100.ts", "part 10.ts"]
check(NewestFirst.sorted(names, name: { $0 }) == [
    "c 20261203_2100.ts", "a 20261203_0900.ts", "b 20260101.ts", "z.ts", "part 10.ts", "part 2.ts",
], "최신 순서")
do {
    var choices = FolderChoices()
    choices.byFolder = ["/a": .video(path: "/a/b.ts", title: "b"), "/c": .photo(file: "x.jpg")]
    check(try JSONDecoder().decode(FolderChoices.self, from: JSONEncoder().encode(choices)) == choices, "고른 그림 저장")
} catch {
    check(false, "JSON: \(error)")
}

/// Drags at an even speed, 60 events a second, and returns how far the time moved.
func drag(_ seek: inout SwipeSeek, points: Double, speed: Double, from start: Double = 0, x: Double = 400, clock: inout Double) -> Double {
    let before = seek.ms
    let count = max(1, Int((abs(points) / speed * 60).rounded()))
    for n in 1...count {
        clock += 1.0 / 60
        let total = start + points * Double(n) / Double(count)
        seek.move(step: points / Double(count), total: total, x: x, width: 800, at: clock)
    }
    return seek.ms - before
}
let hours = 5 * 3_600_000.0
var clock = 0.0
check(SwipeSeek(fromMs: 0, lengthMs: 0, at: 0) == nil, "길이를 모르면 밀어서 이동하지 않는다")
var slow = SwipeSeek(fromMs: hours / 2, lengthMs: hours, at: clock)!
let slowMove = drag(&slow, points: 80, speed: 80, clock: &clock)
check(slowMove > 5_900 && slowMove < 6_700, "천천히 밀면 화면 폭의 10%가 약 6초: \(slowMove)")
var fast = SwipeSeek(fromMs: 0, lengthMs: hours, at: clock)!
let fastMove = drag(&fast, points: 400, speed: 2000, clock: &clock)
check(fastMove > 0.12 * hours && fastMove < 0.4 * hours, "빠르게 반 화면을 밀면 크게 간다: \(fastMove / hours)")
let back = drag(&fast, points: -40, speed: 60, from: 400, clock: &clock)
check(back < -3_000 && back > -0.05 * hours, "되돌리며 늦추면 세밀하게 움직인다: \(back)")
check(SwipeSeek.msPerWidth(speed: 50, lengthMs: hours) == 60_000, "느린 쪽 끝")
check(abs(SwipeSeek.msPerWidth(speed: 9000, lengthMs: hours) - hours / 2) < 1, "빠른 쪽 끝")
check(abs(SwipeSeek.msPerWidth(speed: 9000, lengthMs: 240_000) - 180_000) < 1, "빠른 쪽은 적어도 3분")
check(SwipeSeek.msPerWidth(speed: 9000, lengthMs: 30_000) <= 30_000.001, "짧은 영상은 길이를 넘지 않는다")
var short = SwipeSeek(fromMs: 0, lengthMs: 30_000, at: clock)!
check(drag(&short, points: 400, speed: 2000, clock: &clock) <= 15_001, "짧은 영상은 화면 폭에 길이만큼")
var end = SwipeSeek(fromMs: hours - 1000, lengthMs: hours, at: clock)!
_ = drag(&end, points: 300, speed: 2000, clock: &clock)
check(end.ms == hours, "끝에서 멈춘다")
check(drag(&end, points: -10, speed: 600, from: 300, clock: &clock) < -500, "끝에서 되돌리면 바로 움직인다")
var begin = SwipeSeek(fromMs: 1000, lengthMs: hours, at: clock)!
_ = drag(&begin, points: -300, speed: 2000, clock: &clock)
check(begin.ms == 0 && drag(&begin, points: 10, speed: 600, from: -300, clock: &clock) > 500, "처음에서도 같다")
var edge = SwipeSeek(fromMs: 0, lengthMs: hours, at: clock)!
_ = drag(&edge, points: 100, speed: 100, x: 790, clock: &clock)
let atEdge = edge.ms
edge.hold(seconds: 1)
check(abs(edge.ms - atEdge - 0.02 * hours) < 1, "가장자리에 머물면 계속 간다")
_ = drag(&edge, points: -5, speed: 100, from: 100, x: 785, clock: &clock)
let released = edge.ms
edge.hold(seconds: 1)
check(edge.ms == released, "되돌리면 멈춘다")
var inward = SwipeSeek(fromMs: hours / 2, lengthMs: hours, at: clock)!
_ = drag(&inward, points: -20, speed: 100, x: 780, clock: &clock)
let started = inward.ms
inward.hold(seconds: 1)
check(inward.ms == started, "가장자리에서 시작한 것만으로는 움직이지 않는다")
check(SwipeSeek.isNoticeable(from: 10, to: 30, marks: [20], lengthMs: 100), "태그를 지날 때")
check(!SwipeSeek.isNoticeable(from: 10, to: 15, marks: [20], lengthMs: 100), "아무것도 지나지 않을 때")
check(SwipeSeek.isNoticeable(from: 90, to: 100, marks: [], lengthMs: 100), "끝에 닿을 때")

if failures > 0 { exit(1) }
print("모두 맞음")
