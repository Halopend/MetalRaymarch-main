# Perf matrix — threadgroup

- **default**: `19b5e4399025` · arm64 · macOS 27.2.1
- **g16x16**: `19b5e4399025` · arm64 · macOS 27.2.1
- **g32x8**: `19b5e4399025` · arm64 · macOS 27.2.1
- **g64x16**: `19b5e4399025` · arm64 · macOS 27.2.1
- **g8x8**: `19b5e4399025` · arm64 · macOS 27.2.1
- 5 launches per build, alternated. Times are GPU ms per frame (command buffer start to end); `min` is each launch's fastest frame, `avg`/`p95` over its measured frames; cells show the median over launches.
- extra env: `{"THRESHOLD_BENCHMARK_FORMAT": "f16"}`
- g16x16 only: `{"THRESHOLD_BENCHMARK_GUIDE_GROUP": "16x16"}`
- g32x8 only: `{"THRESHOLD_BENCHMARK_GUIDE_GROUP": "32x8"}`
- g64x16 only: `{"THRESHOLD_BENCHMARK_GUIDE_GROUP": "64x16"}`
- g8x8 only: `{"THRESHOLD_BENCHMARK_GUIDE_GROUP": "8x8"}`


## g16x16 vs default

| job | variant | size | default min | g16x16 min | Δ min | verdict | default avg | g16x16 avg | Δ avg | default p95 | g16x16 p95 | spread default/g16x16 | steps |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| tg1080/Start | native | 1920x1080 | 11.67 | 11.64 | -0.3% | same | 13.70 | 13.57 | -1.0% | 14.90 | 14.44 | 1.2% / 1.0% | 26.00 |
| tg1080/Start | temporal@0.33 | 1920x1080 | 3.23 | 3.29 | +1.7% | same | 3.50 | 4.22 | +20.6% | 3.82 | 5.21 | 12.3% / 11.5% |  |
| tg1080/Start | spatial@0.33 | 1920x1080 | 2.23 | 2.22 | -0.4% | same | 2.38 | 2.37 | -0.3% | 2.49 | 2.48 | 0.9% / 2.6% |  |
| tg1080/Twilight Mandelbox | native | 1920x1080 | 8.01 | 8.17 | +2.1% | same | 8.75 | 9.61 | +9.7% | 9.57 | 10.93 | 0.4% / 13.9% | 5.48 |
| tg1080/Twilight Mandelbox | temporal@0.33 | 1920x1080 | 3.40 | 3.34 | -1.9% | same | 5.18 | 4.83 | -6.8% | 7.41 | 6.71 | 20.9% / 8.1% |  |
| tg1080/Twilight Mandelbox | spatial@0.33 | 1920x1080 | 2.21 | 2.21 | +0.3% | same | 2.39 | 2.51 | +5.0% | 2.60 | 3.30 | 1.4% / 45.5% |  |
| tg1080/Crystal Palace | native | 1920x1080 | 5.57 | 5.58 | +0.3% | same | 6.64 | 6.43 | -3.2% | 8.08 | 8.04 | 23.1% / 12.4% | 9.40 |
| tg1080/Crystal Palace | temporal@0.33 | 1920x1080 | 3.03 | 2.83 | -6.7% | same | 4.78 | 3.84 | -19.7% | 6.50 | 5.29 | 22.5% / 24.7% |  |
| tg1080/Crystal Palace | spatial@0.33 | 1920x1080 | 1.44 | 1.43 | -0.9% | same | 1.59 | 1.67 | +4.8% | 1.71 | 2.03 | 2.4% / 4.2% |  |
| tg1080/Balanced | native | 1920x1080 | 17.06 | 17.06 | -0.0% | same | 19.71 | 19.65 | -0.3% | 21.91 | 21.66 | 4.4% / 23.3% | 39.82 |
| tg1080/Balanced | temporal@0.33 | 1920x1080 | 4.95 | 4.91 | -0.9% | same | 5.49 | 5.52 | +0.6% | 6.45 | 6.41 | 7.5% / 25.8% |  |
| tg1080/Balanced | spatial@0.33 | 1920x1080 | 4.06 | 4.08 | +0.6% | same | 4.63 | 4.47 | -3.5% | 5.47 | 4.99 | 1.8% / 1.1% |  |
| tgPanel/Twilight Mandelbox | native | 3024x1964 | 17.88 | 18.03 | +0.8% | same | 18.18 | 19.44 | +7.0% | 18.54 | 20.99 | 1.6% / 27.2% | 3.73 |
| tgPanel/Twilight Mandelbox | temporal@0.33 | 3024x1964 | 7.32 | 8.55 | +16.8% | same | 10.92 | 10.51 | -3.8% | 14.27 | 14.22 | 20.2% / 19.6% |  |
| tgPanel/Crystal Palace | native | 3024x1964 | 12.91 | 12.98 | +0.5% | same | 13.60 | 14.00 | +3.0% | 14.08 | 16.02 | 0.7% / 32.1% | 7.66 |
| tgPanel/Crystal Palace | temporal@0.33 | 3024x1964 | 7.93 | 7.92 | -0.1% | same | 10.73 | 9.53 | -11.1% | 13.70 | 13.19 | 24.6% / 14.6% |  |

