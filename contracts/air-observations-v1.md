# 공공 농도 수집·조회 계약 v1

## 범위와 준비 상태

이 서비스는 명시적으로 설정한 에어코리아 실외 측정소 한 곳의 자료를 수집·정규화·SQLite 보관하고, 지역·기간으로 조회하는 로컬 개발 서버다. `regionId`는 운영자가 지정한 공개 자료 묶음 ID이며 지역 전체의 대표성을 검증했다는 뜻이 아니다. 상세 GPS·건강·이동 경로는 서버에 보내지 않는다. 지역별 측정소 목록·자동 스케줄링·외부 배포는 다루지 않는다.

실인증 응답, 시간대 및 평균 구간 의미 검증 전에는 모든 관측의 `semanticValidation=pending`, `exposureEligible=false`, `intervalStart=null`, `intervalEnd=null`이다. 측정소 농도 조회가 가능해져도 흡입량 계산 가능 상태로 승격하지 않는다. `/readiness`는 이 버전에서 계속 503이며 `semantic_validation_pending` 사유를 포함한다. `/health`의 200은 생존만 나타낸다. 지하역사·객차는 단위·시간·대표성 조건을 확인한 뒤 별도 계약으로 연결한다.

## 설정과 실행 경계

- `AIR_DATA_PORT`(기본 3000), `AIR_DATA_DB_PATH`(서비스 내부의 Git 제외 SQLite 경로 기본값), `AIR_DATA_STATION_NAME`, `AIR_DATA_REGION_ID`, `AIR_DATA_PUBLIC_API_KEY`를 사용한다. 측정소·지역의 실제 기본값은 없다. 측정소와 지역은 둘 다 설정하거나 둘 다 비워야 한다. 설정 문자열의 길이·제어문자 및 region ID 문자 집합을 제한한다.
- 키는 포털의 **Decoding 키**를 서버 로컬 환경에만 설정한다. 이는 이 서버의 입력 정책이며 공식 문서가 특정 클라이언트의 키 표현을 확정했다는 뜻은 아니다. 선행·후행 공백 및 제어문자가 있으면 고정 오류로 거부하고 trim으로 고치지 않는다. URLSearchParams로 한 번 인코딩한다. Encoding 키 자동 추측·이중 디코딩을 하지 않는다. `.env.example`에는 빈 값·설명만 두고 `.env`는 Git 제외한다. 키 원문을 명령 인수에 넣지 않는다.
- `npm start`는 127.0.0.1에만 바인딩하며 외부 API를 호출하지 않는다. `npm run collect`만 명시 설정과 키를 확인해 일회 수집한다. HTTP 조회로 수집을 유발하지 않는다. 런타임에 합성 fixture를 적재하거나 장애 대체값으로 제공하지 않는다.
- 원 요청 URL, 인증키, upstream 응답 전문·resultMsg, IP, 환경설정 원문, 예외 stack/cause를 로그나 HTTP 오류에 출력하지 않는다. 고정 오류 코드·수집 건수·성공 여부만 출력한다. DB도 선택한 공개 측정 필드와 수집 상태만 저장한다.

## 에어코리아 어댑터와 수집 제한

공식 endpoint는 `https://apis.data.go.kr/B552584/ArpltnInforInqireSvc/getMsrstnAcctoRltmMesureDnsty`로 고정한다. `stationName`은 서버 설정에서만 받고 `dataTerm=DAILY`, `returnType=json`, `ver=1.3`, `numOfRows=100`을 지정한다. 클라이언트로부터 임의 upstream 주소·측정소를 받지 않는다. redirect는 따라가지 않는다.

한 수집은 최대 2페이지·200개 원시 행이다. 각 HTTP 시도는 본문 읽기까지 10초, 본문 최대 1 MiB로 제한한다. 네트워크·시간 초과·5xx에 한 번만 지연 재시도한다. 429·인증/서비스 오류·스키마 실패는 재시도하지 않는다. 총 최대 4회 요청이며 페이지 번호·총 개수·실제 행수의 일관성을 확인한다. 누락 페이지·상한 초과·충돌 중복·필수 envelope/page/identity/dataTime 구조·파싱 오류가 있으면 전체 수집을 실패 처리한다. 오래된 캐시는 보존하고 성공 시각으로 갱신하지 않는다. 정상 0개 응답도 캐시를 지우거나 기존 관측을 새 자료로 만들지 않는다.

