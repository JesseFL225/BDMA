##### Step 02: checks of the shared data preparation #####
# Tests prepare_data() on the real data and on small hand-made data: the
# split by time, the locked test outcomes, the feature matrices, and that all
# preprocessing is learned on the training set only. No predictive model is
# fitted and no test outcome is read. A failed check stops the script.
# Run from the repository root:
#   Rscript moddeling/02_voorbereiding/validate_preparation.R
# Writes the checks and split counts to moddeling/02_voorbereiding/output/.

source("moddeling/02_voorbereiding/prepare_data.R")
output_folder <- "moddeling/02_voorbereiding/output"
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)

# Files this script must not change: the clean data and Step 01.
protected_files <- c("data/disruptions_2011_2025_clean.csv",
  list.files("moddeling/01_target", recursive = TRUE, full.names = TRUE))
hashes_before <- tools::md5sum(protected_files)
checks <- character()
check <- function(condition, description) {
  if (!isTRUE(condition)) stop(description)
  checks <<- c(checks, description)
}

##### 1. Checks on the real data #####

prepared <- prepare_data()
check(identical(as.integer(prepared$audit$split_counts), c(33004L, 5296L, 5948L, 0L, 0L)),
      "Expected real-data row counts; no exclusions")
all_ids <- unlist(lapply(prepared[c("train", "validation", "test")], `[[`, "ids"), use.names = FALSE)
check(length(all_ids) == 44248 && !anyNA(all_ids) && !anyDuplicated(all_ids),
      "Complete, unique, nonoverlapping IDs")
check(all(prepared$train$metadata$local_start_year %in% 2011:2023) &&
        all(prepared$validation$metadata$local_start_year == 2024) &&
        all(prepared$test$metadata$local_start_year == 2025), "Chronological local-date split")
check(all(is.na(prepared$test$y)) && all(is.na(prepared$test$duration_minutes)) &&
        all(is.na(prepared$test$class_id)) && !any(prepared$test$metadata$outcome_available), "Test outcomes locked")
for (split_name in c("train", "validation", "test")) {
  check(is.ordered(prepared[[split_name]]$y) && identical(levels(prepared[[split_name]]$y), prepared$class_levels),
        paste(split_name, "fixed ordered target levels"))
  if (split_name != "test") check(!anyNA(prepared[[split_name]]$y), paste(split_name, "complete target labels"))
  for (feature_set in names(prepared$preprocessing)) {
    feature_matrix <- prepared[[split_name]]$X[[feature_set]]
    check(nrow(feature_matrix) == length(prepared[[split_name]]$ids) && all(is.finite(feature_matrix)) &&
            identical(colnames(feature_matrix), colnames(prepared$train$X[[feature_set]])),
          paste(split_name, feature_set, "aligned finite matrix and column order"))
  }
}
for (feature_set in names(prepared$preprocessing)) {
  check(identical(prepared$preprocessing[[feature_set]]$fit_ids, prepared$train$ids),
        paste(feature_set, "preprocessing fitted only on training IDs"))
  check(!any(grepl("rdt_id|end_time|duration|calculated|difference|statistical|long_disruption",
                   colnames(prepared$train$X[[feature_set]]))), paste(feature_set, "no forbidden predictor names"))
}
check(!any(grepl("cause", colnames(prepared$train$X$archived_context))), "Cause omitted unless explicitly requested")
check(identical(prepared$audit$boundary_checks$class_id, c(0L, 1L, 1L, 2L, 100L, 101L, 101L)),
      "All seven requested target boundaries")

##### 2. Checks on small hand-made data #####

# The test outcomes are deliberately invalid text: reading them would fail.
fixture <- data.frame(rdt_id = as.character(1:6),
 start_time = c("2023-01-01T08:00:00Z", "2023-12-31T22:50:00Z", "2024-01-02T08:00:00Z",
                "2024-02-02T08:00:00Z", "2025-01-02T08:00:00Z", "2025-02-02T08:00:00Z"),
 start_year = c(2023, 2023, 2024, 2024, 2025, 2025), source_year = c(2023, 2023, 2024, 2024, 2025, 2025),
 rdt_lines_id = c("1,1,2", "99", "888", NA, "999", "999"),
 rdt_station_codes = c("UT,UT,ASD", NA, NA, "RTD", "SHL", NA),
 cause_group = c("known", "purged_only", "new_cause", NA, "test_only", "test_only"),
 cause_missing = c(FALSE, FALSE, FALSE, TRUE, FALSE, FALSE),
 end_time = c("2023-01-01T08:20:00Z", "2023-12-31T23:10:00Z",
              "2024-01-02T08:30:00Z", "2024-02-02T08:20:00Z", "LOCKED", "LOCKED"),
 duration_minutes = c("20", "20", "30", "20", "LOCKED", "LOCKED"))
fixture_path <- tempfile(fileext = ".csv")
write.csv(fixture, fixture_path, row.names = FALSE, na = "NA")
fixture_prepared <- prepare_data(data_path = fixture_path, expected_rows = 6L, include_retrospective_cause = TRUE)
check(identical(fixture_prepared$train$ids, "1") && identical(fixture_prepared$exclusions$rdt_id, "2"),
      "Unfinished training event purged at local midnight boundary")
