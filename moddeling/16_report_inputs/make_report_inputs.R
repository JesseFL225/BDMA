##### Step 16: report inputs, tables and figures from the saved step results #####
# Turns the saved results of Steps 01 to 13 and of the frozen 2025 test
# (Step 09) into tables and figures, in the order of the report sections.
# Three of its figures are in the report: fig5 = Figure 2, fig3 = Figure C1
# and fig4 = Figure D1; full_analysis.R makes the other report tables and
# figures. The figure and table numbers below are this step's own.
# A reader can run it to reproduce every number in them.
#
# What this script does not do:
#   - It fits no model and changes no model choice.
#   - It only reads the saved 2025 predictions of the frozen models. The extra
#     diagnostics computed here (AUC, decision-level rates) are additional
#     evaluation of models that were already frozen, not model selection.
#
# Inputs (all read-only):
#   data/disruptions_2011_2025_clean.csv
#   Data Cleaning/output/yearly_profile.csv
#   moddeling/13_survival/output/all_model_comparison.csv        (validation 2024)
#   moddeling/09_modelkeuze_en_test/output/test_*.csv             (test 2025)
#   moddeling/09_modelkeuze_en_test/output/*_test_predictions.csv.gz
#
# Outputs (moddeling/16_report_inputs/output/):
#   fig1_duration_distribution.png   fig2_yearly_shift.png
#   fig3_validation_comparison.png   fig4_test_gain_over_baseline.png
#   fig5_information_vs_algorithm.png fig6_calibration_60min.png
#   table1_feature_dictionary.csv     table2_cause_groups.csv
#   table3_validation_models.csv      table4_test_results.csv
#   table5_test_decision_level.csv    checks.csv
#
# Run from the repository root:
#   Rscript moddeling/16_report_inputs/make_report_inputs.R
# Base R only. Runs in well under a minute.


##### 1. Setup #####

output_folder <- "moddeling/16_report_inputs/output"
dir.create(output_folder, showWarnings = FALSE, recursive = TRUE)
test_folder <- "moddeling/09_modelkeuze_en_test/output"

# Two categorical colours, checked for colour-vision deficiency and contrast:
# blue = time-only scenario, orange = context scenario. Baselines are drawn as
# hollow markers and models as filled markers, so a reader never needs the
# colour alone to tell them apart.
colour_time_only <- "#2a78d6"
colour_context <- "#eb6834"
text_colour <- "#0b0b0b"   # titles and labels
axis_colour <- "#52514e"   # axes and secondary text
grid_colour <- "#e4e3df"   # light grid lines

# Open a PNG file in the output folder with the shared style.
open_figure <- function(file_name, width = 1800, height = 1050) {
  png(file.path(output_folder, file_name), width = width, height = height, res = 200, bg = "#fcfcfb")
  par(family = "sans", col.axis = axis_colour, col.lab = text_colour, col.main = text_colour, fg = axis_colour,
      cex.main = 1.05, font.main = 2, las = 1, mgp = c(2.4, 0.6, 0), tcl = -0.25)
  return(invisible(NULL))
}

# A number with a fixed number of decimals, for labels.
format_number <- function(value, digits = 4) {
  return(formatC(value, format = "f", digits = digits))
}

# A proportion as a percentage, for labels.
format_percent <- function(proportion, digits = 1) {
  return(paste0(formatC(100 * proportion, format = "f", digits = digits), "%"))
}

# Save a table as a CSV file in the output folder.
save_table <- function(output_table, file_name) {
  write.csv(output_table, file.path(output_folder, file_name), row.names = FALSE)
  return(invisible(NULL))
}

# Every check is stored in one table, written to checks.csv at the end.
checks <- data.frame(check = character(), passed = logical())
add_check <- function(label, ok) {
  checks[nrow(checks) + 1, ] <<- list(label, isTRUE(ok))
  return(invisible(NULL))
}