SQLite transaction으로 네트워크 호출 전에 수집 시작을 예약하고, 같은 DB의 다음 수집은 15분 뒤부터 허용한다. 충돌·실패·프로세스 종료도 예약을 소모한다. 같은 예약 transaction에서 UTC 날짜별 호출 예산 384회 중 최악의 4회를 선차감한다. 실제 호출이 적거나 실패해도 환급하지 않는다. 이 날짜·예산은 보수적인 로컬 운영 정책이며 제공기관 쿼터 초기화 시각을 가정하지 않는다. 한 DB를 공유하는 수집 프로세스에 대한 제한이며, 다른 앱/DB에서 같은 키를 사용한 제공기관 전체 쿼터를 보장하지 않는다. 운영자의 반복 수집에서도 이 제한을 우회하지 않는다.

응답 envelope/header/body/items 및 페이지 메타데이터를 검증한다. 성공 resultCode는 명세의 `00`만 허용한다. 응답에 stationName이 있으면 요청한 이름과 일치해야 하며, 없으면 요청 측정소에 귀속한 식별임을 명시한다. 한 행에서 PM 값 키가 둘 다 사라지거나 값·flag 타입이 객체/배열로 바뀌면 구조 오류로 배치 전체를 거부한다. 한 PM의 값 키만 없으면 다른 PM을 보존하고 해당 PM에 null과 missing_field 사유·필드 부재를 기록한다. 특히 pm25Value는 공식 명세에서 선택 필드다. 문자열의 숫자 파싱 실패는 구조 오류가 아니라 PM별 invalid_value다. AirKorea 기술문서는 XML 예시만 제공하므로 정확한 JSON wrapper/items/type은 현재 디코더 가정이다. 실제 JSON shape 검증 전의 시험 fixture는 명세 기반 **합성**이다.

## 정규화와 시간

PM2.5와 PM10을 각각 하나의 관측으로 저장한다. 단위는 `ug/m3`, 환경은 `outdoor`, 출처와 어댑터 버전을 보존한다. `*Value24`·등급·통합지수는 농도로 사용하지 않는다.

관측에는 sourceId, stationId(출처+설정 측정소 이름의 안정 식별), stationName, regionId, pollutant, rawTime, observedAt, timeZoneAssumption, rawValue, rawFlag, value, quality, receivedAt, revision을 포함한다. 숫자 원문과 null/누락을 구분할 수 있도록 보존한다. `receivedAt`은 해당 revision을 처음 수신한 시각, `lastReceivedAt`은 마지막 동일 내용 수신 시각이다. 응답 전문은 보관하지 않는다.

- `dataTime`은 엄격한 달력 날짜와 시각으로 검증하고, `Asia/Seoul` 가정으로 UTC ISO 8601로 변환한다. 무효 날짜를 JavaScript Date의 자동 보정으로 받아들이지 않는다. 00:00~23:59와 24:00을 허용한다. 24:00은 다음 날 00:00으로 해석하고 원문을 보존하며 24:01 이상은 거부한다. 이는 이 어댑터의 명시적 방어 정책으로, 공식 시간 의미 실검증을 대신하지 않는다. 모든 관측의 적용 구간은 여전히 null이다.
- 숫자 0은 유효한 0이다. 빈 문자열·null·결측 기호는 null, 음수·비수치·유한하지 않은 수는 null과 사유로 남긴다. 공백을 숫자 0으로 바꾸지 않는다. 드문 고농도를 임의 상한으로 절단하지 않는다.
- PM별 rawFlag가 absent/null/빈 문자열 이외의 값이면 모두 이상 또는 미확인 상태로 보류한다. 이때 숫자가 있어도 정규화 value는 null로 보류한다. flag 원문·부재 상태를 보존하고 알 수 없는 장비 상태를 정상 검증 완료로 표시하지 않는다. 구조 오류와 필드 결측은 구분한다.
- 원측정 시각을 수신 시각으로 대체하지 않는다. 인접 행 또는 수신 시각으로 평균 구간을 만들어내지 않는다. 보간·최근 값 이월·미관측 시간 채우기는 없다.

## 저장·갱신·재현

schema version을 가진 SQLite 저장소를 사용한다. logical ID는 source+station+pollutant+observedAt으로 정하며 revision은 이 서버가 관찰한 내용 변경 순서다. 제공기관 확정본의 revision이나 수정 시각을 뜻하지 않는다.

동일 내용 재수신은 새 revision을 생성하지 않는다. 내용 digest에는 rawTime/rawValue/rawFlag, field 존재 여부, value/quality 및 해석 버전을 포함하고 receivedAt을 제외한다. 원시값·flag·해석이 달라지면 이전 revision을 보존하고 새 revision을 만든다. A→B→A로 돌아온 값도 세 번째 revision이며 과거 revision을 다시 최신으로 지정하지 않는다. 같은 배치 안의 동일 logical ID에 다른 내용이 있으면 전체 배치를 거부한다. 최신 조회는 logical ID별 현재 revision 하나만 반환하며 과거 날짜가 늦게 수신돼도 observedAt을 바꾸지 않는다. 공개 이력 조회 API는 후속 범위지만 저장된 revision은 재현을 위해 유지한다.

