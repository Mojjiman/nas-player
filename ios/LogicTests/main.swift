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
let corner = CGPoint(x: 537, y: 251)
check(wide.pinched(PictureZoom(), by: 2, at: middle, moved: .zero) == PictureZoom(scale: 2), "가운데 확대")
let zoomed = wide.pinched(PictureZoom(), by: 2, at: corner, moved: .zero)
check(near(zoomed.offset.width, -100) && near(zoomed.offset.height, -50), "손가락 자리가 그대로 있다")
check(wide.pinched(PictureZoom(), by: 1_000, at: middle, moved: .zero).scale == AppConfig.maxZoom, "최대 배율")
var deep = PictureZoom()
for _ in 1...10 { deep = wide.pinched(deep, by: 1.5, at: corner, moved: .zero) }
// The spot under the fingers, measured in the picture itself.
check(abs((corner.x - 437 - deep.offset.width) / deep.scale - 100) < 0.01, "크게 확대해도 손가락 자리가 그대로 있다")
check(wide.clamped(PictureZoom(scale: 2, offset: CGSize(width: 9999, height: 0))).offset.width < 400, "가장자리")
check(wide.snapped(PictureZoom(scale: 1.05)).isFit, "맞춤으로 붙기")
check(wide.snapped(PictureZoom(scale: wide.fillScale * 1.05)).scale == wide.fillScale, "채우기로 붙기")
check(wide.snapped(PictureZoom(scale: 2)).scale == 2, "그 밖의 배율은 그대로")

let whole = wide.visible(PictureZoom())
check(near(whole.minX, 0) && near(whole.width, 1) && near(whole.height, 1), "맞춤이면 그림 전체를 저장한다")
let half = wide.visible(PictureZoom(scale: 4))
check(near(half.midX, 0.5) && near(half.midY, 0.5) && near(half.height, 0.25), "확대하면 보이는 부분만")
let left = wide.visible(wide.clamped(PictureZoom(scale: 4, offset: CGSize(width: 9999, height: 0))))
check(near(left.minX, 0) && near(left.width, half.width), "왼쪽 끝")

let listed = ["a 20261201.ts", "b 20261203.ts", "c 20261202.ts"]
func arranged(_ order: VideoOrder, hides: Bool, current: String = "") -> String {
    VideoListRules(order: order, hidesWatched: hides).arranged(
        listed, name: { $0 }, isWatched: { $0.hasPrefix("b") }, isCurrent: { $0 == current }
    ).map { String($0.prefix(1)) }.joined()
}
check(arranged(.name, hides: false) == "abc" && arranged(.newest, hides: false) == "bca", "정렬")
check(arranged(.name, hides: true) == "ac" && arranged(.newest, hides: true, current: listed[1]) == "bca", "다 본 영상 숨기기")

var light = BrightnessDrag(from: 0.5)
light.move(step: -AppConfig.brightnessReach / 4)
check(near(light.level, 0.75), "위로 밀면 밝아진다")
light.move(step: -AppConfig.brightnessReach)
light.move(step: AppConfig.brightnessReach / 2)
check(near(light.level, 0.5), "끝에서 되돌리면 바로 따라온다")
check(BrightnessDrag.begins(x: 100, y: 200, width: 874, height: 402), "왼쪽 절반")
check(!BrightnessDrag.begins(x: 500, y: 200, width: 874, height: 402), "오른쪽 절반은 아니다")
check(!BrightnessDrag.begins(x: 100, y: 10, width: 874, height: 402), "위쪽 끝은 시스템 것")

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

let posterArea = CGRect(origin: .zero, size: AppConfig.posterSize)
let cardArea = CGRect(origin: .zero, size: AppConfig.cardSize)
check(AppConfig.cardScenes.count == 3, "카드에는 세 장면")
for (n, scene) in AppConfig.cardScenes.enumerated() {
    check(posterArea.contains(scene.crop), "자를 자리는 그림 안: \(n)")
    check(cardArea.contains(scene.tile), "놓을 자리는 카드 안: \(n)")
    let shapes = (scene.crop.width / scene.crop.height) / (scene.tile.width / scene.tile.height)
    check(abs(shapes - 1) < 0.02, "모양이 거의 같다: \(n)")
    for other in AppConfig.cardScenes[(n + 1)...] {
        check(!scene.tile.intersects(other.tile) && !scene.crop.intersects(other.crop), "겹치지 않는다: \(n)")
    }
}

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

/// A flick that arrives in only a few events; the first can come long after the finger touched the screen.
func flick(_ points: Double, seconds: Double, events: Int, lengthMs: Double) -> Double {
    var seek = SwipeSeek(fromMs: 0, lengthMs: lengthMs, at: 10)!
    for n in 1...events {
        let share = Double(n) / Double(events)
        seek.move(step: points / Double(events), total: points * share, x: 300, width: 874, at: 10 + seconds * share)
    }
    return seek.ms
}
let minute = 60_000.0
for events in 1...4 {
    let quick = flick(400, seconds: 0.3, events: events, lengthMs: hours)
    check(quick > 30 * minute && quick < 0.5 * hours, "\(events)번 만에 끝난 빠른 밀기도 크게 간다: \(quick / minute)분")
    let less = flick(320, seconds: 0.5, events: events, lengthMs: hours)
    check(less > 5 * minute && less < quick, "조금 느리면 덜 간다: \(less / minute)분")
}