##### 2. Report section 2, data description: feature dictionary #####

# The models never see the raw columns directly: Step 02 turns them into the
# features below. Duration, end time and statistical cause are never features.
feature_dictionary <- data.frame(
  feature_set = c(rep("time_only (and archived_context)", 5), rep("archived_context only", 7)),
  feature = c("hour_X0 … hour_X23", "weekday_X1 … weekday_X7", "month_X1 … month_X12",
              "weekend", "rush_hour",
              "cause_group_* (incl. __MISSING__, __UNSEEN__)", "cause_missing",
              "route_count", "station_count", "routes_missing / stations_missing",
              "hub_* (5 hubs)", "route_X* (20 routes)"),
  source_column = c("start_time", "start_time", "start_time", "start_time", "start_time",
                    "cause_group", "cause_group / cause_nl", "rdt_lines_id", "rdt_station_codes",
                    "rdt_lines_id / rdt_station_codes", "rdt_station_codes", "rdt_lines_id"),
  meaning = c(
    "Local start hour (Europe/Amsterdam), one-hot",
    "Local weekday, Monday = 1, one-hot",
    "Local month, one-hot",
    "1 if Saturday or Sunday",
    "1 on weekdays 07:00–09:00 and 16:00–19:00",
    "Broad cause category as finally recorded (retrospective), one-hot; categories learned on training",
    "1 if the cause is missing or 'unknown'",
    "Number of affected routes (median-imputed if missing, standardised)",
    "Number of affected stations (median-imputed if missing, standardised)",
    "1 if no route / station information is recorded",
    "1 if Amsterdam C., Utrecht C., Rotterdam C., Schiphol Airport or Den Haag C. is affected",
    "1 if one of the 20 most frequent training routes is affected (multi-hot)"),
  known_at_onset = c(rep("yes", 5), rep("not guaranteed: may be revised after onset", 7)))
save_table(feature_dictionary, "table1_feature_dictionary.csv")


##### 3. Report section 4, descriptive analysis of the clean data #####

clean <- read.csv("data/disruptions_2011_2025_clean.csv", stringsAsFactors = FALSE)
duration <- clean$duration_minutes
add_check("Clean data has 44,248 rows", nrow(clean) == 44248)

# Figure 1: duration distribution in 10-minute bins, shown up to 300 minutes;
# the long tail is summarised in the subtitle. hist() closes the bins on the
# right, (0, 10], (10, 20], ..., so they differ slightly from the target
# classes [0, 10), [10, 20), ... (the report's Figure 1 uses the classes).
open_figure("fig1_duration_distribution.png")
par(mar = c(4.2, 5.2, 3.6, 1), mgp = c(3.4, 0.6, 0))
bin_breaks <- seq(0, 300, by = 10)
shown_durations <- duration[duration < 300]
duration_histogram <- hist(shown_durations, breaks = bin_breaks, plot = FALSE)
plot(NA, xlim = c(0, 300), ylim = c(0, max(duration_histogram$counts) * 1.08), xaxs = "i", yaxs = "i",
     xlab = "Disruption duration (minutes); each bar = one 10-minute target class",
     ylab = "Number of disruptions", axes = FALSE,
     main = "Most disruptions are short, but the tail is long")
abline(h = pretty(c(0, max(duration_histogram$counts))), col = grid_colour, lwd = 1)
rect(duration_histogram$breaks[-length(duration_histogram$breaks)] + 0.6, 0,
     duration_histogram$breaks[-1] - 0.6, duration_histogram$counts, col = colour_time_only, border = NA)
abline(v = 60, col = axis_colour, lty = 2, lwd = 1.5)
text(62, max(duration_histogram$counts) * 1.0, "60 min", adj = 0, col = axis_colour, cex = 0.8)
axis(1, at = seq(0, 300, 30))
axis(2)
mtext(sprintf("Median %d min · %s over 60 min · %s over 300 min (not shown) · %s in the final class (≥ 1010 min)",
              as.integer(median(duration)), format_percent(mean(duration > 60)),
              format_percent(mean(duration >= 300)), format_percent(mean(duration >= 1010), 2)),
      side = 3, line = 0.3, cex = 0.75, col = axis_colour)
