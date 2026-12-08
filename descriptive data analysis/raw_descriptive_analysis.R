##### Descriptive analysis of the raw disruption data (phase 0) #####
# Describes the raw data before any cleaning: a variable dictionary, data
# quality checks, the duration distribution and counts per year, cause, route,
# month, weekday and hour. Base R only.
# In RStudio: open Train-disruptions.Rproj, then source this file.
# In a terminal from the repository root:
#   Rscript "descriptive data analysis/raw_descriptive_analysis.R"
# Outputs: descriptive data analysis/raw_analysis_output/
# The source CSV is only read; no observations are removed or overwritten.


##### 1. Read the raw data #####

# The script works from the repository root and from its own folder.
project_root <- if (file.exists("data/disruptions_2011_2025_raw.csv")) "." else ".."
input_file <- file.path(project_root, "data", "disruptions_2011_2025_raw.csv")
output_folder <- file.path(project_root, "descriptive data analysis", "raw_analysis_output")
if (!file.exists(input_file)) stop("Open the project folder before running this script.")
dir.create(output_folder, showWarnings = FALSE)
raw_data <- read.csv(input_file, na.strings = c("", "NA"),
                     stringsAsFactors = FALSE, check.names = FALSE)
number_of_records <- nrow(raw_data)
if (number_of_records == 0) stop("The input file contains no observations.")


##### 2. Variable dictionary #####

# Interpretations are inferred from field names and observed values; an
# official source codebook was not supplied.
variable_descriptions <- c(
  rdt_id = "Record identifier; uniqueness is checked below.",
  ns_lines = "Affected railway route(s), using the NS naming field.",
  rdt_lines = "Affected railway route(s), using the RDT naming field.",
  rdt_lines_id = "Route identifier(s); stored as text because a cell may contain multiple IDs.",
  rdt_station_names = "Affected station name(s), where recorded.",
  rdt_station_codes = "Affected station code(s), where recorded.",
  cause_nl = "Reported disruption cause in Dutch.",
  cause_en = "Reported disruption cause in English.",
  statistical_cause_nl = "Statistical cause label in Dutch; exact coding rules are unverified.",
  statistical_cause_en = "Statistical cause label in English; exact coding rules are unverified.",
  cause_group = "Broad category grouping disruption causes.",
  start_time = "Recorded start timestamp; source timezone is unspecified.",
  end_time = "Recorded end timestamp; source timezone is unspecified.",
  duration_minutes = "Recorded disruption duration in minutes.",
  source_year = "Year label of the source data; compared with the start timestamp below."
)
# One row per column: type, meaning, missing values and number of distinct values.
variable_dictionary <- data.frame(
  variable = names(raw_data),
  imported_type = vapply(raw_data, function(column) paste(class(column), collapse = "/"), character(1)),
  meaning = unname(variable_descriptions[names(raw_data)]),
  nonmissing = vapply(raw_data, function(column) sum(!is.na(column)), integer(1)),
  missing = vapply(raw_data, function(column) sum(is.na(column)), integer(1)),
  missing_pct = vapply(raw_data, function(column) round(mean(is.na(column)) * 100, 2), numeric(1)),
  distinct_nonmissing = vapply(raw_data, function(column) length(unique(column[!is.na(column)])), integer(1)),
  row.names = NULL
)


##### 3. Derived times and durations #####