// NAS folders. The JSON is what 0.2.2 wrote.
do {
    let old = #"{"videos":[{"source":{"smb":{"path":"/share/a.ts"}},"title":"a","lengthMs":10,"positionMs":5,"openedAt":0}],"version":1}"#
    let source = try JSONDecoder().decode(WatchHistory.self, from: Data(old.utf8)).videos[0].source
    check(source == .nas(path: "/share/a.ts", serverID: NASServer.firstID), "0.2.2의 영상은 첫 서버의 것")
    check(source != .nas(path: "/share/a.ts", serverID: "other"), "다른 서버의 같은 경로는 다른 영상")
    let first = String(decoding: try JSONEncoder().encode(VideoSource.nas(path: "/a", serverID: NASServer.firstID)), as: UTF8.self)
    check(!first.contains("server"), "첫 서버의 영상은 예전 형식 그대로 저장한다: \(first)")
    let other = VideoSource.nas(path: "/a", serverID: "other")
    check(try JSONDecoder().decode(VideoSource.self, from: JSONEncoder().encode(other)) == other, "다른 서버의 영상 저장")
    check(other.serverID == "other" && VideoSource.smb(path: "/a").serverID == NASServer.firstID, "서버 구분")
    let tag = #"{"smb":{"path":"/share/a.ts"}}"#
    check(try JSONDecoder().decode(VideoSource.self, from: Data(tag.utf8)) == source, "태그와 기록의 영상이 같다")
} catch {
    check(false, "JSON: \(error)")
}
check(SMBAddress("\\\\host\\share\\a") == SMBAddress("smb://host/share/a/"), "주소의 여러 모양")
check(SMBAddress("\u{202A}host/share\u{202C} ")?.path == "/share", "보이지 않는 문자")
check(SMBAddress("host")?.path == "/" && SMBAddress("  ") == nil, "서버만 있을 때와 비었을 때")
check(SMBAddress("host/가 나")?.url?.path == "/가 나", "주소를 URL로")
var setup = NASSetup.migrated(address: "host/share/video", user: "me")
check(setup.servers == [NASServer(id: NASServer.firstID, host: "host", user: "me")], "예전 주소가 첫 서버가 된다")
check(setup.folders.map(\.name) == ["video"] && setup.folders[0].path == "/share/video", "예전 주소가 첫 폴더가 된다")
check(NASSetup.migrated(address: "", user: "").folders.isEmpty, "예전 주소가 없을 때")
setup.addFolder(name: " 둘째 ", path: "/share/b", serverID: NASServer.firstID)
check(setup.folders.map(\.name) == ["video", "둘째"], "같은 서버의 폴더")
check(setup.saveServer(nil, host: "HOST", user: "me") == NASServer.firstID, "같은 주소는 같은 서버")
let secondID = setup.saveServer(nil, host: "nas2", user: "you")
setup.addFolder(name: "", path: "/x", serverID: secondID)
setup.addFolder(name: "", path: "/x", serverID: secondID)
check(secondID != NASServer.firstID && setup.folders(on: secondID).map(\.name) == ["x"], "다른 서버, 같은 폴더는 한 번만")
check(setup.saveServer(NASServer.firstID, host: "newhost", user: "me") == NASServer.firstID, "주소를 바꿔도 같은 서버")
check(setup.server(host: "newhost")?.id == NASServer.firstID && setup.folders.count == 3, "폴더는 그대로")
setup.changeFolder(setup.folders[1].id, name: "", path: "/share/c")
check(setup.folders[1].name == "c" && setup.folders[1].path == "/share/c", "폴더 바꾸기")
setup.removeFolder(setup.folders[2].id)
check(setup.server(host: "nas2")?.id == secondID && setup.folders(on: secondID).isEmpty, "폴더를 다 빼도 접속은 남는다")
setup.removeServer(NASServer.firstID)
check(setup.connected.map(\.id) == [secondID] && setup.folders.isEmpty, "접속을 지우면 폴더도 빠진다")
check(setup.server(NASServer.firstID)?.isRemoved == true, "태그가 가리키는 서버는 기억한다")
check(setup.saveServer(nil, host: "newhost", user: "me") == NASServer.firstID, "다시 접속하면 같은 서버")
check(setup.connected.count == 2, "다시 접속한 서버")
let bare = NASSetup.migrated(address: "host", user: "me")
check(bare.connected.count == 1 && bare.folders.isEmpty, "폴더가 없는 예전 주소")
do {
    // As written by 0.6.1 and older.
    let old = """
        {"version":1,"servers":[{"id":"first","host":"host","user":"me","isRemoved":false}],
        "folders":[{"id":"6F9619FF-8B86-4011-B42D-00C04FC964FF","name":"video","serverID":"first","path":"/share/video"}]}
        """
    let read = try JSONDecoder().decode(NASSetup.self, from: Data(old.utf8))
    check(read.connected.count == 1 && read.folders(on: NASServer.firstID).map(\.path) == ["/share/video"], "예전 목록 읽기")
} catch {
    check(false, "예전 목록을 읽지 못함: \(error)")
}

// Titles, with invented examples.
func name(_ file: String) -> String { let name = VideoName(file); return name.title + "|" + (name.detail ?? "-") }
check(name("[가나 채널]_첫 방송_20261009_2030.ts") == "첫 방송|가나 채널 · 2026. 10. 9.", "녹화 이름")
check(name("[a]__두 번째__방송__20261209_203015.ts") == "두 번째__방송|a · 2026. 12. 9.", "앞뒤의 밑줄만 뺀다")
check(name("[a]_20261209_2030.mkv") == "a|2026. 12. 9.", "제목이 없는 녹화")
check(name("[a]_b_20261399_2030.ts") == "[a]_b_20261399_2030|-", "날짜가 아닌 숫자")
check(name("여행 2026.MP4") == "여행 2026|-" && name("vol.2") == "vol.2|-" && name(".ts") == ".ts|-", "그 밖의 이름")

