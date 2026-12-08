##### Step 11: historical features experiment #####
# Experiment 2: do features about earlier disruptions (history) improve the
# Step 10 regression? Same clean data, feature preprocessing, disruptions and
# model settings as Step 10; only the history features are added. No external
# data, no new cleaning, no new tuning and no test evaluation.
# Run from the repository root:
#   Rscript moddeling/11_historische_kenmerken/run_history_regression.R
# Writes moddeling/11_historische_kenmerken/output/ and this step's README.md.


##### 1. Setup #####

source("moddeling/10_regressie_experiment/regression.R")
# Synthetic checks of the history features run first (a failed check stops the script).
source("moddeling/11_historische_kenmerken/validate_history.R")
# install.packages("xgboost")
library(xgboost)
output_folder <- "moddeling/11_historische_kenmerken/output"
dir.create(file.path(output_folder, "models"), recursive = TRUE, showWarnings = FALSE)

step_folders <- list.dirs("moddeling", recursive = FALSE)
protected_files <- c(
  list.files("data", full.names = TRUE, pattern = "csv$"),
  unlist(lapply(
    step_folders[grepl("^(0[1-9]|10)_", basename(step_folders))],
    function(step_folder) list.files(step_folder, recursive = TRUE, full.names = TRUE)
  ))
)
hashes_before <- tools::md5sum(protected_files)


##### 2. History features for all development disruptions (2011-2024) #####

events <- read_development_history()
message("Building as-of history for ", nrow(events), " development records only")
history <- make_history_features(events)
stopifnot(all(history$checks[-1]))
write.csv(history$checks, file.path(output_folder, "point_in_time_checks.csv"), row.names = FALSE)
history_file <- gzfile(file.path(output_folder, "development_history_features.csv.gz"), "wt")
tryCatch(
  write.csv(cbind(rdt_id = history$ids, history$values), history_file, row.names = FALSE),
  finally = close(history_file)
)

classes <- read.csv("moddeling/01_target/output/classes.csv")
class_assigner <- load_duration_assigner("moddeling/01_target/define_duration_classes.R", classes)
step10_settings <- read.csv("moddeling/10_regressie_experiment/output/selected_settings.csv")
step10_grid <- read.csv("moddeling/10_regressie_experiment/output/candidate_grid.csv")
write.csv(
  merge(step10_settings, step10_grid, by = "candidate"),
  file.path(output_folder, "fixed_settings_from_step10.csv"),
  row.names = FALSE
)


##### 3. Compare with Step 10 on the validation folds 2022 and 2023 #####

fold_results <- data.frame()
for (last_training_year in c(2021L, 2022L)) {
  fold_data <- prepare_data(
    train_years = 2011:last_training_year,
    validation_years = last_training_year + 1L,
    include_retrospective_cause = TRUE,
    include_test_outcomes = FALSE
  )
  for (feature_set in c("time_only", "archived_context")) {
    message("History regression ", feature_set, " fold ", last_training_year + 1L)
    augmented <- augment_history(fold_data, history, feature_set)
    chosen_candidate <- step10_settings$candidate[step10_settings$feature_set == feature_set]
    setting <- step10_grid[step10_grid$candidate == chosen_candidate, ]
    model <- fit_duration_regression(augmented$train, fold_data$train$duration_minutes, setting)
    predicted_minutes <- predict_duration_regression(model, augmented$validation)
    model_scores <- regression_metrics(
      fold_data$validation$duration_minutes, predicted_minutes, class_assigner
    )
    # The same fold of Step 10, without history features.
    step10_folds <- read.csv("moddeling/10_regressie_experiment/output/tuning_folds.csv")
    step10_folds <- step10_folds[
      step10_folds$feature_set == feature_set &
        step10_folds$candidate == setting$candidate &
        step10_folds$validation_year == last_training_year + 1L,
    ]
    stopifnot(
      nrow(step10_folds) == 1L,
      step10_folds$n == length(predicted_minutes),
      all(is.na(fold_data$test$duration_minutes))
    )
    fold_results <- rbind(fold_results, data.frame(
      feature_set = feature_set,
      validation_year = last_training_year + 1L,
      n = length(predicted_minutes),
      old_mae_minutes = step10_folds$mae_minutes,
      history_mae_minutes = model_scores$mae_minutes
    ))
    rm(model)
    gc(FALSE)
  }
}
write.csv(fold_results, file.path(output_folder, "forward_fold_comparison.csv"), row.names = FALSE)


