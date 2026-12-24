# 실외 공공 관측 참고 조회 계약 v1

[완료 이동 리포트](recorded-trip-report-v1.md) · [서버 원관측](air-observations-v1.md)

## 범위와 의미

완료 이동 리포트에서 AirKorea 실외 측정소의 수집 자료를 명시적으로 조회한다. 입력은 이미 검증해 받아들인 완료 이동의 시간과 별도 설정된 공개 regionId다. 참조 조회는 개인 이동·구간 저장소나 원자료를 변경하지 않으며 ExposureCore에 농도·환기 binding을 만들지 않는다. 기존 로컬 리포트의 PM별 dose=nil, 전체 분모와 미산정 상태는 유지한다.

서버의 수집 지점이 사용자의 현재 위치나 이동 경로를 대표한다고 판정하지 않는다. 자유 입력 역·노선, GPS 또는 region 이름으로 공식 station ID를 추론하지 않는다. 지하역사 자료는 시간대·평균 구간·단위·상태의 API 의미가 별도로 남아 있어 이번 클라이언트에 넣지 않는다.

공식 운영지침에서 AirKorea 1시간 자료의 Endtime 표기와 PM 단위를 확인했지만 현재 서버 v1의 원자료는 pending/false/null을 유지한다. 시간대 Asia/Seoul 가정, 명시 선택한 측정소·EPA 시나리오를 사용하는 파생 계산 정책은 [실외 시나리오 계약](outdoor-station-scenario-v1.md)이며, 이번 참조 화면을 그 계산 완료로 표시하지 않는다.

## 요청과 설정

앱 시작·리포트 열기만으로 외부 자료를 조회하지 않는다. 준비된 완료 리포트에서 사용자가 ‘실외 관측 참고’를 누를 때만 기존 GET /v1/observations를 호출한다. 공공 API 키는 서버 수집기에만 남고 iOS에는 넣지 않는다.

설정은 비밀이 아닌 origin URL과 공개 region ID의 쌍이다. 둘 다 비면 notConfigured, 일부만 있거나 문법이 틀리면 invalid다. 자동 지역·측정소·임시 서버 fallback은 없다. 기본 origin은 없다.

- 정상 설정은 HTTPS origin만 허용한다. user/password, query, fragment, root 이외 path를 거부한다.
- DEBUG 빌드에서 명시한 localhost 또는 127.0.0.1의 HTTP origin만 로컬 시험 예외로 허용한다. Release는 이 예외를 허용하지 않는다. 필요한 ATS 예외도 Debug의 최소 로컬 범위로만 적용하며 Release 산출물에서는 제거한다. 전역 NSAllowsArbitraryLoads를 넣거나 TLS 검증을 해제하지 않는다.
- region ID는 서버와 같은 ASCII 영문·숫자 시작, 이후 영문·숫자·점·밑줄·하이픈, 총 1~64자다.
- 설정 이름은 `DEULSUM_AIR_DATA_REFERENCE_BASE_URL`과 `DEULSUM_AIR_DATA_REFERENCE_REGION_ID`다. 제품 화면에는 endpoint·환경변수·내부 오류 원문을 표시하지 않는다.

이동을 [S,E)라 할 때 후보 조회 범위는 [S,E+1시간)이다. 공식 Endtime 관측은 표시시각 직전 한 시간의 자료이므로 02:10~02:20 이동에서도 03시 관측을 받을 수 있어야 한다. 이 확장은 후보 수신만 위한 것이며 시간 겹침 또는 적용 가능성을 판정한 결과가 아니다. t==S인 행도 조회될 수 있으나 이를 산정시간으로 세지 않는다.

서버 v1은 밀리초까지만 받으므로 실제 wire 경계는 from=floor(S×1000)/1000, to=ceil((E+3600)×1000)/1000으로 바깥쪽 정규화한다. 각 경계의 확장은 1ms 미만이며 원래 받아들인 이동 시간은 바꾸지 않는다. 화면은 실제 요청 범위를 표시하고 이를 노출 coverage로 세지 않는다.

S/E와 확장 끝은 유한해야 하고 이동은 양의 길이여야 한다. 정규화한 실제 요청 범위는 서버의 달력 유효 범위 안이며 최대 7일 이하여야 한다. 초과·역전·무효 값이면 네트워크 요청 전에 명시 unavailable로 끝내며 무음 절단·여러 요청으로 자동 분할하지 않는다. UTC Z 시각의 from/to와 regionId 세 인수만 각 한 번 보낸다. trip ID·GPS·구간명·역/노선·연령·건강 정보는 요청에 포함하지 않는다.

## 전송과 실패

URLSession 기반 GET은 응답 본문 수신을 포함해 최대 10초, 수신 데이터 최대 1 MiB로 제한한다. 본문을 전부 받은 뒤에만 크기를 검사하지 않는다. redirect는 같은 host를 포함해 모두 거부하고 자동 재시도하지 않는다. 임시 세션을 사용하며 응답·쿠키·인증 정보를 지속 저장하지 않는다. HTTP 조회는 기존 서버의 원격 수집을 유발하지 않는다.

HTTP 200의 올바른 JSON만 자료로 받아들인다. non-200, 제한 초과, 잘못된 JSON·계약·identity와 transport 실패는 고정 사용자 오류로 구분한다. 임의 서버 메시지·URL·응답 전문·예외/stack을 UI·로그에 내보내지 않는다. 실패를 빈 자료로 바꾸거나 합성 값으로 대체하지 않는다.

## 응답 검증

