##### Step 04: multinomial logistic regression with ridge regularization #####
# Chooses the ridge penalty on the validation folds 2022 and 2023, refits the
# chosen penalty on 2011-2023 and scores the validation set 2024, for both
# feature sets. The 2025 outcomes stay locked.
# Run from the repository root:
#   Rscript moddeling/04_logistic_regression/run_logistic_regression.R
# Writes predictions, metrics, checks and figures to moddeling/04_logistic_regression/output/.


##### 1. Packages, shared code and setup #####

source("moddeling/02_voorbereiding/prepare_data.R")
source("moddeling/07_evaluatie/evaluate.R")
source("moddeling/04_logistic_regression/logistic_regression.R")
source("moddeling/04_logistic_regression/validate_logistic_regression.R")
if (!requireNamespace("glmnet", quietly = TRUE)) stop("Install glmnet first: install.packages('glmnet')")
# install.packages("glmnet")
library(glmnet)
set.seed(42)
started <- Sys.time()

protected_files <- c("data/disruptions_2011_2025_clean.csv", unlist(lapply(
  c("moddeling/01_target", "moddeling/02_voorbereiding", "moddeling/03_baselines", "moddeling/07_evaluatie"),
  function(step_folder) list.files(step_folder, recursive = TRUE, full.names = TRUE)), use.names = FALSE))
hashes_before <- tools::md5sum(protected_files)
output_folder <- "moddeling/04_logistic_regression/output"
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)

penalties <- c(.1, .01, .001)
feature_sets <- c("time_only", "archived_context")


##### 2. Choose the ridge penalty on the validation folds #####

# Fold 1 trains up to 2021 and predicts 2022; fold 2 trains up to 2022 and
# predicts 2023. The preprocessing is refitted on each fold's training years.
tuning <- data.frame()
for (last_training_year in c(2021L, 2022L)) {
  fold_data <- prepare_data(
    train_years = 2011:last_training_year,
    validation_years = last_training_year + 1L,
    include_retrospective_cause = TRUE,
    include_test_outcomes = FALSE
  )
  for (feature_set in feature_sets) {
    message("Tuning ", feature_set, ": train through ", last_training_year)
    # One fit gives the whole path of penalties; each penalty is then scored.
    model <- fit_multinomial(
      fold_data$train$X[[feature_set]],
      fold_data$train$y,
      fold_data$class_levels,
      lambdas = penalties
    )
    for (penalty in penalties) {
      probabilities <- predict_multinomial(model, fold_data$validation$X[[feature_set]], penalty)
      prediction_table <- multinomial_prediction_table(fold_data, probabilities, feature_set)
      fold_evaluation <- evaluate_predictions(
        prediction_table,
        expected_ids = fold_data$validation$ids,
        expected_true_class = fold_data$validation$y
      )
      tuning <- rbind(tuning, data.frame(
        feature_set = feature_set,
        alpha = 0,
        lambda = penalty,
        train_through = last_training_year,
        validation_year = last_training_year + 1L,
        train_n = length(fold_data$train$ids),
        validation_n = length(fold_data$validation$ids),
        feature_columns = ncol(fold_data$train$X[[feature_set]]),
        minimum_training_class = min(model$training_counts),
        absent_classes = sum(model$training_counts == 0),
        boundary_exclusions = sum(fold_data$exclusions$reason == "training_event_not_finished_before_validation"),
        preprocessing_training_only = identical(fold_data$preprocessing[[feature_set]]$fit_ids, fold_data$train$ids),
        convergence_code = model$convergence_code,
        log_loss = fold_evaluation$summary$log_loss
      ))
      message("  lambda=", penalty, " fold log loss=", round(fold_evaluation$summary$log_loss, 6))
    }
    rm(model, probabilities, prediction_table, fold_evaluation)
    gc(FALSE)
  }
  rm(fold_data)
  gc(FALSE)
  write.csv(tuning, file.path(output_folder, "tuning_fold_results.csv"), row.names = FALSE)
}
# Lowest mean log loss over the two folds; ties go to the stronger penalty.
selection <- select_regularisation(tuning)
write.csv(selection$summary, file.path(output_folder, "tuning_summary.csv"), row.names = FALSE)
write.csv(selection$selected, file.path(output_folder, "selected_settings.csv"), row.names = FALSE)


##### 3. Refit on 2011-2023 and score the validation set 2024 #####

