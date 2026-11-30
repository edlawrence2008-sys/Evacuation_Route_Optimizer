# Analysis summary
Source: `C:\Users\Ed\AppData\Roaming\Godot\app_userdata\Evacuation Route Optimizer\experiments\assignment_150_v1\S1_prelim`  
Runs: 100  
Primary rule: each scenario separately; complete runs only; nine pre-specified contrasts against C0 with Holm correction; secondary outcomes exploratory.
## Descriptive outcomes (complete runs only)

| Scenario | Condition | n valid | n total | incomplete | Mean (s) | SD | 95% CI mean | Median | IQR | P95 | Max | CV | 95% CI CV |
|---|---|---:|---:|---:|---:|---:|---|---:|---|---:|---:|---:|---|
| S1_symmetric | C6 ACO | 10 | 10 | 0 | 40.69 | 4.99 | 37.93-43.69 | 39.78 | 36.47-45.23 | 49.60 | 49.60 | 0.123 | 0.072-0.148 |
| S1_symmetric | C0 Logit baseline | 10 | 10 | 0 | 64.05 | 9.66 | 58.55-69.81 | 62.52 | 57.80-70.33 | 83.47 | 83.47 | 0.151 | 0.077-0.198 |
| S1_symmetric | C2 Equal split | 10 | 10 | 0 | 45.44 | 7.08 | 41.50-49.61 | 44.52 | 40.70-48.23 | 58.10 | 58.10 | 0.156 | 0.084-0.199 |
| S1_symmetric | C3 Greedy capacity | 10 | 10 | 0 | 41.39 | 3.96 | 39.20-43.58 | 40.45 | 38.03-44.77 | 47.27 | 47.27 | 0.096 | 0.058-0.115 |
| S1_symmetric | C4 Greedy congestion | 10 | 10 | 0 | 42.62 | 7.83 | 38.61-47.35 | 40.37 | 38.17-41.07 | 59.87 | 59.87 | 0.184 | 0.035-0.227 |
| S1_symmetric | C5 Local search | 10 | 10 | 0 | 42.92 | 4.98 | 40.36-45.93 | 41.87 | 39.73-44.87 | 54.63 | 54.63 | 0.116 | 0.046-0.154 |
| S1_symmetric | C1 Nearest | 10 | 10 | 0 | 43.39 | 7.21 | 39.59-47.66 | 42.02 | 38.93-44.37 | 59.93 | 59.93 | 0.166 | 0.063-0.217 |
| S1_symmetric | C8 Static flow | 10 | 10 | 0 | 41.66 | 5.44 | 38.62-44.81 | 40.60 | 38.07-44.80 | 49.87 | 49.87 | 0.131 | 0.077-0.159 |
| S1_symmetric | C7 PSO | 10 | 10 | 0 | 40.68 | 5.43 | 38.16-44.24 | 39.20 | 37.83-41.27 | 54.97 | 54.97 | 0.134 | 0.036-0.185 |
| S1_symmetric | C9 Time-expanded flow | 10 | 10 | 0 | 38.77 | 3.87 | 36.61-41.11 | 37.52 | 35.53-41.50 | 45.93 | 45.93 | 0.100 | 0.059-0.120 |

## Predicted versus measured (complete runs)

The aligned error is `measured total - predicted completion from run start`. A negative value means the optimizer under-predicted the completion time.

| Scenario | Condition | n | Predicted mean (s) | Measured mean (s) | Bias (s) | LoA low (s) | LoA high (s) | MAE (s) | RMSE (s) | MAPE (%) | Pearson | Spearman |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| S1_symmetric | C6 ACO | 10 | 31.86 | 40.69 | 8.83 | -0.69 | 18.35 | 8.83 | 9.96 | 20.73 | 0.291 | 0.430 |
| S1_symmetric | C0 Logit baseline | 0 | - | - | - | - | - | - | - | - | - | - |
| S1_symmetric | C2 Equal split | 10 | 34.84 | 45.44 | 10.60 | -3.10 | 24.29 | 10.60 | 12.50 | 21.95 | 0.231 | 0.406 |
| S1_symmetric | C3 Greedy capacity | 10 | 31.77 | 41.39 | 9.62 | 1.90 | 17.34 | 9.62 | 10.32 | 22.62 | 0.118 | -0.006 |
| S1_symmetric | C4 Greedy congestion | 10 | 34.10 | 42.62 | 8.52 | -7.26 | 24.30 | 8.66 | 11.44 | 18.33 | -0.033 | -0.345 |
| S1_symmetric | C5 Local search | 10 | 31.80 | 42.92 | 11.12 | 1.42 | 20.83 | 11.12 | 12.08 | 25.13 | 0.106 | 0.321 |
| S1_symmetric | C1 Nearest | 10 | 39.01 | 43.39 | 4.39 | -9.13 | 17.90 | 4.61 | 7.87 | 9.29 | 0.355 | 0.636 |
| S1_symmetric | C8 Static flow | 10 | 33.62 | 41.66 | 8.04 | -2.66 | 18.74 | 8.04 | 9.56 | 18.14 | 0.126 | 0.152 |
| S1_symmetric | C7 PSO | 10 | 32.06 | 40.68 | 8.61 | -2.46 | 19.69 | 8.61 | 10.15 | 20.10 | -0.230 | -0.042 |
| S1_symmetric | C9 Time-expanded flow | 10 | 33.20 | 38.77 | 5.57 | -2.51 | 13.66 | 5.77 | 6.81 | 14.18 | -0.085 | -0.055 |

