# 로컬 이동 기록 계약 v1

[적산 입력 계약](README.md)

이 계약은 사용자가 시작한 한 이동의 시간과 위치 원자료를 기기에 저장하는 첫 단계다. 공공 농도 정합·활동별 환기량·구간 편집·결과 revision 저장은 포함하지 않는다. 실제 기록에 합성 농도나 환기량을 넣지 않으며 추정 흡입량은 자료가 준비될 때까지 미산정이다.

## 경계와 저장

- `TripCore`: Foundation과 OS SQLite3를 사용하는 도메인·저장 계층. CLLocationManager·SwiftUI·ExposureCore에 의존하지 않는다.
- iOS 앱: Core Location 어댑터, 권한·수명주기 처리, 기록 coordinator와 화면. SQLite 작업 성공을 확인한 뒤 저장 성공을 표시한다.
- 데이터는 전용 Application Support 디렉토리에 둔다. SQLite transaction과 외래키를 사용하고 schema version을 확인한다. 모르는 미래 버전·열리지 않는 DB를 빈 저장소로 덮어쓰지 않는다.
- 위치 원자료는 서버로 전송하거나 로그에 넣지 않는다. 첫 화면은 좌표 대신 기록 상태·시각·표본 개수를 보여준다.
- iOS 저장 파일은 `completeUntilFirstUserAuthentication` 보호와 백업 제외를 적용한다. DB뿐 아니라 journal/WAL/SHM 등 생성 파일까지 확인한다. 첫 잠금 해제 전에는 접근할 수 없고, 이후 다시 잠긴 동안에는 접근할 수 있는 보호 수준이다. [Apple 파일 보호](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication).
- 디렉토리를 먼저 보호하고 DB open·쓰기·checkpoint 후 생성 또는 재생성된 DB/WAL/SHM의 보호·백업 제외 속성을 적용·확인한다. 속성 적용 실패를 무시해 수집을 계속하지 않는다. 첫 잠금 해제 전 open 실패는 저장소 사용 불가로 남기고, 다시 접근 가능해진 뒤 기존 DB에서 복구한다. [Apple 백업 제외 속성](https://developer.apple.com/documentation/foundation/urlresourcekey/isexcludedfrombackupkey).
- 실제 iPhone의 위 보호 조건은 필수다. 시뮬레이터에서 해당 보호 속성이 제공되지 않는 경우는 컴파일 대상에 한정한 명시적 분기로 다룬다. 파일 I/O 오류와 백업 제외 검증은 시뮬레이터에서도 유지하며, 이 실행을 기기 암호화·잠금 보호 증거로 쓰지 않는다. 지원 범위와 관측한 속성은 해당 실행 기록에 남긴다.

## 최소 저장 의미

실제 Swift 필드명과 DB migration은 구현 후 이 의미와 대조해 고정한다.

| 대상 | 저장할 의미 | 규칙 |
|---|---|---|
| Trip | id, 시작, nullable 종료, 상태, 시간대, revision, 기록 모드, 마지막 영속 checkpoint, 생성 환경 | `recording/interrupted/completed`, `gps/manual`, Asia/Seoul. 실제 기기·시뮬레이터·UI 시험의 생성 환경을 구분 |
| LocationSample | id, tripId, 관측시각, 수신시각, 위도·경도, 수평 정확도, 소스 | 원 관측시각을 수신시각으로 덮어쓰지 않음. 시뮬레이터·시험 위치를 실기기 관측으로 표시하지 않음 |
| SessionEvent | id, tripId, 발생시각, 원인, 필요 시 공백 시작·끝 | 권한 변경, 일시 중단, 저장 오류, 재실행 복구 등 확인 가능한 사건만 기록. 기록하지 못한 원인을 추측하지 않음 |

시각은 UTC 기준 절대 시각으로 저장하고 첫 화면의 일자 기준은 Asia/Seoul이다. 시간 범위는 `[start, end)`이다. 종료·재개 시각이 기존 시각보다 뒤로 돌아가는 입력은 정상 처리로 숨기지 않는다. 경과시간을 음수로 만들거나 완료 이동을 다시 열지 않는다.

SQLite v1의 시각 저장 형식은 Unix seconds의 `REAL`이다. 모든 입력 Date는 이 직렬화 형식으로 왕복 변환한 정밀도로 규격화한 뒤 검증·재시도 비교·fingerprint·저장에 사용한다. 같은 경계 시각을 저장 후 다시 읽을 때 Foundation 내부 epoch 변환의 반올림 때문에 다른 시각으로 판정하지 않는다. 임의 허용 오차로 서로 다른 시각을 같다고 처리하거나 기존 DB의 epoch를 바꾸지 않는다.

## 상태 전이

```mermaid
stateDiagram-v2
    [*] --> recording: 사용자가 이동 시작
    recording --> interrupted: 확인된 중단 또는 재실행 복구
    interrupted --> recording: 사용자가 이어 기록
    recording --> completed: 사용자가 종료
    interrupted --> completed: 사용자가 종료
    completed --> [*]: 삭제
```

- 한 저장소에는 종료되지 않은 이동이 최대 한 개다. `interrupted`도 활성 이동을 점유한다. 동일 transaction과 SQLite 제약(활성 상태에 대한 unique partial index 등)으로 보장하며 actor의 사전 조회만으로 보장했다고 간주하지 않는다. 연속 탭·동시 요청이 두 이동을 만들지 않아야 한다.
- 시작 시각은 사용자가 기록을 시작한 시각이다. 권한 대기·GPS 공백·수동 기록도 전체 이동 시간에 포함하며 마지막 GPS 시각으로 이동을 자동 종료하지 않는다.
- 기록 중 상태와 최신 checkpoint는 영속 저장한다. 재실행에서 미완료 recording이 발견되면 마지막 checkpoint 이후를 불확실한 공백으로 남기고 interrupted로 복구한다. 사용자가 이어 기록하거나 종료하기 전 GPS를 자동 시작하지 않는다.
- 이벤트 처리는 재수신·재실행해도 같은 사건을 중복 생성하지 않는다. 종료 재시도는 완료된 종료시각을 바꾸지 않으며, 삭제 재시도는 이미 삭제된 자료를 되살리지 않는다.
- 시작 요청에는 안정된 trip/operation ID를 사용한다. 동일 요청 재시도는 저장된 결과를 반환하고 다른 시작 요청은 활성 이동이 있으면 conflict다. resume/interrupt/complete의 같은 목표 상태 재시도는 원 상태·시각을 유지한다. 변경 없는 재시도에서 revision을 올리지 않는다.
- 같은 요청인지 판단할 때 ID뿐 아니라 원 요청의 전체 의미를 비교한다. 시작 당시 모드는 이후 변경된 현재 모드와 분리해 보존하고, 위치 추가 요청은 표본 payload와 commit 시각을, 모드 변경 요청은 목표 모드를 구분한다. 같은 ID에 다른 payload가 오면 성공한 재시도로 숨기지 않고 conflict로 처리한다.
- 명시적 interrupt는 확인한 원인과 공백을 상태·checkpoint·revision과 함께 영속화한다. 저장/삭제 실패를 프로세스 재실행이나 위치 오류로 바꾸어 기록하지 않는다. 완료·중단 시 마지막 명시 기록 모드는 보존하며, 수집 중지는 상태와 coordinator가 통제한다.
- checkpoint는 마지막 GPS 관측시각이 아니라 실제 commit된 recorder heartbeat 또는 수신 처리 경계다. sample/event와 checkpoint의 전진은 같은 transaction으로 저장한다. DB에 쓰지 못한 시각을 메모리에서만 앞당겨 복구 기준으로 쓰지 않는다.
- 단순 GPS 신호 부족과 프로세스 중단은 다른 사건이다. GPS가 없는 동안에도 이동 시간은 유지한다. 새 위치 수신은 이전 공백을 관측 경로로 채운다는 뜻이 아니다.
- 수동 기록은 GPS 없이 시작·종료할 수 있다. 권한 거부·제한·서비스 비활성화를 설명하고 사용자가 가능한 기록 방식을 선택할 수 있게 한다.

## 위치 입력과 비동기 경계

- 좌표·정확도·시각은 유한해야 한다. 위도·경도 범위를 벗어나거나 정확도가 음수인 값, 이동 시작 전 cached 위치, 수신시각보다 미래인 관측은 정상 위치로 채택하지 않는다.
- 동일 위치 관측의 재전달을 수신시각이 달라졌다는 이유만으로 새 관측으로 늘리지 않는다. v1 중복 키는 `tripId + source + observedAt + latitude + longitude + horizontalAccuracy`이며 receivedAt·임의 UUID를 제외한다. 같은 시각의 다른 원 관측을 임의로 평균하지 않는다. 출처를 확인하지 못하면 unknown으로 두며 device로 추정하지 않는다.
- 활성 세션 안의 유효한 역순 수신은 원 관측시각을 보존하고 조회 시 정렬한다. 이동 시작 또는 현재 재개 시각 이전의 cached 위치는 새 세션에 채택하지 않는다. 거부 표본은 좌표를 포함하지 않은 사유·개수 이벤트로 남긴다. [Apple 위치 delegate](https://developer.apple.com/documentation/corelocation/cllocationmanagerdelegate), [수평 정확도](https://developer.apple.com/documentation/corelocation/cllocation/horizontalaccuracy).
- delegate가 종료·삭제 뒤 늦게 호출되거나 이전 이동의 비동기 응답이 도착해도 새 이동에 섞이지 않아야 한다. 수신 작업은 해당 이동 식별자와 세션을 확인한다.
- 권한 요청·GPS 시작은 사용자의 시작 또는 이어 기록 동작에 연결한다. 화면을 열었다는 이유만으로 위치 권한을 요청하지 않는다.
- 앱 Info.plist에는 `NSLocationWhenInUseUsageDescription`을 설정한다. 첫 문구는 “시작한 이동의 경로와 시간을 기기에 기록하기 위해 위치를 사용합니다. 기록 중에는 화면이 꺼져도 위치를 받을 수 있습니다.”로 한다. 빌드된 앱의 키·문구와 실제 요청 시점을 확인한다. 이번 단계는 Always 권한을 요청하지 않는다. [Apple When In Use 권한](https://developer.apple.com/documentation/corelocation/cllocationmanager/requestwheninuseauthorization()).
- 종료·삭제·권한 거부 시 위치 업데이트를 멈춘다. 저장이 실패하면 성공 화면으로 넘어가지 않고 실패 상태를 보여주며 추가 수집을 통제한다.
- 환경·활동·승강장·객차를 GPS만으로 확정하거나 위치 공백을 직선 관측으로 보간하지 않는다.

## 백그라운드와 복구 범위

첫 어댑터는 CLLocationManager 표준 업데이트를 사용한다. 백그라운드 위치는 `UIBackgroundModes=location`과 `allowsBackgroundLocationUpdates`를 함께 구성하고, 사용자가 전경에서 시작한 이동에 한정한다. 필요한 설정 없이 background flag만 켜면 실행 오류가 발생할 수 있다. [Apple background 설정](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates).

첫 버전은 `pausesLocationUpdatesAutomatically=false`를 명시한다. 예상 밖 pause/resume delegate가 오면 이벤트·공백을 남기고 연속 수집 성공으로 표시하지 않는다. `locationUnknown`은 일시적인 위치 부재로 처리하고, denied·서비스 비활성화는 GPS를 멈춘 뒤 수동 기록 또는 중단 상태로 설명한다. 종료·삭제·중단은 `stopUpdatingLocation`과 background flag 해제를 함께 수행한다. [Apple 자동 pause](https://developer.apple.com/documentation/corelocation/cllocationmanager/pauseslocationupdatesautomatically).

pause 뒤 resume 없이 종료·수동 전환·실패 중단이 발생해도 열린 pause부터 그 경계까지의 공백을 남긴다. 공백 저장 실패 시 원 명령과 시각을 보존해 재시도하며, 메모리 상태를 지우는 것으로 확인된 공백을 잃지 않는다.

표준 업데이트는 앱 종료 후 새 위치 전달을 계속 보장하지 않는다. 잠금·백그라운드·강제 종료·OS에 의한 중단은 실제 기기에서 별도로 관찰하고, 시뮬레이터 시험만으로 실제 출퇴근 기록 성공이라고 판정하지 않는다. [Apple 표준 업데이트](https://developer.apple.com/documentation/corelocation/cllocationmanager/startupdatinglocation()).

## 삭제와 실패

삭제 identity·확인·보호 실패 재확인·메모리 정리 범위는 [삭제 검증 계약](privacy-deletion-v1.md)을 함께 따른다. 개별 이동 삭제는 문자열 ID뿐 아니라 이동 생성 generation을 같은 transaction에서 대조한다.

개별 이동 삭제는 연결된 위치·이벤트를 같은 transaction에서 삭제한다. 전체 삭제도 연관 자료를 남기지 않는다. 활성 이동 삭제를 확정하면 먼저 수집을 멈추고 삭제 결과를 확인한다. coordinator가 이미 받은 비동기 응답이 삭제된 이동을 다시 쓰지 못하게 한다.

활성 이동 삭제가 DB 오류로 실패하면 GPS를 자동 재시작하지 않는다. coordinator는 기존 세션 token을 무효화한 채 저장 오류·중단 상태를 표시하고, 다음 DB 접근 성공 때 interrupted와 공백을 영속화한다. 그동안 DB에 남은 recording을 UI의 정상 수집 상태로 표시하지 않는다. 기록 재개는 복구 성공 후 사용자가 선택한다.

삭제·쓰기 실패는 오류로 표시하고 재시도할 수 있어야 한다. 논리적 조회에서 사라짐, SQLite 공간 회수, 저장 매체의 물리적 복구 불가능성은 서로 다른 주장이다. 이번 단계가 검증하지 않은 삭제 보장을 문서·화면에 쓰지 않는다.
