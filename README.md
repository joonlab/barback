<div align="center">

<img src="assets/AppIcon.svg" width="168" alt="Barback app icon" />

# Barback

macOS 메뉴바 아이콘을 정리하는 앱입니다.
골라 둔 아이콘만 메뉴바에 정한 순서로 남기고, 나머지는 패널에서 엽니다.

![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-6_toolchain-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-22c55e)
![Status](https://img.shields.io/badge/status-v0.2-blue)

</div>

---

## 무엇을 해결하나

노치가 있는 맥북은 메뉴바 오른쪽에 아이콘을 12~16개쯤만 놓을 수 있습니다. 그보다 많으면 macOS 가 넘치는 아이콘을 화면 밖으로 밀어내고, 어느 것이 남을지는 사용자가 정할 수 없습니다. 아이콘 폭이 바뀌거나 앱이 다시 뜨면 보이는 구성이 달라지고, 배터리 같은 아이콘이 사라지기도 합니다.

Barback 은 메뉴바를 두 구역으로 나눕니다.

| 구역 | 내용 |
|---|---|
| 항상 보임 | 사용자가 고른 아이콘. 정한 순서대로 유지합니다. |
| 숨김 | 나머지 전부. 화면 밖에 두고 Barback 패널에서 엽니다. |

새로 생긴 아이콘은 숨김 구역으로 들어가므로 보이는 구역에 끼어들지 않습니다.

## 기능

- 항상 보일 아이콘과 순서를 설정 창에서 정합니다. 배치가 어긋나면 자동으로 되돌립니다(끌 수 있음).
- Barback 아이콘을 누르면 숨긴 아이콘이 패널에 뜹니다. 저장해 둔 그림으로 바로 뜨고, 뒤에서 새로 캡처해 바꿉니다.
- 패널에서 아이콘을 누르면 그 앱의 메뉴가 열립니다. 숨김 구역의 아이콘은 메뉴바로 잠깐 꺼내 연 뒤, 메뉴가 닫히면 되돌립니다.
- 패널에서 글자를 치면 이름으로 걸러집니다. 화살표·Return·Esc 로 조작합니다.
- 패널의 아이콘을 우클릭하면 "메뉴바에 항상 보이게 고정"을 고를 수 있습니다.
- 전역 단축키 ⌥⌘B 로 패널을 엽니다(설정에서 켬).
- 다른 디스플레이에 그려지는 메뉴바 복사본은 목록에서 뺍니다(같은 아이콘이 두 번 나오지 않음).

## 설치

```bash
git clone https://github.com/joonlab/barback.git
cd barback
bash scripts/bundle.sh release          # Barback.app 을 만든다(ad-hoc 서명)
cp -R Barback.app /Applications/
open -a Barback
```

코드서명 인증서가 있으면 `BARBACK_SIGN_ID=<인증서 해시>` 를 붙여 빌드합니다. ad-hoc 서명은 빌드할 때마다 권한을 다시 줘야 합니다.

### 권한

시스템 설정 > 개인정보 보호 및 보안에서 다음을 허용합니다.

- 손쉬운 사용: 아이콘을 옮기고 메뉴를 여는 데 필요합니다.
- 화면 기록: 메뉴바 창 이름을 읽고 아이콘 그림을 캡처하는 데 필요합니다. 허용한 뒤 Barback 을 다시 실행해야 적용됩니다.

두 권한이 모두 있어야 구역을 나눕니다. 하나라도 없으면 메뉴바를 건드리지 않고 기다립니다.

### 처음 실행하면

지금 메뉴바에 보이는 아이콘과 배터리를 "항상 보임"으로 등록하고, 나머지를 숨김 구역으로 보냅니다. 노치 오른쪽 공간에 들어가는 만큼만 등록합니다. 그 뒤 Barback 아이콘 우클릭 > 설정에서 바꿉니다.

## 사용법

| 동작 | 결과 |
|---|---|
| Barback 아이콘 클릭 | 숨긴 아이콘 패널 열기·닫기 |
| Barback 아이콘 우클릭 | 설정, 지금 정렬, 자동 되돌리기 켬·끔, 로그 보기, 종료 |
| 패널에서 아이콘 클릭 | 그 아이콘의 메뉴 열기 |
| 패널에서 ⌥ 클릭 | 그 아이콘의 우클릭 메뉴 열기 |
| 패널에서 아이콘 우클릭 | 열기, 우클릭 메뉴 열기, 항상 보이게 고정 |
| 설정 창에서 드래그 | 항상 보임 순서 바꾸기(위 = 메뉴바의 왼쪽) |

명령행으로 실행 중인 Barback 을 조작할 수 있습니다.

```bash
/Applications/Barback.app/Contents/MacOS/Barback --toggle-panel   # 패널 열기·닫기
/Applications/Barback.app/Contents/MacOS/Barback --settings       # 설정 창
/Applications/Barback.app/Contents/MacOS/Barback --arrange        # 지금 정렬
/Applications/Barback.app/Contents/MacOS/Barback --dump           # 현재 배치와 정렬 계획 출력(아무것도 옮기지 않음)
```

로그는 `~/Library/Logs/Barback.log` 에 남습니다.

## 폭 한도

항상 보임 아이콘의 폭 합계(시계·제어 센터·Barback 아이콘 포함)가 노치 오른쪽 공간을 넘으면, 넘치는 아이콘은 목록의 위쪽(메뉴바의 왼쪽)부터 숨김 구역에 둡니다. 넘친 채로 두면 macOS 가 왼쪽 아이콘들을 가리고 순서를 뒤섞기 때문입니다. 설정 창 위쪽에 사용 폭과 한도가 나옵니다.

마이크·카메라 사용 표시처럼 macOS 가 자리를 정하는 표시는 옮기지 않고, 그 폭만큼 한도에서 뺍니다.

## 구조 (`Sources/Barback`)

| 파일 | 하는 일 |
|---|---|
| `main.swift` · `AppDelegate.swift` | 실행 진입점, 명령행 처리, 권한 요청 |
| `AppController.swift` | Barback 아이콘과 구분선 생성, 패널·설정·엔진 연결 |
| `WindowServer.swift` | 비공개 함수 연결: 메뉴바 창 목록, 창 프레임, 합성 캡처 |
| `ItemIdentity.swift` | 각 창이 어느 앱의 아이콘인지 식별(손쉬운 사용 프레임 대응) |
| `BarSnapshot.swift` | 한 시점의 메뉴바 배치. 활성 메뉴바 줄만 담는다 |
| `IconStore.swift` | 아이콘 그림 캡처와 메모리·디스크 캐시 |
| `EventSynth.swift` | ⌘-드래그 합성으로 옮기기, 클릭 합성 |
| `Activator.swift` | 아이콘 메뉴 열기(누르기 동작 우선, 안 되면 합성 클릭) |
| `LayoutStore.swift` | 고정 목록과 설정 저장 |
| `LayoutEngine.swift` | 배치 감시, 정렬 계획, 적용, 숨긴 아이콘 잠깐 꺼내기 |
| `RevealPanel.swift` | 패널 |
| `SettingsWindowController.swift` | 설정 창 |
| `Hotkey.swift` · `Log.swift` | 전역 단축키, 로그 |

## macOS 26 (Tahoe) 에서 확인한 사실

26.6.2 에서 직접 재어 확인한 내용입니다.

- 메뉴바 아이콘 창은 전부 Control Center 소유입니다. 어느 앱 것인지는 각 앱의 `AXExtrasMenuBar` 자식 프레임과 창 프레임을 맞춰 알아냅니다.
- 디스플레이가 둘 이상이면 아이콘 창이 디스플레이마다 한 세트씩 있습니다. 활성 메뉴바 쪽이 실제 창이고 다른 쪽은 복사본입니다. 시계 창이 있는 줄로 실제 창 줄을 고릅니다.
- 화면 밖 아이콘까지 포함한 창 목록은 `CGSGetProcessMenuBarWindowList` 로 얻습니다.
- 그림은 `SLWindowListCreateImageFromArray` 로 창 여러 개를 한 장에 받아 프레임으로 자릅니다. 창 40개가 15~30ms 입니다. ScreenCaptureKit 창별 캡처는 창당 130ms 이상이고 화면 밖 창은 실패합니다.
- 옮기기는 ⌘ 를 누른 mouseDown 과 mouseUp 을 목적지 좌표에서 합성합니다. 놓은 점이 들어 있는 아이콘의 왼쪽에 끼워집니다. 메뉴바는 오른쪽 정렬이라 아이콘을 집는 순간 그 왼쪽 아이콘들이 집은 아이콘 폭만큼 오른쪽으로 옵니다. 왼쪽으로 옮길 때는 그만큼 좌표를 더해야 합니다.
- status item 의 length 를 아주 크게 주면 약 5,016pt 로 잡히고, 그 왼쪽 아이콘은 화면 밖으로 밀립니다. 구분선은 이 방식입니다.
- 노치 화면에서 아이콘 왼쪽 끝이 노치 오른쪽 경계보다 약 16pt 이상 오른쪽이어야 보입니다.

## 알려진 한계

- 비공개 함수에 의존합니다. macOS 판올림 때 동작이 바뀔 수 있습니다.
- 아이콘을 옮기는 동안 커서가 0.1~0.2초쯤 목적지로 갔다가 돌아옵니다. 마우스가 움직이는 동안에는 옮기기를 미룹니다.
- 시계와 제어 센터는 macOS 가 자리를 고정합니다.
- 시스템 설정 > 메뉴 막대에서 꺼 둔 앱은 목록에 나오지 않습니다.
- 메뉴바 자동 숨김을 켠 상태는 시험하지 않았습니다.

## 라이선스

[MIT License](LICENSE) © 2026 JoonLab (준랩) · PARK JOON

포크하거나 코드를 가져다 쓸 때는 저작권 표시와 라이선스 전문을 유지해 주세요.

> Based on **Barback** by JoonLab (준랩) — https://github.com/joonlab/barback

메뉴바 조작 방식은 오픈소스 [Ice](https://github.com/jordanbaird/Ice) 와 [Thaw](https://github.com/thaw-app/Thaw)(둘 다 GPLv3)의 동작 원리를 조사한 뒤 새로 구현했습니다. 두 프로젝트의 소스는 복사하지 않았습니다.

## 기여

이슈와 PR 을 받습니다. 버그를 알릴 때는 macOS 버전, 디스플레이 구성, `Barback --dump` 출력, 로그를 함께 적어 주세요.
