# 실외 관측소 기반 시나리오 계약 v1

[원관측 참고 조회](public-observation-reference-v1.md) · [계산 입력](README.md)

## 결과의 의미와 적용 범위

저장된 완료 이동의 사용자가 선택한 실외 구간에 한 측정소의 시간별 농도와 EPA 집단 평균 환기량을 적용한 **관측소 기반 추정 흡입량 시나리오**다. 개인이 실제 마신 공기나 질병 위험을 측정한 결과가 아니다. 첫 버전은 AirKorea 한 측정소, Asia/Seoul 가정, 기존 21세 이상 EPA 기준선 28개만 지원한다. 자동 GPS 측정소 선택, 지하역사·객차 적용, 웨어러블, 여러 이동의 일별 합산, 영속 재계산 이력은 별도다.

실외 원관측의 semanticValidation=pending, exposureEligible=false, intervalStart/End=null과 value_unverified를 그대로 유지한다. 기존 ExposureAligner의 publicObservation 불허 정책을 해제하거나 public 자료를 synthetic·validated로 바꾸지 않는다. 새 순수 builder가 명시한 가정과 적용 참조를 가진 별도 ExposureInput을 만들며 농도 상태는 modeled다. ExposureCalculator와 EPAVentilationBaseline의 검증된 수학·계수는 재사용한다. 기존 완료 이동 시간·미산정 리포트 및 참고 조회 화면을 별도 상태로 유지한다.

## 입력과 명시적 선택

일관되게 받아들인 완료 이동 snapshot의 trip ID·revision·segment revision·시작/종료·Asia/Seoul과 저장 segment ID/시간/환경/활동을 사용한다. 참고 조회가 성공한 같은 이동의 원관측 snapshot 및 요청 범위를 연결한다. 화면에 표시한 문자열을 숫자·시각으로 역파싱하지 않는다. 이동 capture origin(device/simulator/uiTest 의미)을 요청에 보존한다. 실제 기기 이동과 실제 AirKorea snapshot인 경우만 ExposureInput/ExposureResult.isSynthetic=false이며, 시뮬레이터·UI 시험 이동 또는 합성 관측이 하나라도 있으면 true다. 이 표식과 별도로 공공 관측/합성 이동 등 각 입력 출처를 보여준다.

원관측 snapshot discriminator와 sourceId/adapterVersion 조합은 실제 AirKorea의 airkorea/airkorea-outdoor-v1 또는 합성 fixture의 synthetic_airkorea/synthetic-airkorea-outdoor-v1로 고정하고 혼합·충돌은 거부한다. 합성 DTO를 Core 시험에서 만드는 것은 가능하지만 앱의 합성 주입은 DEBUG와 명시한 UI 시험 flag 안에서만 허용한다. 실제 응답 오류를 합성 경로로 전환하지 않는다.

사용자는 계산 전에 적용할 저장 실외 구간, 표시된 측정소, EPA 연령과 강도, 아래 가정을 명시적으로 선택한다. 최초 진입의 구간·연령·강도·동의에 계산 가능한 자동 기본값을 넣지 않는다. 한 시나리오에서 선택한 구간들에 동일한 EPA 연령/강도를 적용하는 범위부터 지원할 수 있으며 적용 범위를 분명히 표시한다. 걷기·달리기 등 저장 활동으로 EPA 강도를 자동 추론하지 않는다.

- 측정소 농도를 선택한 실외 구간의 농도로 가정하며 개인 경로 대표성을 검증한 것은 아님.
- 원 시간 라벨을 Asia/Seoul로 해석한다는 모델 가정. 공식 문서가 시간대를 명시했다고 표시하지 않음.
- EPA 2011 Table 6-2의 미국 남녀 합산 집단 평균 환기량을 사용. 개인 측정·한국인 보정·심박 기반 환기량이 아님.

현재 지원 밖 연령, 입력 부재, 가정 미확인, 선택 구간 없음은 안정된 unavailable 사유로 명확히 처리한다. 잘못된 수치·시간·중복·identity와 상충 입력은 오류로 거부한다. 실외가 아니거나 활동이 미확인인 구간을 선택하려는 입력은 거부한다. 저장 구간 ID 및 선택 구간 ID 중복·존재하지 않는 선택 ID는 Set 변환·dictionary 생성 전에 오류로 거부하며 무음 dedupe하지 않는다. 미선택·미입력·지하철 시간은 전체 분모에 남고 해당 시나리오에서 계산되지 않는다. 연령·구간 선택은 단말 메모리 안에만 두며 서버에 보내지 않는다.

