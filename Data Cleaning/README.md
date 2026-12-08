# Data Cleaning

Run from the BDMA project root (base R only):

```sh
Rscript "Data Cleaning/clean_disruptions.R"
```

This reads `data/disruptions_2011_2025_raw.csv` and rebuilds the clean data
`data/disruptions_2011_2025_clean.csv`: 44,248 disruptions with the current input and settings.
The raw dataset is never overwritten.

The clean file is frozen for the 2025 test
(`moddeling/09_modelkeuze_en_test/output/frozen_manifest.csv`). On another machine or R
version a few `difference_minutes` values are written with one digit more or less, which
would change the file's MD5 without changing the data. The script therefore writes the clean
data to a temporary file first and replaces the committed file only if `all.equal()` finds a
difference larger than a tolerance of 1e-9. A rerun with the same raw data and settings keeps
the committed file, and `moddeling/run_all.R` still passes. If the file was overwritten anyway,
restore it with `git checkout -- data/disruptions_2011_2025_clean.csv`.

Run R in a UTF-8 locale (for example `LC_ALL=C.UTF-8`). In another locale `read.csv()` stops
at the first accented character with only a warning; the script then stops because it read
fewer than 62,540 raw records.

The `output` folder contains the step-by-step report, filter counts,
excluded records with all reasons, endpoint classification, missingness,
retention by year and threshold sensitivity.

This strict selection excludes international or unresolved routes, test/information
messages, invalid records, durations above 24 hours and duration discrepancies
above one minute. These are explicit analysis choices, not proof that every
excluded event is erroneous. In particular, they substantially reduce pre-2017
coverage and exclude genuine long events. See `output/cleaning_report.md`.

Describe how the clean data differ by year (retention, median duration, share
over 60 minutes, cause mix); writes `output/yearly_profile.csv`:

```sh
python3 "Data Cleaning/yearly_profile.py"
```

Note: the `long_disruption` column (duration > 60) stems from the original binary
plan. The modelling target is the 102-class duration target in `moddeling/01_target/`.

Run the checks of the cleaning (it reruns the cleaning and rebuilds the outputs in `output/`):

```sh
Rscript "Data Cleaning/test_clean_disruptions.R"
```

Dataset: Rijden de Treinen, CC BY 4.0.
Code prepared with AI assistance.