dev.off()

# Figure 2: how the data differ by year (two panels, never a dual axis)
yearly <- read.csv("Data Cleaning/output/yearly_profile.csv")
open_figure("fig2_yearly_shift.png", width = 2000, height = 950)
par(mfrow = c(1, 2), mar = c(4, 4.6, 3.4, 1))
# One panel: a yearly value as a line with points; 2011-2016 is shaded.
plot_year_panel <- function(values, y_label, title, y_limits) {
  plot(NA, xlim = range(yearly$year) + c(-0.5, 0.5), ylim = y_limits, xlab = "Start year",
       ylab = y_label, main = title, axes = FALSE)
  abline(h = pretty(y_limits), col = grid_colour)
  rect(2010.5, y_limits[1], 2016.5, y_limits[2], col = "#f1f0ed", border = NA)
  text(2013.5, y_limits[2] * 0.97, "2011–2016", col = axis_colour, cex = 0.75)
  lines(yearly$year, values, col = colour_time_only, lwd = 2)
  points(yearly$year, values, pch = 21, bg = colour_time_only, col = "#fcfcfb", cex = 1.3, lwd = 1.5)
  axis(1, at = seq(2011, 2025, 2))
  axis(2)
  return(invisible(NULL))
}
plot_year_panel(yearly$retained_pct, "% of raw records kept", "Share kept after cleaning", c(0, 100))
plot_year_panel(yearly$median_duration_min, "Median duration (minutes)", "Median duration of kept disruptions",
                c(0, 170))
dev.off()

# Table 2: cause groups in the clean data (all years), size and duration
cause_table <- do.call(rbind, lapply(split(clean, clean$cause_group), function(cause_rows) {
  return(data.frame(
    cause_group = cause_rows$cause_group[1], n = nrow(cause_rows), share = round(nrow(cause_rows) / nrow(clean), 4),
    median_duration_min = median(cause_rows$duration_minutes),
    share_over_60_min = round(mean(cause_rows$duration_minutes > 60), 4)))
}))
cause_table <- cause_table[order(-cause_table$n), ]
save_table(cause_table, "table2_cause_groups.csv")


##### 4. Report section 5, validation 2024: all model families #####

validation <- read.csv("moddeling/13_survival/output/all_model_comparison.csv")
validation <- validation[validation$split == "validation", ]
# Display name per model key, used in Table 3 and Figure 3.
model_display_names <- c(global = "Global frequency baseline", cause = "Cause-group baseline",
            logistic_time = "Logistic regression", logistic_context = "Logistic regression",
            forest_time = "Random forest", forest_context = "Random forest",
            boosting_time = "Multiclass XGBoost", boosting_context = "Multiclass XGBoost",
            survival_time = "Survival, 2011–2023", survival_context = "Survival, 2011–2023",
            survival_recent_time = "Survival, 2017–2023", survival_recent_context = "Survival, 2017–2023")
validation$model_label <- model_display_names[validation$key]

# Table 3: every model with its gain over the baseline of its scenario
# The baseline of the time-only scenario is the frequency baseline, the
# baseline of the context scenario the cause baseline (both 2011-2023).
baseline_log_loss <- c(time_only = validation$log_loss[validation$key == "global"],
                       archived_context = validation$log_loss[validation$key == "cause"])
validation$gain_over_baseline <- baseline_log_loss[validation$feature_set] - validation$log_loss
validation_table <- data.frame(feature_set = validation$feature_set, model = validation$model_label,
  log_loss = round(validation$log_loss, 4), gain_over_baseline = round(validation$gain_over_baseline, 4),
  exact_class = round(validation$accuracy, 4), within_one_class = round(validation$within_one_class_pct / 100, 4),
  rps = round(validation$rps, 5))
