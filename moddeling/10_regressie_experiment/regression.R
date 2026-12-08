##### Step 10: regression experiment (model and metric functions) #####
# Experiment 1: the same feature variables, but the target variable is the
# duration in minutes (a number) instead of the 102 classes. XGBoost minimises
# the absolute error, so it predicts the conditional median duration.
# Sourced by run_regression.R and run_history_regression.R.

# Use the project's own package folder first, if it exists.
if (dir.exists(".R-library")) .libPaths(c(normalizePath(".R-library"), .libPaths()))
source("moddeling/02_voorbereiding/prepare_data.R")

# true_minutes:      the reported durations.
# predicted_minutes: the predicted durations.
# class_assigner:    function that turns minutes into the 102 classes (Step 01).
regression_metrics <- function(true_minutes, predicted_minutes, class_assigner) {
  stopifnot(
    length(true_minutes) == length(predicted_minutes),
    length(true_minutes) > 0,
    all(is.finite(true_minutes)),
    all(is.finite(predicted_minutes)),
    all(true_minutes >= 0),
    all(predicted_minutes >= 0)
  )
  error <- predicted_minutes - true_minutes
  metrics <- data.frame(
    n = length(true_minutes),
    mae_minutes = mean(abs(error)),
    median_absolute_error_minutes = median(abs(error)),
    rmse_minutes = sqrt(mean(error^2)),
    within_10_pct = 100 * mean(abs(error) <= 10),
    within_20_pct = 100 * mean(abs(error) <= 20),
    exact_class_pct = 100 * mean(class_assigner(true_minutes) == class_assigner(predicted_minutes)),
    underestimation_pct = 100 * mean(error < 0),
    mean_signed_error_minutes = mean(error)
  )
  return(metrics)
}

# feature_matrix:   one row per disruption, one column per feature variable.
# duration_minutes: the target variable.
# settings:         one row of the grid (max_depth, nrounds).
fit_duration_regression <- function(feature_matrix, duration_minutes, settings) {
  stopifnot(
    is.matrix(feature_matrix),
    nrow(feature_matrix) == length(duration_minutes),
    all(is.finite(feature_matrix)),
    all(is.finite(duration_minutes)),
    all(duration_minutes > 0),
    !is.null(colnames(feature_matrix))
  )
  if (!requireNamespace("xgboost", quietly = TRUE)) stop("Install xgboost first.")

  # Absolute-error objective; the model starts from the training median.
  xgboost_parameters <- list(
    objective = "reg:absoluteerror",
    eval_metric = "mae",
    tree_method = "hist",
    max_depth = settings$max_depth,
    eta = 0.05,
    min_child_weight = 10,
    subsample = 0.8,
    colsample_bytree = 0.8,
    lambda = 1,
    base_score = median(duration_minutes),
    nthread = 2L,
    seed = 42L
  )
  training_data <- xgboost::xgb.DMatrix(feature_matrix, label = duration_minutes, nthread = 2L)
  fitted_booster <- xgboost::xgb.train(
    params = xgboost_parameters,
    data = training_data,
    nrounds = settings$nrounds,
    verbose = 0
  )
  model <- list(
    fit = fitted_booster,
    settings = settings,
    params = xgboost_parameters,
    feature_columns = colnames(feature_matrix),
    training_median = median(duration_minutes)
  )
  return(model)
}

predict_duration_regression <- function(model, feature_matrix) {
  stopifnot(
    is.matrix(feature_matrix),
    identical(colnames(feature_matrix), model$feature_columns),
    all(is.finite(feature_matrix))
  )
  predicted_minutes <- as.numeric(predict(
    model$fit,
    xgboost::xgb.DMatrix(feature_matrix, nthread = 2L)
  ))
  stopifnot(length(predicted_minutes) == nrow(feature_matrix), all(is.finite(predicted_minutes)))
  # A duration cannot be negative; no rounding and no upper limit.
  return(pmax(0, predicted_minutes))
}
