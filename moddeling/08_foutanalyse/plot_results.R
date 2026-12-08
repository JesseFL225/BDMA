##### Step 08: figures of the model comparison #####
# Draws the figures of Step 08 from the saved outputs; no model is fitted and
# no outcome is read. All values are validation results (2024).
# Sourced at the end of run_error_analysis.R.

output_folder <- "moddeling/08_foutanalyse/output"
saved_comparison <- read.csv(file.path(output_folder, "validation_comparison.csv"))
saved_importance <- read.csv(file.path(output_folder, "permutation_summary.csv"))
saved_selection <- read.csv(file.path(output_folder, "validation_selection_proposal.csv"))
bar_colours <- c("#54738A", "#9BAAB5", "#268B81", "#D88343")
display_name <- function(key) {
  names_by_key <- c(
    global = "Global baseline", cause = "Cause baseline",
    logistic_time = "Logistic regression", logistic_context = "Logistic regression",
    forest_time = "Random forest", forest_context = "Random forest",
    boosting_time = "Gradient boosting", boosting_context = "Gradient boosting"
  )
  return(names_by_key[key])
}

# Validation log loss per model, one panel per feature set.
png(file.path(output_folder, "validation_model_comparison.png"), 1500, 850, res = 140)
par(mfrow = c(1, 2), mar = c(5, 10, 4, 1), family = "sans")
for (feature_set in c("time_only", "archived_context")) {
  feature_set_rows <- saved_comparison[saved_comparison$feature_set == feature_set, ]
  feature_set_rows <- feature_set_rows[order(feature_set_rows$log_loss, decreasing = TRUE), ]
  bar_positions <- barplot(feature_set_rows$log_loss, horiz = TRUE, names.arg = display_name(feature_set_rows$key),
    las = 1, col = bar_colours[seq_len(nrow(feature_set_rows))], border = NA,
    xlim = c(0, max(feature_set_rows$log_loss) * 1.05),
    xlab = "Multiclass log loss (lower is better)",
    main = if (feature_set == "time_only") "Time-only: 2024" else "Archived context: 2024")
  text(feature_set_rows$log_loss - 0.04, bar_positions, sprintf("%.3f", feature_set_rows$log_loss),
       pos = 2, cex = .8, col = "white", font = 2)
}
dev.off()

# Per model: share of 2024 disruptions with an underestimated, exact or
# overestimated class.
png(file.path(output_folder, "validation_error_direction.png"), 1600, 900, res = 140)
par(mar = c(5, 15, 6, 2))
ordered_rows <- saved_comparison[
  order(saved_comparison$feature_set, saved_comparison$log_loss, decreasing = TRUE),
]
direction_rates <- rbind(
  ordered_rows$underestimation_rate, ordered_rows$accuracy, ordered_rows$overestimation_rate
) * 100
barplot(direction_rates, horiz = TRUE, border = NA, las = 1, col = c("#CE8153", "#2A8B80", "#6E90B5"),
  names.arg = paste(display_name(ordered_rows$key), ifelse(ordered_rows$feature_set == "time_only", "(time)", "(context)")),
  xlab = "Percentage of 2024 validation disruptions", main = "Most errors underestimate the duration class",
  xlim = c(0, 100))
legend("top", inset = c(0, -0.09), xpd = NA, horiz = TRUE, c("Underestimated", "Exact class", "Overestimated"),
  fill = c("#CE8153", "#2A8B80", "#6E90B5"), bty = "n", cex = .8)
dev.off()

# Permutation importance of the feature groups, one panel per feature set.
png(file.path(output_folder, "grouped_permutation_importance.png"), 1600, 850, res = 140)
par(mfrow = c(1, 2), mar = c(5, 11, 4, 2))
for (feature_set in c("time_only", "archived_context")) {
  importance_rows <- saved_importance[saved_importance$feature_set == feature_set, ]
  importance_rows <- importance_rows[order(importance_rows$mean_log_loss_increase), ]
  group_labels <- c(time_of_week = "Hour / weekday / rush", month = "Month",
    route_station_context = "Routes / stations / hubs", cause = "Archived cause")
  axis_upper <- max(.01, importance_rows$mean_log_loss_increase + importance_rows$sd_log_loss_increase)
  axis_lower <- min(0, importance_rows$mean_log_loss_increase - importance_rows$sd_log_loss_increase)
  bar_positions <- barplot(importance_rows$mean_log_loss_increase, horiz = TRUE,
    names.arg = group_labels[importance_rows$group], las = 1,
    col = "#268B81", border = NA, xlim = c(axis_lower * 1.2, axis_upper * 1.2),
    xlab = "Increase in log loss after permutation", main = paste("Best tree:", feature_set))
  segments(importance_rows$mean_log_loss_increase - importance_rows$sd_log_loss_increase, bar_positions,
    importance_rows$mean_log_loss_increase + importance_rows$sd_log_loss_increase, bar_positions)
  abline(v = 0, col = "#444444")
}
dev.off()

# Confusion matrix of the chosen context model on the validation year.
chosen_context <- saved_selection[saved_selection$feature_set == "archived_context", ]
confusion_paths <- c(
  forest_context = "05_random_forest/output/archived_context_confusion_matrix.csv",
  boosting_context = "06_gradient_boosting/output/archived_context_confusion_matrix.csv",
  logistic_context = "04_logistic_regression/output/archived_context_confusion_matrix.csv",
  cause = "03_baselines/output/cause_confusion_matrix.csv")
stopifnot(chosen_context$key %in% names(confusion_paths))
confusion_counts <- as.matrix(read.csv(file.path("moddeling", confusion_paths[[chosen_context$key]]),
  row.names = 1, check.names = FALSE))
png(file.path(output_folder, "selected_context_confusion_matrix.png"), 1300, 1100, res = 140)
par(mar = c(6, 6, 4, 2))
# Each row (true class) is divided by its total, so the colours show shares.
row_shares <- confusion_counts / pmax(rowSums(confusion_counts), 1)
image(0:101, 0:101, t(row_shares), zlim = c(0, 1), col = colorRampPalette(c("#F4F7F8", "#126C67"))(100),
 xlab = "Predicted class index", ylab = "True class index", main = "Validation confusion matrix (row-normalised)")
abline(0, 1, lty = 2, col = "#D88343")
mtext("Colour: within-class fraction, from 0 (light) to 1 (dark).", side = 3, line = .4, cex = .8)
mtext("Class 101 is >=1010 minutes; classes without support are blank.", side = 1, line = 4, cex = .8)
dev.off()
