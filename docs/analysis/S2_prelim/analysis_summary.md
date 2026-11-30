# Analysis summary
Source: `C:\Users\Ed\AppData\Roaming\Godot\app_userdata\Evacuation Route Optimizer\experiments\assignment_150_v1\S2_prelim`  
Runs: 100  
Primary rule: each scenario separately; complete runs only; nine pre-specified contrasts against C0 with Holm correction; secondary outcomes exploratory.
## Descriptive outcomes (complete runs only)

| Scenario | Condition | n valid | n total | incomplete | Mean (s) | SD | 95% CI mean | Median | IQR | P95 | Max | CV | 95% CI CV |
|---|---|---:|---:|---:|---:|---:|---|---:|---|---:|---:|---:|---|
| S2_asymmetric | C6 ACO | 10 | 10 | 0 | 52.55 | 7.14 | 48.77-56.90 | 49.78 | 46.80-59.80 | 64.53 | 64.53 | 0.136 | 0.074-0.156 |
| S2_asymmetric | C0 Logit baseline | 10 | 10 | 0 | 77.25 | 12.27 | 70.21-84.56 | 75.68 | 67.40-85.20 | 99.37 | 99.37 | 0.159 | 0.084-0.202 |
| S2_asymmetric | C2 Equal split | 10 | 10 | 0 | 110.60 | 31.29 | 94.89-132.19 | 98.05 | 95.93-100.67 | 176.40 | 176.40 | 0.283 | 0.032-0.328 |
| S2_asymmetric | C3 Greedy capacity | 10 | 10 | 0 | 52.51 | 5.06 | 49.55-55.53 | 52.20 | 48.80-56.83 | 60.57 | 60.57 | 0.096 | 0.060-0.120 |
| S2_asymmetric | C4 Greedy congestion | 10 | 10 | 0 | 54.97 | 9.85 | 49.51-61.16 | 53.73 | 47.10-62.67 | 75.07 | 75.07 | 0.179 | 0.097-0.230 |
| S2_asymmetric | C5 Local search | 10 | 10 | 0 | 53.12 | 7.30 | 49.53-57.60 | 52.03 | 47.67-54.47 | 71.43 | 71.43 | 0.138 | 0.050-0.187 |
| S2_asymmetric | C1 Nearest | 10 | 10 | 0 | 94.39 | 17.77 | 84.07-104.33 | 94.05 | 89.50-109.57 | 118.87 | 118.87 | 0.188 | 0.089-0.256 |
| S2_asymmetric | C8 Static flow | 10 | 10 | 0 | 56.50 | 8.21 | 51.85-61.34 | 53.45 | 50.57-64.43 | 70.60 | 70.60 | 0.145 | 0.082-0.175 |
| S2_asymmetric | C7 PSO | 10 | 10 | 0 | 55.18 | 5.73 | 52.01-58.58 | 54.17 | 50.13-56.53 | 65.53 | 65.53 | 0.104 | 0.045-0.128 |
| S2_asymmetric | C9 Time-expanded flow | 10 | 10 | 0 | 55.86 | 7.60 | 51.34-60.34 | 55.57 | 48.53-64.30 | 66.47 | 66.47 | 0.136 | 0.084-0.164 |

## Predicted versus measured (complete runs)

The aligned error is `measured total - predicted completion from run start`. A negative value means the optimizer under-predicted the completion time.

| Scenario | Condition | n | Predicted mean (s) | Measured mean (s) | Bias (s) | LoA low (s) | LoA high (s) | MAE (s) | RMSE (s) | MAPE (%) | Pearson | Spearman |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| S2_asymmetric | C6 ACO | 10 | 39.67 | 52.55 | 12.88 | -1.50 | 27.25 | 12.88 | 14.64 | 23.30 | -0.348 | -0.370 |
| S2_asymmetric | C0 Logit baseline | 0 | - | - | - | - | - | - | - | - | - | - |
| S2_asymmetric | C2 Equal split | 10 | 92.08 | 110.60 | 18.53 | -42.77 | 79.82 | 20.05 | 34.98 | 13.95 | 0.037 | -0.139 |
| S2_asymmetric | C3 Greedy capacity | 10 | 39.63 | 52.51 | 12.87 | 3.20 | 22.54 | 12.87 | 13.70 | 23.90 | 0.339 | 0.236 |
| S2_asymmetric | C4 Greedy congestion | 10 | 42.01 | 54.97 | 12.96 | -5.94 | 31.86 | 12.96 | 15.86 | 21.60 | 0.208 | 0.273 |
| S2_asymmetric | C5 Local search | 10 | 39.55 | 53.12 | 13.57 | -0.81 | 27.96 | 13.57 | 15.26 | 24.47 | -0.041 | -0.055 |
| S2_asymmetric | C1 Nearest | 10 | 75.83 | 94.39 | 18.56 | -9.45 | 46.58 | 18.56 | 22.99 | 18.34 | 0.599 | 0.358 |
| S2_asymmetric | C8 Static flow | 10 | 41.72 | 56.50 | 14.78 | -0.66 | 30.22 | 14.78 | 16.56 | 24.91 | 0.292 | 0.152 |
| S2_asymmetric | C7 PSO | 10 | 39.70 | 55.18 | 15.49 | 4.13 | 26.85 | 15.49 | 16.43 | 27.40 | -0.108 | 0.079 |
| S2_asymmetric | C9 Time-expanded flow | 10 | 42.11 | 55.86 | 13.75 | 0.43 | 27.08 | 13.75 | 15.19 | 23.56 | 0.562 | 0.442 |