validation_table <- validation_table[order(validation_table$feature_set != "time_only", validation_table$log_loss), ]
save_table(validation_table, "table3_validation_models.csv")
add_check("Validation table has 12 model rows (6 per feature set)", nrow(validation_table) == 12)

# Figure 3: gain over the baseline of the scenario (positive = better)
# Plotting the gain instead of the raw log loss avoids bars that all look equal.
open_figure("fig3_validation_comparison.png", width = 2000, height = 1050)
par(mfrow = c(1, 2), mar = c(4.2, 10.5, 3.4, 1))
# One panel: the models of one feature set as dots on a line from 0.
plot_gain_panel <- function(feature_set, colour, title) {
  model_rows <- validation[validation$feature_set == feature_set & !validation$key %in% c("global", "cause"), ]
  model_rows <- model_rows[order(model_rows$gain_over_baseline), ]
  x_limits <- c(min(0, model_rows$gain_over_baseline) - 0.008, max(model_rows$gain_over_baseline) + 0.010)
  row_positions <- seq_len(nrow(model_rows))
  plot(NA, xlim = x_limits, ylim = c(0.5, nrow(model_rows) + 0.5), axes = FALSE,
       xlab = "Gain over baseline (higher = better)", ylab = "", main = title)
  abline(v = pretty(x_limits), col = grid_colour)
  abline(v = 0, col = axis_colour, lwd = 1.5)
  segments(0, row_positions, model_rows$gain_over_baseline, row_positions, col = colour, lwd = 2)
  points(model_rows$gain_over_baseline, row_positions, pch = 21, bg = colour, col = "#fcfcfb", cex = 1.5, lwd = 1.5)
  # Value labels sit on the outer side of each dot so they never cover the bar.
  text(model_rows$gain_over_baseline, row_positions, format_number(model_rows$gain_over_baseline, 4),
       pos = ifelse(model_rows$gain_over_baseline < 0, 2, 4), cex = 0.7, col = text_colour)
  axis(1, at = pretty(x_limits, n = 5), labels = format_number(pretty(x_limits, n = 5), 2), cex.axis = 0.85)
  axis(2, at = row_positions, labels = model_rows$model_label, tick = FALSE, cex.axis = 0.85)
  mtext("0 = baseline", side = 3, line = 0.2, adj = 0, cex = 0.7, col = axis_colour)
  return(invisible(NULL))
}
plot_gain_panel("time_only", colour_time_only, "Time-only (validation 2024)")
plot_gain_panel("archived_context", colour_context, "Archived context (validation 2024)")
dev.off()


##### 5. Report section 5, final test 2025 (frozen models, opened once) #####

test_summary <- read.csv(file.path(test_folder, "test_summary.csv"))
test_bootstrap <- read.csv(file.path(test_folder, "test_bootstrap.csv"))
test_thresholds <- read.csv(file.path(test_folder, "test_thresholds.csv"))
test_calibration <- read.csv(file.path(test_folder, "test_calibration.csv"))
# The four frozen models of the test: per scenario a baseline and a model.
test_model_keys <- c("survival_recent_time_baseline", "survival_recent_time", "forest_context_baseline",
                     "forest_context")
test_model_names <- c(survival_recent_time_baseline = "Global frequency baseline (2017–2023)",
                      survival_recent_time = "Survival model (2017–2023)",
                      forest_context_baseline = "Cause-group baseline (2011–2023)",
                      forest_context = "Random forest (2011–2023)")
test_scenario <- c(survival_recent_time_baseline = "time_only", survival_recent_time = "time_only",
                   forest_context_baseline = "archived_context", forest_context = "archived_context")

