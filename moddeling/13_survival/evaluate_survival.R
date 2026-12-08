##### Step 13: common diagnostics of all saved validation predictions #####
# For the twelve saved prediction tables (six model families times two
# feature sets) on the validation set 2024: log loss, ranked probability
# score (RPS), the central 80% interval, probabilities of ending before 30,
# 60 and 120 minutes, calibration, a day bootstrap of the survival models and
# errors per cause group and month. No 2025 outcomes are read.
# Sourced by run_survival.R; can also be run on its own from the repository root.

source("moddeling/05_random_forest/tree_workflow.R")
output_folder <- "moddeling/13_survival/output"


##### 1. Validation data and the saved prediction files #####

prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)
stopifnot(all(is.na(prepared$test$y)), all(is.na(prepared$test$duration_minutes)))
prediction_sources <- data.frame(
  key = c("global", "cause", "logistic_time", "logistic_context",
          "forest_time", "forest_context", "boosting_time", "boosting_context",
          "survival_time", "survival_context", "survival_recent_time", "survival_recent_context"),
  path = c("03_baselines/output/global", "03_baselines/output/cause",
           "04_logistic_regression/output/time_only", "04_logistic_regression/output/archived_context",
           "05_random_forest/output/time_only", "05_random_forest/output/archived_context",
           "06_gradient_boosting/output/time_only", "06_gradient_boosting/output/archived_context",
           "13_survival/output/time_only", "13_survival/output/archived_context",
           "13_survival/output/time_only_since2017", "13_survival/output/archived_context_since2017")
)

# The observed class as a number from 1 to 102, and as a cumulative 0/1 row
# (1 from the observed class onwards), needed for the RPS.
true_class_number <- prepared$validation$class_id + 1L
true_cumulative <- outer(true_class_number, 1:101, `<=`) * 1
local_dates <- format(
  parse_utc(prepared$validation$metadata$start_time), "%Y-%m-%d", tz = "Europe/Amsterdam"
)


##### 2. Diagnostics per model #####

model_summary <- calibration_bins <- threshold_results <- interval_rows <- data.frame()
evaluations <- list()
for (source_row in seq_len(nrow(prediction_sources))) {
  key <- prediction_sources$key[source_row]
  prediction_table <- read.csv(
    paste0("moddeling/", prediction_sources$path[source_row], "_validation_predictions.csv.gz"),
    check.names = FALSE
  )
  evaluation <- evaluate_predictions(
    prediction_table,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )

  probabilities <- as.matrix(prediction_table[prepared$probability_columns])
  cumulative_probabilities <- t(apply(probabilities, 1, cumsum))
  cumulative_probabilities[, 102] <- 1
  rps_per_disruption <- rowMeans((cumulative_probabilities[, 1:101] - true_cumulative)^2)

  interval_lower_class <- apply(cumulative_probabilities, 1, function(cumulative_row) {
    which(cumulative_row >= .1)[1]
  })
  interval_upper_class <- apply(cumulative_probabilities, 1, function(cumulative_row) {
    which(cumulative_row >= .9)[1]
  })
  interval_width_minutes <- prepared$classes$upper_exclusive_minutes[interval_upper_class] -
    prepared$classes$lower_inclusive_minutes[interval_lower_class]
  interval_covers_outcome <- true_class_number >= interval_lower_class &
    true_class_number <= interval_upper_class
  model_summary <- rbind(model_summary, cbind(
    key = key,
    evaluation$summary,
    rps = mean(rps_per_disruption),
    central80_class_coverage = mean(interval_covers_outcome),
    mean_interval_class_count = mean(interval_upper_class - interval_lower_class + 1L),
    finite_interval_fraction = mean(is.finite(interval_width_minutes)),
    mean_finite_interval_width_minutes = if (any(is.finite(interval_width_minutes))) {
      mean(interval_width_minutes[is.finite(interval_width_minutes)])
    } else {
      NA_real_
    }
  ))
  interval_rows <- rbind(interval_rows, data.frame(
    key = key,
    rdt_id = prediction_table$rdt_id,
    lower_class = interval_lower_class - 1L,
    upper_class = interval_upper_class - 1L,
    lower_minutes = prepared$classes$lower_inclusive_minutes[interval_lower_class],
    upper_minutes_exclusive = prepared$classes$upper_exclusive_minutes[interval_upper_class],
    covered = interval_covers_outcome
  ))

  for (minutes_limit in c(30L, 60L, 120L)) {
    # The classes are half-open [0, 10), [10, 20), ..., so the cumulative
    # probability gives P(duration < limit), not P(duration <= limit).
    probability_ends_before <- cumulative_probabilities[, minutes_limit / 10L]
    ended_before <- as.integer(prepared$validation$duration_minutes < minutes_limit)
    threshold_results <- rbind(threshold_results, data.frame(
      key = key,
      threshold_minutes_exclusive = minutes_limit,
      n = length(probability_ends_before),
      predicted_rate = mean(probability_ends_before),
      observed_rate = mean(ended_before),
      brier_score = mean((probability_ends_before - ended_before)^2)
    ))
    # Calibration: group the predictions in bins of 0.1 and compare the mean
    # predicted probability with the observed share in each bin.
    probability_bin <- pmin(9L, floor(probability_ends_before * 10))
    for (bin_value in sort(unique(probability_bin))) {
      in_bin <- probability_bin == bin_value
      calibration_bins <- rbind(calibration_bins, data.frame(
        key = key,
        threshold_minutes_exclusive = minutes_limit,
        probability_bin_lower = bin_value / 10,
        n = sum(in_bin),
        mean_probability = mean(probability_ends_before[in_bin]),
        observed_fraction = mean(ended_before[in_bin]),
        small_bin = sum(in_bin) < 50
      ))
    }
  }
  evaluations[[key]] <- list(
    loss = evaluation$per_observation$log_loss,
    rps = rps_per_disruption,
    feature_set = as.character(evaluation$summary$feature_set),
    predicted = match(prediction_table$predicted_class, prepared$class_levels)
  )
}
model_summary <- model_summary[order(model_summary$feature_set, model_summary$log_loss), ]
write.csv(model_summary, file.path(output_folder, "all_model_comparison.csv"), row.names = FALSE)
write.csv(threshold_results, file.path(output_folder, "operational_thresholds.csv"), row.names = FALSE)
write.csv(calibration_bins, file.path(output_folder, "calibration_bins.csv"), row.names = FALSE)
write_gzip_csv(interval_rows, file.path(output_folder, "central80_intervals.csv.gz"))