원본 서버 v1 계약의 필수 필드와 nullable 필드를 대조한다. top-level source는 airkorea 및 airkorea-outdoor-v1, region ID는 요청과 같아야 한다. 반환 range는 확장 요청 from/to 및 [from,to)와 같아야 한다. station 이름·ID는 비어 있지 않고 유효한 제한 문자열이어야 한다.

top-level과 각 item의 semanticValidation=pending, exposureEligible=false, intervalStart/End=null을 확인한다. item source는 airkorea, 저장 adapter는 airkorea-outdoor-v1로 각각 고정해 수용한다. 이는 이번 client의 버전 지원 범위이며 서버의 top-level 현재 adapter와 item 저장 adapter가 일반적으로 같다는 규칙은 아니다. 다른 저장 adapter는 unsupported로 거부한다. station ID/이름/region은 해당 응답과 일치하고, environment=outdoor, pollutant=pm25 또는 pm10, unit=ug/m3여야 한다. id·양의 revision·원 표시시각·observedAt·수신시각·시간대 가정·quality·raw 값/flag 및 stationNameOrigin(response_match 또는 request_scope)의 자료 참조를 보존한다. known v1의 timeZoneAssumption은 Asia/Seoul이며 rawTime을 수집 서버의 strict 달력 규칙(24:00 포함)으로 해석한 값이 observedAt과 같아야 한다. observedAt·receivedAt·lastReceivedAt은 strict UTC 시각이고 receivedAt ≤ lastReceivedAt이어야 한다. 관측시각은 요청 범위 안에 있어야 한다.

최대 1,000개 행이며 ID 중복, source/station/PM/observedAt 조합이 같은 논리 관측 중복, 상충된 identity는 오류다. 비유한·음수 농도, 알 수 없는 PM/단위/품질/adapter, null과 값의 모순 등은 거부한다. value_unverified는 0 이상의 유한 값만, missing/invalid_value/flagged는 nil과 서버 사유를 보존한다. 숫자 0을 결측으로 바꾸지 않는다. 원자료를 검증 완료, Core valid 또는 실제 적용 구간으로 재라벨하지 않는다. 반환 순서는 화면에서 결정적으로 정렬할 수 있으나 중복의 winner·평균을 고르거나 누락을 채우지 않는다.

### 값·품질 일관성

raw 값/flag의 present=false이면 value=null이어야 한다. present=true/null과 필드 부재를 구별한다. 서버 v1의 품질 우선순위와 고정 조합을 유지하며 임의 reason을 일반 정상 안내로 바꾸지 않는다.

| 조건(위에서부터) | quality.status | quality.reason / value |
|---|---|---|
| rawFlag.value가 null도 빈 문자열도 아님 | flagged | upstream_flag_present / nil |
| raw 값 부재 | missing | value_field_missing / nil |
| raw 값 null·trim 후 빈 값·trim 후 하이픈 | missing | upstream_missing_value / nil |
| raw 값이 v1의 10진 문법에 맞지 않거나 음수·비유한 | invalid_value | upstream_invalid_value / nil |
| 그 외 유한 0 이상 raw 값, flag 필드 존재 | value_unverified | semantic_validation_pending / raw 값과 같은 수 |
| 그 외 유한 0 이상 raw 값, flag 필드 부재 | value_unverified | flag_field_missing / raw 값과 같은 수 |

rawFlag의 공백 문자열은 비어 있지 않은 flag다. 원문을 trim해 정상으로 바꾸지 않는다. flag가 present=true/value=null이어도 기관이 정상 측정 상태로 승인했다는 뜻은 아니다.

## 상태와 화면

참고 자료 상태는 로컬 리포트와 분리한다. idle/notConfigured/invalid, loading, available, empty, unavailable와 failure를 구분한다. available은 items가 비어 있지 않을 때만, empty는 items가 비었을 때만 수용한다. collection.lastStatus=failed여도 이전 저장 관측이 있으면 해당 자료와 최근 수집 상태를 함께 표시하며 transport 실패로 바꾸지 않는다. 새 요청의 loading/notConfigured/invalid/unavailable/failure 상태에서는 이전 items와 요청 식별정보를 즉시 비운다. 관측 조회가 실패하거나 비어도 이미 준비된 로컬 시간 리포트를 숨기지 않는다.

표시할 내용은 측정소 이름, 실제 공공 자료 또는 격리 합성 시험의 출처, 조회 범위, 원 자료의 표시시각과 수신시각, PM별 수치·단위·자료 상태다. ‘관측소 자료이며 이동 노출 계산에 반영하지 않았습니다’라는 의미를 명확히 보인다. 품질 값 value_unverified를 기관 확정·개인 실측으로 부르지 않고 ‘적용 검토 전’으로 설명한다. unavailable·missing에는 질량 0을 표시하지 않는다. rawTime은 제공기관의 원 표시시각이다. observedAt을 변환해 표시한다면 Asia/Seoul 가정 변환임을 명시해 공식 시간대 확정과 구분한다. 행이 있다는 이유로 완전성·최신성·이동 대표성을 보장하지 않는다.

새 조회·재시도·닫기·다른 이동 선택·구간 편집·삭제·상세 재조회는 이전 참고 결과를 즉시 무효화한다. 요청 세대를 대조해 늦은 응답이 이전 이동의 자료를 다시 표시하지 못하게 한다. 삭제 중에는 UI와 실행 진입점에서 모두 열기·재시도를 막는다. 재시도는 현재 준비된 리포트와 현재 설정·클라이언트를 사용한다. 참고 결과는 메모리에만 보관하고 삭제 후 복원하지 않는다.