var library = TagLibrary()
let day = Date(timeIntervalSince1970: 1_000_000)
let videoA = VideoSource.smb(path: "/a.ts"), videoB = VideoSource.smb(path: "/b.ts")
_ = library.add(ms: 90_000, to: videoA, title: "a.ts", lengthMs: 0, now: day)
let late = library.add(ms: 30_000, to: videoA, title: "a.ts", lengthMs: 0, now: day + 20)
_ = library.add(ms: 60_000, to: videoB, title: "b.ts", lengthMs: 0, now: day + 10)
let again = library.add(ms: 30_500, to: videoA, title: "a.ts", lengthMs: 0, now: day + 30)
check(late.isNew && !again.isNew && again.tag == late.tag && library.tagCount == 3, "같은 순간은 한 번만")
check(library.moments(.newest).map(\.tag.ms) == [30_000, 60_000, 90_000], "최근에 단 순")
check(library.moments(.time).map(\.tag.ms) == [30_000, 90_000, 60_000], "영상 시간 순")
library.rename(late.tag.id, to: " 노래 ")
check(library.moments(.name).map(\.tag.ms) == [30_000, 90_000, 60_000], "이름이 없는 것은 뒤로")
check(library.moments(.time, search: "노래").map(\.tag.ms) == [30_000], "태그 이름으로 찾기")
check(library.groups(.newest).map(\.video.title) == ["a.ts", "b.ts"], "영상별")
check(library.groups(.newest)[0].moments.map(\.tag.ms) == [30_000, 90_000], "영상 안에서는 늘 시간 순")
check(library.groups(.newest, search: "B.TS").map(\.moments.count) == [1], "영상 이름으로 찾기")
check(library.commonNames(5) == ["노래"], "자주 쓴 이름")
let before = library
let removed = library.moments(.time)[2]
library.remove(removed.id)
check(library.video(for: videoB) == nil, "마지막 태그를 지우면 영상도 빠진다")
library.restore(removed)
library.restore(removed)
check(library == before, "되돌리면 그대로")
let marks = library.video(for: videoA)!.tags
check(marks.current(at: 10_000) == nil && marks.current(at: 29_000)?.ms == 30_000, "지금 순간")
check(marks.next(after: 30_000)?.ms == 90_000 && marks.next(after: 90_000) == nil, "다음 태그")
check(marks.previous(before: 91_000)?.ms == 30_000 && marks.previous(before: 95_000)?.ms == 90_000, "이전 태그")
check(marks.nearest(to: 33_000, within: 5_000)?.ms == 30_000 && marks.nearest(to: 50_000, within: 5_000) == nil, "가까운 태그")
do {
    let old = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","ms":5,"name":"a"}"#
    check(try JSONDecoder().decode(TimeTag.self, from: Data(old.utf8)).createdAt == nil, "0.2의 태그")
} catch {
    check(false, "JSON: \(error)")
}

/// Runs one sample per second and gives the last verdict.
func verdict(seconds: Int, _ sample: (Int) -> (shouldPlay: Bool, timeMs: Int32, readBytes: Int32)) -> StallWatch.Verdict {
    var watch = StallWatch()
    var last = StallWatch.Verdict.idle
    for second in 0...seconds {
        let (shouldPlay, timeMs, readBytes) = sample(second)
        last = watch.check(StallWatch.Sample(
            at: TimeInterval(second), shouldPlay: shouldPlay, timeMs: timeMs, readBytes: readBytes))
    }
    return last
}
let patience = Int(AppConfig.stallTime), openPatience = Int(AppConfig.stallOpenTime)
check(verdict(seconds: 60) { (true, Int32($0 * 1000), 5) } == .moving, "읽을 것이 이미 다 있어도 재생 중")
check(verdict(seconds: patience) { _ in (true, 9_000, 5) } == .stalled, "시간도 데이터도 그대로면 멈춤")
check(verdict(seconds: patience - 1) { _ in (true, 9_000, 5) } == .slow, "조금은 기다린다")
check(verdict(seconds: 120) { (true, 9_000, Int32($0 / 5)) } == .slow, "느려도 읽히면 멈춤이 아니다")
check(verdict(seconds: 60) { _ in (false, 9_000, 5) } == .idle, "일시정지와 끝")
check(verdict(seconds: 60) { ($0 > 55, 9_000, 5) } == .slow, "다시 재생하면 새로 센다")
check(verdict(seconds: openPatience - 1) { _ in (true, 0, 0) } == .slow, "여는 데는 더 오래 기다린다")
check(verdict(seconds: openPatience) { _ in (true, 0, 0) } == .stalled, "열리지 않음")
check(verdict(seconds: 60) { (true, 9_000, $0 % 2 == 0 ? .max : .min) } == .slow, "읽은 양이 한 바퀴 돌아도")
var sleeper = StallWatch()
_ = sleeper.check(.init(at: 0, shouldPlay: true, timeMs: 9_000, readBytes: 5))
check(sleeper.check(.init(at: 600, shouldPlay: true, timeMs: 9_000, readBytes: 5)) == .moving, "앱이 잠든 시간은 세지 않는다")
func alarms(seconds: Int, _ sample: (Int) -> (isRunning: Bool, shown: Int32, played: Int32)) -> Int {
    var watch = SilenceWatch()
    return (0...seconds).filter {
        let (isRunning, shown, played) = sample($0)
        return watch.check(at: TimeInterval($0), isRunning: isRunning, shown: shown, played: played)
    }.count
}
check(alarms(seconds: 60) { (true, Int32($0 * 30), Int32($0 * 47)) } == 0, "소리가 나오는 동안")
check(alarms(seconds: 60) { (true, Int32($0 * 30), Int32(min($0, 9) * 47)) } == 1, "그림만 가면 한 번 알린다")
check(alarms(seconds: 60) { (true, Int32($0 * 30), 0) } == 0, "소리 없는 영상")
check(alarms(seconds: 60) { ($0 < 9, Int32(min($0, 9) * 30), Int32(min($0, 9) * 47)) } == 0, "일시정지는 침묵이 아니다")
check(alarms(seconds: 60) { (true, Int32(min($0, 9) * 30), Int32(min($0, 9) * 47)) } == 0, "그림도 멈췄으면 다른 문제")
check(StallWatch.brokeOff(atShare: 0.4, lengthMs: 3_600_000), "한가운데서 끝나면 끊긴 것")
check(!StallWatch.brokeOff(atShare: 0.99, lengthMs: 36_000_000) && !StallWatch.brokeOff(atShare: 0.8, lengthMs: 20_000)
    && !StallWatch.brokeOff(atShare: 0, lengthMs: 3_600_000), "진짜 끝과 시작 전")