새 관측·revision 갱신과 수집 성공 기록은 하나의 transaction이다. 실패 시 이전 캐시를 부분 덮어쓰지 않는다. 이미 더 새로운 수집 예약이 있으면 오래된 수집의 commit을 거부해, 중단·재개된 프로세스가 새 결과를 뒤늦게 덮어쓰지 못하게 한다. DB는 처음 명시된 stationName+regionId를 고정한다. 이후 설정이 다르면 startup/collect를 configuration_mismatch로 거부하고 새 DB를 요구한다. 설정을 아직 하지 않은 빈 DB는 처음 설정할 때 고정한다. 설정 변경으로 기존 자료를 재라벨링하거나 섞지 않는다. 알 수 없는 DB schema는 자동 초기화하지 않고 오류 처리한다. 보관기간 자동 삭제 정책은 아직 적용하지 않으므로 로컬 운영자가 DB 크기를 관리한다.

## HTTP 조회

모든 응답은 JSON UTF-8, `Cache-Control: no-store`다. 여기서 캐시는 SQLite에 저장된 공공 자료이며 HTTP 캐싱은 하지 않는다.

`GET /v1/observations?regionId=<configured>&from=<UTC>&to=<UTC>`

- 필수 인수는 각각 한 번만 허용한다. 중복·알 수 없는 인수·잘못된 지역 ID·무효 시각은 명시 오류다. 경로·GPS·키 인수를 추가로 받지 않는다.
- UTC Z 시각만 허용하고 엄격한 날짜 검증을 한다. `from < to`, 기간은 최대 7일이다. `[from,to)`에 **observedAt이 속하는 관측**을 반환한다. 구간을 덮는 농도나 전체 이동 노출의 완전성을 보장하는 API가 아니다.
- 정렬은 observedAt 및 안정 식별자로 고정한다. 최대 1,000개이며 초과 시 범위를 줄이라는 오류를 반환하고 몰래 자르지 않는다.
- 등록한 지역에 결과가 없으면 200의 빈 items와 `empty` 상태다. 응답에는 region, 조회 범위, 자료 출처, pending 의미 검증, 최근 수집 상태를 포함한다. 행이 있어도 최신 자료/완전한 자료라는 보장은 하지 않는다.
- 수집 미설정·DB 접근 실패는 503의 고정 코드로 반환한다. 알 수 없는 지역은 404, 잘못된 요청은 400, 알 수 없는 경로는 404, GET 이외는 405 + Allow: GET이다. 모든 요청 실패는 예외 원문 없이 처리하고 이후 요청을 계속 처리한다.

## JSON 필드 표기

조회 `items`의 PM 이름은 `pm25`와 `pm10`이며 `unit=ug/m3`다. `id`와 `revision`으로 저장된 관측을 참조한다. `rawValue`와 `rawFlag`는 각각 `{present: boolean, value: string|null}`로 표현해 부재와 null을 구분한다. 원시 JSON 숫자는 문자열로 표현하며 응답 전문이나 원시 JSON 타입 자체를 재현하는 필드는 아니다. `quality`는 `{status, reason}`이다.

| quality.status | 의미 |
|---|---|
| value_unverified | 숫자 형식이 유효하다. 실제 시간·장비 상태·적용 구간 검증은 대기 중이다 |
| missing | 해당 PM의 필드 부재 또는 null/빈 문자열/결측 기호 |
| invalid_value | 음수·비수치·유한하지 않은 수. 16진/2진 문자열을 농도로 해석하지 않는다 |
| flagged | 비어 있지 않은 flag로 보류. 공백 문자열도 미확인 상태로 처리한다 |

양의 고농도는 임의로 잘라내지 않고, PM 값 문자열은 부호·소수·지수를 포함할 수 있는 10진 숫자 형식으로만 파싱한다. `receivedAt`은 현재 revision의 최초 수신, `lastReceivedAt`은 해당 logical ID의 마지막 수신이다. item의 `adapterVersion`은 저장된 해석 버전이며 top-level source의 adapterVersion은 현재 서비스 어댑터다. 모든 item의 의미 검증 및 계산 허용 필드는 앞의 pending/false/null 규칙을 따른다.

## 지하역사 관측

[지하역사 별도 계약](subway-observations-v1.md)은 인증된 응답의 원관측 보존·조회만 연결한다. 이 문서의 기존 실외 schema/DB/API는 유지하며 지하역사 값의 단위·시간·대표성 승인과 노출 계산 연결은 여전히 후속이다.

근거: [공식 에어코리아 API](https://www.data.go.kr/data/15073861/openapi.do), [Node SQLite 문서](https://nodejs.org/api/sqlite.html).
