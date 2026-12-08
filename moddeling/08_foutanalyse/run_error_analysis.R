##### Step 08: model comparison and error analysis (validation 2024) #####
# Compares the eight saved validation prediction tables of Steps 03-06, and
# analyses the errors: per subgroup (cause group, month, season, rush hour,
# route), per class, a day bootstrap of the chosen models and grouped
# permutation importance of the best tree model. No test labels are read.
# Run after Steps 05 and 06, from the repository root:
#   Rscript moddeling/08_foutanalyse/run_error_analysis.R
# Writes moddeling/08_foutanalyse/output/.


##### 1. Setup #####

source("moddeling/05_random_forest/tree_workflow.R")
source("moddeling/05_random_forest/random_forest.R")
source("moddeling/06_gradient_boosting/gradient_boosting.R")
# install.packages(c("ranger", "xgboost"))
library(ranger)
library(xgboost)
set.seed(42)

# Files this step must not change: the data and Steps 01-04 and 07.
protected_files <- protected_modelling_files()
hashes_before <- tools::md5sum(protected_files)
output_folder <- "moddeling/08_foutanalyse/output"
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)
prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)
stopifnot(all(is.na(prepared$test$y)), all(is.na(prepared$test$duration_minutes)))


##### 2. Evaluate the eight saved validation prediction tables #####

prediction_sources <- data.frame(
  key = c("global", "cause", "logistic_time", "logistic_context",
          "forest_time", "forest_context", "boosting_time", "boosting_context"),
  path = c("03_baselines/output/global", "03_baselines/output/cause",
           "04_logistic_regression/output/time_only", "04_logistic_regression/output/archived_context",
           "05_random_forest/output/time_only", "05_random_forest/output/archived_context",
           "06_gradient_boosting/output/time_only", "06_gradient_boosting/output/archived_context")
)
evaluations <- list()
for (source_row in seq_len(nrow(prediction_sources))) {
  prediction_table <- read.csv(
    paste0("moddeling/", prediction_sources$path[source_row], "_validation_predictions.csv.gz"),
    check.names = FALSE
  )
  evaluations[[prediction_sources$key[source_row]]] <- evaluate_predictions(
    prediction_table,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )
}
comparison <- do.call(rbind, lapply(names(evaluations), function(key) {
  return(cbind(key = key, evaluations[[key]]$summary))
}))
rownames(comparison) <- NULL
comparison <- comparison[order(comparison$feature_set, comparison$log_loss), ]
write.csv(comparison, file.path(output_folder, "validation_comparison.csv"), row.names = FALSE)


##### 3. Errors per subgroup #####

clean_path <- "data/disruptions_2011_2025_clean.csv"
header <- names(read.csv(clean_path, nrows = 0))
column_classes <- setNames(rep("NULL", length(header)), header)
column_classes[c("rdt_id", "start_time", "cause_group", "rdt_lines_id")] <- "character"
metadata <- read.csv(clean_path, colClasses = column_classes, na.strings = c("", "NA"))
metadata <- metadata[match(prepared$validation$ids, metadata$rdt_id), ]
stopifnot(identical(metadata$rdt_id, prepared$validation$ids))

start_times <- parse_utc(metadata$start_time)
month <- as.integer(format(start_times, "%m", tz = "Europe/Amsterdam"))
hour <- as.integer(format(start_times, "%H", tz = "Europe/Amsterdam"))
weekday <- as.integer(format(start_times, "%u", tz = "Europe/Amsterdam"))
metadata$date <- as.character(as.Date(format(start_times, "%Y-%m-%d", tz = "Europe/Amsterdam")))
metadata$month <- sprintf("%02d", month)
metadata$season <- c("winter", "winter", "spring", "spring", "spring", "summer",
                     "summer", "summer", "autumn", "autumn", "autumn", "winter")[month]
metadata$rush_hour <- ifelse(
  weekday <= 5 & ((hour >= 7 & hour < 9) | (hour >= 16 & hour < 19)), "rush", "off_peak"
)
metadata$cause_group[is.na(metadata$cause_group)] <- "unknown"
routes <- list_tokens(metadata$rdt_lines_id)

# The direction compares the predicted class with the true class: "under"
# means the predicted class is shorter than the true class.
group_metrics <- function(evaluation, in_group, group_type, group_value) {
  group_rows <- evaluation$per_observation[in_group, ]
  metrics <- data.frame(
    model = evaluation$summary$model,
    feature_set = evaluation$summary$feature_set,
    group_type = group_type,
    group = group_value,
    n = nrow(group_rows),
    exact_count = sum(group_rows$direction == "exact"),
    under_count = sum(group_rows$direction == "under"),
    over_count = sum(group_rows$direction == "over"),
    accuracy = mean(group_rows$direction == "exact"),
    under_rate = mean(group_rows$direction == "under"),
    over_rate = mean(group_rows$direction == "over"),
    within_one_class_pct = 100 * mean(group_rows$within_one_class),
    log_loss = mean(group_rows$log_loss),
    small_group = nrow(group_rows) < 50L
  )
  return(metrics)
}

