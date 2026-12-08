##### Step 07: checks of the shared evaluator #####
# Tests evaluate_predictions() on artificial predictions only: known answers
# for log loss, accuracy, macro-F1, within one class and the confusion
# matrix, and refusal of every kind of invalid input. No real outcome is
# evaluated. A failed check stops the script.
# Run from the repository root:
#   Rscript moddeling/07_evaluatie/validate_evaluation.R
# Writes the checks and synthetic metrics to moddeling/07_evaluatie/output/.


##### 1. Setup #####

source("moddeling/07_evaluatie/evaluate.R")
# Files this script must not change: the clean data, Step 01 and Step 02.
protected_files <- c("data/disruptions_2011_2025_clean.csv",
  list.files("moddeling/01_target", recursive = TRUE, full.names = TRUE),
  list.files("moddeling/02_voorbereiding", recursive = TRUE, full.names = TRUE))
hashes_before <- tools::md5sum(protected_files)
classes <- evaluation_classes("moddeling/01_target/output/classes.csv")
labels <- classes$label
checks <- character()
check <- function(condition, description) {
  if (!isTRUE(condition)) stop(description)
  checks <<- c(checks, description)
}
numbers_equal <- function(actual, expected) {
  return(isTRUE(all.equal(as.numeric(actual), as.numeric(expected), tolerance = 1e-12)))
}

# A prediction table in the evaluator's format from true classes and probabilities.
make_fixture <- function(true_classes, probabilities) {
  table_metadata <- data.frame(rdt_id = paste0("synthetic_", seq_along(true_classes)), split = "validation",
    model = "synthetic", feature_set = "time_only", true_class = labels[true_classes],
    predicted_class = labels[max.col(probabilities, ties.method = "first")])
  colnames(probabilities) <- paste0("p_", labels)
  return(cbind(table_metadata, as.data.frame(probabilities, check.names = FALSE)))
}


##### 2. Four disruptions with known answers #####

fixture_probabilities <- matrix(0, 4, 102)
fixture_probabilities[1, c(1, 2)] <- c(.8, .2)
fixture_probabilities[2, c(2, 3)] <- c(.2, .8)
fixture_probabilities[3, c(3, 1)] <- c(.1, .9)
fixture_probabilities[4, c(102, 101)] <- c(.3, .7)
fixture_table <- make_fixture(c(1, 2, 3, 102), fixture_probabilities)
original_table <- fixture_table
result <- evaluate_predictions(fixture_table, expected_ids = fixture_table$rdt_id,
                               expected_true_class = fixture_table$true_class)
check(numbers_equal(result$summary$log_loss, -mean(log(c(.8, .2, .1, .3)))), "Known natural-log multiclass loss")
check(numbers_equal(result$summary$accuracy, .25), "Known accuracy")
check(numbers_equal(result$summary$macro_f1, (2 / 3) / 102), "Fixed-102 macro-F1 convention")
check(numbers_equal(result$summary$within_one_class_pct, 75), "Known within-one-class percentage")
check(numbers_equal(result$summary$underestimation_rate, .5) && numbers_equal(result$summary$overestimation_rate, .25),
      "Known under/overestimation rates")
check(identical(result$per_observation$class_offset, c(0L, 1L, -2L, -1L)), "Ordinal signed offsets preserve row order")
check(identical(dim(result$confusion_matrix), c(102L, 102L)) &&
        identical(rownames(result$confusion_matrix), labels) && identical(colnames(result$confusion_matrix), labels),
      "Full confusion matrix in fixed true-row/predicted-column order")
check(result$confusion_matrix[1, 1] == 1 && result$confusion_matrix[2, 3] == 1 &&
        result$confusion_matrix[3, 1] == 1 && result$confusion_matrix[102, 101] == 1 &&
        sum(result$confusion_matrix) == 4, "Known confusion matrix cells and total")
check(all(result$per_class$support[c(1, 2, 3, 102)] == 1) && sum(result$per_class$support) == 4 &&
        result$per_class$recall[1] == 1 && all(result$per_class$recall[c(2, 3, 102)] == 0),
      "Known class recall and support")
check(is.na(result$per_class$recall[4]) && result$per_class$f1[4] == 0 && result$per_class$f1[101] == 0,
      "Absent-class recall NA and F1 zero, including false-positive-only class")