// Four seconds of a test picture each, made with ffmpeg, a key frame every second. In "open" the groups of
// pictures are open, and the 33 bits of the clock run over after the second one.
func recording(_ name: String, _ ending: String = "ts") -> [UInt8] {
    guard let data = FileManager.default.contents(atPath: "LogicTests/\(name).\(ending)") else {
        check(false, "\(name).\(ending)이 없다")
        return []
    }
    return [UInt8](data)
}
func keyFrame(
    _ bytes: [UInt8], from: Int, _ program: TransportStream.Program, isAtEnd: Bool = false
) -> TransportStream.KeyFrame? {
    guard case .found(let frame) = TransportStream.keyFrame(in: bytes, from: from, of: program, isAtEnd: isAtEnd)
    else { return nil }
    return frame
}
func continues(_ bytes: [UInt8], from: Int, _ program: TransportStream.Program) -> Int? {
    guard case .needsMore(let next) = TransportStream.keyFrame(in: bytes, from: from, of: program) else { return nil }
    return next
}
let recordings: [(name: String, codec: VideoCodec, starts: [Int])] = [
    ("h264", .h264, [564, 12972, 27824, 42676]), ("open", .h264, [564, 10340, 20868, 33276]),
    ("hevc", .hevc, [564, 11280, 24440, 37600]),
]
for (name, codec, starts) in recordings {
    let bytes = recording(name)
    guard let program = TransportStream.program(in: bytes),
          let beginning = TransportStream.beginning(of: bytes, program) else {
        check(false, "\(name): 영상을 찾지 못함")
        continue
    }
    check(program == .init(videoPID: 0x100, clockPID: 0x100, codec: codec), "\(name): 영상 번호와 종류")
    let clock = StreamClock(beginning: beginning)
    for (second, start) in starts.enumerated() {
        // From the middle of a packet of the group before.
        let from = second == 0 ? 0 : starts[second - 1] + 1_001
        guard let frame = keyFrame(bytes, from: from, program) else {
            check(false, "\(name): \(second)번째 키프레임이 없음")
            continue
        }
        check(frame.start == start, "\(name): \(second)번째 키프레임의 자리 \(frame.start)")
        check(clock.ms(frame.pts) == Int32(second * 1000 + 780), "\(name): 시간 \(clock.ms(frame.pts))")
        check(keyFrame(bytes, from: start, program)?.start == start, "\(name): 바로 그 자리에서 찾기")
        check(ElementaryStream.parameterSets(frame.data, codec)?.count == (codec == .h264 ? 2 : 3), "\(name): 매개변수")
        let sample = ElementaryStream.sample(frame.data, codec)
        var place = 0
        while place + 4 <= sample.count { place += 4 + sample[place..<(place + 4)].reduce(0) { $0 << 8 | Int($1) } }
        check(place == sample.count && place > 100, "\(name): 길이로 이은 그림")
    }
    let last = starts[3]
    let size = UInt64(bytes.count)
    for offset in [0, bytes.count / 2 + 77] {
        let end = TransportStream.end(of: Array(bytes[offset...]), at: UInt64(offset), size: size, program, clock)
        check(end.map { (4_740...5_200).contains($0.lengthMs) } ?? false, "\(name): 끝에서 찾은 길이 \(end?.lengthMs ?? -1)")
    }
    check(TransportStream.end(of: [1, 2, 3], at: 5, size: 8, program, clock) == nil, "\(name): 끝에 그림이 없음")
    check(keyFrame(bytes, from: last + 188, program, isAtEnd: true) == nil, "\(name): 마지막 키프레임 뒤")
    // Far enough to see what kind of picture it is.
    let cut = Array(bytes[..<(last + (codec == .hevc ? 15 : 5) * 188)])
    check(continues(cut, from: starts[2] + 188, program) == last, "\(name): 잘린 키프레임은 이어서 읽는다")
    check(keyFrame(cut, from: last, program, isAtEnd: true)?.start == last, "\(name): 파일 끝의 키프레임")
    // Cameras: four bytes before each packet.
    var long: [UInt8] = []
    for place in stride(from: 0, to: bytes.count, by: 188) {
        long += [0, 0, 0, 0]
        long += bytes[place..<min(place + 188, bytes.count)]
    }
    check(TransportStream.program(in: long) == program, "\(name): 192바이트 묶음")
    check(keyFrame(long, from: 5_000, program)?.start == starts[1] / 188 * 192 + 4, "\(name): 192바이트 묶음의 자리")
    let damaged = Array(bytes[..<6_000]) + bytes[6_100...]
    check(keyFrame(damaged, from: 5_000, program)?.start == starts[1] - 100, "\(name): 빠진 데이터 뒤에서 다시 맞추기")
}
var ranges = TagLibrary()
let moment = ranges.add(ms: 60_000, to: videoA, title: "a.ts", lengthMs: 0, now: day).tag
check(!ranges.setEnd(moment.id, toMs: 60_500) && !ranges.setEnd(moment.id, toMs: 10_000), "끝은 시작보다 뒤")
check(ranges.setEnd(moment.id, toMs: 75_000), "구간으로 만들기")
let stretch = ranges.video(for: videoA)!.tags[0]
check(stretch.timeText == "0:01:00–0:01:15", "구간의 시간")
let turn = RangeRepeat(stretch)!
check(turn.verdict(at: 58_000) == .inside && turn.verdict(at: 74_999) == .inside, "구간 안과 바로 앞 키프레임")
check(turn.verdict(at: 75_000) == .over && turn.verdict(at: 76_500) == .over, "구간의 끝")
check(turn.verdict(at: 200_000) == .left && turn.verdict(at: 1_000) == .left, "다른 곳으로 가면 반복이 끝난다")
check(ranges.setEnd(moment.id, toMs: nil) && RangeRepeat(ranges.video(for: videoA)!.tags[0]) == nil, "다시 한 순간으로")
check(Clock.exactText(3_723_456) == "1:02:03.45", "한 장의 시간")