## 원관측과 시간 적용

공식 AirKorea 1시간 Endtime 라벨 T에 대해 모델 구간은 [T-3600초,T)다. 실제 적용은 이 구간과 선택한 저장 실외 구간 및 전체 이동의 교집합이다. 서버 조회를 위해 확장한 시간 전체를 coverage로 세지 않는다. 보간, 직전 값 이어 붙이기, 미래 예보·24시간 예측이동농도 전용은 하지 않는다.

strict reference client가 확인한 source=airkorea, adapter=airkorea-outdoor-v1, station/region identity, PM별 ug/m3와 원 ID/revision/rawTime/observedAt/receivedAt/lastReceivedAt/raw value/flag/quality를 typed snapshot으로 보존한다. 파생 builder도 유한 시각·값, 올바른 revision/identity/시간 범위·중복과 선택 참조를 방어 검증한다. rawTime과 Asia/Seoul 변환 observedAt의 일치, 24:00의 다음 날 정규화, 요청 범위 일치를 유지한다.

시간 라벨이 정각이 아닌 행을 한 시간 평균으로 확대하지 않는다. 해당 행은 적용 제외 사유로 보존하고 유효한 다른 정각 행을 임의로 폐기하지 않는다. ID 중복 또는 station/PM/observedAt 논리 중복은 revision의 대소와 관계없이 전체 요청을 거부한다. 최신 revision 선택은 서버의 계약이며 builder는 임의 winner를 고르지 않는다.

모델 농도로 사용 가능한 후보는 finite 0 이상 value_unverified이며 flag 필드가 존재하고 값이 null 또는 정확한 빈 문자열인 행이다. 이를 기관의 정상·확정 품질로 승격하지 않는다. flag 필드 부재, 비어 있지 않은 flag(공백 포함), missing·invalid_value·flagged는 해당 PM의 미산정 사유로 보존한다. 숫자 0은 산정 가능한 0이며 결측을 0으로 바꾸지 않는다. 관측 시각과 해당 구간의 교집합만 사용하므로 최근 수집 실패라도 유효하게 보존된 과거 시간별 자료를 쓸 수 있고 수집 상태를 함께 표시한다.

## 수학·산정 범위·출처

겹치지 않는 원관측·선택 구간 경계로 slice를 만들고 농도 × 환기량 × 시간(초) / 60000으로 µg를 계산한다. PM2.5와 PM10은 각각 계산하고 더하지 않는다. 결측이 있는 PM만 해당 시간을 제외한다. modeledConcentrationSeconds는 그 PM의 산정시간과 같다. scopeSeconds는 항상 전체 완료 이동 시간이다. partial은 산정 가능한 구간의 소계, none은 nil/미산정, full은 전 시간 모델 계산 가능을 뜻하며 정확도 인증이 아니다.

처리 상한은 저장 구간 128개, 관측 1,000개, 생성 slice 4,096개이며 wire로 정규화·확장한 요청은 기존 참고 계약의 7일 이하다. 제한을 넘으면 무음 절단 없이 명시 오류다. 유한·양의 이동/참고 범위·7일 상한·저장/선택 구간 ID 중복은 baseline builder의 날짜 순회와 Dictionary/Set 생성에 앞서 preflight한다.

ExposureInput.modelVersion과 파생 결과 policyVersion은 outdoor_station_scenario_v1이다. Concentration.sourceId와 sourceVersion은 각각 해당 원관측의 sourceId와 adapterVersion을 사용하고 status=modeled를 고정한다. 따라서 Calculator가 반환한 원자료 참조와 별도 모델 정책이 함께 남는다. slice별 원 ID/revision은 별도 audit에 보존한다.