## Stability and same-seed repeatability

| Scenario | Condition | n | CV | 95% CI CV | Same-seed repeats | ICC(2,1) |
|---|---|---:|---:|---|---:|---:|
| S1_symmetric | C6 ACO | 10 | 0.123 | 0.072-0.148 | 0 | - |
| S1_symmetric | C0 Logit baseline | 10 | 0.151 | 0.077-0.198 | 0 | - |
| S1_symmetric | C2 Equal split | 10 | 0.156 | 0.084-0.199 | 0 | - |
| S1_symmetric | C3 Greedy capacity | 10 | 0.096 | 0.058-0.115 | 0 | - |
| S1_symmetric | C4 Greedy congestion | 10 | 0.184 | 0.035-0.227 | 0 | - |
| S1_symmetric | C5 Local search | 10 | 0.116 | 0.046-0.154 | 0 | - |
| S1_symmetric | C1 Nearest | 10 | 0.166 | 0.063-0.217 | 0 | - |
| S1_symmetric | C8 Static flow | 10 | 0.131 | 0.077-0.159 | 0 | - |
| S1_symmetric | C7 PSO | 10 | 0.134 | 0.036-0.185 | 0 | - |
| S1_symmetric | C9 Time-expanded flow | 10 | 0.100 | 0.059-0.120 | 0 | - |


## Inferential tests

The primary test is Friedman per scenario. The pre-specified family is each non-baseline condition versus C0, Holm-corrected. Secondary outcomes and the full pairwise set are exploratory.

### S1_symmetric

Friedman chi2=29.280, p=0.0005812, blocks=10, conditions=10, Kendall's W=0.325.

| Comparison | Test | n | Raw p | Holm p | Mean diff (s) | % diff | 95% CI diff | Effect size |
|---|---|---:|---:|---:|---:|---:|---|---:|
| C6 ACO vs C0 Logit baseline | paired t | 10 | 2.491e-06 | 2.242e-05 | -23.36 | -36.47% | -27.74--19.29 | -3.302 |
| C7 PSO vs C0 Logit baseline | paired t | 10 | 3.114e-06 | 2.491e-05 | -23.37 | -36.49% | -27.41--18.98 | -3.215 |
| C9 Time-expanded flow vs C0 Logit baseline | paired t | 10 | 6.066e-06 | 4.246e-05 | -25.27 | -39.46% | -30.49--20.48 | -2.967 |
| C8 Static flow vs C0 Logit baseline | paired t | 10 | 6.949e-05 | 0.0004169 | -22.39 | -34.96% | -28.51--16.56 | -2.187 |
| C3 Greedy capacity vs C0 Logit baseline | paired t | 10 | 9.317e-05 | 0.0004658 | -22.65 | -35.37% | -29.16--15.99 | -2.105 |
| C4 Greedy congestion vs C0 Logit baseline | paired t | 10 | 0.000134 | 0.000536 | -21.43 | -33.46% | -28.25--15.71 | -2.006 |
| C5 Local search vs C0 Logit baseline | paired t | 10 | 0.0002004 | 0.0006013 | -21.13 | -32.99% | -27.89--14.66 | -1.900 |
| C1 Nearest vs C0 Logit baseline | paired t | 10 | 0.0004354 | 0.0008708 | -20.65 | -32.25% | -27.40--13.41 | -1.706 |
| C2 Equal split vs C0 Logit baseline | paired t | 10 | 0.001791 | 0.001791 | -18.61 | -29.06% | -26.47--10.06 | -1.383 |

Approximate minimum detectable difference (paired t, α=.05 two-sided, power=.80): **7.04 s** (SD diff 7.07, n=10).

All other pairwise comparisons are exploratory and are not reported as confirmatory. With n=10, the smallest exact two-sided Wilcoxon p is 0.00195; a 45-test Holm threshold is 0.00111, so the nine-test C0 family is the pre-specified one.

## Exit distribution (mean share per exit)

| Condition | E1 | E2 | E3 | E4 |
|---|---:|---:|---:|---:|
| C6 ACO | 25.6% | 24.7% | 24.5% | 24.5% |
| C0 Logit baseline | 26.3% | 23.7% | 22.9% | 26.5% |
| C2 Equal split | 24.1% | 26.6% | 23.7% | 24.9% |
| C3 Greedy capacity | 25.0% | 24.8% | 25.1% | 24.5% |
| C4 Greedy congestion | 25.2% | 24.7% | 25.0% | 24.5% |
| C5 Local search | 25.8% | 25.1% | 25.3% | 23.1% |
| C1 Nearest | 27.5% | 25.3% | 25.1% | 21.4% |
| C8 Static flow | 25.3% | 24.6% | 25.3% | 24.1% |
| C7 PSO | 25.0% | 25.2% | 25.1% | 24.0% |
| C9 Time-expanded flow | 25.0% | 24.8% | 25.5% | 24.1% |

Figures written to C:\Users\Ed\AppData\Roaming\Godot\app_userdata\Evacuation Route Optimizer\experiments\assignment_150_v1\S1_prelim\figures.