##### 3. Survival models against the forest: resample whole days #####

# Describes the uncertainty after development and selection; this is not a
# new confirmatory test and not a correction for multiple comparisons.
bootstrap_results <- data.frame()
for (key in prediction_sources$key[grepl("survival", prediction_sources$key)]) {
  comparator <- if (evaluations[[key]]$feature_set == "time_only") "forest_time" else "forest_context"
  for (metric in c("loss", "rps")) {
    difference <- evaluations[[key]][[metric]] - evaluations[[comparator]][[metric]]
    daily_sums <- tapply(difference, local_dates, sum)
    daily_counts <- table(factor(local_dates, levels = names(daily_sums)))
    set.seed(42)
    resampled_means <- replicate(500, {
      sampled_days <- sample.int(length(daily_sums), replace = TRUE)
      sum(daily_sums[sampled_days]) / sum(daily_counts[sampled_days])
    })
    bootstrap_results <- rbind(bootstrap_results, data.frame(
      key = key,
      comparator = comparator,
      metric = metric,
      mean_difference = mean(difference),
      lower_95 = unname(quantile(resampled_means, .025)),
      upper_95 = unname(quantile(resampled_means, .975))
    ))
  }
}
write.csv(bootstrap_results, file.path(output_folder, "paired_day_bootstrap.csv"), row.names = FALSE)

# Proposal: the lowest validation log loss per feature set.
proposal <- do.call(rbind, lapply(c("time_only", "archived_context"), function(feature_set) {
  feature_set_rows <- model_summary[model_summary$feature_set == feature_set, ]
  return(feature_set_rows[which.min(feature_set_rows$log_loss), ])
}))
write.csv(proposal, file.path(output_folder, "validation_selection_proposal.csv"), row.names = FALSE)


##### 4. Errors per stored cause group and per local month #####

# Read only rdt_id and cause_group from the clean data.
clean_path <- "data/disruptions_2011_2025_clean.csv"
header <- names(read.csv(clean_path, nrows = 0))
column_classes <- setNames(rep("NULL", length(header)), header)
column_classes[c("rdt_id", "cause_group")] <- "character"
metadata <- read.csv(clean_path, colClasses = column_classes)
metadata <- metadata[match(prepared$validation$ids, metadata$rdt_id), ]
stopifnot(identical(as.character(metadata$rdt_id), prepared$validation$ids))
metadata$cause_group[is.na(metadata$cause_group) | metadata$cause_group == ""] <- "unknown"
metadata$month <- substr(local_dates, 1, 7)
group_errors <- data.frame()
for (key in c("forest_context", "survival_context", "survival_recent_context")) {
  for (group_type in c("cause_group", "month")) for (group_value in sort(unique(metadata[[group_type]]))) {
    in_group <- metadata[[group_type]] == group_value
    model_errors <- evaluations[[key]]
    group_errors <- rbind(group_errors, data.frame(
      key = key,
      group_type = group_type,
      group = group_value,
      n = sum(in_group),
      small_group = sum(in_group) < 50,
      log_loss = mean(model_errors$loss[in_group]),
      rps = mean(model_errors$rps[in_group]),
      exact_accuracy = mean(model_errors$predicted[in_group] == true_class_number[in_group])
    ))
  }
}
write.csv(group_errors, file.path(output_folder, "subgroup_errors.csv"), row.names = FALSE)