## g32x8 vs default

| job | variant | size | default min | g32x8 min | Δ min | verdict | default avg | g32x8 avg | Δ avg | default p95 | g32x8 p95 | spread default/g32x8 | steps |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| tg1080/Start | native | 1920x1080 | 11.67 | 11.61 | -0.6% | same | 13.70 | 13.68 | -0.2% | 14.90 | 14.87 | 1.2% / 1.2% | 26.00 |
| tg1080/Start | temporal@0.33 | 1920x1080 | 3.23 | 3.22 | -0.3% | same | 3.50 | 3.68 | +5.0% | 3.82 | 5.00 | 12.3% / 11.6% |  |
| tg1080/Start | spatial@0.33 | 1920x1080 | 2.23 | 2.23 | +0.4% | same | 2.38 | 2.38 | -0.1% | 2.49 | 2.49 | 0.9% / 1.2% |  |
| tg1080/Twilight Mandelbox | native | 1920x1080 | 8.01 | 8.03 | +0.3% | same | 8.75 | 8.96 | +2.4% | 9.57 | 9.76 | 0.4% / 2.0% | 5.48 |
| tg1080/Twilight Mandelbox | temporal@0.33 | 1920x1080 | 3.40 | 3.72 | +9.4% | same | 5.18 | 5.45 | +5.1% | 7.41 | 8.46 | 20.9% / 26.3% |  |
| tg1080/Twilight Mandelbox | spatial@0.33 | 1920x1080 | 2.21 | 2.21 | -0.1% | same | 2.39 | 2.38 | -0.3% | 2.60 | 2.55 | 1.4% / 2.4% |  |
| tg1080/Crystal Palace | native | 1920x1080 | 5.57 | 5.57 | +0.0% | same | 6.64 | 7.74 | +16.5% | 8.08 | 10.44 | 23.1% / 18.6% | 9.40 |
| tg1080/Crystal Palace | temporal@0.33 | 1920x1080 | 3.03 | 2.50 | -17.5% | same | 4.78 | 2.93 | -38.7% | 6.50 | 3.64 | 22.5% / 154.6% |  |
| tg1080/Crystal Palace | spatial@0.33 | 1920x1080 | 1.44 | 1.43 | -0.7% | same | 1.59 | 1.59 | -0.2% | 1.71 | 1.73 | 2.4% / 3.7% |  |
| tg1080/Balanced | native | 1920x1080 | 17.06 | 17.06 | +0.0% | same | 19.71 | 19.57 | -0.7% | 21.91 | 21.69 | 4.4% / 2.7% | 39.82 |
| tg1080/Balanced | temporal@0.33 | 1920x1080 | 4.95 | 4.93 | -0.5% | same | 5.49 | 5.32 | -3.2% | 6.45 | 5.59 | 7.5% / 7.6% |  |
| tg1080/Balanced | spatial@0.33 | 1920x1080 | 4.06 | 4.08 | +0.6% | same | 4.63 | 4.43 | -4.2% | 5.47 | 4.69 | 1.8% / 3.4% |  |
| tgPanel/Twilight Mandelbox | native | 3024x1964 | 17.88 | 17.89 | +0.1% | same | 18.18 | 18.52 | +1.9% | 18.54 | 20.52 | 1.6% / 0.5% | 3.73 |
| tgPanel/Twilight Mandelbox | temporal@0.33 | 3024x1964 | 7.32 | 8.42 | +15.0% | same | 10.92 | 10.77 | -1.4% | 14.27 | 16.17 | 20.2% / 12.0% |  |
| tgPanel/Crystal Palace | native | 3024x1964 | 12.91 | 12.91 | +0.0% | same | 13.60 | 13.55 | -0.3% | 14.08 | 14.08 | 0.7% / 0.3% | 7.66 |
| tgPanel/Crystal Palace | temporal@0.33 | 3024x1964 | 7.93 | 7.92 | -0.1% | same | 10.73 | 9.71 | -9.5% | 13.70 | 13.14 | 24.6% / 14.5% |  |

