##### Step 13: survival model trained on 2017-2023 only #####
# Check of the structural change in the registration around 2017: the
# survival model is trained on 2017-2023 only, with the settings already
# chosen on the forward folds 2022 and 2023 (no new tuning). Its time-only
# version is the chosen time-only model of the final test (Step 09).
# Sourced by run_survival.R. It overwrites two files that are frozen for the
# 2025 test (Step 09, frozen_manifest.csv): run it only in a separate copy.

source("moddeling/13_survival/survival.R")
output_folder <- "moddeling/13_survival/output"
selected_settings <- read.csv(file.path(output_folder, "selected_settings.csv"))
candidate_grid <- read.csv(file.path(output_folder, "candidate_grid.csv"))

recent_data <- prepare_data(
  train_years = 2017:2023,
  include_retrospective_cause = TRUE,
  include_test_outcomes = FALSE
)
# The 2025 outcomes must stay locked.
stopifnot(all(is.na(recent_data$test$y)), all(is.na(recent_data$test$duration_minutes)))

for (feature_set in c("time_only", "archived_context")) {
  message("Recent-period survival sensitivity: ", feature_set)
  chosen_candidate <- selected_settings$candidate[selected_settings$feature_set == feature_set]
  setting <- candidate_grid[candidate_grid$candidate == chosen_candidate, ]

  model <- fit_survival(
    recent_data$train$X[[feature_set]],
    recent_data$train$y,
    recent_data$class_levels,
    setting
  )
  model$fit_ids <- recent_data$train$ids
  model$dataset_md5 <- recent_data$audit$dataset_md5
  model$classes_md5 <- recent_data$audit$classes_md5
  model$feature_set <- feature_set
  model$package_version <- as.character(packageVersion("xgboost"))

  probabilities <- predict_survival(model, recent_data$validation$X[[feature_set]])
  prediction_table <- tree_prediction_table(
    recent_data, probabilities, feature_set, "discrete_time_hazard_since2017"
  )
  evaluate_predictions(
    prediction_table,
    expected_ids = recent_data$validation$ids,
    expected_true_class = recent_data$validation$y
  )

  write_gzip_csv(
    prediction_table,
    file.path(output_folder, paste0(feature_set, "_since2017_validation_predictions.csv.gz"))
  )
  model_path <- file.path(output_folder, "models", paste0(feature_set, "_since2017.rds"))
  saveRDS(model, model_path)

  reloaded_probabilities <- predict_survival(
    readRDS(model_path),
    recent_data$validation$X[[feature_set]][1:10, ]
  )
  stopifnot(max(abs(probabilities[1:10, ] - reloaded_probabilities)) < 1e-10)

  write.csv(
    data.frame(rdt_id = recent_data$train$ids),
    file.path(output_folder, paste0(feature_set, "_since2017_fit_ids.csv")),
    row.names = FALSE
  )
  rm(model, probabilities, prediction_table)
  gc(FALSE)
}