subgroups <- data.frame()
for (key in names(evaluations)) {
  evaluation <- evaluations[[key]]
  for (group_type in c("cause_group", "month", "season", "rush_hour")) {
    for (group_value in sort(unique(metadata[[group_type]]))) {
      subgroups <- rbind(
        subgroups,
        group_metrics(evaluation, metadata[[group_type]] == group_value, group_type, group_value)
      )
    }
  }
  # The 20 routes are fixed by their training frequency, never by validation errors.
  for (route_id in prepared$preprocessing$archived_context$top_routes) {
    on_route <- vapply(routes, function(disruption_routes) route_id %in% disruption_routes, logical(1))
    if (any(on_route)) {
      subgroups <- rbind(subgroups, group_metrics(evaluation, on_route, "route_id", route_id))
    }
  }
}
write.csv(subgroups, file.path(output_folder, "subgroup_errors.csv"), row.names = FALSE)

per_class_errors <- do.call(rbind, lapply(names(evaluations), function(key) {
  evaluation <- evaluations[[key]]
  return(cbind(
    model = evaluation$summary$model,
    feature_set = evaluation$summary$feature_set,
    evaluation$per_class
  ))
}))
write.csv(per_class_errors, file.path(output_folder, "errors_per_class.csv"), row.names = FALSE)
ordinal_errors <- do.call(rbind, lapply(names(evaluations), function(key) {
  evaluation <- evaluations[[key]]
  return(cbind(
    model = evaluation$summary$model,
    feature_set = evaluation$summary$feature_set,
    evaluation$ordinal_summary
  ))
}))
write.csv(ordinal_errors, file.path(output_folder, "ordinal_comparison.csv"), row.names = FALSE)


##### 4. Chosen models against the others: resample whole days #####

# Whole calendar days are resampled, not single disruptions, because
# disruptions on the same day are not independent. This describes the
# validation uncertainty after selection; it is not an unbiased test interval.
bootstrap <- data.frame()
selected <- do.call(rbind, lapply(c("time_only", "archived_context"), function(feature_set) {
  feature_set_rows <- comparison[comparison$feature_set == feature_set, ]
  return(feature_set_rows[which.min(feature_set_rows$log_loss), ])
}))
for (selected_row in seq_len(nrow(selected))) {
  selected_model <- selected[selected_row, ]
  comparators <- comparison$key[
    comparison$feature_set == selected_model$feature_set & comparison$key != selected_model$key
  ]
  for (comparator in comparators) {
    difference <- evaluations[[selected_model$key]]$per_observation$log_loss -
      evaluations[[comparator]]$per_observation$log_loss
    daily_sums <- tapply(difference, metadata$date, sum)
    daily_counts <- table(factor(metadata$date, levels = names(daily_sums)))
    set.seed(42)
    resampled_means <- replicate(500, {
      sampled_days <- sample.int(length(daily_sums), length(daily_sums), replace = TRUE)
      sum(daily_sums[sampled_days]) / sum(daily_counts[sampled_days])
    })
    bootstrap <- rbind(bootstrap, data.frame(
      feature_set = selected_model$feature_set,
      selected = selected_model$key,
      comparator = comparator,
      log_loss_difference = mean(difference),
      lower_95 = unname(quantile(resampled_means, .025)),
      upper_95 = unname(quantile(resampled_means, .975)),
      days = length(daily_sums),
      replicates = 500L
    ))
  }
}
write.csv(selected, file.path(output_folder, "validation_selection_proposal.csv"), row.names = FALSE)
write.csv(bootstrap, file.path(output_folder, "paired_day_bootstrap.csv"), row.names = FALSE)


##### 5. Grouped permutation importance of the best tree model #####

