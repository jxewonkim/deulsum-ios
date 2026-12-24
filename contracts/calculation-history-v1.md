# 계산 이력·재계산 계약 v1

[실외 시나리오](outdoor-station-scenario-v1.md) · [로컬 구간](trip-segments-v1.md)

## 목적과 기존 계약의 변경

완료 이동에서 사용자가 명시적으로 저장한 관측소 시나리오의 전체 입력과 결과를 단말에 보관한다. 재실행 후 과거 계산을 읽고 현재 구간·새로 조회한 관측으로 다시 계산해 별도 이력으로 저장한다. 같은 계산을 반복 저장하거나 재시도해도 흡입량을 더하지 않는다. 과거와 새 결과의 질량을 합산하지 않는다.

실외 시나리오의 과학적 정책·raw pending/false/null·modeled·전체 분모·PM별 nil/0/소계와 명시적 선택은 유지한다. 이 계약은 실외 시나리오의 메모리 전용 규칙 중 **‘이 결과 저장’으로 확정한 전체 snapshot과 결과**에 대해서만 로컬 영속 보관을 허용한다. 저장하지 않은 초안과 가정은 계속 메모리 전용이다. 원자료·연령·가정을 서버나 로그로 보내지 않는다. 기존 보호 디렉토리의 동일 SQLite 파일에 보관하고 이동 삭제 때 함께 제거한다.

초기 새 계산은 여전히 구간·연령·강도·세 가정이 미선택이다. 사용자가 과거 이력의 입력을 명시적으로 불러온 경우에만 연령·강도를 제안한다. 선택 구간과 세 확인은 모두 다시 선택한다. 이전의 실외 구간이 삭제·변경되었는데도 과거 구간을 현 입력으로 되살리지 않는다. 여러 이동의 하루 합산, 자동 주기 수집·재계산, 새 과학 모델·지하철 적용·운영 서버 배포는 이번 범위가 아니다.

## 저장 경계와 형식

TripCore는 ExposureCore를 import하지 않는다. 계산 이력 헤더와 버전이 있는 opaque Data를 원자적으로 저장한다. 앱 전용 codec가 전체 OutdoorStationScenarioReport(inputSnapshot 포함)를 하나의 archive로 검증·인코딩/복호화한다. 원 snapshot과 결과를 별도 행에서 중복 관리하지 않는다.

archive format은 `outdoor_station_archive_v1`이다. envelope의 format version과 report를 함께 보관한다. JSON은 sortedKeys로 canonical하게 인코딩한다. Date는 timeIntervalSinceReferenceDate의 유한 binary64 bitPattern을 16자리 소문자 hex 문자열로 저장하는 명시적 custom 전략을 사용한다. 표시용 ISO8601 또는 Unix seconds 변환으로 Date를 다시 규격화하지 않는다. 나머지 Double은 JSON 숫자로 쓰되 음의 0·소수·큰/작은 유한 값의 정확한 round-trip을 검증한다.

같은 policy라도 codec/schema의 의미를 바꾸면 archive format version을 올리고 별도 호환·이관 정책을 둔다.

쓰기·읽기 모두 byte 상한을 먼저 확인한다. 복호화 뒤 request의 구간 128개·관측 1,000개, 결과 interval/slice 4,096개 등 기존 상한을 확인한다. 지원하는 정책/모델 버전인지 확인한 뒤 같은 builder로 inputSnapshot을 다시 계산해 calculated/report 존재·inputId 일치와 typed report의 정확한 동등성을 요구한다. 기본 Equatable에 더해 모든 Date/Double의 bitPattern을 대조한다. 쓰기 직후 동일 codec의 encode/decode/reencode bytes 일치는 검사하지만, 읽기에서 예전 저장 bytes와 현재 Foundation encoder bytes의 동일성을 요구하지 않는다. 정상 공백·key 순서·slash/escape·숫자 표기 차이를 손상으로 오인하지 않는다. bounded standard JSON/중복 key 검사(최대 nesting 64)와 원 JSON/현재 typed schema의 중첩 key·array 크기·스칼라 종류 구조 대조로 unknown/missing 구조를 거부한다. 손상·비유한 값·조작된 결과도 거부한다. 기존 계산 수학을 codec 안에 복제하지 않는다.

TripCore는 payload SHA-256을 별도로 계산·보존하고 조회 시 대조한다. digest는 손상 검출이며 악성 로컬 소프트웨어에 대한 인증 수단은 아니다. inputId는 계산 의미 identity, payload digest는 저장 bytes의 무결성으로 구분한다. 앱은 복호화한 report와 DB 헤더의 inputId, trip ID/revision·segment revision, 정책/모델·archive 버전, isSynthetic 및 현재/과거 이동의 capture origin 대응을 대조한다. 과거 이동 snapshot과 source provenance를 불변으로 보관한다.

