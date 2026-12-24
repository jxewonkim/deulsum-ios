# 완료 이동 리포트 계약 v1

[기록 계약](trip-recording-v1.md) · [구간 계약](trip-segments-v1.md) · [정합 계약](exposure-alignment-v1.md)

## 범위

저장된 완료 이동의 시간과 사용자 입력 구간을 기존 ExposureAligner·ExposureCalculator에 연결하고 iOS 상세에서 이동 리포트를 보여준다. 전체 이동, 해당 이동의 날짜별 범위, 구간별 환경·활동과 미산정 사유를 확인할 수 있다. 서버에서 수집한 공공 관측을 이번 단계에서 소비하거나 계산 가능으로 바꾸지 않는다.

이번 진입점은 기록과 구간 snapshot만 받는다. 농도·환기 binding은 비어 있으며 외부에서 주입할 수 없다. 실제 기록에 합성 농도 또는 기본 환기량을 넣지 않는다. EPA 강도를 활동명에서 추론하거나 나이·건강정보를 새로 수집하지 않는다. 모든 PM의 결과는 자료 부족에 따른 dose=null·calculatedSeconds=0·coverage=none이며 미산정을 0 µg로 표시하지 않는다.

전체와 날짜별 결과 모두 modeledConcentrationSeconds=0이며 채택 source reference도 없다. 정합의 농도/환기 binding audit 배열은 비어 있고 각 slice의 농도·환기량은 nil이다. 전체 scopeSeconds는 이동 전체 시간, 날짜별 scopeSeconds는 해당 날짜와 이동의 교집합이다.

ExposureCore에는 binding 입력을 받지 않는 전용 report builder와 결과 모델만 추가한다. DB schema, 기존 정합·계산 API와 공공 origin 차단 정책, 합성 데모와 원자료 저장은 유지한다. 네트워크 연결·자동 수집·개인 위치 전송·HealthKit·새 결과 저장 테이블은 범위 밖이다. 날짜별 표시는 이 이동에 속한 시간만 포함하며 다른 이동·체류시간을 합친 하루 전체 리포트로 표현하지 않는다.

## 입력과 시간

- 길이가 양수인 completed TripRecord와 같은 이동의 최신 TripSegmentSnapshot을 사용한다. recording/interrupted 또는 0길이는 보고서가 준비되지 않은 상태이며 임의 종료 시각을 만들지 않는다.
- trip ID, 시작·종료 시각, trip revision과 snapshot의 tripRevision을 대조한다. 불일치·삭제·조회 오류는 이전 보고서로 대체하지 않는다. 구간 revision도 결과의 입력 참조에 보존한다.
- 기존 API의 두 조회를 원자적이라고 가정하지 않는다. details A → 최신 segment snapshot → details B를 읽고 A/B trip의 ID·revision·state·bounds·timeZone·captureOrigin과 snapshot의 ID·bounds·tripRevision이 일치할 때만 결과를 만든다. 불일치는 한 번만 다시 읽고 재발 시 sourceChanged 오류로 종료한다. nil은 삭제/찾을 수 없음이며 무한 재조회하지 않는다.
- snapshot의 저장된 segments를 유일한 사용자 입력 원본으로 정합한다. 구간 ID·시각·환경·활동을 보존하며 구간 공백은 aligner가 만든 미확인 slice로 남긴다. 중복·범위 이탈·중첩·비유한 시각을 정상 시간으로 보정하지 않는다.
- timeline의 unknownComplement를 입력 segment로 전달하지 않는다. 구간 라벨·입력/환경/활동 시간·PM 결과는 모두 일치 검사를 통과한 같은 snapshot/report 묶음에서 만들며 다른 조회본의 일부와 섞지 않는다.
- 분모는 종료−시작 전체 시간이며 GPS 표본 수나 기록 공백 사건 수로 줄이지 않는다. UI의 ‘구간 미입력 시간’은 사용자 구간의 여집합이며 GPS 수신 공백과 다르다.
- ‘구간 입력 시간’, ‘환경 확인 시간’, ‘활동 확인 시간’을 구분한다. unknown 값을 포함한 사용자 입력을 환경·활동 둘 다 확인된 시간으로 승격하지 않는다. 환경 확인은 환경 != unknown, 활동 확인은 활동 != unknown인 저장 구간의 시간을 각각 합한다.
- 역/노선 라벨은 사용자가 적은 설명으로만 취급한다. 공식 측정 지점 또는 stationId로 변환하지 않으며 정합의 stationId는 nil이다.
- 원 날짜 정밀도는 유지하고 UI에서만 표현한다. 날짜별 분할은 기존 calculator와 저장된 Asia/Seoul 시간대를 사용한다. 각 날짜의 PM별 전체 범위 합은 이동 전체 범위와 같다.

