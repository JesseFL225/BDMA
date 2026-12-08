##### Step 04: multinomial logistic regression with ridge regularization (functions) #####
# Logistic regression extended to the 102 duration classes, with a ridge
# (L2) penalty against overfitting, fitted with glmnet. The shared
# preparation (Step 02) and evaluation (Step 07) stay outside this file.
# glmnet accepts a matrix of class counts as the target variable: one extra
# pseudo-row at the training mean adds one count to every class, so classes
# that are rare or absent in a training fold do not break the fit and no real
# disruption has to be removed.
# Sourced by run_logistic_regression.R and validate_logistic_regression.R.

# feature_matrix: one row per disruption, one column per feature variable.
# class_labels:   the duration class of each disruption.
# lambdas:        the ridge penalties to fit; alpha = 0 means ridge.
fit_multinomial <- function(feature_matrix, class_labels, class_levels, lambdas = c(.1, .01, .001), alpha = 0,
                            pseudo_count = 1, probability_floor = 1e-15) {
  if (!requireNamespace("glmnet", quietly = TRUE)) stop("Install glmnet before running Step 04.")
  if (!is.matrix(feature_matrix) || !is.numeric(feature_matrix) || any(!is.finite(feature_matrix)) ||
      nrow(feature_matrix) != length(class_labels) ||
      is.null(colnames(feature_matrix)) || anyDuplicated(colnames(feature_matrix))) {
    stop("Invalid training matrix/labels.")
  }
  if (length(class_levels) != 102 || anyNA(class_labels) || any(!as.character(class_labels) %in% class_levels)) {
    stop("Invalid fixed class contract.")
  }
  if (any(!is.finite(lambdas)) || any(lambdas <= 0) || anyDuplicated(lambdas) ||
      length(alpha) != 1 || !is.finite(alpha) || alpha < 0 || alpha > 1 ||
      length(pseudo_count) != 1 || !is.finite(pseudo_count) || pseudo_count <= 0 ||
      length(probability_floor) != 1 || !is.finite(probability_floor) || probability_floor <= 0 ||
      probability_floor >= 1 / 102) {
    stop("Invalid regularisation or smoothing parameters.")
  }

  class_numbers <- match(as.character(class_labels), class_levels)
  response_counts <- matrix(0, nrow(feature_matrix) + 1L, length(class_levels), dimnames = list(NULL, class_levels))
  response_counts[cbind(seq_len(nrow(feature_matrix)), class_numbers)] <- 1
  response_counts[nrow(response_counts), ] <- pseudo_count
  mean_features <- colMeans(feature_matrix)
  augmented_features <- rbind(feature_matrix, mean_features)

  glmnet_warnings <- character()
  set.seed(42)
  glmnet_fit <- withCallingHandlers(
    glmnet::glmnet(augmented_features, response_counts, family = "multinomial", alpha = alpha,
      lambda = sort(lambdas, decreasing = TRUE), standardize = FALSE, intercept = TRUE,
      thresh = 1e-7, maxit = 100000, type.multinomial = "ungrouped"),
    warning = function(warning_condition) {
      glmnet_warnings <<- c(glmnet_warnings, conditionMessage(warning_condition))
      invokeRestart("muffleWarning")
    }
  )
  if (glmnet_fit$jerr != 0 || length(glmnet_fit$lambda) != length(lambdas) ||
      !isTRUE(all.equal(as.numeric(glmnet_fit$lambda), sort(lambdas, decreasing = TRUE)))) {
    stop("glmnet did not successfully converge for the complete requested lambda path.")
  }
  if (length(glmnet_warnings)) stop(paste("glmnet warning requires review:", paste(glmnet_warnings, collapse = "; ")))

  model <- list(
    fit = glmnet_fit, class_levels = class_levels, feature_columns = colnames(feature_matrix), alpha = alpha,
    lambdas = glmnet_fit$lambda, n_train = nrow(feature_matrix), training_counts = tabulate(class_numbers, nbins = 102),
    pseudo_count = pseudo_count, mean_features = mean_features, probability_floor = probability_floor,
    convergence_code = glmnet_fit$jerr, passes = glmnet_fit$npasses
  )
  return(model)
}

predict_multinomial <- function(model, feature_matrix, lambda) {
  if (!is.matrix(feature_matrix) || !identical(colnames(feature_matrix), model$feature_columns) ||
      any(!is.finite(feature_matrix))) {
    stop("Prediction features must be finite and match training columns exactly.")
  }
  if (length(lambda) != 1 || !lambda %in% model$lambdas) stop("Use a fitted lambda, without interpolation.")
  glmnet_output <- predict(model$fit, newx = feature_matrix, s = lambda, type = "response")
  if (!identical(dimnames(glmnet_output)[[2]], model$class_levels)) {
    stop("glmnet class order differs from the frozen contract.")
  }
  probabilities <- matrix(glmnet_output[, , 1], nrow = nrow(feature_matrix), ncol = 102,
                          dimnames = list(NULL, model$class_levels))
  if (any(!is.finite(probabilities)) || any(probabilities < 0) || any(rowSums(probabilities) <= 0)) {
    stop("Invalid glmnet probability output.")
  }
  # A fixed numerical lower bound only (1e-15); it is never estimated from held-out labels.
  probabilities <- pmax(probabilities, model$probability_floor)
  return(probabilities / rowSums(probabilities))
}

multinomial_prediction_table <- function(prepared, probabilities, feature_set, model = "multinomial_ridge",
                                         split = "validation") {
  if (split != "validation") stop("Step 04 generates validation/fold predictions only.")
  split_data <- prepared[[split]]
  if (nrow(probabilities) != length(split_data$ids) || !identical(colnames(probabilities), prepared$class_levels)) {
    stop("Prediction alignment mismatch.")
  }
  table_metadata <- data.frame(rdt_id = split_data$ids, split = split, model = model, feature_set = feature_set,
    true_class = as.character(split_data$y),
    predicted_class = prepared$class_levels[max.col(probabilities, ties.method = "first")])
  probability_columns <- as.data.frame(probabilities)
  names(probability_columns) <- prepared$probability_columns
  return(cbind(table_metadata, probability_columns))
}

# Equal weight for each validation year (2022 and 2023); in a tie the
# stronger penalty (larger lambda) is chosen.
select_regularisation <- function(tuning) {
  if (any(!is.finite(tuning$log_loss)) || any(tuning$validation_year >= 2024)) {
    stop("Invalid training-only tuning scores.")
  }
  candidates <- unique(tuning[c("feature_set", "alpha", "lambda")])
  candidate_scores <- lapply(seq_len(nrow(candidates)), function(candidate_row) {
    candidate <- candidates[candidate_row, ]
    candidate_folds <- tuning[tuning$feature_set == candidate$feature_set & tuning$alpha == candidate$alpha &
                                tuning$lambda == candidate$lambda, ]
    if (!identical(sort(candidate_folds$validation_year), c(2022L, 2023L))) {
      stop("Every candidate requires both chronological folds.")
    }
    return(data.frame(candidate, mean_log_loss = mean(candidate_folds$log_loss),
                      sd_log_loss = sd(candidate_folds$log_loss)))
  })
  tuning_summary <- do.call(rbind, candidate_scores)
  selected_settings <- do.call(rbind, lapply(split(tuning_summary, tuning_summary$feature_set), function(feature_set_rows) {
    return(feature_set_rows[order(feature_set_rows$mean_log_loss, -feature_set_rows$lambda, feature_set_rows$alpha), ][1, ])
  }))
  rownames(selected_settings) <- NULL
  return(list(summary = tuning_summary, selected = selected_settings))
}