check(result$ordinal_summary$n[result$ordinal_summary$subset == "true_open_ended"] == 1 &&
        result$ordinal_summary$underestimation_rate[result$ordinal_summary$subset == "true_open_ended"] == 1,
      "Open-ended class separately reported without minute errors")
check(identical(fixture_table, original_table), "Evaluator leaves input unchanged")


##### 3. Special cases: perfect, uniform and zero probability #####

perfect <- evaluate_predictions(make_fixture(1:102, diag(102)))
check(perfect$summary$log_loss == 0 && perfect$summary$accuracy == 1 &&
        perfect$summary$macro_f1 == 1 && perfect$summary$within_one_class_pct == 100,
      "Perfect predictions for all classes")
uniform <- evaluate_predictions(make_fixture(c(1, 102), matrix(1 / 102, 2, 102)))
check(numbers_equal(uniform$summary$log_loss, log(102)), "Uniform probabilities give log(102)")
check(all(uniform$per_observation$predicted_class == labels[1]), "First maximum tie rule")
zero <- evaluate_predictions(make_fixture(2, matrix(c(1, rep(0, 101)), nrow = 1)))
check(is.infinite(zero$summary$log_loss), "Zero true probability produces infinite loss without clipping")
check(all(is.na(zero$ordinal_summary$accuracy[zero$ordinal_summary$n == 0])), "Empty ordinal subsets report NA rates")
check(evaluate_predictions(fixture_table[c(4, 1, 3, 2), ])$per_observation$rdt_id[1] == fixture_table$rdt_id[4],
      "Arbitrary input row order is preserved")
factor_input <- fixture_table
factor_input$true_class <- factor(fixture_table$true_class, levels = labels, ordered = TRUE)
factor_input$predicted_class <- factor(fixture_table$predicted_class, levels = labels, ordered = TRUE)
check(numbers_equal(evaluate_predictions(factor_input)$summary$macro_f1, result$summary$macro_f1),
      "Step 02 ordered factors accepted")
# The same predictions give the same score whatever the model name.
for (model_name in c("baseline", "multinomial_logistic", "random_forest", "gradient_boosting")) {
  altered_table <- fixture_table
  altered_table$model <- model_name
  check(numbers_equal(evaluate_predictions(altered_table)$summary$log_loss, result$summary$log_loss),
        paste("Algorithm-independent", model_name))
}


##### 4. Invalid input must be refused #####

