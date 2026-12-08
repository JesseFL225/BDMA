##### Step 03: frequency baselines #####
# Two baselines that every model must beat, both estimated on the training
# set 2011-2023 and scored on the validation set 2024:
#   - frequency baseline: the share of each duration class (the base rate),
#     the same for every disruption (null model, no feature variables);
#   - cause baseline: the share of each class within the cause group, like a
#     decision tree with a single split on the cause group.
# No model is tuned here; the smoothing settings are fixed in advance.
# Run from the repository root:
#   Rscript moddeling/03_baselines/run_baselines.R
# Writes predictions, metrics and checks to moddeling/03_baselines/output/.

source("moddeling/02_voorbereiding/prepare_data.R")
source("moddeling/07_evaluatie/evaluate.R")
source("moddeling/03_baselines/baselines.R")
source("moddeling/03_baselines/validate_baselines.R")
set.seed(42) # Baselines are deterministic; recorded for the shared project contract.

##### 1. Data #####

# Files this step must not change: the clean data and Steps 01, 02 and 07.
protected_files <- c("data/disruptions_2011_2025_clean.csv", unlist(lapply(
  c("moddeling/01_target", "moddeling/02_voorbereiding", "moddeling/07_evaluatie"),
  function(step_folder) list.files(step_folder, recursive = TRUE, full.names = TRUE)), use.names = FALSE))
hashes_before <- tools::md5sum(protected_files)

# The cause groups are used explicitly (retrospective); they are not read or encoded here.
prepared <- prepare_data(include_retrospective_cause = TRUE, include_test_outcomes = FALSE)

##### 2. Fit the two baselines on 2011-2023 #####

# Fixed in advance, not tuned on 2024 or 2025:
#   smoothing_alpha:   pseudo-count added to every class (Laplace smoothing);
#   prior_mass_lambda: weight of the overall class shares in each cause group.
smoothing_alpha <- 1
prior_mass_lambda <- 102
global_fit <- fit_global_baseline(prepared$train$y, prepared$class_levels, smoothing_alpha)
cause_fit <- fit_cause_baseline(
  prepared$train$y,
  prepared_cause_groups(prepared, "train"),
  prepared$class_levels,
  smoothing_alpha,
  prior_mass_lambda
)

##### 3. Predict and score the validation year 2024 #####

probabilities <- list(
  global = predict_global_baseline(global_fit, length(prepared$validation$ids)),
  cause = predict_cause_baseline(cause_fit, prepared_cause_groups(prepared, "validation"))
)
predictions <- list(
  global = baseline_prediction_table(prepared, probabilities$global, "global_frequency_laplace", "time_only"),
  cause = baseline_prediction_table(prepared, probabilities$cause, "cause_group_shrinkage_retrospective",
                                    "archived_context")
)
evaluations <- lapply(predictions, function(prediction_table) {
  return(evaluate_predictions(
    prediction_table,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  ))
})
checks <- validate_baselines(prepared, global_fit, cause_fit, predictions, evaluations)
if (!identical(hashes_before, tools::md5sum(protected_files))) stop("Protected files changed.")
checks <- rbind(checks, data.frame(check = "Clean data and all Steps 01, 02 and 07 files unchanged", result = "PASS"))

##### 4. Save the results #####

output_folder <- "moddeling/03_baselines/output"
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)
comparison <- do.call(rbind, lapply(evaluations, `[[`, "summary"))
rownames(comparison) <- NULL
write.csv(comparison, file.path(output_folder, "validation_comparison.csv"), row.names = FALSE)
write.csv(checks, file.path(output_folder, "validation_checks.csv"), row.names = FALSE)

write.csv(data.frame(prepared$classes, training_count = global_fit$counts,
  empirical_frequency = global_fit$counts / global_fit$n_train,
  smoothed_probability = as.numeric(global_fit$probabilities)),
  file.path(output_folder, "global_training_distribution.csv"), row.names = FALSE)
cause_distributions <- do.call(rbind, lapply(cause_fit$groups, function(cause_group) {
  return(data.frame(
    cause_group = cause_group,
    training_group_n = unname(cause_fit$group_n[cause_group]),
    class_label = prepared$class_levels,
    training_class_count = as.numeric(cause_fit$counts[cause_group, ]),
    smoothed_probability = as.numeric(cause_fit$probabilities[cause_group, ])
  ))
}))
write.csv(cause_distributions, file.path(output_folder, "cause_training_distributions.csv"), row.names = FALSE)

validation_groups <- prepared_cause_groups(prepared, "validation")
write.csv(data.frame(
  cause_group = names(table(validation_groups)),
  records = as.integer(table(validation_groups)),
  uses_global_fallback = !names(table(validation_groups)) %in% cause_fit$groups
), file.path(output_folder, "validation_cause_coverage.csv"), row.names = FALSE)

for (baseline_name in names(predictions)) {
  # Lossless compressed CSV keeps the full 5296 x 108 prediction contract small.
  prediction_path <- file.path(output_folder, paste0(baseline_name, "_validation_predictions.csv.gz"))
  prediction_file <- gzfile(prediction_path, "wt")
  tryCatch(write.csv(predictions[[baseline_name]], prediction_file, row.names = FALSE), finally = close(prediction_file))
  restored <- read.csv(prediction_path, check.names = FALSE)
  restored_evaluation <- evaluate_predictions(
    restored,
    expected_ids = prepared$validation$ids,
    expected_true_class = prepared$validation$y
  )
  if (!isTRUE(all.equal(restored_evaluation$summary, evaluations[[baseline_name]]$summary, tolerance = 1e-12))) {
    stop("Saved prediction CSV did not reproduce evaluation.")
  }
  checks <- rbind(checks, data.frame(
    check = paste(baseline_name, "compressed prediction round-trip preserves contract and metrics"),
    result = "PASS"
  ))
  for (component in c("per_class", "ordinal_summary")) {
    write.csv(evaluations[[baseline_name]][[component]],
              file.path(output_folder, paste0(baseline_name, "_", component, ".csv")), row.names = FALSE, na = "NA")
  }
  write.csv(as.data.frame.matrix(evaluations[[baseline_name]]$confusion_matrix),
            file.path(output_folder, paste0(baseline_name, "_confusion_matrix.csv")), row.names = TRUE)
}
write.csv(checks, file.path(output_folder, "validation_checks.csv"), row.names = FALSE)

writeLines(c("# Baseline run verification", "",
 paste(nrow(checks), "checks passed. All performance results are 2024 validation only."),
 paste("Training rows:", length(prepared$train$ids)), paste("Validation rows:", length(prepared$validation$ids)),
 paste("Preparation exclusions:", nrow(prepared$exclusions)),
 "Test outcomes: locked; no test predictions or evaluation generated.",
 paste("Global alpha:", smoothing_alpha), paste("Cause prior mass lambda:", prior_mass_lambda),
 "Seed: 42 (deterministic algorithms).",
 paste("Dataset MD5:", prepared$audit$dataset_md5), paste("Classes MD5:", prepared$audit$classes_md5),
 paste("Unseen/missing cause validation rows using fallback:", sum(!validation_groups %in% cause_fit$groups)),
 "Protected input hashes verified unchanged.", "", capture.output(sessionInfo())),
 file.path(output_folder, "verification_report.md"))
cat(nrow(checks), "checks passed.\n")
print(comparison)
cat("Global modal class:", prepared$class_levels[which.max(global_fit$probabilities)], "\n")
cat("Results saved in", output_folder, "\n")