# The settings are fixed before the final validation comparison is prepared.
prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)
models <- predictions <- evaluations <- list()
for (feature_set in feature_sets) {
  chosen_penalty <- selection$selected$lambda[selection$selected$feature_set == feature_set]
  message("Final fit ", feature_set, ", selected lambda=", chosen_penalty)
  models[[feature_set]] <- fit_multinomial(
    prepared$train$X[[feature_set]],
    prepared$train$y,
    prepared$class_levels,
    lambdas = chosen_penalty
  )
  probabilities <- predict_multinomial(models[[feature_set]], prepared$validation$X[[feature_set]], chosen_penalty)
  predictions[[feature_set]] <- multinomial_prediction_table(prepared, probabilities, feature_set)
  evaluations[[feature_set]] <- evaluate_predictions(
    predictions[[feature_set]],
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )

  prediction_file <- gzfile(file.path(output_folder, paste0(feature_set, "_validation_predictions.csv.gz")), "wt")
  tryCatch(write.csv(predictions[[feature_set]], prediction_file, row.names = FALSE), finally = close(prediction_file))
  for (component in c("summary", "per_class", "ordinal_summary", "per_observation")) {
    component_values <- evaluations[[feature_set]][[component]]
    if (component == "per_observation") {
      component_file <- gzfile(file.path(output_folder, paste0(feature_set, "_", component, ".csv.gz")), "wt")
      tryCatch(write.csv(component_values, component_file, row.names = FALSE), finally = close(component_file))
    } else {
      write.csv(component_values, file.path(output_folder, paste0(feature_set, "_", component, ".csv")),
                row.names = FALSE, na = "NA")
    }
  }
  write.csv(as.data.frame.matrix(evaluations[[feature_set]]$confusion_matrix),
    file.path(output_folder, paste0(feature_set, "_confusion_matrix.csv")), row.names = TRUE)
}


##### 4. Comparison with the baselines of Step 03 #####

# The saved baseline predictions must reproduce their saved scores on the
# same validation disruptions.
baselines <- read.csv("moddeling/03_baselines/output/validation_comparison.csv")
baseline_checks <- vapply(c("global", "cause"), function(baseline_name) {
  baseline_predictions <- read.csv(
    paste0("moddeling/03_baselines/output/", baseline_name, "_validation_predictions.csv.gz"),
    check.names = FALSE
  )
  baseline_evaluation <- evaluate_predictions(
    baseline_predictions,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )
  expected_scores <- baselines[baselines$model == baseline_evaluation$summary$model, , drop = FALSE]
  rownames(expected_scores) <- NULL
  return(isTRUE(all.equal(baseline_evaluation$summary, expected_scores, tolerance = 1e-12)))
}, logical(1))
comparison <- rbind(baselines, do.call(rbind, lapply(evaluations, `[[`, "summary")))
rownames(comparison) <- NULL
write.csv(comparison, file.path(output_folder, "validation_comparison.csv"), row.names = FALSE)


##### 5. Checks, figures and the verification report #####

checks <- validate_logistic_regression(
  prepared, models, predictions, evaluations, tuning, selection$selected, baseline_checks
)
# The saved prediction files must give exactly the same scores.
for (feature_set in feature_sets) {
  restored <- read.csv(file.path(output_folder, paste0(feature_set, "_validation_predictions.csv.gz")),
                       check.names = FALSE)
  restored_evaluation <- evaluate_predictions(
    restored,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )
  if (!isTRUE(all.equal(restored_evaluation$summary, evaluations[[feature_set]]$summary, tolerance = 1e-12))) {
    stop("Prediction round-trip changed scores.")
  }
  checks <- rbind(checks, data.frame(
    check = paste(feature_set, "saved prediction round-trip reproduces shared metrics"),
    result = "PASS"
  ))
}
if (!identical(hashes_before, tools::md5sum(protected_files))) stop("Protected files changed.")
checks <- rbind(checks, data.frame(
  check = "Clean dataset and all files in Steps 01, 02, 03 and 07 unchanged",
  result = "PASS"
))
write.csv(checks, file.path(output_folder, "validation_checks.csv"), row.names = FALSE)
source("moddeling/04_logistic_regression/plot_results.R")
write.csv(data.frame(
  feature_set = feature_sets,
  n_train = vapply(models, `[[`, integer(1), "n_train"),
  convergence_code = vapply(models, `[[`, integer(1), "convergence_code"),
  passes = vapply(models, `[[`, integer(1), "passes")
), file.path(output_folder, "fit_diagnostics.csv"), row.names = FALSE)
writeLines(c("# Step 04 verification", "", paste(nrow(checks), "checks passed."),
 paste("Runtime seconds:", round(as.numeric(difftime(Sys.time(), started, units = "secs")), 1)),
 paste("Dataset MD5:", prepared$audit$dataset_md5), paste("Classes MD5:", prepared$audit$classes_md5),
 "Seed 42. Ridge alpha=0; lambda grid 0.1, 0.01, 0.001.",
 "Pseudo-count 1 per class at training mean; numerical probability floor 1e-15.",
 "Archived context includes explicitly enabled retrospective cause information.",
 "No test outcomes imported, reconstructed or evaluated. Protected files unchanged.", "", capture.output(sessionInfo())),
 file.path(output_folder, "verification_report.md"))
print(selection$summary)
print(selection$selected)
print(comparison)
cat(nrow(checks), "checks passed.\n")