# P(ends before T minutes) = sum of the probabilities of the classes below T.
# AUC = probability that a disruption which ended before T received a higher
# P(ends before T) than one that did not (0.5 = random guessing).
area_under_curve <- function(score, is_positive) {
  score_ranks <- rank(score)
  number_positive <- sum(is_positive)
  number_negative <- sum(!is_positive)
  return((sum(score_ranks[is_positive]) - number_positive * (number_positive + 1) / 2) /
           (number_positive * number_negative))
}
decision_rows <- list()
for (model_key in test_model_keys) {
  predictions <- read.csv(gzfile(file.path(test_folder, paste0(model_key, "_test_predictions.csv.gz"))),
                          stringsAsFactors = FALSE, check.names = FALSE)
  probability_columns <- grep("^p_", names(predictions), value = TRUE)
  stopifnot(length(probability_columns) == 102)
  true_class_index <- match(paste0("p_", predictions$true_class), probability_columns)
  stopifnot(!anyNA(true_class_index), nrow(predictions) == 5948)
  probabilities <- as.matrix(predictions[, probability_columns])
  for (minutes in c(30, 60, 120)) {
    classes_below <- minutes / 10                       # classes 1 to classes_below cover [0, minutes)
    probability_before <- rowSums(probabilities[, seq_len(classes_below), drop = FALSE])
    ended_before <- true_class_index <= classes_below
    brier_score <- mean((probability_before - ended_before)^2)
    # The Brier score must equal the one Step 09 saved for this model.
    saved_brier_score <- test_thresholds$brier_score[test_thresholds$key == model_key &
                                                       test_thresholds$threshold_minutes_exclusive == minutes]
    add_check(sprintf("Brier %s <%d min reproduces Step 09", model_key, minutes),
              abs(brier_score - saved_brier_score) < 1e-9)
    decision_rows[[length(decision_rows) + 1]] <- data.frame(
      key = model_key, model = test_model_names[[model_key]], feature_set = test_scenario[[model_key]],
      threshold_minutes = minutes,
      predicted_rate = round(mean(probability_before), 4), observed_rate = round(mean(ended_before), 4),
      brier_score = round(brier_score, 4), auc = round(area_under_curve(probability_before, ended_before), 4),
      sd_of_predicted_probability = round(sd(probability_before), 4))
  }
  # The log loss must equal the one Step 09 saved for this model.
  log_loss <- -mean(log(probabilities[cbind(seq_len(nrow(probabilities)), true_class_index)]))
  add_check(sprintf("Log loss %s reproduces Step 09", model_key),
            abs(log_loss - test_summary$log_loss[test_summary$key == model_key]) < 1e-9)
}
decision_table <- do.call(rbind, decision_rows)
save_table(decision_table, "table5_test_decision_level.csv")

# Table 4: overall test results with an intuitive translation of log loss
# exp(-log loss) = geometric mean of the probability given to what actually
# happened. A uniform guess over 102 classes would give 1/102 = 0.98%.
test_rows <- test_summary[match(test_model_keys, test_summary$key), ]
baseline_of_model <- c(survival_recent_time = "survival_recent_time_baseline", forest_context = "forest_context_baseline")
gain_over_baseline <- sapply(test_model_keys, function(model_key) {
  if (model_key %in% names(baseline_of_model)) {
    return(test_rows$log_loss[test_rows$key == baseline_of_model[[model_key]]] -
             test_rows$log_loss[test_rows$key == model_key])
  }
  return(NA)
})
bootstrap_rows <- test_bootstrap[match(test_model_keys, test_bootstrap$key), ]
test_table <- data.frame(model = test_model_names[test_model_keys], feature_set = test_scenario[test_model_keys],
  log_loss = round(test_rows$log_loss, 4),
  prob_on_true_class_geomean = round(exp(-test_rows$log_loss), 4),
  gain_over_baseline = round(gain_over_baseline, 4),
  gain_95ci_low = round(-bootstrap_rows$upper_95, 4), gain_95ci_high = round(-bootstrap_rows$lower_95, 4),
  relative_prob_increase_vs_baseline = round(exp(gain_over_baseline) - 1, 4),
  exact_class = round(test_rows$accuracy, 4), within_one_class = round(test_rows$within_one_class_pct / 100, 4),
  underestimation_rate = round(test_rows$underestimation_rate, 4), rps = round(test_rows$rps, 5),
  central80_coverage = round(test_rows$central80_coverage, 4),
  mean_finite_80pct_width_min = round(test_rows$mean_finite_width_minutes, 1))
