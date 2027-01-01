# Deulsum

Deulsum ("inhalation" in Korean) is an iOS app that estimates how much particulate matter (PM2.5 and PM10) is inhaled on each trip segment by people who move around outdoors for work.

<p>
  <img src="docs/screenshots/trip-segments.png" width="240" alt="Segment screen: a 30-minute trip with 10 minutes entered as a subway ride and 20 minutes left as unknown">
  <img src="docs/screenshots/demo-dose-and-coverage.png" width="240" alt="Result screen: PM2.5 estimate of 16.00 µg from 20 of 30 minutes, and PM10 marked as not calculated because data are missing">
  <img src="docs/screenshots/daily-report.png" width="240" alt="Daily report: PM2.5 subtotal of 2.6 µg from 20 of 40 recorded minutes, with no PM10 result and 10 overlapping minutes left out">
</p>

Screenshots were taken in the iOS simulator with the synthetic sample data in this repository. The trips and values are not real measurements.

## Status

This is an iOS prototype. It has gone through automated tests and some checks on a real device. Its performance has not yet been evaluated in the field against a measuring instrument. The app's interface is in Korean. Built with AI coding agents.

## Problem

Air quality apps show the current concentration for an area, but they do not account for how long or at what intensity a person was moving. Deulsum combines travel time, monitoring station concentrations, and minute ventilation (the volume of air breathed in over 1 minute) for each activity level to calculate the inhaled dose per segment. It also shows how many minutes of the total recorded time could be calculated.

## How it works

```
Inhaled dose (µg) = concentration (µg/m³) x minute ventilation (L/min) x time (min) / 1000
Example: 40 µg/m³ x 20 L/min x 30 min / 1000 = 24 µg
```

- **Trip recording**: Trips are recorded by GPS or manually, and a completed trip is divided into segments such as outdoors, platform, and train car. Records are stored only in SQLite on the device.
- **Concentration**: The server collects hourly PM2.5 and PM10 from an AirKorea monitoring station. Each reading is applied to the 1-hour period immediately before its timestamp.
- **Ventilation**: The app uses mean minute ventilation from Table 6-2 of the US EPA Exposure Factors Handbook (2011). There are 28 values in total, covering 7 age groups from age 21 up and 4 activity levels. Users choose their own age and activity level.
- **Not calculated**: A segment with no concentration or ventilation value is left as "not calculated". It is not filled with 0 or with neighboring values. Time that is not calculated still counts toward the total recorded time.
- **Daily total**: You select one calculation result for each trip, and the app adds them up by date. PM2.5 and PM10 are never added together, and any time when two trips overlap is left as not calculated.

## Folder structure

| Path | Contents |
|---|---|
| `apps/ios/` | SwiftUI app, unit and UI tests, XcodeGen spec |
| `packages/ExposureCore/` | Inhaled dose calculation, EPA ventilation table, time alignment |
| `packages/TripCore/` | Storage for trips, segments, and calculation history (SQLite) |
| `services/air-data/` | AirKorea collection commands and query server (Node.js) |
| `contracts/` | Calculation input schema and rules for each module |
| `fixtures/synthetic/` | 5 synthetic inputs and expected values calculated by hand |

## Getting started

Development used Xcode 26.6 and Node.js 26.7.0, and the app requires iOS 18 or later. There are no external packages. Run the commands below from the repository root.

```sh
swift test --package-path packages/ExposureCore
swift test --package-path packages/TripCore
npm --prefix services/air-data test
```

To run the app, open `apps/ios/Deulsum.xcodeproj` and use the `Deulsum` scheme. Installing it on a real device requires setting your own signing team. Trip recording and the synthetic data demo work without any keys.

To use real concentrations, request access to [AirKorea air pollution information](https://www.data.go.kr/data/15073861/openapi.do) (in Korean) on the Korea Public Data Portal. Then copy `services/air-data/.env.example` to `.env` and fill in the API key, station name, and region ID. Set `DEULSUM_AIR_DATA_REFERENCE_BASE_URL` and `DEULSUM_AIR_DATA_REFERENCE_REGION_ID` in the app's run environment variables. The collection commands are in the [server guide](services/air-data/README.md) (in Korean). The API key stays on the server only and does not go in the app.

## Evaluation design

The design separates the exploratory participants, whose data are used to set the rules, from the final evaluation participants from the start. The calculation method and exclusion rules are to be fixed before anyone looks at the final evaluation data. The outdoor concentration applied by the app will be compared with the concentration from a portable instrument measured at the same time and in the same environment, to obtain bias and mean absolute error. The proportion of time that could not be calculated will also be reported. Participant recruitment and measurement have not started yet.

## Limitations

- Results are estimates. They are not measurements of what an individual actually inhaled or of disease risk.
- The concentration from one configured monitoring station is applied to all outdoor segments. The app does not choose a station automatically by location, so the value may differ from the concentration along the route.
- Ventilation values are averages for the US adult population and have not been adjusted for Koreans or for individuals.
- PM2.5 in underground subway stations is collected but not used in calculations, because its units and the definition of its measurement timestamps could not be confirmed. Platform and train car segments are not calculated.
- There are no features specific to workers, such as work schedules or worksite management. There is no wearable integration either.
