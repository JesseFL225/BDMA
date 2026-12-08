# Predicting the duration of train disruptions (BDMA, Part B)

At the start of a train disruption we predict a probability distribution over 102
ten-minute intervals (the last one: ≥ 1010 minutes). Data: Rijden de Treinen,
2011–2025, 44,248 selected domestic disruptions.

**Status (8 December 2026):** modelling completed, final test on 2025 done
(13 November 2026) and report submitted (8 December 2026). The code is complete; the
presentation follows.

## Start here

| If you want to… | Read |
|---|---|
| Reproduce the report's tables, figures and numbers | [the steps below](#reproduce-the-report-step-by-step) |
| Understand what we did, which decisions we took and why | [docs/PROCESS.md](docs/PROCESS.md) |
| Get exact numbers, limitations and the frozen model settings | [docs/HANDOVER.md](docs/HANDOVER.md) |
| See every report table and figure, and the one script that makes them | [full_analysis.R](full_analysis.R), `full_analysis_output/` (file names start with the report label) |
| See the review of the data preparation and the descriptive analysis behind report steps 2–4 | [descriptive data analysis/REVIEW_data_preparation.md](descriptive%20data%20analysis/REVIEW_data_preparation.md), `descriptive data analysis/clean_descriptive_analysis.R` |
| Reproduce a step or understand the code | [moddeling/README.md](moddeling/README.md) |

## Result in short (final test 2025, lower log loss is better)

| Information at prediction time | Chosen model | Log loss | Baseline | Exact class |
|---|---|---:|---:|---:|
| Time features only | Survival boosting (trained 2017–2023) | 3.1620 | 3.2065 | 10.93% |
| Archived context (cause, route) | Random forest (trained 2011–2023) | 3.0189 | 3.0273 | 12.02% |

Both models beat their baseline, but the gain is modest and a precise end time remains
unpredictable. The main finding: **knowing the cause matters far more than the algorithm**
(AUC for "ends within 60 min": 0.57 without cause, 0.78 with cause). The preferred model is
the random forest, provided the cause is available at the first message.

## Folders

```
full_analysis.R             the whole analysis in one script; writes full_analysis_output/
data/                       raw and clean dataset (only Data Cleaning writes here)
Data Cleaning/              raw → clean data, with a report per filter
descriptive data analysis/  exploration of the raw data; review of the cleaning and descriptive
                            analysis of the clean data (report Figure 1 and Appendix F)
moddeling/                  all modelling steps 01–16, each with README, code and output/
                            (steps 12 and 14 are a README only)
docs/                       process story and handover
```

Some folder names are Dutch: `moddeling` = modelling, `voorbereiding` = preparation,
`evaluatie` = evaluation, `foutanalyse` = error analysis, `modelkeuze_en_test` = model
choice and test, `regressie_experiment` = regression experiment, `historische_kenmerken`
= historical features, `modelstrategie` = model strategy, `bronnenonderzoek` = source
research, `koppelpilot` = linkage pilot. They were kept because scripts refer to them.

## Reproduce the report, step by step

1. **Get the code and the data.** Download this repository (on GitHub:
   *Code > Download ZIP*); the data are in the folder `data/`. The data come from the open
   data page of Rijden de Treinen, https://www.rijdendetreinen.nl/open-data/treinstoringen
   (licence CC BY 4.0), which offers one CSV file per year: `disruptions-2011.csv` to
   `disruptions-2025.csv`. We stacked these 15 files into one table and added the column
   `source_year` (the year of the file): that is `data/disruptions_2011_2025_raw.csv`
   (62,540 records), the input of the analysis. The site refreshes its files every year,
   so use the copy in `data/` to get exactly our numbers. `data/disruptions_2011_2025_clean.csv`
   holds the 44,248 cleaned disruptions.
2. **Install R and three packages.** R 4.3 or newer; then, once, in R:
   `install.packages(c("glmnet", "ranger", "xgboost"))` (Matrix comes with R).
3. **Open the repository folder as the working directory**, for example by opening
   `Train-disruptions.Rproj` in RStudio.
4. **Run the whole analysis:** `Rscript full_analysis.R` (or *Source* in RStudio). It takes
   about 15 to 25 minutes, starts from the raw CSV and writes everything to
   `full_analysis_output/`.
5. **Compare with the report.** Every table and figure has a file named after its report
   label in `full_analysis_output/`, for example `table_1_final_test_2025.csv` (Table 1),
   `C1_validation_2024.csv` (Table C1) and `figure_E1_confusion_matrix_2025.png`
   (Figure E1). Section 11 of the script prints the numbers that the report quotes in its
   text and notes. Tables A1 and A2 (the data dictionary) are written by hand.
6. **Optional check (about 1 minute):** `Rscript moddeling/run_all.R` verifies that the
   code, data and saved predictions of the final test are unchanged and re-runs every
   automated check. It needs Python 3 (standard library only) and trains no models.

Good to know:
- **Small differences on another computer.** The random forest and XGBoost results can
  differ in the third decimal with other package versions or another operating system;
  the baselines, logistic regression and survival models reproduce to four decimals. The
  step folders and the final test ran on R 4.4.2 with ranger 0.18.0 and xgboost 3.2.1.1
  (steps 02, 03, 04 and 07: R 4.5.2 with glmnet 4.1-10 and Matrix 1.7-4). The values in
  the report are the saved ones in `full_analysis_output/`.
- **The pilot of first NS messages** (Step 15, cited in report Steps 2, 5 and 6): section 11
  counts its numbers from the saved results in `moddeling/15_koppelpilot/output/`.
  Rerunning the pilot itself needs internet: `download.py` fetches 12 small files (about
  172 KB) from the NDOV archive at trein.fwrite.org and records their SHA-256 hashes in
  `download_manifest.json`; then run `pilot.py` and `report.py`.
- **The official final test is done; do not run it again.** We used the test year 2025
  exactly once, on 13 November 2026, with `moddeling/09_modelkeuze_en_test/final_test.R`:
  the models were chosen on 2024 first, then scored on 2025. That script now refuses a
  second run. `full_analysis.R` recalculates the 2025 results from scratch with the same
  choice made on 2024, so it can be run as often as you like: it uses 2025 to choose
  nothing and does not touch the files of the official test.
- The step folders in `moddeling/` are the original step-by-step record of the analysis;
  [moddeling/README.md](moddeling/README.md) explains how to run them one by one.

## Team and source

Team: Jesse Fleischmann, Max Lukas, Mart Spierings, Oliver Rubbens and Ruben Ezinga.
Contributions to the code: Jesse (data supply), Mart (exploration, target, shared
preparation and evaluation, baselines, logistic regression), Oliver (cleaning, tree
models, error analysis, experiments, survival, final test, source research), Max (review
of the data preparation, descriptive analysis of the clean data, code review).
Data: [Rijden de Treinen](https://www.rijdendetreinen.nl/open-data/treinstoringen), CC BY 4.0.