save_table(test_table, "table4_test_results.csv")

# Figure 4: test gain over the matched baseline with 95% day-bootstrap interval
open_figure("fig4_test_gain_over_baseline.png", width = 1800, height = 800)
par(mar = c(4.2, 14, 3.4, 1.5))
figure_rows <- c("forest_context", "survival_recent_time")
# The bootstrap stores model minus baseline; the gain is the negative of that.
gain <- -test_bootstrap$mean_log_loss_difference[match(figure_rows, test_bootstrap$key)]
gain_lower <- -test_bootstrap$upper_95[match(figure_rows, test_bootstrap$key)]
gain_upper <- -test_bootstrap$lower_95[match(figure_rows, test_bootstrap$key)]
row_colours <- c(colour_context, colour_time_only)
plot(NA, xlim = c(-0.005, 0.115), ylim = c(0.5, 2.5), axes = FALSE, ylab = "",
     xlab = "Log-loss gain over matched baseline (higher = better)",
     main = "Final test 2025: both frozen models beat their baseline")
abline(v = seq(0, 0.07, 0.01), col = grid_colour)
abline(v = 0, col = axis_colour, lwd = 1.5)
segments(gain_lower, 1:2, gain_upper, 1:2, col = row_colours, lwd = 3)
points(gain, 1:2, pch = 21, bg = row_colours, col = "#fcfcfb", cex = 1.8, lwd = 1.5)
text(gain_upper, 1:2, sprintf("%s  (95%% CI %s to %s)", format_number(gain), format_number(gain_lower),
                              format_number(gain_upper)), pos = 4, cex = 0.75, col = text_colour)
axis(1, at = seq(0, 0.10, 0.02))
axis(2, at = 1:2, tick = FALSE, cex.axis = 0.85,
     labels = c("Random forest vs cause baseline\n(archived context)", "Survival vs global baseline\n(time-only)"))
mtext("Interval: 500 resamples of calendar days. 0 = no improvement.", side = 3, line = 0.2, adj = 0, cex = 0.7,
      col = axis_colour)
dev.off()

# Figure 5: information versus algorithm, decision-level Brier score and AUC
open_figure("fig5_information_vs_algorithm.png", width = 2000, height = 1100)
par(mfrow = c(1, 2), mar = c(4.2, 4.6, 3.6, 1), oma = c(2.4, 0, 0, 0))
# One panel: one metric for the four models at the three duration limits.
plot_decision_panel <- function(metric, y_label, title, y_limits, reference_line = NULL) {
  plot(NA, xlim = c(0.6, 3.4), ylim = y_limits, axes = FALSE, xlab = "Question: does the disruption end before …",
       ylab = y_label, main = title)
  abline(h = pretty(y_limits), col = grid_colour)
  if (!is.null(reference_line)) {
    abline(h = reference_line, col = axis_colour, lty = 2)
    text(1.5, reference_line, "0.5 = no ranking ability", adj = c(0.5, 1.6), cex = 0.7, col = axis_colour)
  }
  # Each model gets its own small horizontal offset so the dots do not overlap.
  horizontal_offsets <- c(survival_recent_time_baseline = -0.18, survival_recent_time = -0.06,
                          forest_context_baseline = 0.06, forest_context = 0.18)
  for (model_key in test_model_keys) {
    model_rows <- decision_table[decision_table$key == model_key, ]
    colour <- if (test_scenario[[model_key]] == "time_only") colour_time_only else colour_context
    is_model <- !grepl("baseline", model_key)   # filled = model, hollow = baseline
    points(seq_along(model_rows$threshold_minutes) + horizontal_offsets[[model_key]], model_rows[[metric]],
           pch = if (is_model) 21 else 1, bg = if (is_model) colour else NA, col = colour, cex = 1.6, lwd = 2)
  }
  axis(1, at = 1:3, labels = c("30 min", "60 min", "120 min"))
  axis(2)
  return(invisible(NULL))
}
plot_decision_panel("brier_score", "Brier score (lower = better)", "Prediction error", c(0.12, 0.26))
plot_decision_panel("auc", "AUC (higher = better)", "Ranking short vs long disruptions", c(0.45, 0.85),
                    reference_line = 0.5)
