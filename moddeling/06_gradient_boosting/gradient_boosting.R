##### Step 06: multiclass XGBoost (model functions) #####
# Defines how the gradient-boosting model is fitted and how it predicts the
# probability of each of the 102 duration classes. The shared tree workflow
# (05_random_forest/tree_workflow.R) calls these two functions.
# Sourced by run_gradient_boosting.R, validate_tree_models.R and run_error_analysis.R.

# feature_matrix: one row per disruption, one column per feature variable.
# class_labels:   the duration class of each disruption (one of the 102 labels).
# settings:       one row of the hyperparameter grid (max_depth, eta, nrounds).
fit_boosting <- function(feature_matrix, class_labels, class_levels, settings, seed = 42L) {
  check_tree_input(feature_matrix, class_labels, class_levels)

  # XGBoost numbers the classes 0 to 101. A class that is absent from the
  # training data keeps its number, so the output always has 102 columns.
  zero_based_labels <- match(as.character(class_labels), class_levels) - 1L
  training_data <- xgboost::xgb.DMatrix(feature_matrix, label = zero_based_labels, nthread = 2L)

  # Fixed settings; only max_depth, eta and nrounds come from the tuning grid.
  xgboost_parameters <- list(
    objective = "multi:softprob",
    num_class = length(class_levels),
    eval_metric = "mlogloss",
    tree_method = "hist",
    max_depth = settings$max_depth,
    eta = settings$eta,
    min_child_weight = 5,
    subsample = 0.8,
    colsample_bytree = 0.8,
    lambda = 1,
    nthread = 2L,
    seed = seed
  )
  fitted_booster <- xgboost::xgb.train(
    params = xgboost_parameters,
    data = training_data,
    nrounds = settings$nrounds,
    verbose = 0
  )

  # Everything needed to predict later and to check what the model was fitted on.
  model <- list(
    fit = fitted_booster,
    class_levels = class_levels,
    feature_columns = colnames(feature_matrix),
    training_counts = tabulate(zero_based_labels + 1L, nbins = length(class_levels)),
    settings = settings,
    params = xgboost_parameters,
    seed = seed,
    probability_floor = 1e-15
  )
  return(model)
}

predict_boosting <- function(model, feature_matrix) {
  check_tree_prediction_input(model, feature_matrix)
  prediction_data <- xgboost::xgb.DMatrix(feature_matrix, nthread = 2L)
  raw_probabilities <- predict(model$fit, prediction_data)

  # Some xgboost versions return all probabilities as one long vector: turn it
  # into a matrix with one row per disruption and one column per class.
  if (is.null(dim(raw_probabilities))) {
    raw_probabilities <- matrix(raw_probabilities, nrow = nrow(feature_matrix), byrow = TRUE)
  }
  stopifnot(
    identical(dim(raw_probabilities), c(nrow(feature_matrix), length(model$class_levels))),
    all(is.finite(raw_probabilities)),
    all(raw_probabilities >= 0),
    all(abs(rowSums(raw_probabilities) - 1) < 1e-5)
  )

  # Same fixed lower bound as Step 04 (1e-15), so that no class gets
  # probability zero; then rescale every row so it sums to 1.
  probabilities <- pmax(raw_probabilities, model$probability_floor)
  probabilities <- probabilities / rowSums(probabilities)
  colnames(probabilities) <- model$class_levels
  return(probabilities)
}