## Stability and same-seed repeatability

| Scenario | Condition | n | CV | 95% CI CV | Same-seed repeats | ICC(2,1) |
|---|---|---:|---:|---|---:|---:|
| S2_asymmetric | C6 ACO | 10 | 0.136 | 0.074-0.156 | 0 | - |
| S2_asymmetric | C0 Logit baseline | 10 | 0.159 | 0.084-0.202 | 0 | - |
| S2_asymmetric | C2 Equal split | 10 | 0.283 | 0.032-0.328 | 0 | - |
| S2_asymmetric | C3 Greedy capacity | 10 | 0.096 | 0.060-0.120 | 0 | - |
| S2_asymmetric | C4 Greedy congestion | 10 | 0.179 | 0.097-0.230 | 0 | - |
| S2_asymmetric | C5 Local search | 10 | 0.138 | 0.050-0.187 | 0 | - |
| S2_asymmetric | C1 Nearest | 10 | 0.188 | 0.089-0.256 | 0 | - |
| S2_asymmetric | C8 Static flow | 10 | 0.145 | 0.082-0.175 | 0 | - |
| S2_asymmetric | C7 PSO | 10 | 0.104 | 0.045-0.128 | 0 | - |
| S2_asymmetric | C9 Time-expanded flow | 10 | 0.136 | 0.084-0.164 | 0 | - |


## Inferential tests

The primary test is Friedman per scenario. The pre-specified family is each non-baseline condition versus C0, Holm-corrected. Secondary outcomes and the full pairwise set are exploratory.

### S2_asymmetric

Friedman chi2=58.233, p=2.933e-09, blocks=10, conditions=10, Kendall's W=0.647.

| Comparison | Test | n | Raw p | Holm p | Mean diff (s) | % diff | 95% CI diff | Effect size |
|---|---|---:|---:|---:|---:|---:|---|---:|
| C5 Local search vs C0 Logit baseline | paired t | 10 | 7.137e-05 | 0.0006423 | -24.13 | -31.24% | -30.56--17.40 | -2.179 |
| C7 PSO vs C0 Logit baseline | paired t | 10 | 0.0001138 | 0.0009101 | -22.07 | -28.57% | -28.55--15.81 | -2.050 |
| C9 Time-expanded flow vs C0 Logit baseline | paired t | 10 | 0.000217 | 0.001519 | -21.39 | -27.69% | -28.51--15.17 | -1.880 |
| C3 Greedy capacity vs C0 Logit baseline | paired t | 10 | 0.0003177 | 0.001906 | -24.74 | -32.03% | -32.75--16.55 | -1.783 |
| C6 ACO vs C0 Logit baseline | paired t | 10 | 0.0005971 | 0.002986 | -24.70 | -31.97% | -33.56--15.58 | -1.631 |
| C2 Equal split vs C0 Logit baseline | Wilcoxon | 10 | 0.001953 | 0.007812 | 33.35 | 43.18% | 17.04-57.35 | 1.000 |
| C8 Static flow vs C0 Logit baseline | paired t | 10 | 0.00315 | 0.00945 | -20.75 | -26.87% | -30.41--11.06 | -1.262 |
| C4 Greedy congestion vs C0 Logit baseline | Wilcoxon | 10 | 0.003906 | 0.00945 | -22.28 | -28.85% | -29.78--11.71 | -0.964 |
| C1 Nearest vs C0 Logit baseline | paired t | 10 | 0.05278 | 0.05278 | 17.14 | 22.19% | 2.13-30.76 | 0.705 |

Approximate minimum detectable difference (paired t, α=.05 two-sided, power=.80): **15.06 s** (SD diff 15.14, n=10).

All other pairwise comparisons are exploratory and are not reported as confirmatory. With n=10, the smallest exact two-sided Wilcoxon p is 0.00195; a 45-test Holm threshold is 0.00111, so the nine-test C0 family is the pre-specified one.

## Exit distribution (mean share per exit)

| Condition | E1 | E2 | E3 | E4 |
|---|---:|---:|---:|---:|
| C6 ACO | 41.3% | 28.1% | 18.7% | 11.1% |
| C0 Logit baseline | 36.9% | 28.3% | 20.0% | 14.1% |
| C2 Equal split | 26.1% | 26.8% | 23.3% | 23.1% |
| C3 Greedy capacity | 39.5% | 28.9% | 19.5% | 11.5% |
| C4 Greedy congestion | 40.4% | 28.3% | 19.1% | 11.5% |
| C5 Local search | 41.3% | 27.5% | 19.1% | 11.3% |
| C1 Nearest | 29.6% | 25.8% | 24.3% | 19.6% |
| C8 Static flow | 40.3% | 28.0% | 19.1% | 11.9% |
| C7 PSO | 41.3% | 28.2% | 18.9% | 10.9% |
| C9 Time-expanded flow | 40.5% | 27.8% | 19.2% | 11.9% |

Figures written to C:\Users\Ed\AppData\Roaming\Godot\app_userdata\Evacuation Route Optimizer\experiments\assignment_150_v1\S2_prelim\figures.