## g64x16 vs default

| job | variant | size | default min | g64x16 min | Δ min | verdict | default avg | g64x16 avg | Δ avg | default p95 | g64x16 p95 | spread default/g64x16 | steps |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| tg1080/Start | native | 1920x1080 | 11.67 | 11.66 | -0.1% | same | 13.70 | 13.58 | -0.9% | 14.90 | 14.51 | 1.2% / 11.6% | 26.00 |
| tg1080/Start | temporal@0.33 | 1920x1080 | 3.23 | 3.22 | -0.4% | same | 3.50 | 3.48 | -0.5% | 3.82 | 3.75 | 12.3% / 3.6% |  |
| tg1080/Start | spatial@0.33 | 1920x1080 | 2.23 | 2.24 | +0.5% | same | 2.38 | 2.38 | +0.0% | 2.49 | 2.51 | 0.9% / 4.7% |  |
| tg1080/Twilight Mandelbox | native | 1920x1080 | 8.01 | 8.03 | +0.3% | same | 8.75 | 8.74 | -0.2% | 9.57 | 9.56 | 0.4% / 7.1% | 5.48 |
| tg1080/Twilight Mandelbox | temporal@0.33 | 1920x1080 | 3.40 | 3.19 | -6.3% | same | 5.18 | 4.99 | -3.7% | 7.41 | 6.61 | 20.9% / 6.5% |  |
| tg1080/Twilight Mandelbox | spatial@0.33 | 1920x1080 | 2.21 | 2.21 | -0.1% | same | 2.39 | 2.38 | -0.4% | 2.60 | 2.58 | 1.4% / 7.4% |  |
| tg1080/Crystal Palace | native | 1920x1080 | 5.57 | 5.58 | +0.3% | same | 6.64 | 6.31 | -5.0% | 8.08 | 8.38 | 23.1% / 8.7% | 9.40 |
| tg1080/Crystal Palace | temporal@0.33 | 1920x1080 | 3.03 | 2.97 | -2.1% | same | 4.78 | 4.11 | -14.0% | 6.50 | 5.54 | 22.5% / 28.8% |  |
| tg1080/Crystal Palace | spatial@0.33 | 1920x1080 | 1.44 | 1.45 | +1.0% | same | 1.59 | 1.59 | -0.3% | 1.71 | 1.72 | 2.4% / 38.4% |  |
| tg1080/Balanced | native | 1920x1080 | 17.06 | 17.06 | -0.0% | same | 19.71 | 19.56 | -0.8% | 21.91 | 21.66 | 4.4% / 60.8% | 39.82 |
| tg1080/Balanced | temporal@0.33 | 1920x1080 | 4.95 | 4.95 | -0.1% | same | 5.49 | 5.30 | -3.5% | 6.45 | 5.61 | 7.5% / 20.6% |  |
| tg1080/Balanced | spatial@0.33 | 1920x1080 | 4.06 | 4.08 | +0.6% | same | 4.63 | 4.44 | -4.0% | 5.47 | 4.70 | 1.8% / 12.3% |  |
| tgPanel/Twilight Mandelbox | native | 3024x1964 | 17.88 | 17.88 | -0.0% | same | 18.18 | 18.18 | +0.0% | 18.54 | 18.53 | 1.6% / 0.5% | 3.73 |
| tgPanel/Twilight Mandelbox | temporal@0.33 | 3024x1964 | 7.32 | 7.30 | -0.3% | same | 10.92 | 11.49 | +5.2% | 14.27 | 15.00 | 20.2% / 18.9% |  |
| tgPanel/Crystal Palace | native | 3024x1964 | 12.91 | 12.93 | +0.1% | same | 13.60 | 13.57 | -0.2% | 14.08 | 14.11 | 0.7% / 31.1% | 7.66 |
| tgPanel/Crystal Palace | temporal@0.33 | 3024x1964 | 7.93 | 6.91 | -12.8% | same | 10.73 | 8.76 | -18.3% | 13.70 | 13.18 | 24.6% / 16.6% |  |