알 수 없는 archive/policy 버전과 손상 payload는 해당 이력의 읽기 불가 상태로 표시한다. 다른 이력을 지우거나 빈 DB/합성 결과로 대체하지 않는다. 현 builder로 과거 archive를 자동 덮어쓰지 않는다. 삭제는 payload 복호화 성공에 의존하지 않는다. 목록은 작은 헤더만 읽고 선택한 한 건의 bounded payload를 읽는다.

## 원자적 저장과 삭제 세대

SQLite schema 4에 계산 context와 이력 테이블을 추가한다. 기존 schema 1~3의 이동·GPS·사건·구간 이력·반복 경로를 한 migration transaction에서 보존한다. 기존 미래 schema는 계속 거부한다. 기존 migration의 동시 open 잠금 규칙을 유지한다. route-template schema는 version < 3, 계산 schema는 version < 4에서만 생성한다. 기존 v3 DB에 route-template table을 다시 생성하지 않는다.

계산 context는 trip ID의 FK, 이동 생성 때 고정하는 generation token, 0부터 시작하는 deletionEpoch를 가진다. 기존 이동의 migration 때도 context를 정확히 한 행 만든다. token은 migration/start transaction에서 한 번만 생성하며 재개방·동시 open에서 재생성하지 않는다. token은 같은 trip ID가 삭제 뒤 재생성되어도 새 값이다. fetch 이력 snapshot은 현재 completed trip metadata·현재 segment revision·context token/epoch와 정렬된 헤더 목록을 한 read transaction에서 반환한다.

저장 command에는 받아들인 context token/epoch, 예상 trip/segment revision, report에서 얻은 헤더, archive Data, 유한 저장시각을 넣는다. 저장 transaction은 다음 순서를 지킨다.

1. 이동 존재와 context generation/deletionEpoch를 대조한다. 이 삭제 fence 검사 전에 기존 행을 성공으로 반환하지 않는다.
2. (tripId,inputId)가 있으면 동일한 안정 헤더와 payload bytes인 경우 기존 행을 반환한다. 최초 저장시각을 유지하고 행/누적량을 추가하지 않는다. commit 뒤 보호 확인 실패와 외부 구간 편집이 있었어도 같은 행의 저장 사실을 확인할 수 있다. 이것은 과거 행의 존재 확인이지 현재 revision으로 재산정됐다는 뜻이 아니다. 같은 inputId의 다른 내용은 conflict다. 저장시각 차이만으로 같은 계산을 새 행으로 만들지 않는다.
3. 기존 행이 없을 때만 이동 완료·양의 길이·현재 trip/segment revision·정확한 시작/종료·timeZone·captureOrigin을 대조하고, 상한을 검사한 뒤 한 행을 삽입한다. 입력이 바뀌어 inputId가 달라지면 새 행으로 남긴다. 계산 저장은 tripRevision·segmentRevision을 올리지 않는다.

개별 이력 삭제는 context generation을 확인하고, 대상 행이 있으면 예상 deletionEpoch가 일치할 때 행 삭제와 epoch 증가를 한 transaction으로 수행한다. 대상 행이 이미 없으면 currentEpoch가 expectedEpoch 또는 정확히 expectedEpoch+1인 경우에만 다른 행을 건드리지 않는 no-op으로 확인한다. 더 뒤의 epoch이면 receipt 없이 특정 삭제를 증명하지 않고 stale/reload로 처리한다. 삭제 응답은 현재 epoch를 반환하며 pending command는 최초 expectedEpoch를 유지한다. 따라서 삭제 전 fence를 가진 늦은 save는 거부된다. 삭제 후 사용자가 새 context로 같은 계산을 명시적으로 다시 저장하는 것은 가능하다. 같은 inputId가 재생성된 뒤 도착한 이전 delete는 epoch가 달라 새 행을 삭제하지 않는다. epoch overflow는 오류이며 wrap하지 않는다.

한 이력 삭제는 같은 이동의 다른 pending save/delete fence도 stale로 만들 수 있는 보수적 정책이다.

이동 개별 삭제는 계산 context/이력까지 FK cascade로 원자 제거한다. 전체 삭제도 모두 제거한다. 늦은 save는 없어진 trip 또는 달라진 generation/epoch 때문에 과거 결과를 되살리지 못한다. 디스크 바이트의 법의학적 완전 소거를 보장한다는 의미는 아니다. 원자성·storageCounts와 재개방을 통해 논리 삭제를 검증한다.

