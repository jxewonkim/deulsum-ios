# 지하역사 관측 수집·조회 계약 v1

[기존 실외 계약](air-observations-v1.md)

## 범위

공식 지하역사 API의 공개 관측을 명시한 지역·호선·측정시각으로 제한 수집하고, 설정한 source point 한 곳만 SQLite에 보존·조회한다. source point는 `(pstnNm,slineNm,brnchNm,operInstNm)` 원문 조합의 식별이며 특정 방향 승강장·역 전체의 대표성이나 안정적인 공식 장비 ID를 뜻하지 않는다. `pstnNm`을 역명으로 취급하거나 역명 alias/환승역 병합을 하지 않는다.

실외 DB·schema·수집 정책·기존 HTTP 계약을 유지한다. 기존 실외 CLI에도 close 실패 시 임의 stack을 출력하지 않고 단일 고정 오류로 종료하는 최소 보정을 적용한다. 지하역사에는 전용 SubwayObservationStore와 별도 SQLite 파일을 사용한다. 자동 수집 스케줄·외부 배포·iOS 네트워크 연결·공공 관측의 흡입량 적용은 이번 범위 밖이다. 원 위치/건강/경로 자료를 서버로 보내지 않는다.

## 근거와 실응답

[공식 API](https://www.data.go.kr/data/15159322/openapi.do)는 전국 지하역사의 PM2.5 자료와 약 1시간의 검증·공개 지연을 설명한다. `msrmtDt`의 시간대/평균 구간, `msrmtVlNumv`의 단위·평균기간, `msinSttsIndctSeNm`의 상태 코드표, 정렬·snapshot·필터 exact 의미는 공식 Swagger에서 정의하지 않는다. 이 부재를 환경변수로 해소하지 않는다.

2026-09-14 실응답은 top-level header/body, 문자열 resultCode=`200`, body.items 직접 배열이다. 공식 예시의 items.item이나 AirKorea의 response wrapper/00 코드를 수용하지 않는다. 응답의 나열 순서가 최신순이라고 가정하지 않는다.

## 설정과 프로세스

전용 환경 변수는 아래와 같다. 실제 기본 point·키는 제품 코드에 내장하지 않는다.

| 변수 | 의미 |
|---|---|
| AIR_DATA_PUBLIC_SUBWAY_API_KEY | 기존 로컬 Decoding 키; URLSearchParams로 한 번 인코딩 |
| AIR_DATA_SUBWAY_LOCATION_NAME | pstnNm 원문 |
| AIR_DATA_SUBWAY_LINE_NAME | slineNm 원문 |
| AIR_DATA_SUBWAY_BRANCH_NAME | brnchNm 원문 |
| AIR_DATA_SUBWAY_OPERATOR_NAME | operInstNm 원문 |
| AIR_DATA_SUBWAY_REGION_ID | 이 point를 담는 공개 자료 묶음 ID, 기존 region 문법 |
| AIR_DATA_SUBWAY_DB_PATH | 전용 SQLite 경로, 기본 `.data/subway.sqlite3` |

위 point 4개와 region은 모두 설정하거나 모두 비운다. 키만 먼저 설정한 상태는 허용한다. label은 비어 있지 않은 최대 100자 문자열이며 선후 공백·제어문자를 거부하고 trim/NFC/alias로 고치지 않는다. 키·경로·region의 검증은 기존 설정 정책과 같은 제한을 적용한다. 동일 outdoor/subway DB 경로는 거부하며 다른 경로/심볼릭 링크로 같은 DB가 지정돼도 DB의 source marker 검증으로 오인 초기화를 막는다.

`npm run collect:subway -- --raw-hour YYYYMMDDHH`만 외부 수집을 실행한다. raw hour는 운영자가 명시하며 현재 시각을 추측하거나 누락 인수에 기본값을 주지 않는다. 알 수 없는·중복·누락 인수는 고정 오류다. Node의 `--env-file=.env` 사용법을 실행 안내에 적고 키를 CLI 인수로 받지 않는다. 서버 시작/HTTP 조회는 외부 수집을 유발하지 않는다.

## 요청·페이지·호출 예산

Endpoint는 `https://apis.data.go.kr/B552584/udgdScnAutoMntnwRltmUlfdInfoService/getUlfdInfo`로 고정한다. 요청은 `serviceKey`, `returnType=json`, `pageNo`, `numOfRows=100`, 설정 `pstnNm/slineNm`, 명시한 `msrmtDt`만 사용한다. 클라이언트가 upstream URL/키/point를 임의 지정하지 못한다.

한 배치는 최대 2페이지·200행, 한 시도는 본문 읽기까지 10초·1 MiB다. redirect 미추종, network/timeout/5xx만 1회 지연 재시도, 인증/429/서비스·스키마 오류는 무재시도다. 최악 4회 요청을 전용 DB transaction에서 UTC 일별 384회 중 선예약하고 환급하지 않는다. 15분 cooldown은 성공·실패·프로세스 종료에도 유지한다. 이는 같은 DB를 공유하는 이 수집기의 제한이며 계정 전체 쿼터/제공기관 초기화 시각을 보장하지 않는다.

header/body/items 및 pageNo/numOfRows/totalCount를 엄격히 검증한다. pageNo/numOfRows/totalCount는 JSON number 타입의 안전한 정수만 수용하고 string/공백/지수 문자열 등으로 강제 변환하지 않는다. totalCount는 비음수이고 최대 200, 각 페이지는 요청 번호·100행 설정 및 최초 totalCount와 같아야 한다. 예상 행수와 전체 행수를 검증한 뒤 정규화한다. 일부 페이지만 저장하지 않는다. 정렬을 믿거나 첫 페이지를 최신 관측으로 취급하지 않는다. 페이지 사이 내용 이동을 완전히 탐지할 snapshot token은 없으므로 수집 완료를 원자료 완전성으로 표시하지 않는다.

## 행 검증·선택과 empty

8개 필드 중 `msrmtDt`, `slineNm`, `pstnNm`, `brnchNm`, `operInstNm`, `artclNm`은 타입·길이·값이 유효한 필수 문자열이다. source label은 위 설정과 같은 공백·제어문자 제한, item은 `artclNm=PM2.5`만 수용한다. 다른 항목이 추가되면 schema 오류로 새 해석 검토를 요구한다. `msrmtVlNumv`와 `msinSttsIndctSeNm`은 아래 부재·null 규칙으로 처리한다.

먼저 모든 응답 행이 요청 `pstnNm/slineNm/msrmtDt`에 exact 일치하는지 검증한다. 하나라도 다르면 배치 전체를 거부한다. 그 뒤 `brnchNm/operInstNm`이 설정과 exact 일치하는 행만 선택한다. 다른 지점은 제외 건수만 남기고 저장하지 않는다. 필수 identity가 없을 때 요청 point로 재라벨링하지 않는다.

- upstream totalCount=0: 정상 empty. 마지막 시도/완료/empty 상태만 기록하고 이전 cache·lastSuccessAt(마지막 자료 수신 성공)·관측의 lastReceivedAt을 갱신하지 않는다.
- nonempty 정상 배치에서 설정 point 선택 0: `configured_point_not_found` 실패. 설정 오류와 필터/제공 범위 변경을 숨기지 않는다.
- 선택된 동일 logical ID의 exact payload 중복은 하나로 정리하되 원 행수는 수집 요약에 구분한다. 내용 충돌이면 배치 전체 실패다. 조용히 winner/평균을 고르지 않는다.

## 시간·값·상태 보존

`sourceId=keco_subway_realtime`, `adapterVersion=subway-realtime-v1`, environment=`subway_platform`, pollutant=`pm25`로 고정한다. source point의 원문 4개와 안정 pointId를 보존한다. pointId는 locationName/lineName/branchName/operatorName 순서로, 각 원문 UTF-8 바이트 앞에 바이트 길이를 unsigned 32-bit big-endian 4바이트로 붙인 연결 bytes의 SHA-256 소문자 64자리 hex 앞에 `keco_subway_realtime:`을 붙인다. NFC/trim은 하지 않는다. logical ID는 sourceId/pointId/`subway_platform`/`pm25`/rawTime 순서로 같은 길이-prefix SHA-256의 소문자 hex다. 단순 delimiter 결합을 사용하지 않는다. PM10 관측·객차 값은 생성하지 않는다.

rawTime은 정확히 10자리 Gregorian `YYYYMMDDHH`, year 0001~9999, hour 00~23으로 검증한다. JavaScript rollover·0~99년 Date.UTC 보정을 허용하지 않는다. 이는 wire label 구조 정책이며 시간대나 그 시간이 평균 시작/끝이라는 판정이 아니다.

- `observedAt=null`, `timeZone=null`, `unit=null`, `unitStatus=pending`, `statusValidation=pending`, `semanticValidation=pending`, `exposureEligible=false`, `intervalStart/End=null`을 항상 반환한다. 날짜 연산 helper에 UTC를 사용해도 관측의 UTC 시각을 생성하지 않는다. receivedAt/lastReceivedAt 같은 수신 시각만 실제 UTC다.
- rawValue는 `{present,type,value}`로 구분하며 type enum은 `missing|null|number|string`이다. raw string은 최대 100 UTF-16 code units이고 초과하면 배치 schema error다. value는 원 string 또는 number의 canonical string이며 부재/null은 null이다. 원 JSON의 숫자 lexeme/소수 자릿수를 보존하는 필드는 아니다. JSON의 큰 지수에서 생긴 비유한 number도 canonical string으로 구분해 보존하고 정상 숫자로 처리하지 않는다.
- numericValue는 원 타입이 number이고 유한한 0 이상일 때만 해당 숫자다. 0은 유효한 원 숫자이고 `quality.status=numeric_unverified`다. 단위가 확인된 농도값이나 측정 상태 검증 완료를 뜻하지 않는다.
- 부재/null/빈 문자열·공백 문자열/`-`는 numericValue=null, missing과 사유를 보존한다. 다른 string은 숫자 모양이어도 변환하지 않고 null/invalid_type이다. 음수·비유한 number는 null/invalid_value다. object/array/boolean은 행 구조 오류다. 임의 농도 상한으로 절단하지 않는다.
- rawStatus는 `{present,value:string|null}`로 부재/null/문자열을 구분하고 제한 길이 100자를 적용한다. 객체/배열/숫자/boolean은 구조 오류다. `'정상'`이나 다른 label을 유효/무효 코드로 해석하지 않는다. numericValue의 형식 품질과 장비 상태 의미를 분리하고 모든 상태 해석은 pending으로 둔다. 원 status/string value는 HTTP JSON에서 escape하며 로그에 쓰지 않는다.

quality 매핑은 아래처럼 고정한다. status는 `numeric_unverified|missing|invalid_type|invalid_value`만 사용한다.

| 입력 | quality.status | quality.reason |
|---|---|---|
| 값 필드 부재 | missing | missing_field |
| null | missing | null_value |
| trim 후 빈 string | missing | blank_value |
| 정확히 `-` string | missing | missing_marker |
| 그 외 string | invalid_type | unexpected_string_value |
| 음수 number | invalid_value | negative_value |
| 비유한 number | invalid_value | non_finite_value |
| 유한 0 이상 number | numeric_unverified | numeric_format_only |

## 전용 저장소와 갱신

SubwayObservationStore는 source marker와 schema version을 검증한다. 빈 DB만 초기화하고 기존 outdoor/다른 DB, 알 수 없는 version/marker는 거부한다. 기존 실외 DB/table/user_version를 마이그레이션하거나 수정하지 않는다. 첫 설정의 point 4개+region을 고정하며 변경 시 별도 DB를 요구한다.

logical ID는 source+point+environment+pollutant+rawTime에서 결정한다. 원 값의 type/presence/canonical 값, 상태, rawTime, 해석 버전을 내용 digest에 포함하고 수신 시각은 제외한다. exact 재수신은 revision을 늘리지 않고 lastReceivedAt/seenCount만 갱신한다. 변경/A→B→A는 새 immutable revision이며 이전 값을 보존한다. revision은 이 서버의 수신 변경 순서다.

수집 예약은 DB transaction, 네트워크는 밖, 관측 갱신+자료 성공 시각은 하나의 transaction이다. 더 새로운 예약 이후 이전 작업의 commit은 거부한다. 오류/부분 응답/충돌/empty가 이전 cache를 삭제하거나 부분 덮어쓰지 않는다. lastStatus는 never/started/succeeded/empty/failed를 구분하고 lastAttemptAt/lastCompletedAt/lastSuccessAt/lastErrorCode/명시 raw hour를 보존한다. lastSuccessAt은 데이터가 포함된 마지막 성공 배치만 의미한다. lastCompletedAt은 종료된 실패를 포함해 시도 완료를 나타내며 자료 신선도로 사용하지 않는다. item의 adapterVersion은 해당 revision에 저장된 버전을 반환하고, top-level source.adapterVersion만 현재 실행 어댑터 버전이다. 과거 revision을 현재 상수로 재표기하지 않는다. 이력 조회·자동 보관기간 삭제는 후속이다.

## HTTP 조회

`GET /v1/subway-observations?regionId=<configured>&fromRaw=YYYYMMDDHH&toRaw=YYYYMMDDHH`

필수 세 인수만 각각 한 번 허용한다. region 문법은 기존 API와 같으며 raw labels는 위 strict calendar 정책을 따른다. fromRaw < toRaw, 달력 label 기준 최대 168시간, 최대 반환 1000개로 제한한다. 상한 초과는 명시 오류이며 자르지 않는다. `[fromRaw,toRaw)`에 rawTime이 속하는 최신 revision을 rawTime/logical ID순으로 반환한다. 이 범위는 시간대가 확정된 실제 elapsed duration 또는 전체 노출 coverage를 뜻하지 않는다.

200 응답에는 region, point(id와 원문 4개), source/adapter, raw 범위와 명시한 semantics, 수집 상태, items를 담는다. items의 numericValue/rawValue/rawStatus/quality 및 null/pending을 유지한다. 정상 빈 query는 200 empty, 미설정/DB 오류/설정 불일치 503, 다른 region 404, 잘못된 query 400, GET 이외 405, 미등록 경로 404다. 기존 outdoor 경로와 섞지 않는다. JSON UTF-8/Cache-Control:no-store이며 HTTP 조회는 외부 API를 호출하지 않는다.

기존 health의 liveness 200과 readiness 503 및 기존 응답 필드를 유지하고 subway 설정/cache 상태를 분리해 추가한다. 저장소 하나의 오류가 다른 source 조회나 프로세스를 중단시키지 않는다. readiness는 코드 정책상 계속 semantic_validation_pending이며 키 설정 또는 수집 성공으로 우회되지 않는다.

## 비밀·오류

키·원요청 URL·upstream 응답 전문/resultMsg·환경설정 원문·임의 exception/stack/cause·원 상태 문자열을 stdout/stderr 또는 HTTP 오류에 출력하지 않는다. 수집 건수/outcome/고정 코드만 출력한다. CLI는 DB close까지 확인한 뒤 단일 최종 결과를 출력한다. close 실패도 고정 source별 DB 오류로 반환하고 성공 로그와 섞지 않는다. 원 자료로는 명시한 공개 필드만 저장한다. runtime seed나 장애 대체 fixture를 넣지 않는다.
