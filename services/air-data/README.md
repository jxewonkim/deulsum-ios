# air-data

에어코리아 실외 측정소 한 곳의 PM2.5·PM10과 지하역사 측정 지점 한 곳의 PM2.5 원 관측을 제한적으로 수집하고, 서로 분리된 SQLite에서 지역·기간별로 조회하는 로컬 개발 서비스입니다. Node.js `26.7.0`의 내장 TypeScript 실행과 `node:sqlite`만 사용하며 외부 패키지는 없습니다.

실외·지하역사 모두 실제 API 수집·SQLite 저장·HTTP 재조회를 확인했습니다. 공식 운영지침에서 실외 1시간 자료의 종료시각 표기를 확인했으며, 시간대·공간 대표성의 추가 검증과 지하역사 수치의 시간·단위·상태 뜻 확인은 남아 있습니다. 따라서 저장된 모든 관측은 `semanticValidation=pending`, `exposureEligible=false`, `intervalStart=null`, `intervalEnd=null`이며 `/readiness`는 항상 `503 semantic_validation_pending`입니다. 지하역사 숫자는 `numericValue`로 원형만 보존하며 농도나 흡입량 계산에 쓰지 않습니다.

iOS의 별도 관측소 시나리오는 명시적 구간 선택과 가정 확인 뒤 원관측을 읽어 modeled 입력을 만든다. 서버 상태·DB와 `/readiness`를 바꾸지 않는다. 적용 정책은 [실외 시나리오 계약](../../contracts/outdoor-station-scenario-v1.md)에 있다.

## 로컬 설정

`.env.example`은 이름과 빈 자리만 안내하며 자동으로 로드되지 않습니다. 실제 키를 Git, 명령 인수, 로그에 넣지 말고 로컬 셸 또는 비밀 저장 수단에서 환경 변수로 주입하세요. 포털의 Decoding 키를 그대로 넣으며 공백을 제거하거나 Encoding 키를 추측하지 않습니다.

| 환경 변수 | 의미 |
| --- | --- |
| `AIR_DATA_PORT` | HTTP 포트 1~65535, 기본 `3000` |
| `AIR_DATA_DB_PATH` | SQLite 경로, 기본 `services/air-data/.data/air-data.sqlite3` |
| `AIR_DATA_STATION_NAME` | 에어코리아 측정소명 한 곳. 실제 기본값 없음 |
| `AIR_DATA_REGION_ID` | 앱과 합의할 공개 자료 묶음 ID. 영문·숫자·`.`·`_`·`-`만 허용 |
| `AIR_DATA_PUBLIC_API_KEY` | 공공데이터포털 Decoding 키. 수집 CLI에만 필요 |
| `AIR_DATA_SUBWAY_DB_PATH` | 지하역사 전용 SQLite 경로, 기본 `services/air-data/.data/subway.sqlite3` |
| `AIR_DATA_SUBWAY_LOCATION_NAME` | 응답의 `pstnNm`과 정확히 일치하는 지역명 |
| `AIR_DATA_SUBWAY_LINE_NAME` | 응답의 `slineNm`과 정확히 일치하는 노선명 |
| `AIR_DATA_SUBWAY_BRANCH_NAME` | 응답의 `brnchNm`과 정확히 일치하는 측정 지점명 |
| `AIR_DATA_SUBWAY_OPERATOR_NAME` | 응답의 `operInstNm`과 정확히 일치하는 운영 기관명 |
| `AIR_DATA_SUBWAY_REGION_ID` | 앱과 합의할 지하역사 자료 묶음 ID |
| `AIR_DATA_PUBLIC_SUBWAY_API_KEY` | 지하역사 API의 Decoding 키. 지하역사 수집 CLI에만 필요 |

실외 측정소명과 지역 ID는 함께 설정하거나 함께 비워야 합니다. 지하역사는 위치·노선·지점·운영 기관·지역 ID 다섯 값을 모두 설정하거나 모두 비워야 합니다. 각 DB에 처음 설정한 값은 고정됩니다. 다른 설정으로 바꾸려면 별도 DB 파일을 사용해야 하며 기존 행을 새 설정으로 재라벨링하지 않습니다. 실외·지하역사 DB는 같은 파일을 사용할 수 없고, 지하역사 collector는 전용 DB 마커가 없는 파일을 거부합니다.

## API 키 신청과 환경 파일 사용