# For the best tree model per feature set: shuffle one group of feature
# columns at a time (all columns of a group together, so the one-hot coding
# stays consistent) and measure how much the log loss rises. The 2000
# disruptions are drawn at random by row number, not by their errors.
permutation_importance <- data.frame()
for (feature_set in c("time_only", "archived_context")) {
  tree_models <- comparison[comparison$feature_set == feature_set & grepl("forest|boosting", comparison$key), ]
  best_tree <- tree_models[which.min(tree_models$log_loss), ]
  is_forest <- grepl("forest", best_tree$key)
  model_folder <- if (is_forest) "05_random_forest" else "06_gradient_boosting"
  predict_function <- if (is_forest) predict_forest else predict_boosting
  model <- readRDS(file.path("moddeling", model_folder, "output", "models", paste0(feature_set, ".rds")))
  stopifnot(
    identical(model$dataset_md5, prepared$audit$dataset_md5),
    identical(model$classes_md5, prepared$audit$classes_md5),
    identical(model$fit_ids, prepared$train$ids)
  )

  set.seed(42)
  sample_rows <- sort(sample.int(
    length(prepared$validation$ids), min(2000L, length(prepared$validation$ids))
  ))
  sample_features <- prepared$validation$X[[feature_set]][sample_rows, , drop = FALSE]
  true_class_number <- prepared$validation$class_id[sample_rows] + 1L
  mean_log_loss <- function(probabilities) {
    return(mean(-log(probabilities[cbind(seq_len(nrow(probabilities)), true_class_number)])))
  }
  baseline_log_loss <- mean_log_loss(predict_function(model, sample_features))

  column_names <- colnames(sample_features)
  feature_groups <- list(
    time_of_week = which(grepl("^hour_|^weekday_|^weekend$|^rush_hour$", column_names)),
    month = which(grepl("^month_", column_names)),
    route_station_context = which(grepl("^route_|^routes_|^station_|^stations_|^hub_", column_names)),
    cause = which(grepl("^cause_group_|^cause_missing$", column_names))
  )
  feature_groups <- feature_groups[lengths(feature_groups) > 0]
  stopifnot(setequal(unlist(feature_groups), seq_len(ncol(sample_features))))

  for (group_name in names(feature_groups)) for (repeat_id in 1:3) {
    set.seed(42 + repeat_id)
    permuted_features <- sample_features
    shuffled_rows <- sample.int(nrow(sample_features))
    permuted_features[, feature_groups[[group_name]]] <-
      sample_features[shuffled_rows, feature_groups[[group_name]], drop = FALSE]
    permuted_log_loss <- mean_log_loss(predict_function(model, permuted_features))
    permutation_importance <- rbind(permutation_importance, data.frame(
      model = best_tree$model,
      feature_set = feature_set,
      group = group_name,
      repeat_id = repeat_id,
      n = nrow(sample_features),
      baseline_log_loss = baseline_log_loss,
      permuted_log_loss = permuted_log_loss,
      log_loss_increase = permuted_log_loss - baseline_log_loss
    ))
  }
  rm(model)
  gc(FALSE)
}
write.csv(permutation_importance, file.path(output_folder, "grouped_permutation_importance.csv"), row.names = FALSE)

# Mean and standard deviation of the increase over the three repeats.
importance_summary <- aggregate(
  log_loss_increase ~ model + feature_set + group,
  permutation_importance,
  function(increase) c(mean = mean(increase), sd = sd(increase))
)
importance_summary <- cbind(importance_summary[1:3], as.data.frame(importance_summary$log_loss_increase))
names(importance_summary)[4:5] <- c("mean_log_loss_increase", "sd_log_loss_increase")
write.csv(importance_summary, file.path(output_folder, "permutation_summary.csv"), row.names = FALSE)


##### 6. Figures, largest errors and checks #####

source("moddeling/08_foutanalyse/plot_results.R")

# The 20 validation disruptions with the largest log loss for the chosen context model.
selected_context_model <- selected[selected$feature_set == "archived_context", ]
selected_evaluation <- evaluations[[selected_context_model$key]]
largest_losses <- selected_evaluation$per_observation[
  order(-selected_evaluation$per_observation$log_loss),
][1:20, ]
write.csv(largest_losses, file.path(output_folder, "largest_validation_losses.csv"), row.names = FALSE)
stopifnot(identical(hashes_before, tools::md5sum(protected_files)))
writeLines(c("# Error-analysis verification", "",
 "All eight prediction files passed the unchanged shared evaluator with identical validation IDs and labels.",
 "2025 labels remain locked. No test model selection or test evaluation performed.",
 "Metadata-only CSV import; source data and Mart-owned steps unchanged.",
 "Subgroup route memberships overlap. Groups under 50 are flagged; no small-group ranking claims.",
 "Paired bootstrap: 500 resamples of observed calendar days, descriptive validation intervals after selection.",
 "Grouped permutation: fixed random 2000-row validation subset, three repeats; no causal interpretation.",
 "Open-ended class is evaluated separately; class offsets are not minute errors.", "",
 paste("Dataset MD5:", prepared$audit$dataset_md5), capture.output(sessionInfo())),
 file.path(output_folder, "verification_report.md"))
print(comparison)
print(bootstrap)
print(importance_summary)