## 결과와 표현

보고서는 이동 ID·trip revision·segment revision·보고서 정책 버전과 실제 사용한 정합/계산 결과를 연결한다. builder는 요청의 inputId를 받지 않고 내부에서 `policyVersion:tripId의 UTF-8 바이트 수:tripId 원문:tripRevision:segmentRevision` 형식으로 생성한다. 정책 버전은 `recorded_trip_report_v1`이며 revision은 십진 정수다. ID에 구분자가 포함돼도 바이트 길이로 원문 경계를 식별한다. 같은 입력의 결과는 배열 순서·ID·시간·메타데이터가 결정적이어야 하며 UUID·현재 시각으로 매번 바꾸지 않는다. 이 참조는 현재 snapshot의 표시 근거이고 영속 재계산 이력·과거 결과 복원을 완료했다는 뜻은 아니다.

PM2.5와 PM10을 각각 보여주고 합친 질량은 만들지 않는다. 카드에는 미산정 상태, 산정시간/전체 기록시간과 이유를 표시한다. 구간별로 시간·환경·활동·미입력 여부와 농도/환기량 자료 부족을 설명한다. 사용자에게 표시하는 문구는 기술 enum·DB revision·모델 내부 버전 대신 짧은 한국어로 쓴다. 내부 참조는 시험과 향후 재현에 보존한다.

관측이 연결되지 않은 현재 상태와 서버 전체의 최신 수집 성공 여부를 혼동하지 않는다. 앱은 서버를 조회하지 않으므로 ‘최근 관측 없음’이나 서버 장애를 추측하지 않고 ‘이동에 적용할 농도 자료가 연결되지 않았습니다’로 설명한다. 확인되지 않은 단위·평균기간·시간대·공간 적용 근거도 검증된 것처럼 표현하지 않는다.

전용 core builder는 `isSynthetic=false`와 빈 bindings를 고정해 일반 기록의 투영 경로를 사용한다. 앱은 별도 captureOrigin을 유지하고 UI 시험·시뮬레이터 출처를 명시한다. false 값을 현장 검증 완료나 실관측 수신 증거로 사용하지 않는다. 이 경로에서 합성·공공 농도의 선택 인수는 제공하지 않으며 실제 저장소에 fixture를 넣지 않는다.

## 화면·비동기 수명

완료 이동 상세에서 리포트를 열고 구간 편집으로 이동할 수 있다. 리포트 열기/다시 읽기는 최신 저장 snapshot을 조회한다. 편집 후 다시 열면 새 revision의 시간을 반영한다. 저장 전 초안은 리포트에 반영하지 않는다.

loading/ready/unavailable/failure를 구별하며 요청 시작 시 이전 snapshot/report 묶음을 비운다. 닫기·다른 이동 선택·편집 열기/저장·삭제 시작·전체 삭제·상세 재조회/오류는 이전 요청과 결과 묶음을 먼저 무효화한다. 취소가 DB await를 중단하지 못하더라도 늦게 도착한 결과가 화면을 다시 채울 수 없도록 요청 세대를 검사한다. 실패 시 재시도할 수 있고 실패 메시지에 원 GPS·임의 DB 오류/경로를 노출하지 않는다.

PM이 모두 미산정이어도 일관된 완료 이동의 정합·계산이 성공하면 ready 리포트다. unavailable은 미완료·0길이·삭제·반복 불일치 등 입력이 성립하지 않는 경우, failure는 저장소 보호·조회·정합 실패다. 농도 부족 때문에 정상 리포트의 전체 분모·구간·날짜별 내용을 숨기지 않는다.

보고서는 메모리의 조회 결과다. 삭제한 이동의 보고서를 별도 저장·복원하지 않는다. 조회와 동시에 발생한 편집·삭제는 일치 검사를 통과한 snapshot만 표시하고 이후 앱 내부 변경 시 무효화한다. 여러 프로세스의 외부 DB 쓰기에 대한 실시간 감시를 보장하지 않는다.
