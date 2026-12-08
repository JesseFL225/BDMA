# Predicting the duration of train disruptions (BDMA, Part B)

At the start of a train disruption we predict a probability distribution over 102
ten-minute intervals (the last one: ≥ 1010 minutes). Data: Rijden de Treinen,
2011–2025, 44,248 selected domestic disruptions.

**Status (7 December 2026):** modelling completed and final test on 2025 done
(13 November 2026). The code is complete; the report and the presentation are being
finalised.

## Start here

| If you want to… | Read |
|---|---|
| Understand what we did, which decisions we took and why | [docs/PROCESS.md](docs/PROCESS.md) |
| Get exact numbers, limitations and how to finish the report/slides | [docs/HANDOVER.md](docs/HANDOVER.md) |
| **Write the report or the deck** (what to say per section, with ready figures and tables) | [moddeling/16_report_inputs/REPORT_INPUTS.md](moddeling/16_report_inputs/REPORT_INPUTS.md) |
| Write report steps B2–B5 from a checklist, and see the status per section | [report/B2-B5_writing_guide.md](report/B2-B5_writing_guide.md), [report/README.md](report/README.md) |
| See the review of the data preparation and the descriptive analysis behind report steps 2–4 | [descriptive data analysis/REVIEW_data_preparation.md](descriptive%20data%20analysis/REVIEW_data_preparation.md), `descriptive data analysis/clean_descriptive_analysis.R` |
| Read the draft B5 wording | [moddeling/09_modelkeuze_en_test/output/B5_FINAL_REPORT_TEXT.md](moddeling/09_modelkeuze_en_test/output/B5_FINAL_REPORT_TEXT.md) |
| Reproduce a step or understand the code | [moddeling/README.md](moddeling/README.md) |
| Work on this project with an AI assistant (ChatGPT, Claude, Copilot…) | [AGENTS.md](AGENTS.md): rules, pitfalls, a map of every file, and which files to upload |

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
data/                       raw and clean dataset (only Data Cleaning writes here)
Data Cleaning/              raw → clean data, with a report per filter
descriptive data analysis/  exploration of the raw data; review of the cleaning and descriptive
                            analysis of the clean data (report Figure 1 and Appendix F)
moddeling/                  all modelling steps 01–16, each with README, code and output/
report/                     writing guide for report steps B2–B5 and status per section
docs/                       process story and handover
```

Some folder names are Dutch (e.g. `moddeling` = modelling, `foutanalyse` = error
analysis). They were kept because scripts refer to them; see the glossary in AGENTS.md.

## Quick start

You need R (4.3 or newer), the R packages glmnet, ranger and xgboost, and Python 3
(standard library only). Install the packages once from R:

```r
install.packages(c("glmnet", "ranger", "xgboost"))
```

Then, from this folder:

```sh
Rscript moddeling/run_all.R   # ~1 min: checks everything and rebuilds all report figures/tables
```

It verifies that the code, data and models used for the final test are unchanged,
re-runs every automated check (including the review checks of the clean data),
re-verifies the saved predictions and regenerates `moddeling/16_report_inputs/output/`
and `descriptive data analysis/clean_analysis_output/`. It trains no models and needs
only xgboost of the three packages.

**The whole analysis in one script.** [full_analysis.R](full_analysis.R) contains the
complete analysis behind the report, from the raw data to every report table and figure,
including the numbers the report quotes in its text and notes (section 11). It
takes about 15 to 25 minutes and writes only to `full_analysis_output/`, so it leaves the
files that are frozen for the final test alone. It reproduces the final test with the model
choice made on 2024 inside the script; nothing is chosen or tuned on 2025.

The full order is also in [moddeling/README.md](moddeling/README.md).
Do not re-run the final test (`final_test.R`): 2025 has been used once and stays that way.

**Versions used.** Steps 02, 03, 04 and 07 ran on R 4.5.2 with glmnet 4.1-10 and
Matrix 1.7-4; the other steps and the final test ran on R 4.4.2 with ranger 0.18.0 and
xgboost 3.2.1.1. With other versions, baselines, logistic regression and the survival
models reproduce to four decimals; the random forest and XGBoost can differ in the third
decimal.

**Data used.** The raw and clean data are in `data/`. The 12 small files of the linkage
pilot (Step 15, about 172 KB) are not in the repository: `moddeling/15_koppelpilot/download.py`
fetches them from the NDOV archive at trein.fwrite.org and records their SHA-256 hashes in
`moddeling/15_koppelpilot/output/download_manifest.json`.

## Team and source

Team: Jesse Fleischmann, Max Lukas, Mart Spierings, Oliver Rubbens and Ruben Ezinga.
Contributions to the code: Jesse (data supply), Mart (exploration, target, shared
preparation and evaluation, baselines, logistic regression), Oliver (cleaning, tree
models, error analysis, experiments, survival, final test, source research), Max (review
of the data preparation, descriptive analysis of the clean data, code review).
Data: [Rijden de Treinen](https://www.rijdendetreinen.nl/open-data/treinstoringen), CC BY 4.0.
AI assistance was used for code, analysis and documentation.