# Shared legend in the bottom outer margin, so it never covers data.
par(fig = c(0, 1, 0, 1), oma = c(0, 0, 0, 0), mar = c(0, 0, 0, 0), new = TRUE)
plot(0, 0, type = "n", axes = FALSE, xlab = "", ylab = "")
legend("bottom", horiz = TRUE, bty = "n", cex = 0.72, pt.cex = 1.3, pt.lwd = 2, xpd = NA, inset = 0.005,
       legend = c("Time-only: global baseline", "Time-only: survival model",
                  "Context: cause baseline", "Context: random forest"),
       pch = c(1, 21, 1, 21), col = c(colour_time_only, colour_time_only, colour_context, colour_context),
       pt.bg = c(NA, colour_time_only, NA, colour_context), text.col = text_colour)
dev.off()

# Figure 6: calibration of P(ends before 60 min) for the two frozen models
open_figure("fig6_calibration_60min.png", width = 1300, height = 1200)
par(mar = c(4.4, 4.6, 3.6, 1))
plot(NA, xlim = c(0, 1), ylim = c(0, 1), xaxs = "i", yaxs = "i", asp = 1, axes = FALSE,
     xlab = "Predicted probability of ending before 60 min", ylab = "Observed share that ended before 60 min",
     main = "Test 2025: are the probabilities honest?")
abline(h = seq(0, 1, 0.2), v = seq(0, 1, 0.2), col = grid_colour)
abline(0, 1, col = axis_colour, lty = 2)
for (model_key in c("survival_recent_time", "forest_context")) {
  calibration_bins <- test_calibration[test_calibration$key == model_key &
                                         test_calibration$threshold_minutes_exclusive == 60, ]
  colour <- if (model_key == "forest_context") colour_context else colour_time_only
  # Only bins with at least 50 cases are connected; small bins are shown hollow
  # and unconnected, because their observed share is too noisy to trace.
  large_bins <- calibration_bins[!calibration_bins$small_bin, ]
  lines(large_bins$mean_probability, large_bins$observed_fraction, col = colour, lwd = 2)
  points(calibration_bins$mean_probability, calibration_bins$observed_fraction,
         pch = ifelse(calibration_bins$small_bin, 1, 21), bg = colour, col = colour,
         cex = 0.8 + 2.2 * sqrt(calibration_bins$n / max(calibration_bins$n)), lwd = 1.5)
}
axis(1)
axis(2)
legend("topleft", bty = "n", cex = 0.75, text.col = text_colour, pt.cex = 1.3,
       legend = c("Random forest (context)", "Survival model (time-only)", "Hollow: bin with < 50 cases",
                  "Marker size = number of cases"),
       pch = c(21, 21, 1, NA), col = c(colour_context, colour_time_only, axis_colour, NA),
       pt.bg = c(colour_context, colour_time_only, NA, NA))
dev.off()


##### 6. Save the checks #####

save_table(checks, "checks.csv")
if (!all(checks$passed)) stop("Some checks failed: see checks.csv")
cat("Report inputs written to", output_folder, "-", nrow(checks), "checks passed\n")