## g8x8 vs default

| job | variant | size | default min | g8x8 min | Δ min | verdict | default avg | g8x8 avg | Δ avg | default p95 | g8x8 p95 | spread default/g8x8 | steps |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| tg1080/Start | native | 1920x1080 | 11.67 | 11.60 | -0.7% | same | 13.70 | 13.68 | -0.2% | 14.90 | 14.81 | 1.2% / 1.3% | 26.00 |
| tg1080/Start | temporal@0.33 | 1920x1080 | 3.23 | 3.24 | +0.2% | same | 3.50 | 4.24 | +21.0% | 3.82 | 6.47 | 12.3% / 35.7% |  |
| tg1080/Start | spatial@0.33 | 1920x1080 | 2.23 | 2.19 | -1.5% | FASTER | 2.38 | 2.36 | -0.8% | 2.49 | 2.46 | 0.9% / 1.5% |  |
| tg1080/Twilight Mandelbox | native | 1920x1080 | 8.01 | 8.01 | -0.0% | same | 8.75 | 8.77 | +0.2% | 9.57 | 9.61 | 0.4% / 0.7% | 5.48 |
| tg1080/Twilight Mandelbox | temporal@0.33 | 1920x1080 | 3.40 | 3.63 | +6.6% | same | 5.18 | 5.59 | +7.8% | 7.41 | 8.26 | 20.9% / 22.2% |  |
| tg1080/Twilight Mandelbox | spatial@0.33 | 1920x1080 | 2.21 | 2.19 | -1.0% | same | 2.39 | 2.37 | -0.6% | 2.60 | 2.56 | 1.4% / 4.7% |  |
| tg1080/Crystal Palace | native | 1920x1080 | 5.57 | 5.66 | +1.7% | same | 6.64 | 7.80 | +17.4% | 8.08 | 9.32 | 23.1% / 9.3% | 9.40 |
| tg1080/Crystal Palace | temporal@0.33 | 1920x1080 | 3.03 | 3.31 | +9.2% | same | 4.78 | 5.00 | +4.6% | 6.50 | 6.95 | 22.5% / 64.4% |  |
| tg1080/Crystal Palace | spatial@0.33 | 1920x1080 | 1.44 | 1.43 | -0.8% | same | 1.59 | 1.58 | -0.7% | 1.71 | 1.71 | 2.4% / 4.1% |  |
| tg1080/Balanced | native | 1920x1080 | 17.06 | 17.05 | -0.0% | same | 19.71 | 19.72 | +0.0% | 21.91 | 21.73 | 4.4% / 1.3% | 39.82 |
| tg1080/Balanced | temporal@0.33 | 1920x1080 | 4.95 | 5.18 | +4.5% | same | 5.49 | 6.04 | +10.0% | 6.45 | 8.25 | 7.5% / 7.9% |  |
| tg1080/Balanced | spatial@0.33 | 1920x1080 | 4.06 | 4.06 | +0.1% | same | 4.63 | 4.41 | -4.7% | 5.47 | 4.66 | 1.8% / 1.5% |  |
| tgPanel/Twilight Mandelbox | native | 3024x1964 | 17.88 | 17.89 | +0.1% | same | 18.18 | 18.31 | +0.7% | 18.54 | 19.95 | 1.6% / 0.3% | 3.73 |
| tgPanel/Twilight Mandelbox | temporal@0.33 | 3024x1964 | 7.32 | 7.39 | +0.8% | same | 10.92 | 10.26 | -6.1% | 14.27 | 14.77 | 20.2% / 3.3% |  |
| tgPanel/Crystal Palace | native | 3024x1964 | 12.91 | 12.94 | +0.2% | same | 13.60 | 14.06 | +3.4% | 14.08 | 14.98 | 0.7% / 8.0% | 7.66 |
| tgPanel/Crystal Palace | temporal@0.33 | 3024x1964 | 7.93 | 7.79 | -1.8% | same | 10.73 | 9.87 | -7.9% | 13.70 | 13.53 | 24.6% / 15.6% |  |

## Captures