expect_rejection <- function(prediction_table, message_pattern, description, ...) {
  error_message <- tryCatch({
    evaluate_predictions(prediction_table, ...)
    NULL
  }, error = function(error_condition) conditionMessage(error_condition))
  check(!is.null(error_message) && grepl(message_pattern, error_message, fixed = TRUE), description)
}
altered_table <- fixture_table; altered_table$rdt_id[2] <- altered_table$rdt_id[1]
expect_rejection(altered_table, "Duplicate disruption IDs", "Reject duplicate IDs")
altered_table <- fixture_table; altered_table$rdt_id[1] <- NA
expect_rejection(altered_table, "Missing/blank", "Reject missing ID")
altered_table <- fixture_table; altered_table$model[1] <- " "
expect_rejection(altered_table, "Missing/blank", "Reject blank metadata")
altered_table <- fixture_table; altered_table$true_class[1] <- "invalid"
expect_rejection(altered_table, "exact classes.csv labels", "Reject unknown truth class")
altered_table <- fixture_table; altered_table$predicted_class[1] <- "invalid"
expect_rejection(altered_table, "exact classes.csv labels", "Reject unknown predicted class")
altered_table <- fixture_table; altered_table$true_class[1] <- NA
expect_rejection(altered_table, "Missing/blank", "Reject missing truth")
altered_table <- fixture_table; altered_table$true_class <- factor(altered_table$true_class, levels = rev(labels))
expect_rejection(altered_table, "factor levels", "Reject reversed factor class order")
altered_table <- fixture_table; altered_table[[7]][1] <- NA_real_
expect_rejection(altered_table, "missing, NaN or infinite", "Reject missing probability")
altered_table <- fixture_table; altered_table[[7]][1] <- Inf
expect_rejection(altered_table, "missing, NaN or infinite", "Reject infinite probability")
altered_table <- fixture_table; altered_table[[7]][1] <- NaN
expect_rejection(altered_table, "missing, NaN or infinite", "Reject NaN probability")
altered_table <- fixture_table; altered_table[[7]][1] <- -.1
expect_rejection(altered_table, "[0,1]", "Reject negative probability")
altered_table <- fixture_table; altered_table[[7]][1] <- 1.1
expect_rejection(altered_table, "[0,1]", "Reject probability above one")
altered_table <- fixture_table; altered_table[[7]][1] <- .7
expect_rejection(altered_table, "row sums", "Reject non-unit probability row sum")
altered_table <- fixture_table; altered_table[[7]] <- as.character(altered_table[[7]])
expect_rejection(altered_table, "must be numeric", "Reject character probability")
altered_table <- fixture_table[, c(1:6, 8, 7, 9:108)]
expect_rejection(altered_table, "Column names/order", "Reject swapped probability columns")
expect_rejection(fixture_table[, -108], "Column names/order", "Reject missing probability column")
altered_table <- fixture_table; altered_table$extra <- 1
expect_rejection(altered_table, "Column names/order", "Reject unexpected extra column")
altered_table <- fixture_table; names(altered_table)[8] <- names(altered_table)[7]
expect_rejection(altered_table, "Duplicate input column", "Reject duplicate column names")
altered_table <- fixture_table; altered_table$predicted_class[1] <- labels[2]
expect_rejection(altered_table, "first maximum", "Reject inconsistent argmax prediction")
altered_table <- make_fixture(1, matrix(1 / 102, 1, 102)); altered_table$predicted_class <- labels[2]
expect_rejection(altered_table, "first maximum", "Reject inconsistent tied prediction")
altered_table <- fixture_table; altered_table$model[1] <- "another"
expect_rejection(altered_table, "one model", "Reject pooled models")
altered_table <- fixture_table; altered_table$split[1] <- "train"
expect_rejection(altered_table, "one split", "Reject pooled splits")
altered_table <- fixture_table; altered_table$feature_set[1] <- "archived_context"
expect_rejection(altered_table, "one feature_set", "Reject pooled feature sets")
altered_table <- fixture_table; altered_table$feature_set <- "unknown"
expect_rejection(altered_table, "feature_set must", "Reject unsupported feature set")
altered_table <- fixture_table; altered_table$split <- "2024"
expect_rejection(altered_table, "split must", "Reject unsupported split label")
altered_table <- fixture_table; altered_table$split <- "test"
expect_rejection(altered_table, "Test evaluation is locked", "Test split rejected by default; no test evaluation performed")
expect_rejection(fixture_table[0, ], "nonempty", "Reject empty predictions")
expect_rejection(fixture_table, "expected_ids exactly", "Reject reordered cohort", expected_ids = rev(fixture_table$rdt_id))
expect_rejection(fixture_table[-1, ], "expected_ids exactly", "Reject incomplete cohort", expected_ids = fixture_table$rdt_id)
expect_rejection(fixture_table, "expected_true_class", "Reject mismatched reference labels",
                 expected_true_class = rev(fixture_table$true_class))
expect_rejection(fixture_table, "probability_tolerance", "Reject invalid tolerance", probability_tolerance = NA_real_)
expect_rejection(fixture_table, "allow_test", "Reject invalid test-unlock argument", allow_test = NA)
check(identical(hashes_before, tools::md5sum(protected_files)), "Clean dataset, Step 01 and Step 02 unchanged")


##### 5. Save the checks and the synthetic metrics #####

output_folder <- "moddeling/07_evaluatie/output"
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)
write.csv(data.frame(check = checks, result = "PASS"), file.path(output_folder, "synthetic_validation_checks.csv"),
          row.names = FALSE)
write.csv(result$summary, file.path(output_folder, "synthetic_metrics.csv"), row.names = FALSE)
write.csv(result$per_class, file.path(output_folder, "synthetic_per_class.csv"), row.names = FALSE, na = "NA")
write.csv(as.data.frame.matrix(result$confusion_matrix), file.path(output_folder, "synthetic_confusion_matrix.csv"),
          row.names = TRUE)
write.csv(result$ordinal_summary, file.path(output_folder, "synthetic_ordinal_summary.csv"), row.names = FALSE, na = "NA")
writeLines(c("# Synthetic evaluator verification", "", paste(length(checks), "checks passed."),
 "All metrics are from artificial predictions, not model results. No real outcomes were evaluated.",
 "2025 test evaluation was not run. Protected input hashes are unchanged.",
 paste("Class table MD5:", result$settings$classes_md5), "", capture.output(sessionInfo())),
 file.path(output_folder, "verification_report.md"))
cat(length(checks), "synthetic checks passed.\n")
print(result$summary)
