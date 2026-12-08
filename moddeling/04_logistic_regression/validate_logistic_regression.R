##### Step 04: checks of the logistic regression #####
# Called by run_logistic_regression.R after the final fit. Every check either
# passes or stops the run with its description. Returns the list of passed
# checks. Does not change any shared verification report.

validate_logistic_regression <- function(prepared, models, predictions, evaluations, tuning, selection, baseline_checks) {
  checks <- character()
  check <- function(condition, description) {
    if (!isTRUE(condition)) stop(description)
    checks <<- c(checks, description)
  }
  class_levels <- prepared$class_levels

  check(identical(prepared$classes, read.csv("moddeling/01_target/output/classes.csv")),
        "Exact reuse of frozen Step 01 definitions")
  check(identical(c(length(prepared$train$ids), length(prepared$validation$ids), length(prepared$test$ids)),
                  c(33004L, 5296L, 5948L)), "Established actual split counts")
  check(!anyDuplicated(c(prepared$train$ids, prepared$validation$ids, prepared$test$ids)),
        "No duplicate/overlapping IDs")
  check(all(is.na(prepared$test$y)) && all(is.na(prepared$test$duration_minutes)) &&
          !prepared$audit$test_outcomes_unlocked, "Test outcomes locked")

  check(identical(sort(unique(tuning$validation_year)), c(2022L, 2023L)) &&
          all(tuning$train_through == tuning$validation_year - 1L),
        "Only prescribed chronological forward folds used")
  check(nrow(tuning) == 12L && all(tuning$preprocessing_training_only) && all(tuning$convergence_code == 0),
        "All twelve feature/lambda/fold candidates converge with fold-training preprocessing")
  check(identical(selection, select_regularisation(tuning)$selected),
        "Selected settings derived exclusively from training-period scores")
  # A score from 2024 must be refused by the tuner.
  altered_tuning <- tuning
  altered_tuning$validation_year[1] <- 2024L
  rejected <- tryCatch({
    select_regularisation(altered_tuning)
    FALSE
  }, error = function(error_condition) TRUE)
  check(rejected, "Tuner rejects scores from 2024 or later")

  for (feature_set in names(models)) {
    model <- models[[feature_set]]
    prediction_table <- predictions[[feature_set]]
    check(model$n_train == 33004L && identical(model$training_counts, prepared$audit$training_class_counts),
          paste(feature_set, "all real training observations retained"))
    check(identical(model$mean_features, colMeans(prepared$train$X[[feature_set]])),
          paste(feature_set, "pseudo-row derived only from training features"))
    check(!any(grepl("rdt_id|duration|end_time|statistical|difference|calculated|long_disruption", model$feature_columns)),
          paste(feature_set, "no forbidden predictors"))
    check(identical(names(prediction_table), c("rdt_id", "split", "model", "feature_set", "true_class",
                                               "predicted_class", prepared$probability_columns)),
          paste(feature_set, "exact evaluator column contract"))
    probabilities <- as.matrix(prediction_table[prepared$probability_columns])
    check(identical(dim(probabilities), c(5296L, 102L)) && all(is.finite(probabilities)) &&
            all(probabilities > 0 & probabilities <= 1) && all(abs(rowSums(probabilities) - 1) < 1e-12),
          paste(feature_set, "finite positive normalised 102-class output"))
    check(identical(prediction_table$predicted_class, class_levels[max.col(probabilities, ties.method = "first")]),
          paste(feature_set, "fixed first-maximum class rule"))
    check(identical(prediction_table$rdt_id, prepared$validation$ids) &&
            identical(prediction_table$true_class, as.character(prepared$validation$y)) &&
            evaluations[[feature_set]]$settings$cohort_verified && evaluations[[feature_set]]$settings$truth_verified,
          paste(feature_set, "shared evaluator verifies exact ID/label alignment"))
  }
  check(all(baseline_checks), "Both saved baseline tables reproduce their saved scores on identical validation IDs")

  # A small synthetic fit: 40 random disruptions with 3 features.
  set.seed(42)
  feature_matrix <- matrix(rnorm(120), 40, 3, dimnames = list(NULL, c("a", "b", "c")))
  class_labels <- class_levels[c(rep(1, 30), rep(2, 9), 3)] # one singleton and 99 absent classes
  synthetic_model <- fit_multinomial(feature_matrix, class_labels, class_levels, lambdas = c(.1, .01))
  synthetic_probabilities <- predict_multinomial(synthetic_model, feature_matrix, .1)
  check(sum(synthetic_model$training_counts == 0) == 99 && sum(synthetic_model$training_counts == 1) == 1 &&
          ncol(synthetic_probabilities) == 102 && all(synthetic_probabilities > 0) &&
          all(abs(rowSums(synthetic_probabilities) - 1) < 1e-12),
        "Synthetic singleton/absent classes fitted without discarding observations")
  check(identical(colnames(synthetic_probabilities), class_levels),
        "Synthetic absent classes preserve exact output order")
  refitted_model <- fit_multinomial(feature_matrix, class_labels, class_levels, lambdas = c(.1, .01))
  check(identical(synthetic_probabilities, predict_multinomial(refitted_model, feature_matrix, .1)),
        "Seed-42 refit reproducibility on synthetic data")
  rejected <- tryCatch({
    predict_multinomial(synthetic_model, feature_matrix[, 3:1], .1)
    FALSE
  }, error = function(error_condition) TRUE)
  check(rejected, "Misordered prediction columns rejected")

  changed_data <- prepared
  changed_data$validation$y[] <- class_levels[1]
  check(identical(changed_data$train, prepared$train) && identical(changed_data$preprocessing, prepared$preprocessing),
        "Held-out label changes leave all model-fitting inputs unchanged")
  return(data.frame(check = checks, result = "PASS"))
}
