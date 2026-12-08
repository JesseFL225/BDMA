##### Step 03: checks of the frequency baselines #####
# Called by run_baselines.R. Uses hand-calculated examples and the real
# training data. The scores come from the shared evaluator of Step 07 (no
# independent second evaluator), and the test outcomes are never read.
# Every check either passes or stops the run with its description.

validate_baselines <- function(prepared, global_fit, cause_fit, predictions, evaluations) {
  checks <- character()
  check <- function(condition, description) {
    if (!isTRUE(condition)) stop(description)
    checks <<- c(checks, description)
  }
  near <- function(actual, expected) {
    return(isTRUE(all.equal(unname(actual), unname(expected), check.attributes = FALSE, tolerance = 1e-12)))
  }
  class_levels <- prepared$class_levels

  # Tiny hand-counted training sample; 100 classes are deliberately absent.
  class_labels <- class_levels[c(1, 1, 2)]
  hand_global <- fit_global_baseline(class_labels, class_levels, alpha = 1)
  check(near(hand_global$probabilities[c(1, 2, 3)], c(3, 2, 1) / 105),
        "Hand-calculated Laplace probabilities, including absent class")
  check(all(hand_global$probabilities > 0) && abs(sum(hand_global$probabilities) - 1) < 1e-12,
        "Absent classes receive positive normalised global probabilities")
  hand_cause <- fit_cause_baseline(class_labels, c("A", "A", "__MISSING__"), class_levels, lambda = 102)
  expected_probabilities <- (c(2, rep(0, 101)) + 102 * hand_global$probabilities) / 104
  check(near(hand_cause$probabilities["A", ], expected_probabilities), "Hand-calculated cause shrinkage")
  check(near(predict_cause_baseline(hand_cause, c("new", "__UNSEEN__")), predict_global_baseline(hand_global, 2)),
        "Unseen cause groups fall back exactly to global prior")
  check(near(predict_cause_baseline(hand_cause, "__MISSING__"), hand_cause$probabilities["__MISSING__", , drop = FALSE]),
        "Observed missing cause has explicit learned group")
  check(near(predict_cause_baseline(hand_cause, "A") + 0, hand_cause$probabilities["A", , drop = FALSE]) &&
          all(hand_cause$probabilities > 0) && all(abs(rowSums(hand_cause$probabilities) - 1) < 1e-12),
        "Rare cause/class distributions remain positive and normalised")
  no_missing_fit <- fit_cause_baseline(class_labels, rep("A", 3), class_levels)
  check(near(predict_cause_baseline(no_missing_fit, "__MISSING__"), predict_global_baseline(hand_global, 1)),
        "Unobserved missing-cause group uses global fallback")

  # A made-up Step 02 output with one cause group plus the missing and unseen groups.
  synthetic_data <- prepared
  synthetic_data$audit$retrospective_cause <- TRUE
  synthetic_data$preprocessing$archived_context$categorical_levels$cause_group <- c("A", "__MISSING__", "__UNSEEN__")
  cause_block <- diag(3)
  colnames(cause_block) <- paste("cause_group", make.names(c("A", "__MISSING__", "__UNSEEN__"), unique = TRUE), sep = "_")
  synthetic_data$validation$X$archived_context <- cause_block
  check(identical(prepared_cause_groups(synthetic_data, "validation"), c("A", "__MISSING__", "__UNSEEN__")),
        "Cause adapter preserves Step 02 missing and unseen categories")

  train_groups <- prepared_cause_groups(prepared, "train")
  check(sum(global_fit$counts) == length(prepared$train$ids) &&
          identical(global_fit$counts, tabulate(prepared$train$class_id + 1L, nbins = 102)),
        "Global counts match retained training labels only")
  check(sum(cause_fit$counts) == length(prepared$train$ids) &&
          near(colSums(cause_fit$counts), global_fit$counts),
        "Conditional counts aggregate exactly to training counts")
  check(identical(cause_fit$global, global_fit), "Both baselines share exactly the same global training prior")
  for (cause_group in cause_fit$groups) {
    check(identical(as.integer(cause_fit$counts[cause_group, ]),
                    tabulate(prepared$train$class_id[train_groups == cause_group] + 1L, nbins = 102)),
          paste("Training-only counts for cause", cause_group))
  }
  # Changing the validation and test data must not change the fitted baselines.
  changed_data <- prepared
  changed_data$validation$y <- factor(rep(class_levels[102], length(changed_data$validation$ids)),
                                      levels = class_levels, ordered = TRUE)
  changed_data$validation$X$archived_context[, ] <- 0
  changed_data$test$X$archived_context[, ] <- 0
  check(identical(fit_global_baseline(changed_data$train$y, class_levels), global_fit) &&
          identical(fit_cause_baseline(changed_data$train$y, prepared_cause_groups(changed_data, "train"), class_levels),
                    cause_fit),
        "Changing held-out labels/features cannot affect fitted baseline probabilities")
  check(all(is.na(prepared$test$y)) && all(is.na(prepared$test$duration_minutes)) &&
          !prepared$audit$test_outcomes_unlocked, "2025 outcomes remain locked")

  check(identical(predictions$global$rdt_id, predictions$cause$rdt_id) &&
          identical(predictions$global$true_class, predictions$cause$true_class) &&
          nrow(predictions$global) == 5296, "Both models use identical 5296 validation IDs and labels")
  for (baseline_name in names(predictions)) {
    prediction_table <- predictions[[baseline_name]]
    probabilities <- as.matrix(prediction_table[prepared$probability_columns])
    check(ncol(probabilities) == 102 && all(is.finite(probabilities)) && all(probabilities > 0 & probabilities <= 1) &&
            all(abs(rowSums(probabilities) - 1) < 1e-12), paste(baseline_name, "valid positive 102-column probabilities"))
    check(identical(prediction_table$predicted_class, class_levels[max.col(probabilities, ties.method = "first")]),
          paste(baseline_name, "predicted class agrees with fixed-order argmax"))
    check(isTRUE(evaluations[[baseline_name]]$settings$cohort_verified) &&
            isTRUE(evaluations[[baseline_name]]$settings$truth_verified),
          paste(baseline_name, "shared evaluator verified ID and truth alignment"))
  }
  check(all(apply(as.matrix(predictions$global[prepared$probability_columns]), 2, function(column_values) {
    length(unique(column_values)) == 1
  })), "Global predictions constant across validation observations")

  # The baselines also refit on the two forward folds.
  for (last_training_year in c(2021L, 2022L)) {
    fold_data <- prepare_data(train_years = 2011:last_training_year, validation_years = last_training_year + 1L,
                              include_retrospective_cause = TRUE)
    fold_global <- fit_global_baseline(fold_data$train$y, fold_data$class_levels)
    fold_cause <- fit_cause_baseline(fold_data$train$y, prepared_cause_groups(fold_data, "train"), fold_data$class_levels)
    fold_probabilities <- predict_cause_baseline(fold_cause, prepared_cause_groups(fold_data, "validation"))
    check(fold_global$n_train == length(fold_data$train$ids) && all(fold_probabilities > 0) &&
            all(abs(rowSums(fold_probabilities) - 1) < 1e-12) && identical(colnames(fold_probabilities), class_levels) &&
            all(is.na(fold_data$test$y)),
          paste("Chronological fold through", last_training_year, "refits compatible positive baseline probabilities"))
  }
  return(data.frame(check = checks, result = "PASS"))
}
