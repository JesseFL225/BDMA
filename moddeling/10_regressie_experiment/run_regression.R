##### Step 10: regression experiment #####
# Experiment 1: does predicting the duration in minutes directly (regression)
# help? Same feature variables and the same disruptions as the classification
# models; only the target variable and the error measure change (absolute
# error in minutes instead of log loss). This development experiment ran
# before the final test in Step 09, despite its folder number.
# Run from the repository root:
#   Rscript moddeling/10_regressie_experiment/run_regression.R
# Writes moddeling/10_regressie_experiment/output/ and this step's README.md.


##### 1. Setup #####

source("moddeling/10_regressie_experiment/regression.R")
# install.packages("xgboost")
library(xgboost)
set.seed(42)
output_folder <- "moddeling/10_regressie_experiment/output"
dir.create(file.path(output_folder, "models"), recursive = TRUE, showWarnings = FALSE)

protected_files <- c(
  list.files("data", full.names = TRUE, pattern = "csv$"),
  unlist(lapply(sprintf("%02d", 1:9), function(step_prefix) {
    step_folders <- list.dirs("moddeling", recursive = FALSE)
    matching_folder <- step_folders[startsWith(basename(step_folders), step_prefix)]
    unlist(lapply(matching_folder, list.files, recursive = TRUE, full.names = TRUE))
  }))
)
hashes_before <- tools::md5sum(protected_files)

classes <- read.csv("moddeling/01_target/output/classes.csv")
class_assigner <- load_duration_assigner("moddeling/01_target/define_duration_classes.R", classes)

hand_check <- regression_metrics(c(5, 10, 30), c(15, 30, 20), class_assigner)
stopifnot(
  abs(hand_check$mae_minutes - 40 / 3) < 1e-10,
  abs(hand_check$within_10_pct - 200 / 3) < 1e-10,
  hand_check$within_20_pct == 100,
  hand_check$exact_class_pct == 0
)


##### 2. Choose the hyperparameters on the validation folds 2022 and 2023 #####

hyperparameter_grid <- data.frame(
  candidate = c("depth2_round100", "depth4_round100", "depth2_round300"),
  max_depth = c(2L, 4L, 2L),
  nrounds = c(100L, 100L, 300L)
)
write.csv(hyperparameter_grid, file.path(output_folder, "candidate_grid.csv"), row.names = FALSE)
feature_sets <- c("time_only", "archived_context")

# Fold 1 trains up to 2021 and predicts 2022; fold 2 trains up to 2022 and predicts 2023.
tuning_results <- data.frame()
for (last_training_year in c(2021L, 2022L)) {
  fold_data <- prepare_data(
    train_years = 2011:last_training_year,
    validation_years = last_training_year + 1L,
    include_retrospective_cause = TRUE,
    include_test_outcomes = FALSE
  )
  stopifnot(all(is.na(fold_data$test$duration_minutes)))
  for (feature_set in feature_sets) for (candidate_row in seq_len(nrow(hyperparameter_grid))) {
    message(
      "Regression ", feature_set, " fold ", last_training_year + 1L, " ",
      hyperparameter_grid$candidate[candidate_row]
    )
    model <- fit_duration_regression(
      fold_data$train$X[[feature_set]],
      fold_data$train$duration_minutes,
      hyperparameter_grid[candidate_row, ]
    )
    predicted_minutes <- predict_duration_regression(model, fold_data$validation$X[[feature_set]])
    model_scores <- regression_metrics(
      fold_data$validation$duration_minutes, predicted_minutes, class_assigner
    )
    # Baseline: always predict the median duration of the training years.
    baseline_scores <- regression_metrics(
      fold_data$validation$duration_minutes,
      rep(median(fold_data$train$duration_minutes), length(predicted_minutes)),
      class_assigner
    )
    tuning_results <- rbind(tuning_results, data.frame(
      feature_set = feature_set,
      candidate = hyperparameter_grid$candidate[candidate_row],
      validation_year = last_training_year + 1L,
      train_n = length(fold_data$train$ids),
      n = length(predicted_minutes),
      mae_minutes = model_scores$mae_minutes,
      baseline_mae_minutes = baseline_scores$mae_minutes,
      training_only_preprocessing = identical(
        fold_data$preprocessing[[feature_set]]$fit_ids, fold_data$train$ids
      )
    ))
    rm(model)
    gc(FALSE)
  }
}
stopifnot(all(tuning_results$training_only_preprocessing), all(tuning_results$validation_year < 2024))
write.csv(tuning_results, file.path(output_folder, "tuning_folds.csv"), row.names = FALSE)

