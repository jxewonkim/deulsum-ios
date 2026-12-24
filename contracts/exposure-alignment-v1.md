# 환기량 시나리오·시간 정합 계약 v1

[기존 계산 입력](README.md)

## 범위

기존 ExposureCore의 계산 입력/출력 schema, public initializer, calculator와 5개 합성 fixture를 유지한다. 그 앞단에 EPA 집단 시나리오 환기량 모델과 순수 시간 정합기를 추가한다. Foundation/Swift 표준 플랫폼 API만 사용하며 센서·HealthKit·네트워크·DB를 호출하지 않는다.

이번 단계의 수치 검증은 합성 농도와 명시적 적용 구간으로 수행한다. 실제 iOS 이동 화면 연결, 측정소 선택·거리/지역 대표성, 공공 관측의 시간 의미 승인, 활동명→강도 자동 추론, 결과 저장·재계산은 후속 범위다. 실외 공공 관측을 숫자가 있다는 이유로 계산 가능하게 만들지 않는다.

## EPA 집단 기준선

입력은 optional `ageYears: Double`, `intensityClass: sedentary_passive | light | moderate | high`, `intensityBasis: explicit_selection | scenario_assumption`이다. Activity·체중·성별·심박 인수를 받지 않는다. 이 모델은 명시적인 일반 성인 집단 시나리오용이며 특정 개인·특수 집단의 생리적 적합성을 판정하지 않는다.

- age가 NaN/±Infinity 또는 음수이면 명시 validation error다.
- 그 외 미산정은 stable primary reason으로 반환한다. 우선순위는 age 누락 → 0 이상 21 미만 → intensity 누락 → basis 누락이다. nil은 0 L/min이 아니다.
- 유한 Double 연령을 `[21,31)`, `[31,41)`, `[41,51)`, `[51,61)`, `[61,71)`, `[71,81)`, `[81,+∞)`에 대응한다. 마지막 표에 나이 상한을 임의 추가하지 않는다.
- 값은 아래 표에서 직접 선택하며 보간·체중 보정·장기 일일값의 분당 변환·95백분위 사용을 하지 않는다. 앱의 walking/running/riding/resting을 EPA 강도로 자동 변환하지 않는다.

| 연령 | sedentary_passive | light | moderate | high |
|---|---:|---:|---:|---:|
| 21–<31 | 4.2 | 12 | 26 | 50 |
| 31–<41 | 4.3 | 12 | 27 | 49 |
| 41–<51 | 4.8 | 13 | 28 | 52 |
| 51–<61 | 5.0 | 13 | 29 | 53 |
| 61–<71 | 4.9 | 12 | 26 | 47 |
| 71–<81 | 5.0 | 12 | 25 | 47 |
| ≥81 | 4.9 | 12 | 25 | 48 |

단위는 L/min이다. 원표 m³/min × 1000 L/m³이며 총 28개다. 사용 가능한 결과는 기존 `Ventilation(method=activity_baseline)`과 별도 provenance를 포함한다. provenance는 `modelId=epa_efh2011_shortterm_mean_v1`, 표/판본(EFH 2011 Chapter 6 Table 6-2), 원문 URL, 미국 남녀 결합 모집단, 통계 `mean`, 연령 구간, 강도·선택 근거, 원단위와 변환 배수를 보존한다. 수치는 개인 실측치 또는 한국인 대상 정확도 검증 결과가 아니다. 특수 집단·실제 사용자 적용 여부는 별도 제품 정책에서 결정한다.

