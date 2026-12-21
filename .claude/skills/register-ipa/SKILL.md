---
name: register-ipa
description: 저장소 루트에 놓인 iOS .ipa 파일을 해석해 apps/ 아래에 등록(신규)하거나 업데이트하고 index.html 설치 목록을 갱신한다. 사용자가 IPA를 루트에 올렸다고 하거나, "ipa 등록", "앱 등록해줘", "앱 추가", "앱 버전 업데이트"를 요청할 때 사용한다.
---

# IPA 등록

먼저 운영체제를 확인한다. macOS이면 스크립트를 쓰지 않고 [macOS에서는](#macos에서는) 절차를 따른다.

Windows에서는 스크립트가 IPA의 이름·번들 ID·버전·최소 iOS·아이콘·서명 정보를 읽어 `apps/<폴더>/`에 `<폴더>.ipa`, `<폴더>_manifest.plist`, `icon.png`를 만들고 `index.html`에 항목을 넣는다. 매니페스트나 `index.html`을 손으로 고치지 않는다.

## Windows 절차

PowerShell 도구로, 저장소 루트에서 실행한다. (Python·Node는 필요 없다.)

1. 먼저 확인한다. 파일은 바뀌지 않는다.
   ```powershell
   & .\.claude\skills\register-ipa\scripts\register-ipa.ps1 -Inspect
   ```
2. `[오류]`가 없으면 같은 명령을 `-Inspect` 없이 실행한다. 루트의 IPA는 `apps/`로 **이동**된다.
3. `git status`와 `git diff -- index.html apps/*/*.plist`로 결과를 확인한다.
4. 앱 이름, 버전, 신규/업데이트 여부, 등록 경로와 `[경고]` 내용을 사용자에게 알린다.

커밋과 푸시는 사용자가 요청할 때만 한다. 푸시하면 GitHub Pages로 IPA가 바로 공개된다.

## macOS에서는

현재 운영체제가 macOS(`uname`이 `Darwin`)이면 **위 스크립트를 실행하지 않는다.** Windows 전용이다. PowerShell을 설치해서 돌리려 하지 말고, macOS 기본 도구로 같은 결과를 직접 만든다. 아래는 아직 Mac에서 검증하지 않은 방법이므로, 명령이 실패하면 상황에 맞게 다른 방법을 찾는다.

1. IPA를 저장소 밖 임시 폴더에 푼다: `tmp=$(mktemp -d) && unzip -q <파일>.ipa -d "$tmp"`
2. `plutil -p "$tmp"/Payload/*.app/Info.plist`로 `CFBundleIdentifier`, `CFBundleShortVersionString`(없으면 `CFBundleVersion`), `MinimumOSVersion`, 이름을 읽는다. 한국어 이름은 `ko.lproj/InfoPlist.strings`에 있다.
3. `security cms -D -i "$tmp"/Payload/*.app/embedded.mobileprovision`으로 서명 방식(`ProvisionsAllDevices`가 있으면 In-House)과 `ExpirationDate`를 확인한다. 만료됐거나 30일 안에 만료되면 사용자에게 알린다.
4. `apps/*/*.plist`의 `bundle-identifier`와 비교해 신규인지 업데이트인지 정하고, 아래 "동작 규칙"을 따른다. 다음 경우에는 파일을 바꾸지 말고 사용자에게 알린다: 등록된 것보다 낮은 버전, 100MB 초과, 다른 앱이 이미 쓰는 폴더 이름. 폴더 이름은 영문 소문자·숫자·`_`·`-`만 쓴다.
5. 앱 폴더의 `AppIcon60x60@2x.png` 등 가장 큰 iPhone 아이콘을 `sips -s format png <원본> --out apps/<폴더>/icon.png`로 표준 PNG로 변환한다. 변환한 파일에 `CgBI`가 남아 있지 않은지 확인한다(`head -c 64 icon.png | grep -a CgBI`).
6. 기존 앱의 매니페스트와 `index.html`의 `<li>` 항목을 본떠 같은 형식으로 작성한다. 업데이트면 해당 항목의 버전과 최소 iOS만 고치고, 신규면 목록 맨 끝에 추가한다. `plutil -lint`로 매니페스트를 검사한다.
7. 모두 끝난 뒤 루트의 IPA를 `apps/<폴더>/`로 옮기고 임시 폴더를 지운다. 결과 확인과 보고는 Windows 절차 3~4와 같다.

## 동작 규칙

- 번들 ID가 이미 등록돼 있으면 업데이트다. 기존 폴더, 파일 이름, 표시 이름을 유지한다.
- 신규 앱의 폴더 이름은 IPA 파일 이름(소문자)이다.
- 신규 앱의 표시 이름은 한국어 이름, `CFBundleDisplayName`, `CFBundleName` 순으로 고른다.

## 스크립트 옵션 (Windows)

| 옵션 | 용도 |
| --- | --- |
| `-Ipa <경로>` | 특정 파일만 처리. 생략하면 루트의 모든 `*.ipa` |
| `-Name <폴더>` | 신규 앱의 폴더 이름. IPA 파일 이름에 한글이나 공백이 있을 때 필요 |
| `-Title <이름>` | 표시 이름 지정 |
| `-Icon <png>` | IPA에 아이콘이 없을 때 지정 |
| `-Force` | 등록된 것보다 낮은 버전으로 교체. 사용자가 원한다고 확인한 경우에만 사용 |

`-Name`이 필요하면 번들 ID나 실행 파일 이름을 참고해 짧은 영문 이름을 정하고, 정한 이름을 사용자에게 알린다.