##### 5. Figure: log loss of the context models and calibration at 60 minutes #####

png(file.path(output_folder, "probability_diagnostics.png"), width = 1600, height = 750, res = 140, bg = "white")
par(mfrow = c(1, 2), mar = c(5, 9, 3, 1))
context_summary <- model_summary[model_summary$feature_set == "archived_context", ]
model_labels <- c(
  forest_context = "Random forest", survival_recent_context = "Survival: 2017 onward",
  survival_context = "Survival: all years", cause = "Cause baseline",
  logistic_context = "Logistic regression", boosting_context = "Multiclass boosting"
)
plot(context_summary$log_loss, rev(seq_len(nrow(context_summary))), pch = 19, col = "#3478A5", yaxt = "n",
     ylab = "", xlab = "Log loss (lower is better)", main = "2024: archived context",
     xlim = range(context_summary$log_loss) + c(-.004, .004))
axis(2, at = rev(seq_len(nrow(context_summary))), labels = model_labels[context_summary$key], las = 1, cex.axis = .8)
par(mar = c(5, 4, 3, 1))
plot(c(0, 1), c(0, 1), type = "n", xlab = "Predicted probability", ylab = "Observed fraction",
     main = "Ends before 60 minutes", xaxs = "i", yaxs = "i")
abline(0, 1, col = "grey65", lty = 2)
calibration_keys <- c("forest_context", "survival_context", "survival_recent_context")
line_colours <- c("#3478A5", "#C8622B", "#55854A")
for (key_index in seq_along(calibration_keys)) {
  calibration_rows <- calibration_bins[
    calibration_bins$key == calibration_keys[key_index] &
      calibration_bins$threshold_minutes_exclusive == 60,
  ]
  lines(calibration_rows$mean_probability, calibration_rows$observed_fraction, col = line_colours[key_index])
  points(calibration_rows$mean_probability, calibration_rows$observed_fraction,
         col = line_colours[key_index], pch = ifelse(calibration_rows$small_bin, 1, 16))
}
legend("topleft", legend = c(calibration_keys, "Open point: fewer than 50"), col = c(line_colours, "grey40"),
       pch = c(16, 16, 16, 1), cex = .7, bty = "n")
dev.off()


##### 6. Written summary #####

writeLines(c("# Validation selection and uncertainty", "",
 "Development comparison only: 2024 has already informed earlier experiments; 2025 is untouched.",
 "Primary selection: minimum log loss, separately for each feature set. RPS, exact accuracy and calibration are diagnostics.",
 paste("Proposed time-only model:", proposal$key[proposal$feature_set == "time_only"]),
 paste("Proposed archived-context model:", proposal$key[proposal$feature_set == "archived_context"]),
 "", "## Full comparison", "", capture.output(print(model_summary, row.names = FALSE)), "",
 "## Paired day bootstrap", "", capture.output(print(bootstrap_results, row.names = FALSE)), "",
 "Central 80% intervals include entire boundary bins, so discrete coverage can exceed 80% even for a calibrated model.",
 "Finite widths exclude open-ended intervals; interpret alongside finite_interval_fraction. No midpoint for the final class.",
 "These are model-based intervals, not calibrated/conformal guarantees. Calibration is assessed, not fitted on 2024.",
 "Archived causes/locations may be revised. Outcome-selected <=24-hour archive limits generalization.",
 "Survival formulation does not repair selection bias or reconstruct missing censored incidents.",
 "Recent-period sensitivity uses fixed full-history settings and refitted preprocessing; it is not a fully retuned comparison.",
 "All twelve prediction tables passed the unchanged evaluator with identical IDs, classes and labels."),
 file.path(output_folder, "selection_and_uncertainty.md"))
print(model_summary[, c("key", "log_loss", "accuracy", "rps", "central80_class_coverage")])
print(bootstrap_results)