# Lowest mean absolute error over the two folds; the grid order breaks ties.
tuning_summary <- aggregate(mae_minutes ~ feature_set + candidate, tuning_results, mean)
selected_settings <- do.call(rbind, lapply(feature_sets, function(feature_set) {
  feature_set_scores <- tuning_summary[tuning_summary$feature_set == feature_set, ]
  ranking <- order(
    feature_set_scores$mae_minutes,
    match(feature_set_scores$candidate, hyperparameter_grid$candidate)
  )
  return(feature_set_scores[ranking, ][1, ])
}))
write.csv(tuning_summary, file.path(output_folder, "tuning_summary.csv"), row.names = FALSE)
write.csv(selected_settings, file.path(output_folder, "selected_settings.csv"), row.names = FALSE)


##### 3. Refit on 2011-2023 and score the validation set 2024 #####

# The settings are fixed before 2024 is scored. No extra features or other disruptions.
prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)
stopifnot(all(is.na(prepared$test$duration_minutes)), all(is.na(prepared$test$y)))

median_minutes <- median(prepared$train$duration_minutes)
baseline_prediction <- rep(median_minutes, length(prepared$validation$ids))
results <- data.frame(
  model = "training_median",
  feature_set = "none",
  regression_metrics(prepared$validation$duration_minutes, baseline_prediction, class_assigner)
)
predictions <- data.frame(
  rdt_id = prepared$validation$ids,
  split = "validation",
  true_minutes = prepared$validation$duration_minutes,
  training_median = baseline_prediction
)
checks <- data.frame(check = c("Hand-calculated metric fixture", "2025 outcomes locked"), passed = TRUE)

for (feature_set in feature_sets) {
  chosen_candidate <- selected_settings$candidate[selected_settings$feature_set == feature_set]
  setting <- hyperparameter_grid[hyperparameter_grid$candidate == chosen_candidate, ]
  model <- fit_duration_regression(
    prepared$train$X[[feature_set]], prepared$train$duration_minutes, setting
  )
  model$dataset_md5 <- prepared$audit$dataset_md5
  model$fit_ids <- prepared$train$ids
  predicted_minutes <- predict_duration_regression(model, prepared$validation$X[[feature_set]])
  results <- rbind(results, data.frame(
    model = "xgboost_absolute_error",
    feature_set = feature_set,
    regression_metrics(prepared$validation$duration_minutes, predicted_minutes, class_assigner)
  ))
  predictions[[feature_set]] <- predicted_minutes

  # Save the model and check that it reproduces the first 20 predictions.
  model_path <- file.path(output_folder, "models", paste0(feature_set, ".rds"))
  saveRDS(model, model_path)
  reproduced <- predict_duration_regression(
    readRDS(model_path),
    prepared$validation$X[[feature_set]][1:20, , drop = FALSE]
  )
  stopifnot(isTRUE(all.equal(predicted_minutes[1:20], reproduced, tolerance = 1e-10)))
  checks <- rbind(checks, data.frame(
    check = paste(feature_set, "saved model reproduces predictions"),
    passed = TRUE
  ))
}