1. [에어코리아 활용신청](https://www.data.go.kr/data/15073861/openapi.do)과 [지하역사 활용신청](https://www.data.go.kr/data/15159322/openapi.do)을 각각 신청한다. 포털 로그인 후 마이페이지 → 오픈API → 개발계정 상세에서 인증키를 확인한다.
2. 로컬 `.env`에 Decoding 키를 설정한다. 실외는 `AIR_DATA_PUBLIC_API_KEY`, 지하역사는 `AIR_DATA_PUBLIC_SUBWAY_API_KEY`다.
3. 아래처럼 Node에 환경 파일 경로를 명시한다. `npm start`/`npm run collect` 자체는 `.env`를 자동 로드하지 않는다.

```sh
cd services/air-data
node --env-file=.env src/index.ts
# 별도 터미널에서 일회 수집
node --env-file=.env src/collect.ts
# 조회할 원시 시각을 명시한 지하역사 일회 수집
node --env-file=.env src/collect-subway.ts --raw-hour YYYYMMDDHH
```

실제 키와 `.env`는 Git 제외다. 측정소명과 지역 ID는 직접 정해 설정한다. 테스트에 나오는 종로구는 예시 측정소다.

## 실행

```sh
cd services/air-data
npm test
npm start
```

`npm start`는 `127.0.0.1`에만 바인딩하며 외부 API를 호출하지 않습니다. HTTP 요청도 수집을 유발하지 않습니다.

승인된 키와 측정소·지역을 안전하게 설정한 뒤 운영자가 명시적으로 다음 일회 수집을 실행할 수 있습니다.

```sh
npm run collect
npm run collect:subway -- --raw-hour YYYYMMDDHH
```

실외 수집은 공식 endpoint, `DAILY`, JSON, `ver=1.3`, 페이지당 100행으로 고정됩니다. 최대 2페이지, 각 시도 10초와 1 MiB, 페이지별 transient 오류 1회 재시도로 제한되어 전체 최악 경계는 약 40초와 짧은 고정 backoff입니다. redirect·429·인증·서비스·스키마 오류는 재시도하지 않습니다. 시작 전에 최악 4회 요청 토큰을 UTC 일별 384개 한도에서 예약하고, 성공·실패·프로세스 종료 모두 15분 cooldown을 소비합니다. 이 예산은 같은 SQLite 파일을 쓰는 collector만 조정합니다.

실외 배치의 envelope, 페이지 수, 행 수, 관측 시각과 측정소 정체성이 모두 유효할 때만 새 revision과 성공 기록을 한 transaction으로 저장합니다. 한 행의 PM 숫자 결측·음수·비수치는 해당 오염물질만 null과 사유로 남깁니다. 구조 오류나 같은 logical ID의 충돌은 배치 전체를 거부하며 기존 캐시는 유지합니다. 응답 전문, result message, 요청 URL, 키는 저장하지 않습니다.

지하역사 수집은 `msrmtDt` 한 시간을 명시해야 하며 현재 시각을 추정하지 않습니다. `pstnNm`·`slineNm`은 원격 조회 범위로, `brnchNm`·`operInstNm`은 로컬 설정 지점을 정확히 고르는 데 씁니다. 최대 2페이지·200행이고 요청·재시도·본문 크기·cooldown·일별 예산은 실외 수집과 같은 상한을 적용합니다. 빈 upstream 결과는 성공적인 `empty` 시도로 남기되 기존 캐시를 보존합니다. 행이 있는데 설정 지점이 없거나 범위·필드 구조가 다르면 배치 전체를 거부합니다. 지점 ID는 네 원문 라벨의 바이트를 길이와 함께 고정 해시한 값이며 GPS와 역 별칭을 사용하지 않습니다.

## HTTP 계약

모든 응답은 `application/json; charset=utf-8`, `Cache-Control: no-store`입니다.

| 요청 | 상태 | 의미 |
| --- | --- | --- |
| `GET /health` | `200` | 프로세스 생존. DB 오류가 있어도 liveness만 반환 |
| `GET /readiness` | `503` | 실제 의미 검증 대기. 환경 변수로 우회할 수 없음 |
| `GET /v1/observations?regionId=...&from=...&to=...` | `200` | SQLite 최신 revision 조회. 외부 수집 없음 |
| `GET /v1/subway-observations?regionId=...&fromRaw=...&toRaw=...` | `200` | 지하역사 전용 SQLite 최신 revision 조회. 외부 수집 없음 |
| 잘못된 query/request-target | `400` | 고정 JSON 오류 |
| 설정과 다른 region | `404` | `region_not_found` |
| 수집 미설정·DB 접근/설정 불일치 | `503` | 고정 안전 오류 |
| GET 이외 | `405` | `Allow: GET` |

실외 조회 시각은 UTC `Z` ISO 8601만 받으며 `[from,to)`, 최대 7일입니다. 필수 인수는 한 번씩만 허용하고 알 수 없는 인수는 거부합니다. 결과가 1,000개를 넘으면 자르지 않고 범위 축소 오류를 반환합니다. 빈 결과는 `200`과 `status=empty`입니다. 결과는 관측 시각이 범위에 속한다는 뜻이며, 시간 구간 전체를 대표하거나 최신·완전한 자료라는 보장은 없습니다.

실외 JSON decoder는 공식 기술문서의 envelope 이름을 바탕으로 `response.header`, `response.body`, 배열형 `body.items`를 기대합니다. 공식 문서 예시는 XML이지만 2026-09-14 실제 인증 JSON 수집도 성공했습니다. 다른 JSON shape는 조용히 추측하지 않고 스키마 오류로 처리합니다. `dataTime=24:00`은 다음 날 00:00 경계로 해석하고 원문을 보존합니다. AirKorea Endtime 표기는 공식 근거를 확인했지만 `Asia/Seoul`은 명시된 서버 가정이며 API 시간대의 기관 확정이 아닙니다.

지하역사 조회는 10자리 원문 시각 `YYYYMMDDHH` 두 개를 받고 `[fromRaw,toRaw)`로 비교합니다. 달력상 1시간 이상 168시간 이하만 허용합니다. 출력의 `timeZone`, `observedAt`, `unit`, 구간은 null입니다. 원래 숫자가 유한한 0 이상 JSON number일 때만 `numericValue`를 함께 보존하며, 문자열 숫자는 자동 변환하지 않습니다. 상태 문자열은 해석하지 않고 원문으로 저장합니다.
