##### Step 04: figures of the logistic regression #####
# Draws the two PDF figures of Step 04 from the saved summaries; no model is
# fitted. Sourced by run_logistic_regression.R from the repository root.
# The six duration groups in the confusion figure are for display only; the
# models still use the 102 classes.

local({
  output_folder <- "moddeling/04_logistic_regression/output"
  comparison <- read.csv(file.path(output_folder, "validation_comparison.csv"))

  draw_loss <- function() {
    par(mar = c(5, 12, 3, 1))
    model_labels <- c("Global baseline", "Cause baseline (retrospective)", "Multinomial: time only",
                      "Multinomial: archived context")
    bar_heights <- rev(comparison$log_loss)
    bar_positions <- barplot(bar_heights, names.arg = rev(model_labels), horiz = TRUE, las = 1,
      col = rev(c("#8C96A0", "#D9A066", "#2878A0", "#B45124")), xlim = c(0, max(bar_heights) * 1.15),
      xlab = "2024 validation multiclass log loss (lower is better)",
      main = "Baseline and ridge multinomial comparison", cex.names = .85, border = NA)
    text(bar_heights, bar_positions, labels = sprintf(" %.4f", bar_heights), pos = 4, cex = .85)
  }

  draw_confusion <- function() {
    # Display group (1 to 6) of each of the 102 classes.
    display_group <- c(rep(1L, 3), rep(2L, 3), rep(3L, 6), rep(4L, 18), rep(5L, 71), 6L)
    group_labels <- c("0 to <30", "30 to <60", "60 to <120", "120 to <300", "300 to <1010", "1010+")
    par(mfrow = c(1, 2), mar = c(7, 7, 4, 2), oma = c(1, 0, 0, 0))
    for (feature_set in c("time_only", "archived_context")) {
      confusion_counts <- as.matrix(read.csv(file.path(output_folder, paste0(feature_set, "_confusion_matrix.csv")),
                                             row.names = 1, check.names = FALSE))
      grouped_counts <- matrix(0, 6, 6)
      for (true_class in 1:102) for (predicted_class in 1:102) {
        grouped_counts[display_group[true_class], display_group[predicted_class]] <-
          grouped_counts[display_group[true_class], display_group[predicted_class]] +
          confusion_counts[true_class, predicted_class]
      }
      # Share of each true group (row) that was predicted in each group (column).
      row_shares <- grouped_counts / pmax(rowSums(grouped_counts), 1)
      image(1:6, 1:6, t(row_shares[6:1, , drop = FALSE]), col = hcl.colors(30, "Blues 3", rev = TRUE),
        zlim = c(0, 1), axes = FALSE, xlab = "", ylab = "",
        main = if (feature_set == "time_only") "Time-only ridge" else "Archived-context ridge (retrospective)")
      axis(1, at = 1:6, labels = group_labels, las = 2, cex.axis = .7)
      axis(2, at = 1:6, labels = rev(group_labels), las = 2, cex.axis = .7)
      mtext("Predicted interval (minutes)", 1, line = 5.5)
      mtext("True interval (minutes)", 2, line = 5.5)
      for (row_index in 1:6) for (column_index in 1:6) {
        text(column_index, 7 - row_index, sprintf("%.0f%%", 100 * row_shares[row_index, column_index]), cex = .8,
             col = if (row_shares[row_index, column_index] > .6) "white" else "black")
      }
    }
    mtext("Shares within each true interval; bins aggregated for display only", outer = TRUE, line = -.5, cex = .8)
  }

  for (figure_name in c("validation_log_loss", "logistic_confusion_matrices")) {
    figure_width <- if (figure_name == "validation_log_loss") 9 else 12
    figure_height <- if (figure_name == "validation_log_loss") 5 else 6
    draw_figure <- if (figure_name == "validation_log_loss") draw_loss else draw_confusion
    pdf(file.path(output_folder, paste0(figure_name, ".pdf")), width = figure_width, height = figure_height)
    tryCatch(draw_figure(), finally = dev.off())
  }
})