func found(_ name: String, _ path: String? = nil) -> NewVideo { NewVideo(source: .smb(path: path ?? "/" + name), title: name) }
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
let christmas = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 13))!
let fresh = NewVideoRules.newest(
    [found("[a]_x_20261210_0900.ts"), found("[b]_y_20261224_0100.ts"), found("[a]_z_20261209_2359.ts"), found("clip.ts"),
     found("[b]_y_20261224_0100.ts"), found("[c]_w_20261223_2300.ts")], now: christmas, calendar: calendar)
check(fresh.map(\.title) == ["[b]_y_20261224_0100.ts", "[c]_w_20261223_2300.ts", "[a]_x_20261210_0900.ts"], "새 녹화 \(fresh.map(\.title))")

// Backups.
var kept = TagLibrary()
let onFirst = VideoSource.nas(path: "/s/a.ts", serverID: NASServer.firstID)
let onSecond = VideoSource.nas(path: "/s/b.ts", serverID: "two")
let song = kept.add(ms: 60_000, to: onFirst, title: "a.ts", lengthMs: 9_000_000, now: day).tag
kept.rename(song.id, to: "노래")
_ = kept.setEnd(song.id, toMs: 90_000)
_ = kept.add(ms: 5_000, to: onSecond, title: "b.ts", lengthMs: 0, now: day)
var keptHistory = WatchHistory()
keptHistory.opened(onFirst, title: "a.ts", now: day)
keptHistory.watched(onFirst, toMs: 70_000, lengthMs: 9_000_000)
keptHistory.opened(onSecond, title: "b.ts", now: day + 5)
var keptNAS = NASSetup()
keptNAS.servers = [NASServer(id: NASServer.firstID, host: "one", user: "me"), NASServer(id: "two", host: "other", user: "you")]
keptNAS.addFolder(name: "녹화", path: "/s", serverID: NASServer.firstID)
keptNAS.addFolder(name: "둘", path: "/t", serverID: "two")
let keptChoices = FolderChoices(byFolder: ["/s/x": .photo(file: "p.jpg"), "two/t/y": .video(path: "/t/y/c.ts", title: "c")])
let backup = Backup(
    madeAt: day, tags: kept, history: keptHistory, nas: keptNAS, stashAddress: "http://stash", folderChoices: keptChoices,
    folderPhotos: ["p.jpg": Data([1, 2, 3])],
    settings: ["a": .flag(true), "b": .number(1.5), "c": .text("시간"), "d": .number(10)])
