# 합성 이동 자료

이 폴더에는 실제 위치·건강 자료가 없다. 장소·시간·농도·환기량 모두 개발 검증용이다. `input`은 [계약 v1](../../contracts/exposure-input-v1.schema.json)을 따른다. `expected`는 구현 코드와 독립적으로 손계산한 값이다.

| 파일 | 검증 목적 | 기대 결과 |
|---|---|---|
| constant-30m.json | 단위 환산과 PM별 분리 | PM2.5 24 µg, PM10 36 µg, 각각 1800/1800초 |
| partial-coverage.json | 마지막 10분 공백 포함 | PM2.5 16 µg·1200/1800초, PM10 null·0/1800초 |
| no-data.json | 전부 미산정 | 두 PM 모두 null·0/1800초 |
| zero-concentration.json | 유효 0과 결측 구별 | PM2.5 0 µg·1800/1800초, PM10 null |
| across-midnight.json | 서울 날짜 경계 분할 | PM2.5 총 16 µg, 9월 10일·11일 각 8 µg·600초 |

근거 계산: 40 × 20 × 30 / 1000 = 24 µg. 20분이면 16 µg, 10분이면 8 µg. PM10 60 × 20 × 30 / 1000 = 36 µg. 값은 실제 모델의 기준 환기량이나 정확도 결과가 아니다.