[공식 EPA PDF](https://www.epa.gov/system/files/documents/2025-01/efh-chapter06_508.pdf)의 Table 6-2, 인쇄쪽 6-4~6-5를 2026-09-14 재확인했다. 현재 게시 파일명과 본문 판본(September 2011)을 구분한다. 원표의 통계 표기는 Mean이며 arithmetic mean이라는 추가 표기를 직접 인용하지 않는다.

## 정합 입력

정합기는 input ID, `TripInput`, 합성 여부와 아래 세 종류의 배열을 받는다. 모든 식별자·출처·버전은 비어 있지 않아야 한다. 최대 입력은 segment 128개, 농도 binding 512개, 환기 binding 128개다. 상한 초과는 명시 오류이며 무음 절단하지 않는다.

1. **Segment**: ID, 시작/끝, environment, activity, optional station ID. 호출자가 확인한 시간·환경·활동이다. station ID는 외부 자료의 적용 대상을 확인한 식별자이며 자유 입력 역 이름을 자동 변환하지 않는다.
2. **농도 binding**: binding ID, 대상 segment ID, PM, 원자료 참조(ID/revision/sourceId/adapterVersion), source quality status(`valid|missing|invalid|flagged`)와 optional quality reason(비어 있지 않은 고정 snake_case 식별자), source environment/station ID, `origin=synthetic|public_observation`, nullable value, nullable 적용 시작/끝, 의미 검증 상태(`pending|validated`)와 exposureEligible. 원자료 quality는 정합 단계의 미산정 사유와 분리해 audit에 보존하며 원 응답 전문·rawValue/rawFlag는 복제하지 않는다. timestamp를 받아 적용 구간을 추론하는 기능은 없다.
3. **환기 binding**: binding ID, 대상 segment ID, 명시적 시작/끝, 위 EPA 시나리오 입력. 정합기가 모델을 호출해 결과와 provenance를 보존한다. caller가 임의 L/min을 넣거나 검증하지 않은 심박 모델을 선택하는 통로는 이번 API에 두지 않는다.

각 binding은 기존 segment ID를 참조해야 한다. 존재하지 않는 segment 참조는 오류다. 원자료 참조와 binding ID는 구분하므로 한 관측을 여러 구간에 명시적으로 연결할 수 있지만, 두 구간의 시간이 겹치면 segment 검증에서 거부한다.

## 시간·출처 검증과 계산 허용

- trip과 모든 segment/환기 구간은 유한하고 양의 길이를 가진 `[start,end)`다. 농도의 두 경계는 함께 있거나 함께 nil이어야 한다. 한쪽만 있거나 역전·0길이·비유한 구간이면 오류다. 제공된 농도값은 유한한 0 이상이어야 하며 위반하면 오류다. 관측 revision은 양의 정수다.
- 입력을 먼저 검증한 뒤 trip과 segment 적용 범위의 교집합으로 자른다. 관측 구간은 segment를 덮는 더 긴 구간일 수 있다. out-of-range 자료를 현재 시각으로 이동시키거나 이월하지 않는다.
- 이번 버전에서 계산 가능한 농도는 **합성 origin + 합성 input + semanticValidation=validated + exposureEligible=true + sourceQualityStatus=valid + 명시적 적용 구간 + 유효 값 + 아래 공간 조건**을 모두 충족해야 한다. 합성 농도 binding을 비합성 input에 넣으면 명시 오류다.
- `public_observation`은 이 정합기에서 항상 미산정이다. 특히 실외 수집 서버의 `airkorea-outdoor-v1` 관측은 pending/false/null 출처이며 source/modelVersion 또는 합성 input 표시를 바꿔도 public origin의 허용 상태가 바뀌지 않는다. 실제 공공 자료 적용 정책은 [실외 시나리오 계약](outdoor-station-scenario-v1.md)에서 별도로 정한다. 이는 이번 정합 API의 범위 제한이며 EPA 시나리오 모델 자체를 금지하는 조건이 아니다. origin은 호출자의 출처 선언이지 악의적인 합성 재라벨링을 탐지하는 보안 경계가 아니다. 실제 공공 관측 adapter는 public origin을 강제해야 하며, 이번 단계에는 앱의 공공 응답 adapter가 없다.
- 농도를 적용할 때 source environment와 segment environment가 같고, source station ID와 segment station ID가 명시적으로 일치해야 한다. 불일치·station 미확인은 미산정 사유다. 승강장 값을 객차·실외에 적용하지 않는다.
- unknown environment는 농도를 적용하지 않는다. unknown activity는 환기량을 적용하지 않는다. 기존 calculator의 unknown activity/nil ventilation 불변식을 유지한다.
- 농도 적용 predicate를 충족하지 못하는 모든 후보는 segment 단위 candidate audit와 사유에 보존하지만 시간 경계나 농도값을 만들지 않는다. 값이 nil이고 구간만 있거나 EPA 환기 시나리오가 unavailable인 후보도 경계를 만들지 않는다. 유효 0은 정상 농도로 채택한다.

## 경계 결합과 충돌

같은 입력 종류의 동일 ID·동일 payload는 재시도로 보고 하나로 정리한다. 동일 ID·다른 payload는 오류다. 무작위 UUID·Swift Hasher를 결과 ID 생성에 사용하지 않는다.

정렬/중복 제거한 trip, clipped segment, 적용 가능한 농도 및 환기 binding의 경계 합집합으로 원자 구간을 만든다. 전체 trip을 빠짐없이, 겹침 없이 덮는다. segment 공백은 environment/activity unknown, 농도·환기량 nil인 명시 구간으로 남긴다. PM2.5와 PM10의 경계는 함께 나누되 농도 채택·미산정은 독립이다.

서로 다른 segment의 유효 범위 중첩, 같은 segment·PM의 적용 가능한 농도 중첩, 같은 segment의 환기 binding 중첩은 EPA 시나리오 사용 가능 여부와 무관하게 오류다. 농도값이 같더라도 ID가 다른 중첩 binding 중 임의 winner·평균을 고르지 않는다. 서로 다른 PM의 중첩은 정상이다. 아직 적용할 수 없는 후보 관측은 유효한 농도를 덮어쓰지 않는다.

입력 배열 순서와 무관하게 출력 slice 순서·ID·메타데이터가 같아야 한다. ID는 정렬된 시간 경계와 input/segment 식별자에서 결정적으로 만든다. 숫자·시각의 원 정밀도를 유지하고 이 단계에서 UI용 반올림하지 않는다.

## 출력과 미산정 이유

`ExposureAlignmentResult`는 기존 `ExposureInput`과 slice ID로 연결되는 별도 binding/audit 배열을 반환한다. 각 slice에는 segment 참조, PM별 채택 농도와 source record/revision/adapter 참조, 채택된 환기 시나리오의 model/provenance와 사유를 보존한다. 미채택 후보의 ref/quality/원 적용 구간/농도 사유는 전역 `ConcentrationBindingAudit[]`에, 환기 시나리오 result/provenance/원 구간/사유는 전역 `VentilationBindingAudit[]`에 남기며 각 후보의 selectedSliceIds로 연결한다. 미채택 binding ID/result를 slice의 채택 위치에 넣지 않는다. 기존 ExposureInput schema나 calculator 결과에 필드를 추가하지 않는다. 정합 정책은 `alignmentMethodId=explicit_interval_alignment`, `alignmentVersion=1.0.0`, `concentrationPolicy=synthetic_explicit_interval_only_v1`로 audit에 보존하고, 반환 `ExposureInput.modelVersion=exposure_alignment_synthetic_v1`로 고정한다. 이 버전은 비합성 입력의 차단 결과에서도 정합 정책 식별자이며 실제 데이터나 검증 성공을 뜻하지 않는다.

이번 단계는 전달된 content snapshot의 결정성을 보장한다. 저장된 trip/segment revision을 연결한 정확한 편집 이력 재계산은 [계산 이력 계약](calculation-history-v1.md)의 범위이며 현재 결과만으로 보장하지 않는다.

농도 상태와 환기 상태를 분리한다. PM별 계산 가능 여부는 농도·환기량이 둘 다 있는지로 판단한다. 같은 slice에서 PM2.5가 없다고 PM10 값을 없애지 않는다. 환기량이 없으면 농도 자체의 출처는 보존하되 둘 다 계산 불가인 이유를 표시한다. 농도와 환기 사유를 각각 유지하며 PM별 계산 사유는 해당 PM 농도 사유와 환기 사유의 합집합이다. 동일 사유를 중복 제거하고 rawValue의 오름차순 lexical order로 출력한다.

정합 사유 rawValue는 `activity_unknown`, `concentration_data_missing`, `concentration_interval_missing`, `concentration_value_missing`, `environment_unknown`, `exposure_eligibility_pending`, `outside_applicable_scope`, `public_observation_validation_pending`, `segment_unconfirmed`, `semantic_validation_pending`, `source_environment_mismatch`, `source_quality_flagged`, `source_quality_invalid`, `source_quality_missing`, `station_mismatch`, `station_missing`, `ventilation_age_out_of_scope`, `ventilation_interval_missing`, `ventilation_scenario_input_missing`으로 고정한다. EPA 시나리오의 구체적인 primary reason은 별도 모델 provenance/result에 보존한다.

채택된 합성 농도는 기존 합성 fixture 관례에 맞춰 `Concentration.status=observation_based`, `sourceId=recordRef.sourceId`, `sourceVersion=recordRef.adapterVersion`으로 매핑한다. record revision은 companion audit에 따로 보존한다. observation_based는 이 합성 입력의 수치 경로 구분이며 실제 관측 수신을 주장하지 않는다. `isSynthetic=true`와 origin 표시를 유지한다.

정합 결과를 기존 calculator에 넣어 full/partial/none, PM별 dose/산정시간, 서울 자정 분할을 그대로 사용한다. 날짜 경계를 여기서 중복 적산하지 않는다. 결과가 합성이면 isSynthetic=true를 유지한다. 계산 가능한 부분이 없으면 dose=null이며 0으로 바꾸지 않는다.