check(identical(fixture_prepared$preprocessing$archived_context$top_routes, c("1", "2")),
      "Unique routes counted once per event; held-out and purged routes excluded")
check(!any(c("new_cause", "test_only", "purged_only") %in%
             fixture_prepared$preprocessing$archived_context$categorical_levels$cause_group),
      "Cause vocabulary learned from retained training only")
check(fixture_prepared$validation$X$archived_context[1, paste0("cause_group_", make.names("__UNSEEN__"))] == 1,
      "Unseen cause has explicit indicator")
fixture_features <- engineer_features(fixture, include_cause = TRUE)
check(fixture_features$archived_context$route_count[1] == 2 && fixture_features$archived_context$station_count[1] == 2 &&
        is.na(fixture_features$archived_context$station_count[3]),
      "Distinct route/station counts; missing stations remain unknown before imputation")
check(fixture_prepared$preprocessing$archived_context$medians[["station_count"]] == 2 &&
        fixture_prepared$validation$X$archived_context[1, "station_count"] == 0,
      "Missing station count uses training median and training scaling")
check(fixture_prepared$preprocessing$archived_context$medians[["stations_missing"]] == 0,
      "Missingness preprocessing is training-only")
check(all(is.na(fixture_prepared$test$y)), "Malformed test outcomes never parsed")

# Change the held-out context drastically: the fitted preprocessing must not change.
fixture$rdt_lines_id[3:6] <- "777,888,999"
fixture$rdt_station_codes[3:6] <- "XX,YY,ZZ,UT,ASD,RTD"
fixture$cause_group[3:6] <- "changed_holdout"
write.csv(fixture, fixture_path, row.names = FALSE, na = "NA")
changed_prepared <- prepare_data(data_path = fixture_path, expected_rows = 6L, include_retrospective_cause = TRUE)
check(identical(fixture_prepared$preprocessing, changed_prepared$preprocessing) &&
        identical(fixture_prepared$train$X, changed_prepared$train$X),
      "Held-out feature changes cannot affect training transformations")
unlink(fixture_path)

# Local time: 06:30 UTC is 08:30 in Amsterdam in July (summer time), a weekday rush hour.
summer_fixture <- fixture[1, , drop = FALSE]
summer_fixture$start_time <- "2024-07-01T06:30:00Z"
summer_features <- engineer_features(summer_fixture)$time_only
check(summer_features$hour == 8 && summer_features$weekday == 1 && summer_features$rush_hour == 1,
      "Europe/Amsterdam daylight-saving and rush-hour conversion")

##### 3. The two forward folds #####

validation_folds <- list(c(2021, 2022), c(2022, 2023))
fold_counts <- lapply(validation_folds, function(fold_years) {
  fold_data <- prepare_data(train_years = 2011:fold_years[1], validation_years = fold_years[2])
  check(all(fold_data$train$metadata$local_start_year <= fold_years[1]) &&
          identical(fold_data$preprocessing$archived_context$fit_ids, fold_data$train$ids),
        paste("Forward fold ending", fold_years[1], "refits on correct rows"))
  return(data.frame(
    train_through = fold_years[1], validation_year = fold_years[2], train_n = length(fold_data$train$ids),
    validation_n = length(fold_data$validation$ids),
    boundary_exclusions = sum(fold_data$exclusions$reason == "training_event_not_finished_before_validation"),
    outside_requested_years = sum(fold_data$exclusions$reason == "outside_requested_years")
  ))
})
##### 4. Save the checks #####

check(identical(hashes_before, tools::md5sum(protected_files)), "Clean dataset and all Step 01 files unchanged")

write.csv(data.frame(check = checks, result = "PASS"), file.path(output_folder, "validation_checks.csv"), row.names = FALSE)
write.csv(data.frame(split = names(prepared$audit$split_counts), records = as.integer(prepared$audit$split_counts)),
          file.path(output_folder, "split_counts.csv"), row.names = FALSE)
write.csv(prepared$audit$boundary_checks, file.path(output_folder, "class_boundary_checks.csv"), row.names = FALSE)
write.csv(prepared$exclusions, file.path(output_folder, "exclusions.csv"), row.names = FALSE)
write.csv(do.call(rbind, fold_counts), file.path(output_folder, "forward_fold_counts.csv"), row.names = FALSE)
write.csv(data.frame(feature_set = names(prepared$preprocessing), columns = vapply(prepared$train$X, ncol, integer(1)),
                     retrospective = c(FALSE, TRUE), cause_included = FALSE),
          file.path(output_folder, "feature_sets.csv"), row.names = FALSE)
write.csv(data.frame(label = prepared$class_levels, training_count = prepared$audit$training_class_counts),
          file.path(output_folder, "training_class_counts.csv"), row.names = FALSE)
writeLines(c("# Preparation verification", "", paste(length(checks), "checks passed."),
 "No predictive models fitted. Test outcomes were not imported or evaluated.",
 paste("Dataset MD5:", prepared$audit$dataset_md5), paste("Classes MD5:", prepared$audit$classes_md5),
 paste("Target script MD5:", prepared$audit$target_script_md5), "", capture.output(sessionInfo())),
 file.path(output_folder, "verification_report.md"))
cat(length(checks), "checks passed. Outputs:", output_folder, "\n")
print(prepared$audit$split_counts)
print(do.call(rbind, fold_counts))