archive는 최대 4 MiB, 이동별 이력 50건, 전체 이력 500건/합계 payload 64 MiB다. 큰 합법 계산이 4 MiB를 넘으면 계산 결과는 볼 수 있지만 저장은 한도 초과로 명시 거부한다. 이 상한은 계산 가능 범위와 별개다. 전체 용량은 SQL SUM(length(payload))의 Int64 bytes로 센다. 초과 시 저장 불가를 표시하며 몰래 오래된 행을 삭제하거나 payload를 자르지 않는다. 기존 동일 행의 정확한 재시도는 추가 용량을 요구하지 않는다. 모든 SQL은 parameter binding을 사용한다.

앱의 저장 command factory는 같은 inputId의 기존 행이 있는지 먼저 읽는다. 있으면 기존 raw archive를 검증·복호화하고 요청 report와 bit-exact typed 동등성을 확인한 뒤 **기존 raw payload bytes**를 command에 재사용한다. 저장 형식의 표기 차이만으로 충돌하지 않게 하되 TripCore의 opaque bytes 충돌 검사는 유지한다. preflight와 command 생성 모두 UI generation 및 store context를 다시 대조하고 생성 뒤 전 필드를 고정한다. 없던 행이 경합 중 다른 표현 bytes로 먼저 생기면 conflict/reload 후 재시도하며 무음 overwrite하지 않는다.

## iOS 저장·조회·재계산

calculated OutdoorStationScenarioReport인 현재 snapshot에서만 ‘이 결과 저장’을 제공한다. draft/unavailable/reference-only/기존 empty-binding 시간 리포트는 저장 대상이 아니다. 저장 당시 입력·관측·결과·source와 revision을 모두 보존한다. 완료 이동 상세에서 계산 이력을 읽고 한 건을 열어 원래 PM별 수치·전체 분모·사유·가정을 확인한다. ‘저장 당시 계산’과 저장시각을 표시하고 현재 구간 revision과 다르면 ‘구간 수정 전 계산’으로 구분한다. revision이 같아도 관측이 현재 최신이라고 주장하지 않는다. 원자료 조회 없이도 저장 이력은 읽을 수 있어야 한다.

‘이전 입력으로 다시 계산’은 현재 완료 이동·현재 저장 구간과 사용자가 새로 조회한 현재 reference를 사용한다. 이전 관측 snapshot을 자동으로 현 자료로 채택하지 않는다. 필요한 현재 리포트/참고 조회가 없으면 명시적으로 조회를 안내하거나 해당 사용자 동작에서 현재 snapshot과 reference를 새로 읽고 진행할 수 있다. 조회 실패면 이전 archive와 결과는 그대로 남고 새 계산은 생성하지 않는다. 과거 report의 연령·강도만 초안에 불러오고 세 가정과 실외 구간은 다시 선택하게 한다. 다시 계산·저장할 때 동일 input이면 한 행, 새 revision/값/입력이면 새 이력이다.

저장/삭제 command의 inputId·generation/epoch·예상 revision·savedAt·payload를 한 번 만들고 보관한다. 저장/삭제 중과 databaseFailure/databaseOpenFailed/보호 실패로 성공 여부가 불확실한 상태에는 ‘저장 확인 필요’로 표시하고 관련 입력·재조회·재계산·이력/이동/전체 삭제·구간 편집·닫기(대화형 sheet dismiss 포함)를 UI와 coordinator 진입점에서 잠근다. 동일 pending command의 재시도만 허용한다. generation/epoch/revision conflict처럼 확정적인 거부는 pending을 해제하고 현재 자료를 다시 읽도록 안내한다. ProtectedTripStore의 모든 새 read/mutation에 기존 보호 검증 latch를 적용한다. post-commit 보호 실패를 저장 실패로 단정하거나 새 command로 재시도하지 않는다. ‘저장 다시 확인’은 동일 fence/payload를 재실행한다. 외부 경합으로 fence가 stale이면 명시적으로 다시 읽도록 하며 기존 결과를 현재 성공으로 위장하지 않는다.

모든 비동기 진입점과 child action은 generation·선택 trip/계산 ID·현재 parent context를 캡처/대조한다. 이전 화면이 보관한 save/delete/reuse closure와 늦은 응답은 새 화면을 바꾸지 못한다. 이동 변경·닫기·편집·삭제·새 조회에서 임시 계산과 적용 context를 무효화한다. 이미 사용자가 요청해 DB transaction에 들어간 저장의 완료와 화면 표시의 유효성을 구분하고, 삭제 뒤의 DB 재생성은 위 fence로 막는다. 앱 프로세스가 종료되어 메모리 pending이 사라진 뒤에는 새 요청을 자동 재전송하지 않고 저장 이력 재조회로 확인한다.