prediction_file <- gzfile(file.path(output_folder, "validation_predictions.csv.gz"), "wt")
tryCatch(write.csv(predictions, prediction_file, row.names = FALSE), finally = close(prediction_file))
restored <- read.csv(file.path(output_folder, "validation_predictions.csv.gz"))
stopifnot(identical(as.character(restored$rdt_id), prepared$validation$ids))
for (feature_set in feature_sets) {
  stopifnot(isTRUE(all.equal(
    regression_metrics(restored$true_minutes, restored[[feature_set]], class_assigner),
    results[results$feature_set == feature_set, -(1:2)],
    tolerance = 1e-10,
    check.attributes = FALSE
  )))
}
results$mae_reduction_vs_baseline_pct <- 100 * (1 - results$mae_minutes / results$mae_minutes[1])
write.csv(results, file.path(output_folder, "validation_comparison.csv"), row.names = FALSE)


##### 4. Uncertainty: resample whole days (bootstrap) #####

# Descriptive only: 2024 was used during development, so this is not an
# independent test. Whole days are resampled because disruptions on the same
# day are not independent.
dates <- format(
  parse_utc(prepared$validation$metadata$start_time), "%Y-%m-%d", tz = "Europe/Amsterdam"
)
bootstrap <- do.call(rbind, lapply(feature_sets, function(feature_set) {
  error_difference <- abs(predictions[[feature_set]] - predictions$true_minutes) -
    abs(baseline_prediction - predictions$true_minutes)
  daily_totals <- tapply(error_difference, dates, sum)
  daily_counts <- table(factor(dates, levels = names(daily_totals)))
  set.seed(42)
  resampled_means <- replicate(500, {
    sampled_days <- sample.int(length(daily_totals), length(daily_totals), replace = TRUE)
    sum(daily_totals[sampled_days]) / sum(daily_counts[sampled_days])
  })
  return(data.frame(
    feature_set = feature_set,
    mae_difference_minutes = mean(error_difference),
    lower_95 = unname(quantile(resampled_means, .025)),
    upper_95 = unname(quantile(resampled_means, .975))
  ))
}))
write.csv(bootstrap, file.path(output_folder, "paired_day_bootstrap.csv"), row.names = FALSE)


##### 5. Final checks and reports #####

stopifnot(identical(hashes_before, tools::md5sum(protected_files)))
checks <- rbind(checks, data.frame(
  check = c("Saved predictions reproduce metrics", "Data and Steps 01–09 unchanged"),
  passed = TRUE
))
write.csv(checks, file.path(output_folder, "validation_checks.csv"), row.names = FALSE)
writeLines(c("# Regression experiment verification", "", paste("Training rows:", length(prepared$train$ids)),
  paste("Validation rows:", length(prepared$validation$ids)), paste("Training median minutes:", median_minutes),
  paste("Dataset MD5:", prepared$audit$dataset_md5), "Seed 42. Chronological tuning on 2022 and 2023 only.",
  "Same features and eligible rows as classification. No historical/external features added.",
  "2025 outcomes locked. Previous source files/results unchanged.", "", capture.output(sessionInfo())),
  file.path(output_folder, "verification_report.md"))