# Derived values are kept separately from the raw data. UTC is used as a
# neutral clock for parsing naive timestamps, not as a claim about their
# actual timezone. Daylight saving may affect comparisons with the stored duration.
start_moment <- as.POSIXct(raw_data$start_time, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")
end_moment <- as.POSIXct(raw_data$end_time, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")
timestamp_minutes <- as.numeric(difftime(end_moment, start_moment, units = "mins"))
reported_duration <- raw_data$duration_minutes
valid_duration <- !is.na(reported_duration) & is.finite(reported_duration) & reported_duration > 0
start_year <- as.integer(format(start_moment, "%Y", tz = "UTC"))
start_month <- as.integer(format(start_moment, "%m", tz = "UTC"))
start_weekday <- as.integer(format(start_moment, "%u", tz = "UTC"))
start_hour <- as.integer(format(start_moment, "%H", tz = "UTC"))


##### 4. Duration summary and data quality #####

# Numeric summaries keep all recorded numeric values, including invalid ones.
numeric_summary <- function(values) {
  values <- values[!is.na(values) & is.finite(values)]
  if (!length(values)) return(rep(NA_real_, 10))
  return(c(length(values), min(values), quantile(values, .25, names = FALSE), median(values),
           mean(values), quantile(values, .75, names = FALSE), quantile(values, .90, names = FALSE),
           quantile(values, .95, names = FALSE), max(values), sd(values)))
}
duration_summary <- data.frame(
  measure = c("Nonmissing finite observations", "Minimum", "25th percentile", "Median",
              "Mean", "75th percentile", "90th percentile", "95th percentile", "Maximum", "Standard deviation"),
  minutes_or_count = round(numeric_summary(reported_duration), 2)
)

quality_checks <- data.frame(
  check = c("Rows", "Columns", "Exact duplicate rows (after first occurrence)",
            "Repeated nonmissing record IDs (after first occurrence)",
            "Missing durations", "Zero durations", "Negative durations", "Nonfinite nonmissing durations",
            "Nonmissing start timestamps that fail parsing", "Nonmissing end timestamps that fail parsing",
            "End before start", "Source year differs from start year",
            "Duration differs from timestamp interval by more than 1 minute",
            "Positive durations over 24 hours", "Positive durations over 7 days"),
  count = c(number_of_records, ncol(raw_data), sum(duplicated(raw_data)),
            sum(duplicated(raw_data$rdt_id[!is.na(raw_data$rdt_id)])),
            sum(is.na(reported_duration)), sum(reported_duration == 0, na.rm = TRUE),
            sum(reported_duration < 0, na.rm = TRUE),
            sum(!is.na(reported_duration) & !is.finite(reported_duration)),
            sum(!is.na(raw_data$start_time) & is.na(start_moment)), sum(!is.na(raw_data$end_time) & is.na(end_moment)),
            sum(timestamp_minutes < 0, na.rm = TRUE), sum(raw_data$source_year != start_year, na.rm = TRUE),
            sum(abs(reported_duration - timestamp_minutes) > 1, na.rm = TRUE),
            sum(reported_duration > 1440, na.rm = TRUE), sum(reported_duration > 10080, na.rm = TRUE))
)


##### 5. Counts and durations per group #####

# Every row is a recorded event; missing group labels remain visible.
# Duration aggregates use positive finite durations only, with denominators shown.
group_summary <- function(group) {
  group <- as.character(group)
  group[is.na(group) | trimws(group) == ""] <- "(Missing)"
  group_rows <- lapply(sort(unique(group)), function(label) {
    in_group <- group == label
    group_durations <- reported_duration[in_group & valid_duration]
    return(data.frame(group = label, records = sum(in_group),
               pct_of_all_records = round(sum(in_group) / number_of_records * 100, 2),
               valid_duration_n = length(group_durations),
               median_minutes = if (length(group_durations)) round(median(group_durations), 2) else NA_real_,
               mean_minutes = if (length(group_durations)) round(mean(group_durations), 2) else NA_real_,
               total_recorded_minutes = sum(group_durations),
               pct_over_120_minutes = if (length(group_durations)) round(mean(group_durations > 120) * 100, 2)
                                      else NA_real_))
  })
  return(do.call(rbind, group_rows))
}
by_year <- group_summary(raw_data$source_year)
by_cause_group <- group_summary(raw_data$cause_group)
by_cause_group <- by_cause_group[order(-by_cause_group$records), ]
by_cause <- group_summary(raw_data$cause_en)
by_cause <- by_cause[order(-by_cause$records), ]
# Route cells can contain multiple routes. This table counts complete field
# values and combinations, not separate railway lines.
by_route <- group_summary(raw_data$rdt_lines)
by_route <- by_route[order(-by_route$records), ]
by_month <- group_summary(ifelse(is.na(start_month), NA, sprintf("%02d", start_month)))
by_weekday <- group_summary(ifelse(is.na(start_weekday), NA,
  paste0(start_weekday, " ",
         c("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")[start_weekday])))
by_hour <- group_summary(ifelse(is.na(start_hour), NA, sprintf("%02d", start_hour)))

# Observed timestamp ranges help identify partial-year coverage. They do not
# establish whether collection was complete between the first and last record.
yearly_coverage <- do.call(rbind, lapply(sort(unique(raw_data$source_year[!is.na(raw_data$source_year)])),
                                         function(year) {
  year_starts <- start_moment[!is.na(raw_data$source_year) & raw_data$source_year == year & !is.na(start_moment)]
  return(data.frame(source_year = year,
             first_recorded_start = if (length(year_starts)) format(min(year_starts), tz = "UTC") else NA_character_,
             last_recorded_start = if (length(year_starts)) format(max(year_starts), tz = "UTC") else NA_character_))
}))
longest_disruptions <- raw_data[order(reported_duration, decreasing = TRUE, na.last = NA),
                                c("rdt_id", "rdt_lines", "cause_en", "start_time", "end_time", "duration_minutes")]
longest_disruptions <- head(longest_disruptions, 10)


##### 6. Save the tables #####

output_tables <- list(variable_dictionary = variable_dictionary, data_quality = quality_checks,
               duration_summary = duration_summary, yearly_summary = by_year,
               yearly_coverage = yearly_coverage, cause_group_summary = by_cause_group,
               cause_summary = by_cause, route_combination_summary = by_route,
               monthly_summary = by_month, weekday_summary = by_weekday,
               hourly_summary = by_hour, longest_disruptions = longest_disruptions)
for (table_name in names(output_tables)) {
  write.csv(output_tables[[table_name]], file.path(output_folder, paste0(table_name, ".csv")),
            row.names = FALSE, na = "")
}


##### 7. Markdown report with readable tables and interpretation notes #####

# A data frame as the lines of a Markdown table.
markdown_table <- function(table) {
  clean_cell_text <- function(values) {
    values <- as.character(values)
    values[is.na(values)] <- "—"
    values <- gsub("|", "/", values, fixed = TRUE)
    return(gsub("[\r\n]", " ", values))
  }
  table[] <- lapply(table, clean_cell_text)
  return(c(paste0("| ", paste(names(table), collapse = " | "), " |"),
           paste0("| ", paste(rep("---", ncol(table)), collapse = " | "), " |"),
           apply(table, 1, function(row) paste0("| ", paste(row, collapse = " | "), " |"))))
}
report_lines <- c(
  "# Raw train disruption data: descriptive analysis", "",
  sprintf("Input: `%s`. Contains %s records and %s variables. No raw records were removed.", input_file,
          format(number_of_records, big.mark = ","), ncol(raw_data)), "",
  "## Main findings", "",
  sprintf(paste0("- The median recorded duration is %.0f minutes, compared with a mean of %.2f ",
                 "minutes (including zero durations, excluding missing values). The higher mean ",
                 "indicates a right-skewed distribution."),
          median(reported_duration, na.rm = TRUE), mean(reported_duration, na.rm = TRUE)),
  sprintf(paste0("- The longest recorded duration is %s minutes (%.1f days), so extreme records ",
                 "warrant review."),
          format(max(reported_duration, na.rm = TRUE), big.mark = ","), max(reported_duration, na.rm = TRUE) / 1440),
  sprintf("- %s is the most frequent cause group: %s records (%.2f%%).", by_cause_group$group[1],
          format(by_cause_group$records[1], big.mark = ","), by_cause_group$pct_of_all_records[1]),
  sprintf(paste0("- Among cause groups with positive durations, %s has the longest median duration ",
                 "(%.0f minutes)."),
          by_cause_group$group[which.max(by_cause_group$median_minutes)], max(by_cause_group$median_minutes, na.rm = TRUE)),
  sprintf(paste0("- Annual recorded counts range from %s to %s. These counts are not adjusted for ",
                 "service volumes or changes in reporting."),
          format(min(by_year$records), big.mark = ","), format(max(by_year$records), big.mark = ",")),
  paste0("- Inspect the annual coverage table before year-to-year comparisons; an early last ",
         "observation can indicate a coverage gap."),
  sprintf(paste0("- %s durations are zero and %s are missing. %s recorded durations differ from the ",
                 "naive timestamp interval by more than one minute; investigate the source definition ",
                 "before recalculating durations."),
          sum(reported_duration == 0, na.rm = TRUE), sum(is.na(reported_duration)),
          format(sum(abs(reported_duration - timestamp_minutes) > 1, na.rm = TRUE), big.mark = ",")), "",
  "## Variable meanings and completeness", "",
  paste0("Definitions are inferred from column names and observed values; an official ",
         "codebook was not supplied. Missingness treats empty CSV cells and literal NA as ",
         "missing. Route and station fields may contain multiple values."), "",
  markdown_table(variable_dictionary), "",
  "## Data quality", "", markdown_table(quality_checks), "",
  paste0("Zero and negative durations are quality flags, not automatically errors to delete. ",
         "Extremely long events also require investigation before exclusion. Timestamp ",
         "comparisons use naive clock differences because the original timezone is ",
         "unspecified."), "",
  "## Duration distribution", "", markdown_table(duration_summary), "",
  paste0("This distribution includes all recorded finite durations. The group tables below ",
         "calculate duration statistics only for positive finite durations. Compare median ",
         "and mean to assess skew; inspect the longest records before interpreting extremes."), "",
  "## Annual patterns", "", markdown_table(by_year), "",
  "### Observed annual coverage", "", markdown_table(yearly_coverage), "",
  paste0("First and last timestamps indicate the observed range, not verified collection ",
         "completeness. Differences in collection, coding and service volumes may affect ",
         "comparisons across years."), "",
  "## Broad cause categories", "", markdown_table(by_cause_group), "",
  "## Most frequent reported causes (top 15)", "", markdown_table(head(by_cause, 15)), "",
  "## Most frequent route field values (top 10)", "", markdown_table(head(by_route, 10)), "",
  paste0("Each route value is counted as recorded, including combinations. Counts cannot ",
         "establish line reliability without the number of services operated."), "",
  "## Month of start (pooled across years)", "", markdown_table(by_month), "",
  "## Weekday of start (pooled across years)", "", markdown_table(by_weekday), "",
  "## Hour of start (pooled across years)", "", markdown_table(by_hour), "",
  paste0("These are counts, not exposure-adjusted rates. Calendar coverage and train-service ",
         "volumes differ. Missing or unparseable start timestamps appear as a missing group."), "",
  "## Ten longest recorded disruptions", "", markdown_table(longest_disruptions), "",
  "## Interpretation limits", "",
  paste0("- Records represent reported disruption events; they are not individual delayed ",
         "trains or passenger journeys."),
  paste0("- Total recorded minutes sum event durations. Concurrent events can overlap, so ",
         "these totals are not network downtime or passenger delay."),
  paste0("- The over-120-minute percentage uses positive finite durations as its denominator ",
         "and a strict greater-than threshold."),
  "- Associations are descriptive and do not establish causal effects.",
  "- Full tables are exported as CSV files. Plots are saved in descriptive_plots.pdf.", ""
)
writeLines(report_lines, file.path(output_folder, "raw_descriptive_report.md"))


##### 8. Four plots, one per page #####

# No external packages are required.
pdf(file.path(output_folder, "descriptive_plots.pdf"), width = 10, height = 7)
par(mar = c(5, 5, 4, 2))
barplot(by_year$records, names.arg = by_year$group, las = 2,
        col = "steelblue", main = "Recorded disruptions by source year", ylab = "Records")
hist(log10(reported_duration[valid_duration]), breaks = 50, col = "steelblue", border = "white",
     main = "Duration distribution (positive finite durations)",
     xlab = "log10(duration in minutes)", ylab = "Records")
par(mar = c(5, 12, 4, 2))
top_groups <- head(by_cause_group, 12)
barplot(rev(top_groups$records), names.arg = rev(top_groups$group), horiz = TRUE,
        las = 1, col = "steelblue", main = "Most frequent cause groups", xlab = "Records", cex.names = .8)
par(mar = c(5, 5, 4, 2))
barplot(by_hour$records, names.arg = by_hour$group, col = "steelblue",
        main = "Recorded disruptions by start hour", xlab = "Recorded hour (timezone unspecified)", ylab = "Records")
dev.off()

cat("Analysis complete. Outputs saved in:", normalizePath(output_folder), "\n")
print(duration_summary, row.names = FALSE)
print(quality_checks, row.names = FALSE)
