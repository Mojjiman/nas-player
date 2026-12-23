# nas-player

NAS 폴더(SMB)와 Stash의 영상을 재생하고, 보던 시점에 태그를 달아 바로 이동하는 개인용 iOS 플레이어.

지금은 **0.0.1 시험 앱**이다. VLCKit을 넣은 앱이 무료 Apple ID로 설치되는지, NAS·Stash의 영상과 4K가 재생되는지만 본다. 시간 태그는 아직 없다.

- 대상: iPhone, iOS 17 이상
- 저장소: GitHub 비공개(Mac이 없어 Actions macOS 러너로 빌드)
- 재생 엔진: MobileVLCKit 3.7.5 (LGPL v2.1). 저장소에 넣지 않고 `scripts/fetch-vlckit.sh`가 해시를 확인하며 받는다.
- 비밀번호와 API 키는 iPhone Keychain에만 둔다. 앱 로그에서도 가린다.

## 빌드

PR을 열거나 Actions에서 수동 실행하면 `.github/workflows/ios.yml`이 서명 없는 IPA(`NasPlayer-unsigned-ipa`)를 만든다.

## 설치

- PC의 iloader(USB, Import IPA)로 설치한다.
- **`nas-sideload-refresh` 데몬으로 설치하지 않는다.** 데몬은 앱 하나만 다뤄서 TunnelBrowser를 밀어낼 수 있다.
- **데몬이 쓰는 Apple ID를 iloader에 쓰지 않는다.** 개발 인증서가 서로 폐기된다.

## 시험할 것

1. 앱이 설치되고 열린다(동적 프레임워크 서명).
2. NAS 폴더 목록이 나오고 영상이 재생된다.
3. Stash 목록이 나오고 영상이 재생된다.
4. 4K에서 재생 정보의 "버림"이 계속 늘지 않고, 메모리와 발열이 버틸 만하다. 진단 로그에 `videotoolbox`가 있으면 하드웨어 디코딩이다.
