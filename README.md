# Zap

[최신 Zap 앱 다운로드](https://github.com/Taeksu0710/zap/releases/latest/download/Zap.zip) · Apple Silicon Mac · macOS 14 이상

FastFind(youngsam.net/programs/fastfind, Windows용 Rust 파일 검색기)의 macOS 네이티브 클론. NTFS MFT/USN 저널 대신 `getattrlistbulk()` 전체 스캔 + FSEvents 실시간 감지로 같은 목표(수십만 파일을 sub-10ms급으로 검색)를 달성한다. 핵심 차별점은 **한글 초성 검색**(예: `ㄴㄴ` → "나눔고딕" 매칭).

개인용 도구(공증 없음, ad-hoc 서명)로 개발 중이며, 패키지 이름은 여전히 `FindFast`이지만 앱 자체는 **Zap**으로 리브랜딩됐다.

## 현재 상태

**완료**
- 병렬 디렉토리 스캔(`getattrlistbulk` C shim) + trigram/초성 역색인 기반 검색
- 인덱스 영속화 — 커스텀 바이너리 포맷(`~/Library/Application Support/FindFast/index.bin`)에 저장, 재실행 시 전체 재스캔 없이 즉시 로드
- FSEvents 기반 실시간 갱신 — 파일 생성·삭제·이름 변경 후 현재 검색을 자동으로 갱신하고, 재시작 시 저장된 이벤트 번호부터 변경 이력을 확인
- **앱 시작 시 최근 파일 즉시 표시** — 검색어 없이 열면 수정일 최신 순으로 최대 500개가 나온다. 검색창에 커서도 자동으로 들어가 있어 바로 타이핑 시작 가능
- **정렬 기능** — 관련도 / 이름 / 수정일 / 생성일 Picker. 기본값은 수정일 내림차순(최신 먼저). 시간이 같으면 이름과 상위 경로로 순서를 고정
- **수정일·생성일 양쪽 표시** — 결과 행마다 "수정 N일 전 · 생성 N일 전" 형태로 표기
- **수정일 정렬 fast path** — 빌드 시 `mtimeSortedIndices`(mtime 내림차순 인덱스)를 미리 계산해두어, 빈 쿼리나 짧은 검색어처럼 후보가 전체인 경우 O(N log N) 정렬 없이 순서대로 순회하다 limit 도달 즉시 종료
- 검색 결과 더블클릭으로 `NSWorkspace`를 통해 바로 열기
- 스캔 루트는 실행 사용자의 홈 디렉토리로 자동 설정(`NSHomeDirectory()` 기반), 경로 필드 왼쪽 폴더 아이콘을 눌러 `NSOpenPanel`로 원하는 폴더로 변경 가능
- CLI(`findfast`)와 GUI(`Zap.app`) 양쪽 지원, 같은 `FindFastCore` 엔진 공유
- Dock 아이콘 + 앱 번들 패키징(`scripts/build_app.sh`), `scripts/install_app.sh`로 `/Applications`에 배포 설치 가능
- Full Disk Access 온보딩 — 미부여 상태면 앱 실행 시 한 번만 안내 얼럿 표시(시스템 설정으로 바로 이동 버튼 포함)
- **인덱스 빌드 병렬화** — `IndexBuilder.build(from:)`를 CPU 코어 수만큼 샤딩해 병렬 처리. 수정일 순서와 초성 및 확장자별 후보를 미리 계산
- CLI와 GUI가 기본 루트(홈 디렉토리)를 공유해 같은 `index.bin` 캐시를 재사용 — 번갈아 실행해도 서로의 캐시를 무효화하지 않음
- UI 폴리시: 검색창 pill 스타일, 결과 행 hover 하이라이트, 우클릭(Finder에서 보기/경로 복사), 상태 전환 애니메이션

**검색 예시**

| 검색어 | 동작 |
|---|---|
| `ㄴㄴ` | 나눔처럼 연속된 초성과 일치하는 이름 검색 |
| `*.pdf` 또는 `ext:PDF` | 대소문자를 구분하지 않고 확장자 검색 |
| `report *.pdf *.txt` | 이름에 report가 있고 확장자가 pdf 또는 txt인 항목 검색 |
| `ㄴㄴ ext:ttf` | 초성과 확장자를 함께 검색 |

CLI에서는 셸이 별표를 해석하지 않도록 검색어를 따옴표로 감싼다. 예를 들어 `swift run findfast -s 'report *.pdf' -p .`으로 현재 폴더를 검색한다. 경로는 절대경로로 변환하며 존재하지 않는 폴더나 잘못된 인자는 오류로 종료한다.

**미구현 (원 계획의 Phase 2+)**
- 쿼리 문법 확장(`size:` `mtime:` `type:` `dupe:` 등)
- 메뉴바 상주 + 전역 단축키
- QuickLook 미리보기 패널
- Finder 우클릭 확장(FinderSync)
- `content:` 파일 내용 검색
- REST API

## 스캔 범위는 홈 디렉토리로 한정 (의도된 결정)

GUI(`Zap.app`)의 기본 스캔 루트는 **홈 디렉토리**(`NSHomeDirectory()`, 예: `/Users/<user>`)다. `/Applications`, 다른 사용자 폴더, 외장 볼륨 등 그 바깥은 검색되지 않는다.

FastFind(Windows)는 `C:` 드라이브 전체를 인덱싱하지만, 이 macOS 버전은 **개인 파일 검색 용도로는 홈 디렉토리만으로 충분하다고 판단해 의도적으로 범위를 좁혔다** — 전체 디스크로 확장하려면 Full Disk Access 권한이 필요해지고 인덱스 크기도 크게 늘어나는데, 그 비용 대비 실익이 적다고 확인된 결정이다. 전체 디스크 스캔이 필요해지면 `Scanner.swift`의 `defaultSkipPaths`(firmlink 중복 제거용)가 이미 "/"를 루트로 스캔하는 상황을 가정하고 작성돼 있어 큰 재작업 없이 확장 가능하다.

CLI(`findfast`)는 `-p` 플래그로 임의의 루트를 지정할 수 있어, 필요하면 `findfast -s <term> -p /` 로 전체 디스크도 검색 가능하다(단, GUI 기본값과는 무관).

## 아키텍처

```
Sources/
  CFFBulk/                # getattrlistbulk() C shim
  FindFastCore/           # 엔진 전체 (SPM 라이브러리)
    Scanner/              # 병렬 디렉토리 스캔, NFC 정규화
    IndexStore/            # actor 기반 인덱스 보관 + trigram/초성 검색
    Persistence/           # 바이너리 인덱스 직렬화(IndexFile) / 사이드카 메타데이터
    Watcher/               # FSEvents 브리징, dirty 경로 재조정
    QueryParser/           # 쿼리 문자열 파싱 (현재: 이름/초성만)
  findfast/                # CLI 실행파일
  FindFastApp/             # SwiftUI GUI (Zap)
  findfast-tests/          # 경량 자체 테스트 러너 (XCTest 미사용)
Resources/AppIcon.icns      # Zap 아이콘
scripts/build_app.sh        # Zap.app 번들 패키징 스크립트 (.build/Zap.app에 생성)
scripts/install_app.sh      # release 빌드 후 /Applications/Zap.app으로 설치
```

`IndexStore`는 `actor`로 격리되어 있어 검색(reader)과 재조정/저장(writer)이 동시에 발생해도 안전하다 — writer가 교체하기 전까지는 이전 스냅샷으로 응답한다.

## 빌드 & 실행

**요구 사항**
- macOS 14 이상
- Xcode Command Line Tools (`xcode-select --install`)

**CLI**
```bash
swift run findfast -s <검색어> [-p <루트경로>]
```

**GUI (Zap.app) — 개발용 빌드**
```bash
./scripts/build_app.sh debug    # 또는 release
open .build/Zap.app
```
스크립트가 `.build/Zap.app`을 조립하고(Info.plist, 아이콘, ad-hoc 코드사인 포함) 즉시 실행 가능한 번들을 만든다.

**GUI (Zap.app) — /Applications에 배포 설치**
```bash
./scripts/install_app.sh
```
release 구성으로 빌드한 뒤 `/Applications/Zap.app`으로 설치한다. 복사본의 서명을 확인하고 기존 Zap을 임시로 보관한 후 교체하며, 이동에 실패하면 이전 설치본 복구를 시도한다. 이후로는 Dock/Spotlight/Finder에서 일반 앱처럼 실행 가능 — 터미널이나 프로젝트 디렉토리에 의존하지 않는다. 코드를 수정한 뒤 다시 반영하려면 같은 스크립트를 재실행하면 된다.

**다른 사람에게 공유하기**
```bash
./scripts/package_for_sharing.sh
```
`dist/Zap.zip`에는 `Zap.app`, 한국어 실행 안내서(`HOW_TO_OPEN.txt`), MIT 라이선스가 들어 있다. 별도로 `dist/Zap.zip.sha256`을 생성한다. 앱은 ad-hoc 서명만 적용했고 Apple 공증을 받지 않았다. 실행 전 다운로드 출처를 확인한다.

**테스트**
```bash
swift run findfast-tests
swift run -c release findfast-tests --benchmark  # 가상 파일 45만 건, 최대 500건 반환, 7회 중앙값
```

## 알려진 제약

- **캐시 호환성** — 긴 경로를 지원하는 v3 포맷을 사용한다. 구버전 캐시, 손상된 캐시, 다른 루트나 볼륨, 이벤트 이력을 읽을 수 없는 경우 다시 스캔한다. CLI와 GUI는 마지막으로 저장한 루트 하나를 공유한다.
- **실시간 감시** — 이벤트 처리는 비동기다. 감시가 중단되거나 결과가 최신 상태가 아니면 ‘다시 스캔’을 사용한다.
- **접근 제한** — 읽을 수 없는 하위 폴더 수를 표시하고 불완전한 스캔 결과는 디스크에 저장하지 않는다. 기본 제외 폴더(`Library`, `.git`, `node_modules` 등)는 누락 수에 포함하지 않는다.
- **재조정 시 인덱스 전체 재빌드** — FSEvents로 인한 재조정은 변경된 디렉토리만 재스캔하지만, trigram 인덱스는 전체를 다시 빌드한다. 대규모 환경에서 재조정이 잦으면 반복 비용이 쌓일 수 있다.
- **ad-hoc 서명 한계** — 재설치(`install_app.sh` 재실행)할 때마다 서명 식별자가 바뀌어 Full Disk Access 권한이 초기화된다. self-signed 인증서로 고정 서명을 시도했으나 `errSecInternalComponent`로 실패해 보류 중.
