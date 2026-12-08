##### Steps 05 and 06: synthetic checks of the tree models #####
# Checks the random forest and XGBoost functions on a small artificial data
# set, before any real data is used: classes absent from the training data,
# the fixed order of the 102 probability columns, saving and reloading the
# model, refusing wrongly ordered input columns, and the shared evaluator.
# No project outcomes are used. A failed check stops the script.
# Run from the repository root (also called by run_tree_models.R).

source("moddeling/05_random_forest/tree_workflow.R")
source("moddeling/05_random_forest/random_forest.R")
source("moddeling/06_gradient_boosting/gradient_boosting.R")
classes <- evaluation_classes("moddeling/01_target/output/classes.csv")

# Only classes 2, 21 and 102 occur, so 99 of the 102 classes are absent.
set.seed(42)
feature_matrix <- matrix(rnorm(240), ncol = 3, dimnames = list(NULL, c("a", "b", "c")))
class_labels <- classes$label[ifelse(
  feature_matrix[, 1] < -0.5, 2L,
  ifelse(feature_matrix[, 1] > 0.5, 102L, 21L)
)]

forest_model <- fit_forest(
  feature_matrix, class_labels, classes$label,
  data.frame(candidate = "test", mtry_rule = "sqrt", min_node_size = 5L),
  num_trees = 15L
)
boosting_model <- fit_boosting(
  feature_matrix, class_labels, classes$label,
  data.frame(candidate = "test", max_depth = 2L, eta = 0.2, nrounds = 8L)
)

for (model_type in c("forest", "boosting")) {
  model <- if (model_type == "forest") forest_model else boosting_model
  predict_function <- if (model_type == "forest") predict_forest else predict_boosting
  probabilities <- predict_function(model, feature_matrix)

  stopifnot(
    identical(colnames(probabilities), classes$label),
    all(probabilities > 0),
    all(is.finite(probabilities)),
    all(abs(rowSums(probabilities) - 1) < 1e-10),
    sum(model$training_counts == 0) == 99L
  )

  temporary_path <- tempfile(fileext = ".rds")
  saveRDS(model, temporary_path)
  stopifnot(isTRUE(all.equal(
    probabilities, predict_function(readRDS(temporary_path), feature_matrix), tolerance = 1e-10
  )))
  unlink(temporary_path)

  rejected <- try(predict_function(model, feature_matrix[, 3:1]), silent = TRUE)
  stopifnot(inherits(rejected, "try-error"))

  true_classes <- rep(classes$label[1], nrow(feature_matrix))
  fixture <- list(
    validation = list(ids = as.character(seq_len(nrow(feature_matrix))), y = true_classes),
    class_levels = classes$label,
    probability_columns = paste0("p_", classes$label)
  )
  prediction_table <- tree_prediction_table(fixture, probabilities, "time_only", model_type)
  evaluation <- evaluate_predictions(
    prediction_table,
    expected_ids = fixture$validation$ids,
    expected_true_class = true_classes
  )
  stopifnot(is.finite(evaluation$summary$log_loss))
}
cat(paste0("Synthetic forest/boosting checks passed: absent/nonadjacent classes, fixed ",
           "probability order, serialization, input rejection and shared evaluation.\n"))