##### 4. Refit on 2011-2023 and score the validation set 2024 #####

# The fold comparison is descriptive: there is no new selection or tuning.
prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)
stopifnot(all(is.na(prepared$test$duration_minutes)))

step10_predictions <- read.csv("moddeling/10_regressie_experiment/output/validation_predictions.csv.gz")
stopifnot(
  identical(as.character(step10_predictions$rdt_id), prepared$validation$ids),
  identical(as.numeric(step10_predictions$true_minutes), as.numeric(prepared$validation$duration_minutes))
)
step10_report <- readLines("moddeling/10_regressie_experiment/output/verification_report.md")
stopifnot(paste("Dataset MD5:", prepared$audit$dataset_md5) %in% step10_report)
predictions <- data.frame(
  rdt_id = prepared$validation$ids,
  split = "validation",
  true_minutes = prepared$validation$duration_minutes
)
results <- data.frame()
imputation <- data.frame()
checks <- data.frame(
  check = c("Synthetic history edge cases", "All development rows strictly as-of",
            "2025 outcomes unavailable", "Step 10 dataset/cohort/truth match"),
  passed = TRUE
)

for (feature_set in c("time_only", "archived_context")) {
  message("Final history regression ", feature_set)
  augmented <- augment_history(prepared, history, feature_set)
  chosen_candidate <- step10_settings$candidate[step10_settings$feature_set == feature_set]
  setting <- step10_grid[step10_grid$candidate == chosen_candidate, ]
  model <- fit_duration_regression(augmented$train, prepared$train$duration_minutes, setting)
  model$history_imputation <- augmented$imputation
  model$history_columns <- augmented$columns
  model$dataset_md5 <- prepared$audit$dataset_md5
  model$fit_ids <- prepared$train$ids
  predicted_minutes <- predict_duration_regression(model, augmented$validation)
  predictions[[paste0(feature_set, "_original")]] <- step10_predictions[[feature_set]]
  predictions[[paste0(feature_set, "_history")]] <- predicted_minutes
  for (variant in c("original", "history")) {
    results <- rbind(results, data.frame(
      feature_set = feature_set,
      variant = variant,
      regression_metrics(
        prepared$validation$duration_minutes,
        predictions[[paste0(feature_set, "_", variant)]],
        class_assigner
      )
    ))
  }
  imputation <- rbind(imputation, data.frame(
    feature_set = feature_set,
    feature = names(augmented$imputation),
    training_median = augmented$imputation
  ))
  model_path <- file.path(output_folder, "models", paste0(feature_set, ".rds"))
  saveRDS(model, model_path)
  reproduced <- predict_duration_regression(
    readRDS(model_path), augmented$validation[1:20, , drop = FALSE]
  )
  stopifnot(isTRUE(all.equal(predicted_minutes[1:20], reproduced, tolerance = 1e-10)))
  checks <- rbind(checks, data.frame(
    check = paste(feature_set, "serialized predictions match"),
    passed = TRUE
  ))
}
write.csv(imputation, file.path(output_folder, "training_only_imputation.csv"), row.names = FALSE)
write.csv(results, file.path(output_folder, "validation_comparison.csv"), row.names = FALSE)

prediction_file <- gzfile(file.path(output_folder, "validation_predictions.csv.gz"), "wt")
tryCatch(write.csv(predictions, prediction_file, row.names = FALSE), finally = close(prediction_file))
restored <- read.csv(file.path(output_folder, "validation_predictions.csv.gz"))
for (feature_set in c("time_only", "archived_context")) {
  restored_scores <- regression_metrics(
    restored$true_minutes, restored[[paste0(feature_set, "_history")]], class_assigner
  )
  stopifnot(isTRUE(all.equal(
    restored_scores,
    results[results$feature_set == feature_set & results$variant == "history", -(1:2)],
    check.attributes = FALSE,
    tolerance = 1e-10
  )))
}