readme_table <- data.frame(
  Model = c("Median baseline", "Boosting: time", "Boosting: context"),
  MAE_minutes = round(results$mae_minutes, 2),
  Within_10_pct = round(results$within_10_pct, 2),
  Within_20_pct = round(results$within_20_pct, 2),
  Exact_class_pct = round(results$exact_class_pct, 2)
)
markdown_table <- c(
  paste0("| ", paste(names(readme_table), collapse = " | "), " |"),
  "|---|---:|---:|---:|---:|",
  apply(readme_table, 1, function(table_row) paste0("| ", paste(table_row, collapse = " | "), " |"))
)
writeLines(c("# Step 10 — Experiment 1: regression with existing features", "",
 paste0("Owner: Oliver. Status: executed on training/validation only. This development ",
        "experiment runs BEFORE the locked Step 09 final test, despite its folder number. ",
        "Result not adopted (see docs/PROCESS.md, phase 5)."), "",
 paste0("> **Status 13 November 2026:** completed. Where this README says 2025 is \"locked\" ",
        "or that there is no test evaluation, it describes the situation during this step. ",
        "The final test was run afterwards in [step 09](../09_modelkeuze_en_test/README.md). ",
        "The full story is in [docs/PROCESS.md](../../docs/PROCESS.md)."), "",
 "## Question", "", "Does learning duration directly help, without adding data or changing cohort eligibility?", "",
 "## Method and input", "",
 paste0("The unchanged shared preparation provides 2011–2023 training, 2024 validation and ",
        "locked 2025 outcomes. Both existing feature sets are used, with retrospective cause ",
        "explicitly enabled for archived_context. No history features, external sources or ",
        "new cleaning."),
 paste0("XGBoost reg:absoluteerror directly minimises L1 loss in minutes, targeting a ",
        "conditional median. A constant training median is the baseline. Three candidates ",
        "(depth 2/4, rounds 100/300, eta 0.05) are selected by equal-year average MAE on ",
        "forward validation folds 2022 and 2023. No 2024 early stopping or further tuning. ",
        "Predictions are clamped at zero, not rounded or capped at 1440."),
 paste0("Other fixed settings: min_child_weight=10, subsample=0.8, colsample_bytree=0.8, ",
        "lambda=1, two threads, seed 42. Initial prediction is the fold training median."),
 sprintf("Final training median: %.1f minutes.", median_minutes), "",
 "## Validation results", "", markdown_table, "",
 paste0("MAE is mean absolute minute error (lower better). Within ±10/±20 includes the ",
        "boundary. Exact-class accuracy uses the original 102-class definition, including ",
        ">=1010, and is not interchangeable with a minute-error tolerance. Log loss from ",
        "classifiers and minute MAE are different units and cannot be compared numerically."),
 "", "## Impact and limitations", "",
 sprintf(paste0("Archived-context regression changes MAE by %.2f%% relative to the global median ",
                "baseline. This does not prove that new information is unnecessary or that the same ",
                "gain holds on 2025."), results$mae_reduction_vs_baseline_pct[3]),
 paste0("Point regression does not produce class probabilities or prediction intervals. ",
        "Those are separate future experiments. The objective changed from classification ",
        "log loss to absolute error, so improved MAE need not mean improved exact-bin ",
        "accuracy. Archived inputs may be revised after onset; only time-only results avoid ",
        "that specific retrospective-context issue."),
 paste0("The previous 24-hour filter and historical exclusions still restrict ",
        "generalisation. Paired calendar-day bootstrap intervals are descriptive validation ",
        "uncertainty; repeated development against 2024 can overfit that year. Keep 2025 ",
        "untouched."),
 "", "## Files and checks", "",
 paste0("regression.R defines model/metrics; run_regression.R executes this experiment. ",
        "output/ contains the grid, fold results, selected settings, validation predictions ",
        "and metrics, day-bootstrap intervals, and verification. Model caches are local and ",
        "Git-ignored. Checks cover manual error calculations/boundaries, serialization, CSV ",
        "round-trip, test locking and protected-file hashes."),
 "", "## Run", "", "```sh", "Rscript moddeling/10_regressie_experiment/run_regression.R", "```", "",
 paste0("Requires the already installed xgboost package (optional setup: Rscript ",
        "moddeling/05_random_forest/install_dependencies.R). Run from the BDMA root."),
 "", "## Next step", "",
 paste0("Review these results before adding historical features. Keep this run as the fixed existing-feature ",
        "comparator. Do not start the final test or replace the original classifiers automatically."),
 "", "## Change log and source", "",
 paste0("Implemented and executed experiment 1 with AI assistance. Original data and previous modelling outputs ",
        "preserved."),
 "https://xgboost.readthedocs.io/en/stable/parameter.html"), "moddeling/10_regressie_experiment/README.md")
print(results)
print(bootstrap)