결과에는 파생 policy/model 버전, 원 이동·구간 revision, 측정소/region 및 원자료 출처, 원 관측 ID/revision과 원시각·수신시각·품질, 선택한 구간/연령/강도, EPA provenance, 시간·공간 가정, 적용/제외 구간·사유와 실제 적용 시간 참조를 보관한다. 원 snapshot은 변경하지 않는다. 결과 자체에 원 typed reference snapshot 전체(source discriminator와 literal pair, station/range/collection status, top pending/false/nil 및 각 행의 raw value/flag/semantic/interval)를 보존한다. 정규화한 전체 입력 snapshot을 결과에 포함하는 방식도 가능하다. digest나 parent가 별도로 보관한 객체로 원 snapshot 보존을 대신하지 않는다. 순서를 정규화한 동일 입력·버전은 같은 결과/식별자를 만들고, 농도 revision·내용·선택·가정·이동 revision이 달라지면 입력 참조도 달라진다. 부동소수 시간과 연령은 식별자에서 무음 반올림하지 않는다. 정확한 trip 시간·상태·timeZone과 모든 segment 시간/환경/활동/ID, 원 snapshot discriminator·모든 내용, EPA 모델/출처 버전도 식별자에 포함한다. typed section/count와 정규화 순서가 있는 canonical 입력에 안정된 SHA-256을 사용하고 Swift Hasher·무작위 UUID로 대체하지 않는다.

기존 엔진의 단일 이동 날짜별 결과를 보관할 수 있지만 여러 이동을 합친 하루 총량으로 표시하지 않는다. overflow 등 계산 불가능은 고정 실패로 처리하며 유한 숫자인 척 표시하지 않는다.

## 제외 사유의 귀속

후보 원관측 audit과 실제 이동 slice audit을 분리한다. 원관측마다 실제 적용된 구간/시간을 모두 보존하며 적용되지 않은 행도 사유를 남긴다. 한 관측을 여러 비중첩 저장 구간에 적용했을 때 각 교집합을 추적한다.

후보 사유의 stable rawValue는 non_hourly_observation, flag_field_missing, source_flagged, source_missing, source_invalid_value, no_selected_overlap이다. slice별로 unassigned, unselected_segment, environment_not_outdoor, activity_unknown, no_observation 및 해당 PM 후보 품질 사유를 구분한다. 사유가 여럿이면 중복을 제거하고 rawValue 오름차순으로 정렬한다. 비정시 행을 제외한 시간은 다른 유효 정각 관측이 없으면 slice에 no_observation을 기록한다. 원관측의 no_selected_overlap은 정상 관측을 오류로 재라벨하는 것이 아니라 선택한 계산 범위와 겹치지 않았다는 뜻이다.

## iOS 흐름과 무효화

완료 이동 리포트와 같은 이동의 참고 자료가 준비되면 별도 ‘관측소 기반 계산’에서 입력하고 계산한다. 계산은 단말에서 실행하고 추가 네트워크 요청·수집을 일으키지 않는다. 원관측과 연결한 같은 snapshot을 사용하며 화면은 측정소·선택 구간 범위·입력 강도/연령·환기량/근거·시간대 가정과 PM별 추정량·산정시간/전체시간을 보여준다. 각 PM의 관측 없음·원품질 제외 등 미산정 사유도 화면에서 구별하고 audit에만 숨기지 않는다. 계산 전 필수 입력 상태와 계산 실패를 기존 로컬 리포트 실패로 바꾸지 않는다.

입력/선택 변경, 관측 새 조회 시작·실패·빈 응답, 리포트 다시 읽기, 다른 이동, 닫기, 구간 편집, 개별/전체 삭제는 기존 계산 결과와 적용 snapshot을 무효화한다. 재시도는 현재 부모 상태를 실행 시점에 대조한다. 오래된 child가 보관한 입력으로 계산을 다시 여는 것을 허용하지 않는다. 이전 비동기 응답이 새 시나리오를 복원하지 못하도록 generation과 현재 ID/revision을 확인한다. 삭제·갱신 중에는 UI와 실행 진입점 모두 차단한다.

원자료·가정·결과는 이 단계에서 메모리 전용이다. 재실행/닫기 후 복원하지 않으며 연령·위치·건강정보·키·원응답을 로그나 증거에 넣지 않는다. DEBUG 합성 UI fixture는 반드시 시험 출처를 드러내고 정상 런타임의 fallback으로 사용하지 않는다.