##### 5. Uncertainty: resample whole days (bootstrap) #####

# Descriptive only; disruptions on the same day are not independent.
dates <- format(parse_utc(prepared$validation$metadata$start_time), "%Y-%m-%d", tz = "Europe/Amsterdam")
bootstrap <- do.call(rbind, lapply(c("time_only", "archived_context"), function(feature_set) {
  error_difference <- abs(predictions[[paste0(feature_set, "_history")]] - predictions$true_minutes) -
    abs(predictions[[paste0(feature_set, "_original")]] - predictions$true_minutes)
  daily_totals <- tapply(error_difference, dates, sum)
  daily_counts <- table(factor(dates, levels = names(daily_totals)))
  set.seed(42)
  resampled_means <- replicate(500, {
    sampled_days <- sample.int(length(daily_totals), length(daily_totals), replace = TRUE)
    sum(daily_totals[sampled_days]) / sum(daily_counts[sampled_days])
  })
  return(data.frame(
    feature_set = feature_set,
    history_minus_original_mae = mean(error_difference),
    lower_95 = unname(quantile(resampled_means, .025)),
    upper_95 = unname(quantile(resampled_means, .975))
  ))
}))
write.csv(bootstrap, file.path(output_folder, "paired_day_bootstrap.csv"), row.names = FALSE)


##### 6. Final checks and reports #####

stopifnot(identical(hashes_before, tools::md5sum(protected_files)))
checks <- rbind(checks, data.frame(
  check = c("Saved CSV reproduces metrics", "Data and Steps 01–10 unchanged"),
  passed = TRUE
))
write.csv(checks, file.path(output_folder, "validation_checks.csv"), row.names = FALSE)
writeLines(c("# History regression verification", "",
 paste("Development events with as-of feature checks:", nrow(events)),
 paste("Dataset MD5:", prepared$audit$dataset_md5), "No 2025 outcomes loaded. No retrospective access to unfinished outcomes.",
 "Current and equal-time events excluded. Multi-route historical events deduplicated.",
 "Fixed windows and Step 10 settings, no new tuning. Imputation fits training only.",
 paste0("Sequential validation protocol: earlier validation outcomes enter history only once ",
        "their event ended."),
 paste0("Original archive membership and route/cause revisions are NOT reconstructed as they ",
        "were at onset."),
 "", capture.output(sessionInfo())), file.path(output_folder, "verification_report.md"))

readme_table <- data.frame(Features = results$feature_set, Variant = results$variant,
 MAE_minutes = round(results$mae_minutes, 2), Within_10_pct = round(results$within_10_pct, 2),
 Within_20_pct = round(results$within_20_pct, 2), Exact_class_pct = round(results$exact_class_pct, 2))
markdown_table <- c(paste0("| ", paste(names(readme_table), collapse = " | "), " |"), "|---|---|---:|---:|---:|---:|",
 apply(readme_table, 1, function(table_row) paste0("| ", paste(table_row, collapse = " | "), " |")))