do {
    let data = try backup.encoded()
    check(try Backup(data) == backup, "백업을 쓰고 읽기")
    check(try backup.encoded() == data, "같은 내용은 같은 파일")
    let text = String(decoding: data, as: UTF8.self)
    check(!text.lowercased().contains("password"), "백업에 비밀번호 칸이 없다")
    let newer = text.replacingOccurrences(of: #""format":1"#, with: #""format":2"#)
    check(newer != text && (try? Backup(Data(newer.utf8))) == nil, "더 새로운 형식은 읽지 않는다")
} catch {
    check(false, "백업: \(error)")
}
let saver = UserDefaults(suiteName: "backup-check")!
saver.set(true, forKey: "flag"); saver.set(10, forKey: "number"); saver.set("글", forKey: "text")
check(SavedSetting(saver.object(forKey: "flag")) == .flag(true) && SavedSetting(saver.object(forKey: "number")) == .number(10)
    && SavedSetting(saver.object(forKey: "text")) == .text("글") && SavedSetting(saver.object(forKey: "none")) == nil, "설정 값의 종류")
saver.set(SavedSetting.number(10).value, forKey: "number")
check(saver.object(forKey: "number") as? Int == 10, "정수 설정은 정수로 돌아온다")
saver.removePersistentDomain(forName: "backup-check")

let christmasFile = BackupName(christmas, install: "1a2b3c4d", calendar: calendar).file
check(christmasFile == "cue-2026-12-24-1a2b3c4d.json", "백업 이름")
check(BackupName.newestFirst(["x.json", "cue-2026-12-01-aa.json", ".cue-2026-12-03-bb.json.icloud", "cue-2026-12-02-aa.json.tmp"])
    .map(\.file) == ["cue-2026-12-03-bb.json", "cue-2026-12-01-aa.json"], "백업 이름 읽기")

// Onto a new installation where the other NAS was connected first, so that it carries the id of the first.
var newNAS = NASSetup()
_ = newNAS.saveServer(nil, host: "OTHER", user: "you")
let ids = newNAS.merge(keptNAS)
check(newNAS.servers.count == 2 && ids["two"] == NASServer.firstID && ids[NASServer.firstID] != NASServer.firstID, "서버의 새 이름")
check(newNAS.folders.map(\.name) == ["녹화", "둘"] && newNAS.folders[1].serverID == NASServer.firstID, "폴더도 따라온다")
var newTags = TagLibrary()
check(newTags.merge(kept, servers: ids) == 2, "태그 되살리기")
let movedFirst = VideoSource.nas(path: "/s/a.ts", serverID: ids[NASServer.firstID]!)
check(newTags.video(for: movedFirst)?.tags == kept.video(for: onFirst)?.tags, "이름과 구간도 그대로")
check(newTags.video(for: .smb(path: "/s/b.ts")) != nil, "첫 서버의 영상은 서버 이름 없이")
let once = newTags
check(newTags.merge(kept, servers: ids) == 0 && newTags == once, "두 번 되살려도 그대로")
var ownTags = TagLibrary()
_ = ownTags.add(ms: 60_300, to: onFirst, title: "a.ts", lengthMs: 0, now: day + 50)
_ = ownTags.add(ms: 1_000, to: onFirst, title: "a.ts", lengthMs: 0, now: day + 50)
check(ownTags.merge(kept) == 1 && ownTags.video(for: onFirst)!.tags.map(\.ms) == [1_000, 60_300], "지금 있는 태그가 먼저")
var newHistory = WatchHistory()
newHistory.opened(movedFirst, title: "a.ts", now: day - 5)
newHistory.merge(keptHistory, servers: ids)
check(newHistory.videos.map(\.title) == ["b.ts", "a.ts"] && newHistory.video(for: movedFirst)?.positionMs == 70_000, "나중에 본 기록이 남는다")
var newChoices = FolderChoices()
newChoices.merge(keptChoices, servers: ids)
check(newChoices.byFolder["/t/y"] != nil && newChoices.byFolder[ids[NASServer.firstID]! + "/s/x"] == .photo(file: "p.jpg")
    && newChoices.photos == ["p.jpg"], "폴더 그림")

// Writing a backup that breaks off at any point leaves a whole one behind.
final class PaperPlace: BackupPlace {
    struct Broken: Error {}
    let key = "paper", name = "paper"
    let replacesAtOnce: Bool
    var files: [String: Data] = [:]
    /// Writes that still succeed.
    var left = Int.max
    init(replacesAtOnce: Bool = false) { self.replacesAtOnce = replacesAtOnce }
    func names() -> [String] { files.keys.sorted() }
    func read(_ name: String) throws -> Data {
        guard let data = files[name] else { throw Broken() }
        return data
    }
    func write(_ data: Data, as name: String) throws {
        guard left > 0 else {
            files[name] = data.prefix(data.count / 2)
            throw Broken()
        }
        left -= 1
        files[name] = data
    }
    func close() {}
}
do {
    let today = BackupName(day: "2026-12-24", install: "old")
    var later = backup
    later.madeAt = day + 100
    for good in 0...2 {
        let paper = PaperPlace()
        try paper.save(backup.encoded(), as: today)
        paper.left = good
        let isDone = (try? paper.save(later.encoded(), as: today)) != nil
        let rest = try paper.backup(today)
        check(isDone == (good == 2) && rest == (good == 0 ? backup : later), "쓰다 끊긴 백업 \(good)")
        check(try paper.newest(notFrom: "new").backup == rest, "끊긴 뒤에도 찾는다 \(good)")
    }
    let paper = PaperPlace(replacesAtOnce: true)
    try paper.save(backup.encoded(), as: BackupName(day: "2026-12-22", install: "old"))
    check(paper.files.count == 1, "한 번에 바뀌는 곳에는 예비가 없다")
    try paper.save(later.encoded(), as: BackupName(day: "2026-12-25", install: "new"))
    paper.files["cue-2026-12-23-old.json"] = Data()
    paper.files["cue-2026-12-24-newer.json"] = Data(#"{"format":99}"#.utf8)
    let found = try paper.newest(notFrom: "new")
    check(found.backup == backup && found.skipped == ["cue-2026-12-24-newer.json", "cue-2026-12-23-old.json"],
          "읽을 수 없는 백업은 건너뛴다: \(found.skipped)")
    check(try PaperPlace().newest(notFrom: "new").backup == nil, "빈 곳")

    // As 0.9.0 wrote it. Has to stay readable.
    let old = #"""
        {"folderChoices":{"byFolder":{"/s/x":{"photo":{"file":"p.jpg"}}},"version":1},"folderPhotos":{"p.jpg":"AQID"},
        "format":1,"history":{"version":1,"videos":[{"lengthMs":10,"openedAt":0,"positionMs":5,
        "source":{"smb":{"path":"/s/a.ts"}},"title":"a"}]},"madeAt":800000000,
        "nas":{"folders":[{"id":"6F9619FF-8B86-4011-B42D-00C04FC964FF","name":"s","path":"/s","serverID":"first"}],
        "servers":[{"host":"host","id":"first","isRemoved":false,"user":"me"}],"version":1},
        "settings":{"playbackRate":1.5,"playsNext":true,"tagOrder":"time"},"stashAddress":"",
        "tags":{"version":1,"videos":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","lengthMs":10,
        "source":{"smb":{"path":"/s/a.ts"}},"tags":[{"createdAt":0,"id":"6F9619FF-8B86-D011-B42D-00CF4FC964AA","ms":5,"name":"a"}],
        "title":"a","updatedAt":0}]}}
        """#
    let read = try Backup(Data(old.utf8))
    check(read.tags.tagCount == 1 && read.nas.folders.count == 1 && read.history.videos.count == 1
        && read.settings["playsNext"] == .flag(true) && read.folderPhotos["p.jpg"]?.count == 3, "0.9.0의 백업")
} catch {
    check(false, "백업 저장: \(error)")
}
check(Backup.withoutSecrets("http://me:word@host:9999/?apikey=x#y") == "http://host:9999/", "주소 속 비밀번호와 키")
check(Backup.withoutSecrets("http://host:9999") == "http://host:9999" && Backup.withoutSecrets("host") == "host", "보통 주소")

// Single pictures: 100 of them, 40 ms apart, whatever the order in the file and however it is cut up for reading.
for (name, codec, starts) in recordings {
    let bytes = recording(name)
    guard let program = TransportStream.program(in: bytes),
          let beginning = TransportStream.beginning(of: bytes, program) else { continue }
    let clock = StreamClock(beginning: beginning)
    var frames: [FrameStrip.Frame] = []
    var from = 0
    var window = 0
    while window < bytes.count {
        window = min(bytes.count, window + 9_000)
        let part = TransportStream.pictures(
            in: Array(bytes[..<window]), from: from, of: program, isAtEnd: window == bytes.count)
        frames += part.pictures.map {
            FrameStrip.Frame(ticks: clock.ticks($0.pts), start: UInt64($0.start), isKey: $0.isKey, data: $0.data)
        }
        from = part.rest
    }
    check(frames.count == 100, "\(name): 그림 \(frames.count)장")
    check(frames.filter(\.isKey).map(\.start) == starts.map { UInt64($0) }, "\(name): 키프레임 자리")
    let strip = FrameStrip(frames, isAtEnd: true)
    check(strip.places.count == 100, "\(name): 보여 줄 그림 \(strip.places.count)장")
    let steps = strip.places.dropFirst().map { strip.ticks(at: $0) - strip.ticks(at: $0 - 1) }
    check(steps.allSatisfy { $0 == 3_600 }, "\(name): 시간 순")
    // Ten pictures before the third key frame: the second one is where decoding has to start.
    let needed = strip.needed(for: 40...45)
    check(needed.first?.start == UInt64(starts[1]) && needed.contains { $0.ticks == strip.ticks(at: 45) }, "\(name): 풀 그림")
    check(strip.key(before: strip.ticks(at: 49))?.start == UInt64(starts[1]), "\(name): 앞의 키프레임")
    // From the second key frame on; in "hevc" some pictures after it belong before it.
    let later = FrameStrip(Array(frames[(frames.firstIndex { $0.start == UInt64(starts[1]) } ?? 0)...]), isAtEnd: false)
    check(later.places.first.map { later.ticks(at: $0) } == strip.ticks(at: 25), "\(name): 앞 그림이 없는 것은 뺀다")
    check(later.places.last.map { later.ticks(at: $0) } == strip.ticks(at: 99) - 46_800, "\(name): 끝의 반 초는 뺀다")
}
/// A dark picture with one bright spot.
func grey(spot: Int) -> [UInt8] {
    var picture = [UInt8](repeating: 40, count: 50)
    picture[spot] = 200
    return picture
}
let moving: [Int64: [UInt8]] = [0: grey(spot: 0), 3_600: grey(spot: 10), 7_200: grey(spot: 20)]
let brighter: [UInt8] = grey(spot: 10).map { $0 + 9 }
check(PictureMatch.best(for: brighter, at: 90_000, among: moving) == 3_600, "같은 그림 찾기")
let still: [Int64: [UInt8]] = [0: grey(spot: 0), 3_600: grey(spot: 0), 7_200: grey(spot: 0)]
check(PictureMatch.best(for: grey(spot: 0), at: 7_000, among: still) == 7_200, "모두 같으면 시간이 가까운 것")
check(TransportStream.program(in: [UInt8](repeating: 0x47, count: 4_000)) == nil, "TS가 아닌 것")
check(TransportStream.program(in: []) == nil, "빈 파일")
// The same pictures in files that list their key frames. The list of the MP4 is at its end, its first picture
// comes 23 ms late, and it is stored lying on its side.
func reading(_ bytes: [UInt8]) -> Reading {
    { offset, count in offset < UInt64(bytes.count) ? Array(bytes[Int(offset)...].prefix(count)) : [] }
}
func opened(_ name: String, _ ending: String) -> (index: FrameIndex, read: Reading)? {
    let bytes = recording(name, ending)
    guard let format = FrameIndex.Format(fileExtension: ending) else { return nil }
    do {
        return (try FrameIndex.read(format, size: UInt64(bytes.count), reading(bytes)), reading(bytes))
    } catch {
        check(false, "\(name).\(ending): \(error)")
        return nil
    }
}
func pictureSize(_ index: FrameIndex, _ frame: FrameIndex.KeyFrame, _ read: @escaping Reading) -> Int? {
    do {
        let data = try index.data(of: frame, read)
        check(ElementaryStream.isKeyFrame(data, index.setup.codec), "키프레임이어야 한다")
        check(ElementaryStream.parameterSets(data, index.setup.codec) != nil, "매개변수가 있어야 한다")
        return ElementaryStream.units(data).reduce(0) { $0 + $1.count + 4 }
    } catch {
        check(false, "그림을 읽지 못함: \(error)")
        return nil
    }
}
if let (index, read) = opened("turned", "mp4") {
    check(index.keyFrames.map(\.ms) == [23, 1023, 2023, 3023], "MP4 시간 \(index.keyFrames.map(\.ms))")
    check(index.keyFrames.map(\.place) == [
        .bytes(at: 48, count: 1582), .bytes(at: 6711, count: 1202), .bytes(at: 13964, count: 1505),
        .bytes(at: 22499, count: 1765),
    ], "MP4 자리")
    check(index.quarterTurns == 1 && index.setup.codec == .h264 && index.setup.lengthSize == 4, "MP4 방향과 종류")
    for frame in index.keyFrames { check((pictureSize(index, frame, read) ?? 0) >= 1202, "MP4 그림") }
    check([-5, 500, 600, 1023, 99_999].map { index.nearest(to: $0) } == [0, 0, 1, 1, 3], "가까운 키프레임")
}
if let (index, read) = opened("hevc", "mkv") {
    check(index.keyFrames.map(\.ms) == [0, 1000, 2000, 3000], "MKV 시간 \(index.keyFrames.map(\.ms))")
    check(index.setup.codec == .hevc && index.quarterTurns == 0, "MKV 종류")
    for frame in index.keyFrames {
        let size = pictureSize(index, frame, read)
        guard case .block(let cluster, let offset, let time) = frame.place else {
            check(false, "MKV 자리")
            continue
        }
        check(offset != nil, "MKV는 묶음 안의 자리도 적는다")
        // Older files leave it out.
        let sought = FrameIndex.KeyFrame(ms: frame.ms, place: .block(cluster: cluster, offset: nil, time: time))
        check(size != nil && pictureSize(index, sought, read) == size, "MKV 묶음 안에서 찾기")
    }
}
// The same film cut out of a longer one: VLC counts from the time of the first cluster.
do {
    var later = recording("hevc", "mkv")
    // Each cluster begins with E7 and the size and value of its time.
    var clusters: [Int] = []
    for place in 0..<(later.count - 16) where later[place..<(place + 4)].elementsEqual([0x1F, 0x43, 0xB6, 0x75]) {
        clusters.append(place)
    }
    check(clusters.count == 4, "묶음 넷")
    if let first = clusters.first, let mark = later[first..<(first + 16)].firstIndex(of: 0xE7), later[mark + 1] == 0x81 {
        later[mark + 2] = 40
        let index = try? FrameIndex.read(.matroska, size: UInt64(later.count), reading(later))
        check(index?.keyFrames.map(\.ms) == [0, 960, 1960, 2960], "첫 묶음의 시간부터 센다")
    } else {
        check(false, "묶음 시간의 자리")
    }
}
for (name, ending) in [("turned", "mp4"), ("hevc", "mkv")] {
    let bytes = recording(name, ending)
    guard let format = FrameIndex.Format(fileExtension: ending) else { continue }
    // Cut off or damaged files must end in an error, not in a crash.
    for size in stride(from: 0, to: bytes.count, by: 997) {
        let cut = Array(bytes[..<size])
        _ = try? FrameIndex.read(format, size: UInt64(size), reading(cut))
        var damaged = bytes
        for place in stride(from: size % 61, to: bytes.count, by: 211) { damaged[place] ^= 0xFF }
        if let index = try? FrameIndex.read(format, size: UInt64(bytes.count), reading(damaged)) {
            for frame in index.keyFrames.prefix(20) { _ = try? index.data(of: frame, reading(damaged)) }
        }
    }
}
check(FrameIndex.Format(fileExtension: "MOV") == .mp4 && FrameIndex.Format(fileExtension: "avi") == nil, "파일 종류")

let overnight = StreamClock(beginning: (1 << 33) - 90_000)
check(overnight.ms(90_000) == 2_000, "시계가 한 바퀴 돌아도")
check(overnight.ms((1 << 33) - 180_000) == 0, "시작보다 앞선 시간")

let wishes = NewestWish<Int>()
check(wishes.put(1) && !wishes.put(2) && !wishes.put(3), "한 번만 일을 시작한다")
check(wishes.take() == 3 && !wishes.hasNext, "새 것만 남는다")
check(!wishes.put(4), "일하는 동안에는 다시 시작하지 않는다")
wishes.putBack(3)
check(wishes.take() == 4, "다시 해 볼 옛것보다 새 것이 먼저")
wishes.putBack(4)
check(wishes.take() == 4 && wishes.take() == nil && wishes.put(5), "다 하면 다음에 새로 시작한다")

var shelf = Shelf<Int, String>(limit: 10)
shelf.put("a", size: 4, for: 1)
shelf.put("b", size: 4, for: 2)
check(shelf.value(1) == "a", "넣은 것")
shelf.put("c", size: 4, for: 3)
check(!shelf.contains(2) && shelf.contains(1) && shelf.contains(3) && shelf.size == 8, "오래 쓰지 않은 것부터 버린다")
shelf.put("d", size: 5, for: 3)
check(shelf.value(3) == "d" && shelf.size == 9, "같은 것은 바꾼다")
shelf.put("e", size: 11, for: 4)
check(!shelf.contains(4) && shelf.size == 9, "너무 큰 것은 두지 않는다")
shelf.removeAll()
check(shelf.size == 0 && !shelf.contains(1), "모두 비우기")

var fine = FineScrub()
check(fine.ms(atX: 100, coarseMs: 5_000, lengthMs: 9_000_000) == 5_000, "쉬기 전에는 크게 움직인다")
fine.rest(atX: 100, ms: 1_000_000)
check(fine.ms(atX: 110, coarseMs: 1_300_000, lengthMs: 9_000_000) == 1_000_000 + 10 * AppConfig.fineMsPerPoint, "쉰 뒤 조금씩")
check(fine.ms(atX: 90, coarseMs: 0, lengthMs: 9_000_000) == 1_000_000 - 10 * AppConfig.fineMsPerPoint, "뒤로도")
let beyond = 101 + AppConfig.fineReach
check(fine.ms(atX: beyond, coarseMs: 4_000_000, lengthMs: 9_000_000) == 4_000_000 && !fine.isActive, "멀리 가면 다시 크게")
check(fine.ms(atX: 101, coarseMs: 1_030_000, lengthMs: 9_000_000) == 1_030_000, "돌아와도 다시 쉴 때까지는 크게")
fine.rest(atX: 0, ms: 500)
check(fine.ms(atX: -60, coarseMs: 0, lengthMs: 9_000_000) == 0, "시작 앞으로는 가지 않는다")

var pull = CancelPull()
pull.move(up: AppConfig.cancelReach - 1)
check(!pull.isActive, "조금 올린 것은 취소가 아니다")
pull.move(up: AppConfig.cancelReach + 1)
check(pull.isActive, "많이 올리면 취소")
pull.move(up: AppConfig.cancelReturn + 1)
check(pull.isActive, "경계에서 깜빡이지 않는다")
pull.move(up: AppConfig.cancelSlack)
check(pull.share == 0 && !pull.isActive, "비스듬히 끄는 동안은 아무 표시도 없다")
pull.move(up: (AppConfig.cancelSlack + AppConfig.cancelReach) / 2)
check(pull.share == 0.5, "올린 만큼 어두워진다")
pull.move(up: AppConfig.cancelReach * 3)
check(pull.share == 1, "끝까지 올리면 1")
pull.move(up: AppConfig.cancelReturn - 1)
check(!pull.isActive, "내려오면 다시 이동")

check(SkipSeries.isForward(x: 10, width: 800) == false && SkipSeries.isForward(x: 790, width: 800) == true, "양옆")
check(SkipSeries.isForward(x: 400, width: 800) == nil && SkipSeries.isForward(x: 0, width: 0) == nil, "가운데")
var skips = SkipSeries(isForward: true)
for _ in 1...3 { skips.add(10) }
check(skips.seconds == 30, "연타는 더해진다")

let place = SMBPlace(URL(string: "smb://nas.example/video/Folder%20A/clip%231.ts")!)
check(place?.server == "nas.example" && place?.share == "video" && place?.path == "Folder A/clip#1.ts", "SMB 주소")
check(SMBPlace(URL(string: "smb://nas.example:1445/video/a.ts")!)?.server == "nas.example:1445", "포트")
check(SMBPlace(URL(string: "smb://nas.example/video")!) == nil, "공유 폴더뿐인 주소")
check(SMBPlace(URL(string: "http://nas.example/video/a.ts")!) == nil, "SMB가 아닌 주소")

if failures > 0 { exit(1) }
print("모두 맞음")
