##### One entry point for all checks: safe to run at any time #####
# Run from the repository root:   Rscript moddeling/run_all.R
# Needs R with the package xgboost (for the survival checks) and Python 3.
#
# What it does (about a minute, no model training):
#   1. Checks that every file frozen for the 2025 test is unchanged.
#   2. Re-runs the review checks of the clean data and the descriptive analysis
#      behind report steps 2 to 4 (descriptive data analysis/clean_analysis_output/).
#   3. Re-runs the automated checks of the shared preparation, evaluator,
#      history features and survival model.
#   4. Independently re-verifies the saved validation and final-test predictions.
#   5. Re-runs the linkage-pilot unit tests.
#   6. Rebuilds the per-year data profile (Data Cleaning/output/yearly_profile.csv)
#      and the Step 16 tables and figures (moddeling/16_report_inputs/output/).
#
# What it deliberately does not do:
#   - Retrain models. Retraining Steps 05 and 13 would overwrite model and
#     prediction files that are frozen for the 2025 test (moddeling/09_modelkeuze_en_test/output/frozen_manifest.csv)
#     and break the test's provenance checks. full_analysis.R in the repository
#     root reruns the whole analysis from the raw data instead; it writes only to
#     full_analysis_output/ and leaves the frozen files alone.
#   - Re-run the final test. 2025 has been used once (see TEST_OUTCOMES_OPENED.txt).

# Each step: program, script, label. A fourth element "quiet" hides the script's
# own output (long tables); errors are still shown and still stop the run.
check_steps <- list(
  c("Rscript", "descriptive data analysis/review_clean_data.R", "Review checks of the clean data (20 checks)", "quiet"),
  c("Rscript", "descriptive data analysis/clean_descriptive_analysis.R",
    "Descriptive analysis: report Figure 1 and Appendix F", "quiet"),
  c("Rscript", "moddeling/02_voorbereiding/validate_preparation.R", "Shared preparation checks (Step 02)"),
  c("Rscript", "moddeling/07_evaluatie/validate_evaluation.R", "Shared evaluator checks (Step 07)"),
  c("Rscript", "moddeling/11_historische_kenmerken/validate_history.R", "History-feature checks (Step 11)"),
  c("Rscript", "moddeling/13_survival/validate_survival.R", "Survival-model checks (Step 13)"),
  c("python3", "moddeling/13_survival/verify_predictions.py", "Re-verify saved validation predictions (Step 13)"),
  c("python3", "moddeling/09_modelkeuze_en_test/verify_saved_test.py", "Re-verify saved final-test predictions (Step 09)"),
  c("python3", "moddeling/15_koppelpilot/test_pilot.py", "Linkage-pilot unit tests (Step 15)"),
  c("python3", "Data Cleaning/yearly_profile.py", "Per-year profile of the clean data"),
  c("Rscript", "moddeling/16_report_inputs/make_report_inputs.R", "Report-input tables and figures (Step 16)"))

# The Step 02 and 07 checks rewrite a verification report that records the R
# version and machine of the original run. Keep that record: save the reports
# now and put them back afterwards (the checks themselves must still pass).
kept_reports <- c("moddeling/02_voorbereiding/output/verification_report.md",
                  "moddeling/07_evaluatie/output/verification_report.md")
kept_report_bytes <- lapply(kept_reports, function(path) {
  return(readBin(path, "raw", file.size(path)))
})

# Every frozen file (code, data, models, predictions) must still match the hash
# recorded before the test. Even a comment change fails. Fitted models
# (output/models/*.rds) are Git-ignored, so a fresh clone does not have them:
# a missing model file is reported and skipped; a present but different file
# is an error.
frozen_files <- read.csv("moddeling/09_modelkeuze_en_test/output/frozen_manifest.csv", stringsAsFactors = FALSE)
is_present <- file.exists(frozen_files$path)
current_md5 <- rep(NA_character_, nrow(frozen_files))
current_md5[is_present] <- unname(tools::md5sum(frozen_files$path[is_present]))
changed_files <- frozen_files$path[is_present & current_md5 != frozen_files$md5]
if (length(changed_files)) {
  stop("Frozen files changed (restore them with git checkout):\n  ", paste(changed_files, collapse = "\n  "))
}
is_model_file <- grepl("/output/models/", frozen_files$path)
if (any(!is_present & !is_model_file)) {
  stop("Frozen files missing: ", paste(frozen_files$path[!is_present & !is_model_file], collapse = ", "))
}
cat(sprintf("[0/%d] %d frozen test files unchanged", length(check_steps), sum(is_present)))
if (any(!is_present)) cat(sprintf("; %d Git-ignored model file(s) not in this copy, skipped", sum(!is_present)))
cat("\n")

tryCatch({
  for (step_number in seq_along(check_steps)) {
    step <- check_steps[[step_number]]
    cat(sprintf("\n[%d/%d] %s\n", step_number, length(check_steps), step[3]))
    is_quiet <- length(step) > 3 && step[4] == "quiet"
    exit_status <- system2(step[1], shQuote(step[2]), stdout = if (is_quiet) FALSE else "", stderr = "")
    if (!identical(exit_status, 0L)) {
      stop(sprintf("Step failed: %s %s (exit code %s)", step[1], step[2], exit_status))
    }
  }
}, finally = {
  # Byte-exact restore of the original verification reports, also after a failure.
  for (report_number in seq_along(kept_reports)) {
    writeBin(kept_report_bytes[[report_number]], kept_reports[report_number])
  }
})

cat("\nAll checks passed and all report inputs are rebuilt.\n",
    "\nTo reproduce the whole analysis from the raw data, with every report table and figure",
    "\n(about 15 to 25 minutes; it writes only to full_analysis_output/), run:",
    "\n  Rscript full_analysis.R",
    "\nThe step folders can also be rerun one by one, in a separate copy of the repository",
    "\n(Steps 05 and 13 overwrite frozen model and prediction files), in this order:",
    "\n  Rscript \"Data Cleaning/clean_disruptions.R\"        # keeps the committed clean file if the data are equal",
    "\n  Rscript moddeling/03_baselines/run_baselines.R",
    "\n  Rscript moddeling/04_logistic_regression/run_logistic_regression.R",
    "\n  Rscript moddeling/run_tree_models.R                 # Steps 05, 06, 08",
    "\n  Rscript moddeling/10_regressie_experiment/run_regression.R",
    "\n  Rscript moddeling/11_historische_kenmerken/run_history_regression.R",
    "\n  Rscript moddeling/13_survival/run_survival.R",
    "\nand the checks and report inputs above. The committed clean file",
    "\ndata/disruptions_2011_2025_clean.csv is the input of all models.\n", sep = "")