# The context results quoted in the README text below.
context_original <- results[results$feature_set == "archived_context" & results$variant == "original", ]
context_history <- results[results$feature_set == "archived_context" & results$variant == "history", ]
two_decimals <- function(value) format(round(value, 2), nsmall = 2)
writeLines(c("# Step 11 — Experiment 2: historical features", "",
 paste0("Owner: Oliver. Status: implemented and evaluated on 2024. Development experiment ",
        "before the Step 09 final test. No gain; not adopted."), "",
 paste0("> **Status 13 November 2026:** completed. Where this README says 2025 is \"locked\" ",
        "or that there is no test evaluation, it describes the situation during this step. ",
        "The final test was run afterwards in [step 09](../09_modelkeuze_en_test/README.md). ",
        "The full story is in [docs/PROCESS.md](../../docs/PROCESS.md)."), "",
 "## Goal and method", "",
 paste0("Measure whether historical information improves Step 10 absolute-error regression. ",
        "Same clean dataset, feature preprocessing, cohorts and previously selected model ",
        "settings. No external data, new cleaning, new tuning or test evaluation."), "",
 "## Added features", "",
 paste0("Both feature sets add network-wide prior-start counts (24 hours and 7 days), number ",
        "and median duration of globally completed events (90 days), and a missing-history ",
        "indicator. Counts refer to events retained in this selected archive, not all ",
        "real-world disruptions."),
 paste0("Archived context additionally adds counts of earlier events sharing any route (7/30 ",
        "days), number and median duration of completed events sharing a route (90 days), ",
        "and number/median duration of completed events in the same archived cause group (90 ",
        "days). Events sharing multiple routes count once. Median features have missingness ",
        "indicators and training-fitted imputation; count zero is a real zero."), "",
 "## Chronology and assumptions", "",
 paste0("Previous starts must be strictly earlier than the current start. Duration features ",
        "use only events whose recorded end precedes the current start; the 90-day window ",
        "uses completion time. Equal-time and current events are excluded. ",
        "Global/route/cause historical outcomes are not accessible while those events are ",
        "running."),
 paste0("Earlier validation events may update history after completion; models remain fixed. ",
        "This simulates sequential prediction during 2024, not a batch forecast made on 1 ",
        "January. The same rule applies in the earlier folds. No 2025 outcomes are loaded."),
 paste0("Important limitation: we use the final, outcome-filtered clean archive. Its ",
        "membership is not knowable at onset, and route/cause fields may have been revised. ",
        "Start counts are therefore retrospective counts of eligible events, not validated ",
        "real-time load measures. Even strict temporal indexing does not remove this ",
        "selection/availability issue. The actual delay between an end event and its ",
        "publication is unknown. These are historical proof-of-concept results within the ",
        "selected population."), "",
 "## Results", "", markdown_table, "",
 paste0("Lower MAE is better; tolerances include their boundaries. Exact-class accuracy uses ",
        "the unchanged 102-class definition. Descriptive paired calendar-day bootstrap ",
        "intervals are in output/paired_day_bootstrap.csv; negative differences favour ",
        "history. Forward-fold results provide an earlier-year check, not an independent ",
        "test: their settings were previously selected using those years."), "",
 "## Project impact", "",
 paste0("Observed result: history does not improve MAE in either feature set on 2024. ",
        "Context MAE rises from ", two_decimals(context_original$mae_minutes), " to ",
        two_decimals(context_history$mae_minutes), " minutes, while within-20-minute coverage ",
        "rises from ", two_decimals(context_original$within_20_pct), "% to ",
        two_decimals(context_history$within_20_pct), "%. Both descriptive bootstrap intervals for MAE ",
        "differences include zero. Retain Step 10 as the MAE reference; the small tolerance ",
        "gains do not establish an overall improvement."), "",
 paste0("This experiment isolates one feature block while keeping model settings fixed. ",
        "Retain or reject history based on the measured trade-offs, not a promise that more ",
        "columns always help. Repeated work on 2024 can overfit validation; 2025 must remain ",
        "reserved. This step does not automatically replace the original model or start an ",
        "external-data experiment."), "",
 "## Run and outputs", "", "```sh", "Rscript moddeling/11_historische_kenmerken/run_history_regression.R", "```", "",
 paste0("Uses the existing local xgboost installation and Step 10 saved ",
        "predictions/settings. history_features.R builds history; validate_history.R checks ",
        "simultaneous events, uncompleted outcomes, multi-route deduplication, empty ",
        "history, future-label perturbations and row-order invariance. Outputs contain ",
        "development features, per-row chronology checks, imputation, fold comparisons, ",
        "predictions, metrics and verification. Model caches are Git-ignored."), "",
 "## Handoff and change log", "",
 paste0("Review results against Step 10 before deciding on retuning, new data or final model ",
        "selection. Original data and Steps 01–10 remain unchanged. Implemented with AI ",
        "assistance; no commits, pushes or test unlocking performed by these scripts.")),
 "moddeling/11_historische_kenmerken/README.md")
print(results)
print(fold_results)
print(bootstrap)