- default: `tg1080_Balanced-temporal@0.33.png` differs between launches of the same build (not deterministic)
- default: `tg1080_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- default: `tg1080_Start-temporal@0.33.png` differs between launches of the same build (not deterministic)
- default: `tg1080_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- default: `tgPanel_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- default: `tgPanel_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tg1080_Balanced-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tg1080_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tg1080_Start-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tg1080_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tgPanel_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g16x16: `tgPanel_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tg1080_Balanced-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tg1080_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tg1080_Start-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tg1080_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tgPanel_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g32x8: `tgPanel_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tg1080_Balanced-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tg1080_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tg1080_Start-spatial@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tg1080_Start-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tg1080_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tgPanel_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g64x16: `tgPanel_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tg1080_Balanced-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tg1080_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tg1080_Start-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tg1080_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tgPanel_Crystal Palace-temporal@0.33.png` differs between launches of the same build (not deterministic)
- g8x8: `tgPanel_Twilight Mandelbox-temporal@0.33.png` differs between launches of the same build (not deterministic)
- `tg1080_Balanced-temporal@0.33.png`: default vs g16x16 differ (311513 px differ, max channel delta 255/255)
- `tg1080_Crystal Palace-temporal@0.33.png`: default vs g16x16 differ (522133 px differ, max channel delta 36/255)
- `tg1080_Start-temporal@0.33.png`: default vs g16x16 differ (721627 px differ, max channel delta 46/255)
- `tg1080_Twilight Mandelbox-temporal@0.33.png`: default vs g16x16 differ (723451 px differ, max channel delta 32/255)
- `tgPanel_Crystal Palace-temporal@0.33.png`: default vs g16x16 differ (1515706 px differ, max channel delta 61/255)
- `tgPanel_Twilight Mandelbox-temporal@0.33.png`: default vs g16x16 differ (1195245 px differ, max channel delta 70/255)
- 10/16 captures byte-identical between default and g16x16
- `tg1080_Balanced-temporal@0.33.png`: default vs g32x8 differ (311286 px differ, max channel delta 255/255)
- `tg1080_Crystal Palace-temporal@0.33.png`: default vs g32x8 differ (526988 px differ, max channel delta 41/255)
- `tg1080_Start-temporal@0.33.png`: default vs g32x8 differ (722026 px differ, max channel delta 39/255)
- `tg1080_Twilight Mandelbox-temporal@0.33.png`: default vs g32x8 differ (720305 px differ, max channel delta 35/255)
- `tgPanel_Crystal Palace-temporal@0.33.png`: default vs g32x8 differ (1518344 px differ, max channel delta 61/255)
- `tgPanel_Twilight Mandelbox-temporal@0.33.png`: default vs g32x8 differ (1204369 px differ, max channel delta 93/255)
- 10/16 captures byte-identical between default and g32x8
- `tg1080_Balanced-temporal@0.33.png`: default vs g64x16 differ (311050 px differ, max channel delta 255/255)
- `tg1080_Crystal Palace-temporal@0.33.png`: default vs g64x16 differ (495926 px differ, max channel delta 34/255)
- `tg1080_Start-temporal@0.33.png`: default vs g64x16 differ (721678 px differ, max channel delta 44/255)
- `tg1080_Twilight Mandelbox-temporal@0.33.png`: default vs g64x16 differ (720944 px differ, max channel delta 31/255)
- `tgPanel_Crystal Palace-temporal@0.33.png`: default vs g64x16 differ (1519006 px differ, max channel delta 75/255)
- `tgPanel_Twilight Mandelbox-temporal@0.33.png`: default vs g64x16 differ (1217126 px differ, max channel delta 80/255)
- 10/16 captures byte-identical between default and g64x16
- `tg1080_Balanced-temporal@0.33.png`: default vs g8x8 differ (310613 px differ, max channel delta 255/255)
- `tg1080_Crystal Palace-temporal@0.33.png`: default vs g8x8 differ (527972 px differ, max channel delta 48/255)
- `tg1080_Start-temporal@0.33.png`: default vs g8x8 differ (723917 px differ, max channel delta 46/255)
- `tg1080_Twilight Mandelbox-temporal@0.33.png`: default vs g8x8 differ (720601 px differ, max channel delta 26/255)
- `tgPanel_Crystal Palace-temporal@0.33.png`: default vs g8x8 differ (1517755 px differ, max channel delta 74/255)
- `tgPanel_Twilight Mandelbox-temporal@0.33.png`: default vs g8x8 differ (1211031 px differ, max channel delta 110/255)
- 10/16 captures byte-identical between default and g8x8
