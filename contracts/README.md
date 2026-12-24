# 계산 입력 계약 v1

이 계약은 계산 엔진이 받는 정규화 입력이다. 원 관측·원시 GPS를 보존하는 앱/서버 어댑터는 별도 계층이며, 이 계약에는 이미 시간·단위가 정규화된 계산 구간만 전달한다.

스키마: [exposure-input-v1.schema.json](exposure-input-v1.schema.json). 첫 버전은 UTC 시각과 Asia/Seoul 일별 경계를 지원한다. 시각은 `2026-09-10T00:00:00Z`처럼 기록한다. 분수 초 입력과 인코딩을 지원하며 단위 시험으로 확인했다.

## 입력의 의미

- `isSynthetic=true`이면 모든 화면·출력에서 가상 자료임을 표시한다. 거짓으로 바꾸는 것만으로 실제 자료나 검증된 모델이 되지는 않는다.
- 농도 단위는 필드명에 따라 µg/m³, 환기량은 L/min이다. 누적 결과 단위는 µg다.
- `trip.startedAt...endedAt`가 전체 시간의 분모다. slices가 없는 시간도 분모에 포함한다.
- 각 slice는 시작 포함·끝 제외다. trip 경계 밖의 부분은 잘라 계산하고, 중첩 여부는 유효한 범위 안에서 판정한다.
- 같은 slice ID와 같은 내용의 재수신은 한 번만 계산한다. 같은 ID에 다른 내용이 있거나 다른 ID의 유효 시간이 중첩되면 오류를 반환해 호출자가 수정하게 한다. 임의의 행 선택으로 충돌을 숨기지 않는다.
- 농도 또는 환기량이 null이면 그 PM의 해당 시간은 계산하지 않는다. 농도 0은 유효하며 환기량은 유한한 양수여야 한다. NaN·Infinity·음수와 역전·0길이 원 구간은 거부한다.
- nullable 필드도 JSON 키를 유지한다. 농도 두 PM 키와 ventilation의 결측은 명시적 `null`로 인코딩하며, 출력의 doseUg와 구간별 PM 추정량도 같은 원칙을 따른다.
- 유한한 입력이라도 개별 또는 누적 추정량이 Double의 유한 표현 범위를 넘으면 명시적 산술 오류를 반환한다. 중간 곱의 overflow만으로 표현 가능한 최종값을 잃지 않도록 계산한다. 이는 물리적 농도·환기량의 적용 상한을 정한 것이 아니다.
- `unknown` 환경은 입력 모델이 확인되지 않은 시간이다. 환경이 unknown이면 숫자가 들어 있어도 계산에서 제외한다. 활동 unknown에 환기량을 넣지 않도록 입력 어댑터에서 검증하고 엔진도 방어한다.
- PM10·PM2.5는 별도 결과다. 전부 미산정이면 null, 유효한 0 농도로 계산되면 0이다. 기여도·시간당 값의 0 분모는 비율 없음으로 표현한다.
- 각 날짜의 scopeSeconds는 그 날짜와 trip의 교집합이다. 여러 trip의 일별 통합은 이 첫 단일-trip 입력 계약 밖이며 향후 중첩 해결 정책을 거쳐 추가한다.

## 기대 출력의 최소 계약

엔진 결과에는 input ID, trip ID, schema/model/engine 버전, isSynthetic과 PM별 결과를 포함한다. PM 결과에는 `doseUg: number|null`, `scopeSeconds`, `calculatedSeconds`, `modeledConcentrationSeconds`, `coverage: full|partial|none`이 필요하다. 구간 기여도와 일별 분할을 제공하면 PM별 동일 범위에서 합계가 일치해야 한다.

`scopeSeconds > 0`에서 calculatedSeconds가 0이면 none, 전체보다 작으면 partial, 같으면 full이다. full은 정확도 인증을 뜻하지 않는다. 첫 코어는 자료를 기다리는 네트워크 상태를 판정하지 않으며 provisional/settled와 결과 revision 관리는 앱 계층에서 맡는다.

출처는 slice의 sourceId/sourceVersion 및 환기량 모델 참조로 추적한다. 첫 입력은 원 관측시각·수신시각이 저장된 원자료를 이 참조로 연결할 수 있는 구조를 전제로 한다. 실제 어댑터가 아직 없으면 실자료 입력 완료로 표시하지 않는다.

## 검증 자료

[합성 자료 목록](../fixtures/synthetic/README.md)의 fixture는 `input`과 독립 손계산 `expected`를 함께 담는다. 40 µg/m³·20 L/min 같은 값은 단위 시험을 위한 합성 값이며 사람의 활동별 호흡량 기본값으로 사용하지 않는다.

## 입력 생성 계층

[EPA 환기량·시간 정합 계약](exposure-alignment-v1.md)은 이 입력을 만드는 별도 순수 계층이다. 명시적 합성 구간·출처·환기 시나리오를 결합하며 기존 schema를 바꾸지 않는다. 공공 출처의 실제 적용은 의미 검증과 별도 adapter 연결 이후다.

[지하역사 관측 수집·조회](subway-observations-v1.md)는 원측정시각 label과 미확정 단위·상태를 보존하는 별도 서버 계약이다. 이 계산 입력에 직접 적용하지 않는다.

[완료 이동 리포트](recorded-trip-report-v1.md)는 저장된 이동·구간 snapshot만으로 정합·미산정 결과를 iOS에 연결한다. 농도·환기 bindings를 주입하지 않으며 공공 관측의 적용 준비와 구간 입력 범위를 구분한다.

[실외 공공 관측 참고 조회 v1](public-observation-reference-v1.md)은 iOS 요청 범위·전송·원자료 검증·상태 분리를 정의한다. 계산용 binding이나 원관측의 검증 상태를 변경하지 않는다.

[실외 관측소 기반 시나리오 v1](outdoor-station-scenario-v1.md)은 원관측 pending을 보존하면서 명시적 시간·공간·EPA 가정으로 modeled 농도 입력을 만드는 별도 파생 계층이다. 기존 합성 정합기의 공공 자료 불허는 유지한다.

[계산 이력·재계산 v1](calculation-history-v1.md)은 명시적 archive 저장·정밀도·멱등·삭제 세대·현재 입력으로 재계산하는 흐름을 정의한다. 실외 시나리오의 과학적 의미는 유지하고 명시 저장한 snapshot에 한해 로컬 영속 보관을 허용한다.

[하루 이동 리포트 v1](daily-trip-report-v1.md)은 여러 이동 원자 조회·계산 이력 명시 선택·기록시간 합집합·겹침 산정 제외·PM별 집계를 정의한다. 하루 전체 생활 노출이나 계산 이력의 자동 채택을 추가하지 않는다.

[삭제·권한·네트워크·로그 v1](privacy-deletion-v1.md)은 원자료·파생·경로 삭제 경계, 요청/확인 identity, 보호 실패의 재확인, 권한·오프라인·전송·로그 인수를 정의한다. 코드/시뮬레이터와 실기기 보호·복구 증거를 구분한다.
