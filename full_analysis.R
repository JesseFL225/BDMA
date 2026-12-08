# =============================================================================
# BM04BIM Big Data Management and Analytics 2026-27 - Group Project, Part B
# Predicting disruption duration on the Dutch rail network
# =============================================================================
#
# Group 1: Ruben Ezinga, Jesse Fleischmann, Max Lukas, Mart Spierings,
#          Oliver Rubbens
#
# This single file contains the complete analysis behind the Part B report,
# from the raw Rijden de Treinen file to every table and figure in the report.
# It runs top to bottom without manual steps.
#
# HOW TO RUN
#   1. Open the repository folder (the folder that contains data/) as the
#      working directory, for example by opening Train-disruptions.Rproj.
#   2. Install the packages once:
#        install.packages(c("glmnet", "ranger", "xgboost", "Matrix"))
#   3. Run:  Rscript full_analysis.R    (or "Source" in RStudio)
#   Runtime is roughly 15 to 25 minutes on a laptop; most of it is model tuning.
#   Run R in a UTF-8 locale (default on macOS), because station names contain
#   accented characters.
#
# INPUT
#   data/disruptions_2011_2025_raw.csv   (62,540 records, 15 columns)
#   Source: https://www.rijdendetreinen.nl/open-data/treinstoringen, CC BY 4.0
#
# OUTPUT  (all written to full_analysis_output/)
#   clean data, cleaning audit, descriptive tables, validation and test
#   results, and all report figures. Nothing in data/ is changed.
#
# STRUCTURE (section numbers follow the report)
#   0  Setup
#   1  Data cleaning                         report Step 4, Appendix B
#   2  Descriptive analysis                  report Step 4, Appendix F
#   3  Target: 102 ten-minute classes        report Steps 1 and 3
#   4  Feature preparation                   report Step 4, Appendix A
#   5  Evaluation measures                   report Step 5
#   6  Models (baselines, logistic regression, random forest, XGBoost,
#      discrete-time survival)               report Step 5
#   7  Tuning on two forward folds           report Appendix C (Table C2)
#   8  Validation on 2024                    report Step 5, Appendix C
#   9  Model choice and final test on 2025   report Step 5, Appendix D and E
#   10 Report tables and figures             report Step 5, Appendices C to E
#   11 Extra report numbers: the numbers in the text and in the notes
#      under the tables and figures          report Steps 2 to 6, Appendices E and F
#
# NOT IN THIS FILE
#   Side experiments that did not make it into the report (predicting minutes
#   directly, history features, an ordinal model proposal) and the linkage pilot
#   of first NS messages (Python, 40 disruptions, cited in Steps 2, 5 and 6) are
#   in the repository under moddeling/ (folders 10, 11, 12 and 15). Section 11.6
#   counts the pilot numbers of the report from the pilot's saved results.
#
# AI USE
#   AI assistants supported coding and documentation. The group reviewed every
#   step and can explain every result.
# =============================================================================


# =============================================================================
# 0. SETUP
# =============================================================================

required_packages <- c("glmnet", "ranger", "xgboost", "Matrix")
missing_packages <- required_packages[!vapply(required_packages, requireNamespace,
                                              logical(1), quietly = TRUE)]
if (length(missing_packages) > 0) {
  stop("Install these packages first: ", paste(missing_packages, collapse = ", "))
}

RANDOM_SEED <- 42L          # one seed for every random step
TIMEZONE <- "Europe/Amsterdam"
RAW_DATA_PATH <- "data/disruptions_2011_2025_raw.csv"
OUTPUT_DIR <- "full_analysis_output"
dir.create(OUTPUT_DIR, recursive = TRUE, showWarnings = FALSE)
CLEAN_DATA_PATH <- file.path(OUTPUT_DIR, "disruptions_2011_2025_clean.csv")

# Years of the chronological split (report Step 4).
TRAINING_YEARS <- 2011:2023
VALIDATION_YEAR <- 2024L
TEST_YEAR <- 2025L

# Small helpers used throughout the file.
save_table <- function(table, file_name) {
  write.csv(table, file.path(OUTPUT_DIR, file_name), row.names = FALSE, na = "NA",
            fileEncoding = "UTF-8")
}
print_section <- function(title) cat("\n=====", title, "=====\n")
run_started_at <- Sys.time()


# =============================================================================
# 1. DATA CLEANING  (report Step 4 "Preparation of the data", Appendix B)
# =============================================================================
# Twelve rules are applied in a fixed order. A record is excluded at the first
# rule it fails; doubtful records are excluded, never corrected with an
# invented value. The raw file is never changed. In terms of the data quality
# issues of Session 3: rules 1 and 2 handle duplicates, rules 6 to 8 missing or
# invalid values, and rules 9, 10 and 12 inconsistent values; rules 3 to 5 and
# 11 set the scope.
print_section("1. Data cleaning")

MAX_DURATION_MINUTES <- 1440    # scope: disruptions that end within 24 hours
MAX_DIFFERENCE_MINUTES <- 1     # allowed gap between reported and computed duration
EXPECTED_RAW_RECORDS <- 62540

raw_records <- read.csv(RAW_DATA_PATH, colClasses = "character",
                        na.strings = c("", "NA"), check.names = FALSE,
                        fileEncoding = "UTF-8")
expected_columns <- c("rdt_id", "ns_lines", "rdt_lines", "rdt_lines_id",
  "rdt_station_names", "rdt_station_codes", "cause_nl", "cause_en",
  "statistical_cause_nl", "statistical_cause_en", "cause_group",
  "start_time", "end_time", "duration_minutes", "source_year")
stopifnot(identical(names(raw_records), expected_columns))
# In a non-UTF-8 locale read.csv() stops at the first accented character.
if (nrow(raw_records) != EXPECTED_RAW_RECORDS) {
  stop("Read ", nrow(raw_records), " of ", EXPECTED_RAW_RECORDS,
       " raw records. Run R in a UTF-8 locale, for example LC_ALL=C.UTF-8.")
}

# 1.1 Normalise text: collapse white space and turn text placeholders into NA.
records <- raw_records
for (column_name in names(records)) {
  values <- trimws(gsub("[[:space:]]+", " ", records[[column_name]]))
  values[!is.na(values) & tolower(values) %in% c("", "na", "nan", "null", "n/a")] <- NA
  records[[column_name]] <- values
}
n_records <- nrow(records)

empty_if_missing <- function(values) ifelse(is.na(values), "", values)
split_comma_list <- function(values) {
  lapply(empty_if_missing(values), function(text) {
    if (!nzchar(text)) character() else trimws(strsplit(text, ",", fixed = TRUE)[[1]])
  })
}

# 1.2 Domestic scope. Every route endpoint must be on an explicit Dutch list;
# unknown endpoints are never assumed to be Dutch. Bad Nieuweschans and
# Oldenzaal ARE Dutch stations near the border.
dutch_endpoints <- c("'s-Hertogenbosch", "Alkmaar", "Almelo", "Almere Oostvaarders",
  "Alphen a/d Rijn", "Amersfoort", "Amsterdam Centraal", "Apeldoorn", "Arnhem Centraal",
  "Baarn", "Bad Nieuweschans", "Breda", "Breda (HSL)", "Delfzijl", "Den Haag Centraal",
  "Den Haag HS", "Den Helder", "Deventer", "Dordrecht", "Ede-Wageningen", "Eemshaven",
  "Eindhoven", "Emmen", "Enkhuizen", "Enschede", "Geldermalsen", "Gouda", "Groningen",
  "Haarlem", "Harlingen Haven", "Heerlen", "Hengelo", "Hilversum", "Hoek van Holland Strand",
  "Hoorn", "Kampen", "Kerkrade Centrum", "Leeuwarden", "Leiden Centraal", "Lelystad Centrum",
  "Maastricht", "Maastricht Randwyck", "Mariënberg", "Nijmegen", "Oldenzaal", "Rhenen",
  "Roermond", "Roosendaal", "Rotterdam Centraal", "Rotterdam Centraal (HSL)",
  "Schiphol Airport", "Schiphol Airport (HSL)", "Sittard", "Stavoren", "Tiel", "Tilburg",
  "Uitgeest", "Utrecht Centraal", "Utrecht Maliebaan", "Veendam", "Venlo", "Vlissingen",
  "Winterswijk", "Woerden", "Zaandam", "Zandvoort aan Zee", "Zutphen", "Zwolle")
foreign_endpoints <- c("Aachen Hbf", "Antwerpen-Centraal", "Basel SBB", "Berlin Ostbahnhof",
  "Bielefeld Hbf", "Brussel-Zuid/Midi", "Brussels Airport-Zaventem", "Dortmund Hbf",
  "Düsseldorf Hbf", "Frankfurt (M) Hbf", "Gronau (Westf.)", "Hamm (Westf.)", "Innsbruck Hbf",
  "Leer (Ostfriesland)", "Liège-Guillemins", "Münster (Westf.) Hbf", "Paris-Nord",
  "Wien Hbf", "Zürich HB")

route_lists <- split_comma_list(records$rdt_lines)          # e.g. "Utrecht Centraal - Zwolle"
route_endpoints <- lapply(route_lists, function(routes) {
  unlist(strsplit(routes, " - ", fixed = TRUE))
})
all_endpoints <- sort(unique(unlist(route_endpoints)))
endpoint_classification <- data.frame(
  endpoint = all_endpoints,
  classification = ifelse(all_endpoints %in% dutch_endpoints, "NL",
                   ifelse(all_endpoints %in% foreign_endpoints, "foreign", "unresolved")))

# Foreign place names anywhere in the free-text location fields also count.
foreign_place_names <- c(
  "Aachen", "Antwerpen", "Antwerp", "Basel", "Berlin", "Berlijn", "Bielefeld",
  "Brussel", "Brussels", "Bruxelles", "Zaventem", "Dortmund", "Düsseldorf", "Dusseldorf",
  "Frankfurt", "Gronau", "Hamm", "Innsbruck", "Leer", "Liège", "Liege", "Luik",
  "Münster", "Munster", "Paris", "Parijs", "Wien", "Vienna", "Wenen", "Zürich", "Zurich",
  "London", "Londen", "St\\.? Pancras", "Ebbsfleet", "Ashford", "Calais", "Lille",
  "Köln", "Koln", "Keulen", "Hannover", "Bad Bentheim", "Emmerich", "Mönchengladbach",
  "Monchengladbach", "Kaldenkirchen", "Herzogenrath", "Hasselt", "Puurs", "Essen",
  "Duisburg", "Oberhausen", "Duitsland", "België", "Belgie", "Engeland", "Frankrijk",
  "Germany", "Belgium", "England", "France", "Oostenrijk", "Zwitserland")
# Whole words only, case-insensitive (so "Leer" does not match "Leerdam").
foreign_name_pattern <- paste0("(?i)(?<![[:alpha:]])(",
                               paste(foreign_place_names, collapse = "|"),
                               ")(?![[:alpha:]])")
location_text <- paste(empty_if_missing(records$ns_lines), empty_if_missing(records$rdt_lines),
                       empty_if_missing(records$rdt_station_names))
is_international <- vapply(route_endpoints, function(endpoints) any(endpoints %in% foreign_endpoints),
                           logical(1)) |
                    grepl(foreign_name_pattern, location_text, perl = TRUE)

# Evidence column for the exclusion log: which foreign names were found.
foreign_evidence <- vapply(seq_len(n_records), function(record_index) {
  name_matches <- regmatches(location_text[record_index],
                             gregexpr(foreign_name_pattern, location_text[record_index], perl = TRUE))[[1]]
  paste(unique(c(intersect(route_endpoints[[record_index]], foreign_endpoints), name_matches)),
        collapse = "; ")
}, character(1))

# A route is unresolved if it is missing, not of the form "A - B", has an
# endpoint on neither list, or its route ids do not match its route names.
is_unresolved_route <- vapply(seq_len(n_records), function(record_index) {
  routes <- route_lists[[record_index]]
  route_ids <- records$rdt_lines_id[record_index]
  length(routes) == 0 ||
    any(lengths(strsplit(routes, " - ", fixed = TRUE)) != 2) ||
    any(!route_endpoints[[record_index]] %in% c(dutch_endpoints, foreign_endpoints)) ||
    is.na(route_ids) ||
    length(routes) != length(split_comma_list(route_ids)[[1]])
}, logical(1))

# 1.3 Test messages and information-only messages (explicit patterns only).
message_text <- apply(records[, c("ns_lines", "rdt_lines", "cause_nl", "cause_en",
                                  "statistical_cause_nl", "statistical_cause_en")],
                      1, paste, collapse = " ")
is_test_message <- grepl(
  "(?i)\\b(testbericht(en)?|testmelding(en)?|test message(s)?|dummy|proefbericht)\\b",
  message_text, perl = TRUE)
information_phrases <- c("reisplanner", "reisinformatie", "vertrektijd", "meer info",
  "extra info", "aanvullende info", "extra uitleg", "toelichting", "app en site",
  "storingen-informatie", "tijdelijk geen actuele informatie")
is_information_message <- grepl(paste(information_phrases, collapse = "|"),
                                empty_if_missing(records$ns_lines), ignore.case = TRUE)

# 1.4 Times and durations. Times are local Dutch time. Ambiguous or
# non-existent times around the daylight-saving change are flagged.
parse_local_time <- function(text) as.POSIXct(text, format = "%Y-%m-%d %H:%M:%S", tz = TIMEZONE)
start_time <- parse_local_time(records$start_time)
end_time <- parse_local_time(records$end_time)
is_invalid_time <- function(original_text, parsed_time) {
  time_format <- "%Y-%m-%d %H:%M:%S"
  rendered_back <- format(parsed_time, time_format, tz = TIMEZONE)
  # Ambiguous: the same clock time also exists one hour earlier or later.
  is_ambiguous <-
    empty_if_missing(format(parsed_time - 3600, time_format, tz = TIMEZONE)) == empty_if_missing(original_text) |
    empty_if_missing(format(parsed_time + 3600, time_format, tz = TIMEZONE)) == empty_if_missing(original_text)
  is.na(original_text) | is.na(parsed_time) |
    empty_if_missing(rendered_back) != empty_if_missing(original_text) | is_ambiguous
}
reported_duration <- suppressWarnings(as.numeric(records$duration_minutes))
computed_duration <- as.numeric(difftime(end_time, start_time, units = "mins"))
duration_difference <- reported_duration - computed_duration
source_year <- suppressWarnings(as.integer(records$source_year))
start_year <- as.integer(format(start_time, "%Y", tz = TIMEZONE))

# 1.5 Identifiers: invalid ids, exact duplicates and ids used for different records.
has_invalid_id <- is.na(records$rdt_id) | !grepl("^[1-9][0-9]*$", empty_if_missing(records$rdt_id))
is_exact_duplicate <- duplicated(records)
is_unique_valid_record <- !is_exact_duplicate & !has_invalid_id
conflicting_ids <- names(which(table(records$rdt_id[is_unique_valid_record]) > 1))

# 1.6 The twelve cleaning rules, in the order of report Table B1.
rule_flags <- data.frame(
  exact_duplicate = is_exact_duplicate,
  invalid_or_conflicting_id = has_invalid_id | records$rdt_id %in% conflicting_ids,
  test_message = is_test_message,
  information_message = is_information_message,
  international_route = is_international,
  unresolved_route = is_unresolved_route,
  invalid_or_ambiguous_time = is_invalid_time(records$start_time, start_time) |
                              is_invalid_time(records$end_time, end_time),
  invalid_duration = !is.finite(reported_duration) | reported_duration <= 0,
  end_not_after_start = is.finite(computed_duration) & computed_duration <= 0,
  invalid_source_year = is.na(source_year) | is.na(start_year) | source_year != start_year |
                        source_year < 2011 | source_year > 2025,
  duration_over_limit = (is.finite(reported_duration) & reported_duration > MAX_DURATION_MINUTES) |
                        (is.finite(computed_duration) & computed_duration > MAX_DURATION_MINUTES),
  duration_mismatch = is.finite(duration_difference) &
                      abs(duration_difference) > MAX_DIFFERENCE_MINUTES)
rule_flags[is.na(rule_flags)] <- TRUE   # a check that cannot be evaluated excludes the record
rule_descriptions <- c("Exact duplicate rows", "Invalid or conflicting IDs", "Test messages",
  "Information and follow-up messages", "International service or foreign route/station",
  "Route cannot be classified reliably", "Missing/invalid/ambiguous time",
  "Missing, non-finite or non-positive duration", "End not after start",
  "Invalid or inconsistent source year", "Reported or calculated duration above 24 hours",
  "Duration difference above 1 minute")

# Apply the rules one after another and log how many records each removes.
is_kept <- rep(TRUE, n_records)
first_exclusion_reason <- rep(NA_character_, n_records)
cleaning_audit <- data.frame()
for (rule_index in seq_along(rule_flags)) {
  removed_now <- is_kept & rule_flags[[rule_index]]
  cleaning_audit <- rbind(cleaning_audit, data.frame(
    step = rule_index, rule = names(rule_flags)[rule_index],
    description = rule_descriptions[rule_index],
    rows_removed_in_this_step = sum(removed_now),
    rows_remaining = sum(is_kept) - sum(removed_now)))
  first_exclusion_reason[removed_now] <- names(rule_flags)[rule_index]
  is_kept[removed_now] <- FALSE
}
all_exclusion_reasons <- apply(rule_flags, 1, function(flag_row) {
  paste(names(rule_flags)[flag_row], collapse = ";")
})

# 1.7 Build the clean table. Times are stored in UTC; month, weekday
# (Monday = 1) and hour stay in local Dutch time.
clean_records <- records[is_kept, ]
clean_records$duration_minutes <- reported_duration[is_kept]
clean_records$source_year <- source_year[is_kept]
clean_records$start_time <- format(start_time[is_kept], "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
clean_records$end_time <- format(end_time[is_kept], "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
clean_records$calculated_minutes <- computed_duration[is_kept]
clean_records$difference_minutes <- duration_difference[is_kept]
clean_records$start_year <- start_year[is_kept]
clean_records$start_month <- as.integer(format(start_time[is_kept], "%m", tz = TIMEZONE))
clean_records$start_weekday <- as.integer(format(start_time[is_kept], "%u", tz = TIMEZONE))
clean_records$start_hour <- as.integer(format(start_time[is_kept], "%H", tz = TIMEZONE))
clean_records$long_disruption <- as.integer(reported_duration[is_kept] > 60)
# Missing stations and causes stay missing; we add indicators, we invent nothing.
clean_records$stations_missing <- is.na(clean_records$rdt_station_codes)
clean_records$cause_missing <- is.na(clean_records$cause_nl)
clean_records$cause_group[is.na(clean_records$cause_group)] <- "unknown"

excluded_records <- cbind(raw_records[!is_kept, ],
  source_csv_row = which(!is_kept) + 1L,
  first_exclusion_reason = first_exclusion_reason[!is_kept],
  all_exclusion_reasons = all_exclusion_reasons[!is_kept],
  foreign_evidence = foreign_evidence[!is_kept],
  calculated_minutes = computed_duration[!is_kept],
  difference_minutes = duration_difference[!is_kept])

# Records per year before and after cleaning (report Tables B2 and F2).
count_per_year <- function(selection) {
  as.integer(table(factor(source_year[selection], levels = 2011:2025)))
}
yearly_retention <- data.frame(year = 2011:2025,
                               raw_rows = count_per_year(rep(TRUE, n_records)),
                               clean_rows = count_per_year(is_kept))
yearly_retention$removed_rows <- yearly_retention$raw_rows - yearly_retention$clean_rows
yearly_retention$retained_pct <- round(100 * yearly_retention$clean_rows /
                                         yearly_retention$raw_rows, 2)
mismatch_by_year <- data.frame(
  year = 2011:2025,
  raw_records = yearly_retention$raw_rows,
  removed_for_duration_mismatch = count_per_year(first_exclusion_reason %in% "duration_mismatch"))
mismatch_by_year$share_of_raw_pct <- round(100 * mismatch_by_year$removed_for_duration_mismatch /
                                             mismatch_by_year$raw_records, 1)

# Checks: every raw record is either kept or logged, and the kept records
# satisfy all rules.
stopifnot(
  nrow(clean_records) + nrow(excluded_records) == n_records,
  !anyDuplicated(clean_records$rdt_id),
  sum(cleaning_audit$rows_removed_in_this_step) == nrow(excluded_records),
  !any(rowSums(rule_flags[is_kept, ]) > 0),
  all(clean_records$duration_minutes > 0 & clean_records$duration_minutes <= MAX_DURATION_MINUTES),
  all(abs(clean_records$difference_minutes) <= MAX_DIFFERENCE_MINUTES))

write.csv(clean_records, CLEAN_DATA_PATH, row.names = FALSE, na = "NA", fileEncoding = "UTF-8")
save_table(cleaning_audit, "B1_cleaning_steps.csv")
save_table(mismatch_by_year, "B2_duration_mismatch_by_year.csv")
save_table(yearly_retention, "yearly_retention.csv")
save_table(excluded_records, "excluded_records.csv")
save_table(endpoint_classification, "endpoint_classification.csv")
print(cleaning_audit[, c("step", "description", "rows_removed_in_this_step", "rows_remaining")],
      row.names = FALSE)
cat("Kept", nrow(clean_records), "of", n_records, "records\n")


# =============================================================================
# 2. DESCRIPTIVE ANALYSIS  (report Step 4 "Descriptive analysis", Appendix F)
# =============================================================================
# Produces report Figure 1, Tables F1 to F3 and Figures F1 to F3.
print_section("2. Descriptive analysis")

disruptions <- read.csv(CLEAN_DATA_PATH, na.strings = c("", "NA"))
number_of_disruptions <- nrow(disruptions)
duration <- disruptions$duration_minutes

# Share (in %) of a set of durations that is longer than a limit.
share_longer_than <- function(minutes, limit) mean(minutes > limit) * 100
share_over_60 <- function(minutes) share_longer_than(minutes, limit = 60)

# 2.1 The target is right-skewed: the mean is far above the median. The long
# tail is kept: an outlier rule such as the IQR rule of Session 3 would remove
# exactly the long disruptions that matter most to travellers.
cat("Median", median(duration), "min; mean", round(mean(duration)), "min;",
    round(share_over_60(duration), 1), "% longer than 60 min;",
    round(mean(duration >= 300) * 100, 1), "% 300 min or longer\n")

# Ten-minute classes: class 0 = [0, 10), ..., class 100 = [1000, 1010),
# class 101 = 1,010 minutes or more.
disruptions$duration_class <- pmin(duration %/% 10, 101)
class_counts <- table(factor(disruptions$duration_class, levels = 0:101))
cat("Largest class holds", round(max(class_counts) / number_of_disruptions * 100, 1),
    "% of the disruptions\n")

# 2.2 Duration by cause group (report Table F1).
summarise_duration <- function(minutes) {
  c(disruptions = length(minutes),
    first_quartile = unname(quantile(minutes, 0.25)),
    median = median(minutes),
    third_quartile = unname(quantile(minutes, 0.75)),
    share_over_60_pct = share_over_60(minutes))
}
cause_summary <- t(sapply(split(disruptions$duration_minutes, disruptions$cause_group),
                          summarise_duration))
duration_by_cause <- data.frame(
  cause_group = rownames(cause_summary),
  disruptions = cause_summary[, "disruptions"],
  share_of_disruptions_pct = round(cause_summary[, "disruptions"] / number_of_disruptions * 100, 1),
  first_quartile_minutes = cause_summary[, "first_quartile"],
  median_minutes = cause_summary[, "median"],
  third_quartile_minutes = cause_summary[, "third_quartile"],
  share_over_60_min_pct = round(cause_summary[, "share_over_60_pct"], 1),
  row.names = NULL)
duration_by_cause <- duration_by_cause[order(duration_by_cause$disruptions, decreasing = TRUE), ]
all_disruptions_summary <- summarise_duration(duration)
table_F1 <- rbind(duration_by_cause, data.frame(
  cause_group = "All disruptions", disruptions = number_of_disruptions,
  share_of_disruptions_pct = 100, first_quartile_minutes = all_disruptions_summary[["first_quartile"]],
  median_minutes = all_disruptions_summary[["median"]],
  third_quartile_minutes = all_disruptions_summary[["third_quartile"]],
  share_over_60_min_pct = round(all_disruptions_summary[["share_over_60_pct"]], 1)))
stopifnot(sum(duration_by_cause$disruptions) == number_of_disruptions)
save_table(table_F1, "F1_duration_by_cause_group.csv")
print(table_F1, row.names = FALSE)

# 2.3 Duration by start hour (local time). Night starts are rare but long.
hour_summary <- t(sapply(split(disruptions$duration_minutes, disruptions$start_hour),
                         summarise_duration))
duration_by_hour <- data.frame(
  start_hour = as.integer(rownames(hour_summary)),
  disruptions = hour_summary[, "disruptions"],
  median_minutes = hour_summary[, "median"],
  share_over_60_min_pct = round(hour_summary[, "share_over_60_pct"], 1),
  row.names = NULL)
is_night_start <- disruptions$start_hour >= 1 & disruptions$start_hour <= 5
cat("Night starts (01:00-05:59):", round(mean(is_night_start) * 100, 1), "% of disruptions,",
    round(share_over_60(duration[is_night_start]), 1), "% longer than 60 min\n")
save_table(duration_by_hour, "duration_by_start_hour.csv")

# 2.4 Entropy and information gain (course book, chapter 3: how a decision tree
# chooses its splits).
# Entropy is 0 bits when all disruptions fall in one class and 1 bit when two
# classes each hold half: entropy = -sum(p * log2(p)).
entropy <- function(classes) {
  shares <- table(classes) / length(classes)
  -sum(shares * log2(shares))
}
# One row per value of a variable: its share of the data and its entropy.
entropy_by_value <- function(values, classes) {
  value_counts <- aggregate(classes ~ values, FUN = length)
  value_entropies <- aggregate(classes ~ values, FUN = entropy)
  data.frame(value = value_counts$values,
             share_of_data = value_counts$classes / length(classes),
             entropy = value_entropies$classes)
}
# Information gain = entropy before the split - weighted entropy after it.
information_gain <- function(values, classes) {
  groups <- entropy_by_value(values, classes)
  entropy(classes) - sum(groups$share_of_data * groups$entropy)
}

disruptions$over_60 <- disruptions$duration_minutes > 60
entropy_over_60 <- entropy(disruptions$over_60)
candidate_variables <- list("cause group" = disruptions$cause_group,
                            "start hour" = disruptions$start_hour,
                            "weekday" = disruptions$start_weekday,
                            "month" = disruptions$start_month,
                            "start year" = disruptions$start_year)
gain_table <- data.frame(
  variable = names(candidate_variables),
  information_gain_bits = vapply(candidate_variables, information_gain, numeric(1),
                                 classes = disruptions$over_60),
  row.names = NULL)
gain_table$share_of_entropy_pct <- round(gain_table$information_gain_bits / entropy_over_60 * 100, 1)
save_table(gain_table, "information_gain.csv")
print(gain_table, row.names = FALSE)

# The same for the full target of 102 classes, in natural-log units of log loss.
entropy_102_classes <- entropy(disruptions$duration_class)
gain_102_classes_cause <- information_gain(disruptions$cause_group, disruptions$duration_class)
cat("102 classes: entropy", round(entropy_102_classes * log(2), 3), "nats; cause group removes",
    round(gain_102_classes_cause / entropy_102_classes * 100, 1), "%\n")

# 2.5 Per year (report Table F2). Before 2017 most records are removed by the
# duration check, and the remaining ones last much longer.
year_summary <- t(sapply(split(disruptions, disruptions$start_year), function(year_data) {
  c(median_minutes = median(year_data$duration_minutes),
    share_over_60_min_pct = share_over_60(year_data$duration_minutes),
    rolling_stock_pct = mean(year_data$cause_group == "rolling stock") * 100,
    unknown_cause_pct = mean(year_data$cause_group == "unknown") * 100)
}))
table_F2 <- data.frame(
  year = yearly_retention$year,
  raw_records = yearly_retention$raw_rows,
  clean_disruptions = yearly_retention$clean_rows,
  kept_pct = round(yearly_retention$retained_pct, 1),
  median_minutes = year_summary[as.character(yearly_retention$year), "median_minutes"],
  share_over_60_min_pct = round(year_summary[as.character(yearly_retention$year), "share_over_60_min_pct"], 1),
  rolling_stock_pct = round(year_summary[as.character(yearly_retention$year), "rolling_stock_pct"], 1),
  unknown_cause_pct = round(year_summary[as.character(yearly_retention$year), "unknown_cause_pct"], 1),
  row.names = NULL)
stopifnot(sum(table_F2$clean_disruptions) == number_of_disruptions)
save_table(table_F2, "F2_disruptions_per_year.csv")

# Report Table F3 and Figure F3: before and from 2017. In 2017 the source changed
# how disruptions are registered: NS announced them earlier, which added many
# short ones, and before 2017 the reported duration was defined differently
# (always shorter than end minus start). The duration check therefore removes
# most 2011-2016 records, and the few that remain are mostly long infrastructure
# disruptions without station information: a selection, not a typical sample.
# This is why the time-only survival model is also trained on 2017-2023 (section 8).
period_of <- function(years) ifelse(years <= 2016, "2011-2016", "2017-2025")
table_F3 <- do.call(rbind, lapply(c("2011-2016", "2017-2025"), function(period) {
  in_years <- period_of(yearly_retention$year) == period
  kept <- disruptions[period_of(disruptions$start_year) == period, ]
  raw_records <- sum(yearly_retention$raw_rows[in_years])
  data.frame(period = period,
             raw_records = raw_records,
             removed_by_duration_check = sum(mismatch_by_year$removed_for_duration_mismatch[in_years]),
             clean_disruptions = nrow(kept),
             kept_pct = round(100 * nrow(kept) / raw_records, 1),
             median_minutes = median(kept$duration_minutes),
             share_over_60_min_pct = round(share_over_60(kept$duration_minutes), 1),
             infrastructure_pct = round(mean(kept$cause_group == "infrastructure") * 100, 1),
             rolling_stock_pct = round(mean(kept$cause_group == "rolling stock") * 100, 1),
             stations_missing_pct = round(mean(kept$stations_missing) * 100, 1))
}))
stopifnot(sum(table_F3$clean_disruptions) == number_of_disruptions,
          sum(table_F3$raw_records) == sum(yearly_retention$raw_rows))
save_table(table_F3, "F3_before_and_from_2017.csv")
print(table_F3, row.names = FALSE)

# Figure F3: (A) what happens to the raw records of each year, (B) the median
# duration of the disruptions that are kept. Dashed line = the 2017 change.
removed_by_duration_check <- mismatch_by_year$removed_for_duration_mismatch
record_counts <- rbind(kept = yearly_retention$clean_rows,
                       duration_check = removed_by_duration_check,
                       other_rules = yearly_retention$removed_rows - removed_by_duration_check)
png(file.path(OUTPUT_DIR, "figure_F3_before_and_from_2017.png"),
    width = 2600, height = 1000, res = 300, pointsize = 10)
par(mfrow = c(1, 2), mar = c(4, 4.6, 2.6, 0.6), las = 1)
bar_positions <- barplot(record_counts, names.arg = yearly_retention$year, las = 2,
                         col = c("steelblue", "darkorange", "grey80"), border = "white",
                         ylim = c(0, 8000), main = "A. Raw records per year", ylab = "")
title(ylab = "Records", line = 3.4)
break_position <- mean(bar_positions[yearly_retention$year %in% c(2016, 2017)])
segments(break_position, 0, break_position, 5000, lty = 2)   # stops below the legend
legend("topleft", bty = "n", fill = c("steelblue", "darkorange", "grey80"), border = "white",
       legend = c("kept", "removed: duration check", "removed: other rules"))
bar_positions <- barplot(table_F2$median_minutes, names.arg = table_F2$year, las = 2,
                         col = ifelse(table_F2$year <= 2016, "lightblue", "steelblue"),
                         border = "white", ylim = c(0, 180),
                         main = "B. Median duration of the kept disruptions", ylab = "")
title(ylab = "Median duration (minutes)", line = 3.4)
abline(v = break_position, lty = 2)
text(x = bar_positions, y = table_F2$median_minutes + 7, labels = table_F2$median_minutes, cex = 0.7)
text(x = break_position + 0.3, y = 172, adj = 0, cex = 0.8,
     labels = "2017: registration change")
invisible(dev.off())

# 2.6 Report Figure 1: (A) the target, (B) duration by cause, (C) share over
# 60 minutes by start hour.
cause_order <- duration_by_cause$cause_group[order(duration_by_cause$median_minutes)]
disruptions$cause_group_ordered <- factor(disruptions$cause_group, levels = cause_order)
disruptions$log10_duration <- log10(disruptions$duration_minutes)
hour_colours <- ifelse(duration_by_hour$start_hour >= 1 & duration_by_hour$start_hour <= 5,
                       "lightblue", "steelblue")
share_300_or_longer <- round(mean(duration >= 300) * 100, 1)
share_over_60_all <- round(share_over_60(duration), 1)
share_night_pct <- round(mean(is_night_start) * 100, 0)

png(file.path(OUTPUT_DIR, "figure_1_descriptive_analysis.png"),
    width = 2600, height = 1000, res = 400, pointsize = 11)
par(mfrow = c(1, 3), mar = c(4, 4.4, 2.6, 0.6), las = 1, cex.main = 1)
# Panel A: one bar per ten-minute class; right = FALSE gives [0, 10), [10, 20), ...
hist(duration[duration < 300], breaks = seq(0, 300, by = 10), right = FALSE,
     col = "steelblue", border = "white", xaxt = "n",
     main = "A. Duration per 10-minute class", xlab = "Duration (minutes)", ylab = "")
axis(side = 1, at = seq(0, 300, by = 60))
title(ylab = "Number of disruptions", line = 3.3)
abline(v = median(duration), lty = 2)
text(x = median(duration) + 8, y = 5600, adj = 0, labels = paste("median", median(duration), "min"))
text(x = 298, y = 3400, adj = 1,
     labels = paste0(format(share_300_or_longer, nsmall = 1), "% last 300 min\nor longer (not shown)"))
# Panel B: box plot on a log scale, shortest median at the bottom.
par(mar = c(4, 7.2, 2.6, 0.6))
boxplot(log10_duration ~ cause_group_ordered, data = disruptions, horizontal = TRUE,
        outline = FALSE, col = "lightblue", frame = FALSE, xaxt = "n", ylim = log10(c(1, 1500)),
        main = "B. Duration by cause group", xlab = "Duration (minutes, log scale)", ylab = "")
minute_ticks <- c(1, 10, 60, 600)
axis(side = 1, at = log10(minute_ticks), labels = minute_ticks)
abline(v = log10(60), lty = 2)
# Panel C: lighter bars mark the rare night starts.
par(mar = c(4, 4.4, 2.6, 0.6))
bar_positions <- barplot(duration_by_hour$share_over_60_min_pct, col = hour_colours,
                         border = "white", ylim = c(0, 100), main = "C. Over 60 min, by start hour",
                         xlab = "Start hour", ylab = "Longer than 60 min (%)")
axis(side = 1, at = bar_positions[c(1, 7, 13, 19, 24)], labels = c("0", "6", "12", "18", "23"),
     tick = FALSE, line = -0.6)
abline(h = share_over_60_all, lty = 2)
text(x = bar_positions[24], y = share_over_60_all + 6, adj = 1,
     labels = paste0("all hours: ", format(share_over_60_all, nsmall = 1), "%"))
text(x = bar_positions[8], y = 74, adj = 0,
     labels = paste0("01-05h: only ", share_night_pct, "% of\nall disruptions"))
invisible(dev.off())

# 2.7 Figure F1: share of disruptions still going after t minutes, per cause group.
time_points <- 0:300
share_still_going <- function(minutes) {
  vapply(time_points, function(limit) share_longer_than(minutes, limit), numeric(1))
}
shown_groups <- c("infrastructure", "accidents", "external", "rolling stock")
group_colours <- c("darkmagenta", "darkgoldenrod", "darkgreen", "dodgerblue")  # colour-blind safe
all_disruptions_curve <- share_still_going(duration)
group_curves <- lapply(shown_groups, function(group) {
  share_still_going(duration[disruptions$cause_group == group])
})
value_at_60 <- c(vapply(group_curves, function(curve) curve[time_points == 60], numeric(1)),
                 all_disruptions_curve[time_points == 60])

png(file.path(OUTPUT_DIR, "figure_F1_still_going.png"),
    width = 1800, height = 1100, res = 300, pointsize = 10)
par(mar = c(4, 4.4, 2.6, 1), las = 1)
plot(time_points, all_disruptions_curve, type = "n", ylim = c(0, 100), xaxt = "n", bty = "l",
     main = "Share of disruptions still going after t minutes",
     xlab = "Minutes since the first message (t)", ylab = "Still going (%)")
axis(side = 1, at = c(0, 30, 60, 120, 180, 240, 300))
abline(v = c(30, 60, 120), col = "grey85")
lines(time_points, all_disruptions_curve, lwd = 2, lty = 2)
for (group_index in seq_along(shown_groups)) {
  lines(time_points, group_curves[[group_index]], lwd = 2, col = group_colours[group_index])
}
legend_order <- order(value_at_60, decreasing = TRUE)
legend("topright", title = "Still going after 60 minutes",
       legend = paste0(c(shown_groups, "all disruptions"), ": ",
                       format(round(value_at_60, 1), nsmall = 1), "%")[legend_order],
       col = c(group_colours, "black")[legend_order], lty = c(1, 1, 1, 1, 2)[legend_order],
       lwd = 2, bty = "n")
invisible(dev.off())

# 2.8 Figure F2: entropy chart. Bar width = share of the disruptions with that
# value, bar height = entropy of that group; the area between the dashed line
# and the bars is the information gain.
cause_groups_entropy <- entropy_by_value(disruptions$cause_group, disruptions$over_60)
cause_groups_entropy <- cause_groups_entropy[order(cause_groups_entropy$share_of_data, decreasing = TRUE), ]
start_hours_entropy <- entropy_by_value(disruptions$start_hour, disruptions$over_60)
draw_entropy_chart <- function(groups, chart_title, x_label, y_label) {
  barplot(groups$entropy, width = groups$share_of_data, space = 0, col = "steelblue",
          border = NA, xlim = c(0, 1), ylim = c(0, 1.05), main = chart_title,
          xlab = x_label, ylab = y_label)
  axis(side = 1, at = c(0, 0.25, 0.5, 0.75, 1), labels = c("0%", "25%", "50%", "75%", "100%"))
  abline(v = cumsum(groups$share_of_data), col = "white", lwd = 0.6)
  abline(h = entropy_over_60, lty = 2)
}
png(file.path(OUTPUT_DIR, "figure_F2_entropy_chart.png"),
    width = 2400, height = 1000, res = 300, pointsize = 10)
par(mfrow = c(1, 2), mar = c(4.2, 4.2, 3, 0.8), las = 1)
draw_entropy_chart(cause_groups_entropy,
  chart_title = paste0("Cause group: information gain ",
                       format(round(gain_table$information_gain_bits[1], 2), nsmall = 2), " bits"),
  x_label = "Share of the disruptions (one bar per cause group)",
  y_label = "Entropy of 'longer than 60 min' (bits)")
bar_middles <- cumsum(cause_groups_entropy$share_of_data) - cause_groups_entropy$share_of_data / 2
text(x = bar_middles[1:2], y = 0.4, labels = cause_groups_entropy$value[1:2], col = "white", cex = 0.8)
text(x = bar_middles[3:4], y = 0.4, labels = cause_groups_entropy$value[3:4], col = "white",
     cex = 0.8, srt = 90)
mtext(paste0("dashed line: all disruptions together, ",
             format(round(entropy_over_60, 2), nsmall = 2), " bits"),
      side = 3, line = 0.1, adj = 0, cex = 0.7)
draw_entropy_chart(start_hours_entropy,
  chart_title = paste0("Start hour: information gain ",
                       format(round(gain_table$information_gain_bits[2], 2), nsmall = 2), " bits"),
  x_label = "Share of the disruptions (one bar per start hour, 0 to 23)", y_label = "")
mtext("narrow bars on the left: starts between 01:00 and 05:00",
      side = 3, line = 0.1, adj = 0, cex = 0.7)
invisible(dev.off())


# =============================================================================
# 3. TARGET: 102 TEN-MINUTE DURATION CLASSES  (report Steps 1 and 3)
# =============================================================================
# Classes [0, 10), [10, 20), ..., [1000, 1010) and an open final class of
# 1,010 minutes or more. The cut-off of the open class is chosen on the
# TRAINING years only: the open class should be about as large as an average
# ten-minute class.
print_section("3. Target classes")

training_durations <- disruptions$duration_minutes[disruptions$start_year %in% TRAINING_YEARS]
candidate_cutoffs <- seq(10, ceiling(max(training_durations) / 10) * 10, by = 10)
cutoff_candidates <- do.call(rbind, lapply(candidate_cutoffs, function(cutoff) {
  regular_class_counts <- tabulate(floor(training_durations[training_durations < cutoff] / 10) + 1L,
                                   nbins = cutoff / 10)
  open_class_count <- sum(training_durations >= cutoff)
  data.frame(cutoff_minutes = cutoff, open_class_count = open_class_count,
             mean_regular_class_count = mean(regular_class_counts),
             absolute_gap = abs(open_class_count - mean(regular_class_counts)))
}))
# Smallest gap; in a tie the smaller cut-off (fewer classes).
selected_cutoff <- cutoff_candidates$cutoff_minutes[
  order(cutoff_candidates$absolute_gap, cutoff_candidates$cutoff_minutes)[1]]
stopifnot(selected_cutoff == 1010)

class_lower_bounds <- seq(0, selected_cutoff, by = 10)
duration_classes <- data.frame(
  class_id = seq_along(class_lower_bounds) - 1L,
  label = c(sprintf("%04d_%04d", head(class_lower_bounds, -1), tail(class_lower_bounds, -1)),
            sprintf("%04d_plus", selected_cutoff)),
  lower_inclusive_minutes = class_lower_bounds,
  upper_exclusive_minutes = c(tail(class_lower_bounds, -1), Inf))
CLASS_LABELS <- duration_classes$label
N_CLASSES <- length(CLASS_LABELS)
stopifnot(N_CLASSES == 102)

# Class id (0 to 101) of a duration in minutes.
assign_duration_class <- function(minutes) {
  as.integer(pmin(floor(minutes / 10), selected_cutoff / 10))
}
stopifnot(identical(assign_duration_class(c(9, 10, 19, 20, 1009, 1010, 1440)),
                    c(0L, 1L, 1L, 2L, 100L, 101L, 101L)))
cat("Open class from", selected_cutoff, "minutes;", N_CLASSES, "classes\n")


# =============================================================================
# 4. FEATURE PREPARATION  (report Step 4 "Features and leakage", Appendix A)
# =============================================================================
# All features come from the clean table. End time, duration and the
# statistical cause are never features. Everything that is learned (category
# lists, medians, scaling, the 20 most frequent routes) is learned on the
# training years only, and relearned for every tuning fold.
#
# Two information scenarios:
#   time_only        - 45 columns from the start time, known at the first message
#   archived_context - adds cause group, routes and stations as finally
#                      recorded (may be revised after the first message)

parse_utc_time <- function(text) as.POSIXct(text, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")

# Split "a, b, c" into unique tokens; empty input gives an empty vector.
split_tokens <- function(values) {
  lapply(values, function(text) {
    if (is.na(text) || !nzchar(trimws(text))) return(character())
    tokens <- unique(trimws(strsplit(text, ",", fixed = TRUE)[[1]]))
    tokens[nzchar(tokens)]
  })
}

# Raw features per disruption. Nothing is learned here.
build_raw_features <- function(data) {
  start_utc <- parse_utc_time(data$start_time)
  start_hour <- as.integer(format(start_utc, "%H", tz = TIMEZONE))
  start_weekday <- as.integer(format(start_utc, "%u", tz = TIMEZONE))   # Monday = 1
  start_month <- as.integer(format(start_utc, "%m", tz = TIMEZONE))
  time_features <- data.frame(
    hour = start_hour, weekday = start_weekday, month = start_month,
    weekend = as.integer(start_weekday >= 6),
    rush_hour = as.integer(start_weekday <= 5 &
                           ((start_hour >= 7 & start_hour < 9) | (start_hour >= 16 & start_hour < 19))))

  affected_routes <- split_tokens(data$rdt_lines_id)
  affected_stations <- split_tokens(toupper(data$rdt_station_codes))
  context_features <- time_features
  context_features$route_count <- ifelse(lengths(affected_routes) == 0, NA_real_, lengths(affected_routes))
  context_features$station_count <- ifelse(lengths(affected_stations) == 0, NA_real_, lengths(affected_stations))
  context_features$routes_missing <- as.integer(lengths(affected_routes) == 0)
  context_features$stations_missing <- as.integer(lengths(affected_stations) == 0)
  # Five large hub stations, fixed in advance (not chosen with the outcome).
  hub_codes <- c(Amsterdam_Centraal = "ASD", Utrecht_Centraal = "UT", Rotterdam_Centraal = "RTD",
                 Schiphol_Airport = "SHL", Den_Haag_Centraal = "GVC")
  for (hub_name in names(hub_codes)) {
    context_features[[paste0("hub_", hub_name)]] <- vapply(affected_stations, function(codes) {
      as.integer(hub_codes[[hub_name]] %in% codes)
    }, integer(1))
  }
  cause_group <- trimws(data$cause_group)
  cause_is_missing <- is.na(cause_group) | !nzchar(cause_group)
  context_features$cause_group <- ifelse(cause_is_missing, "__MISSING__", cause_group)
  context_features$cause_missing <- as.integer(cause_is_missing | tolower(cause_group) == "unknown" |
                                               data$cause_missing %in% c("TRUE", "1"))
  list(time_only = time_features, archived_context = context_features, routes = affected_routes)
}

# Learn the preprocessing on the training rows only.
fit_preprocessor <- function(raw_features, training_rows, feature_set, number_of_top_routes = 20L) {
  training_data <- raw_features[[feature_set]][training_rows, , drop = FALSE]
  categorical_levels <- list(hour = as.character(0:23), weekday = as.character(1:7),
                             month = as.character(1:12))
  if ("cause_group" %in% names(training_data)) {
    # Causes seen in training, plus explicit tokens for missing and unseen causes.
    seen_causes <- setdiff(unique(training_data$cause_group), c("__MISSING__", "__UNSEEN__"))
    categorical_levels$cause_group <- c(sort(seen_causes), "__MISSING__", "__UNSEEN__")
  }
  numeric_columns <- setdiff(names(training_data), names(categorical_levels))
  # Missing numbers (station count before 2017) get the training median
  # (imputation, Session 3). They are missing for every record before 2017, so
  # the missingness depends on the year, which we observe (MAR, Session 3).
  training_medians <- vapply(training_data[numeric_columns], function(values) {
    if (all(is.na(values))) 0 else median(values, na.rm = TRUE)
  }, numeric(1))
  for (column_name in numeric_columns) {
    training_data[[column_name]][is.na(training_data[[column_name]])] <- training_medians[[column_name]]
  }
  training_means <- vapply(training_data[numeric_columns], mean, numeric(1))
  training_sds <- vapply(training_data[numeric_columns], sd, numeric(1))
  training_sds[!is.finite(training_sds) | training_sds == 0] <- 1
  # The most frequent training routes (ties broken alphabetically).
  route_frequency <- table(unlist(raw_features$routes[training_rows], use.names = FALSE))
  route_ranking <- order(-as.numeric(route_frequency), names(route_frequency))
  top_routes <- if (feature_set == "archived_context") {
    head(names(route_frequency)[route_ranking], number_of_top_routes)
  } else character()
  list(feature_set = feature_set, categorical_levels = categorical_levels,
       numeric_columns = numeric_columns, medians = training_medians,
       means = training_means, sds = training_sds, top_routes = top_routes)
}

# Turn raw features into a numeric model matrix with the learned preprocessing:
# one-hot categories, imputed and standardised numbers, route flags. The one-hot
# encoding of Session 3 is built by hand rather than with model.matrix(), so the
# levels stay fixed on the training years and an unseen cause gets its own column.
apply_preprocessor <- function(raw_features, rows, preprocessor) {
  feature_data <- raw_features[[preprocessor$feature_set]][rows, , drop = FALSE]
  model_matrix <- matrix(numeric(), nrow = length(rows), ncol = 0)
  for (column_name in names(preprocessor$categorical_levels)) {
    known_levels <- preprocessor$categorical_levels[[column_name]]
    values <- as.character(feature_data[[column_name]])
    values[is.na(values)] <- "__MISSING__"
    values[!values %in% known_levels] <- "__UNSEEN__"
    one_hot <- outer(values, known_levels, "==") * 1
    colnames(one_hot) <- paste(column_name, make.names(known_levels, unique = TRUE), sep = "_")
    model_matrix <- cbind(model_matrix, one_hot)
  }
  for (column_name in preprocessor$numeric_columns) {
    values <- feature_data[[column_name]]
    values[is.na(values)] <- preprocessor$medians[[column_name]]
    standardised <- matrix((values - preprocessor$means[[column_name]]) / preprocessor$sds[[column_name]],
                           ncol = 1, dimnames = list(NULL, column_name))
    model_matrix <- cbind(model_matrix, standardised)
  }
  for (route_id in preprocessor$top_routes) {
    route_flag <- matrix(vapply(raw_features$routes[rows], function(routes) as.numeric(route_id %in% routes),
                                numeric(1)),
                         ncol = 1, dimnames = list(NULL, paste0("route_", make.names(route_id))))
    model_matrix <- cbind(model_matrix, route_flag)
  }
  storage.mode(model_matrix) <- "double"
  stopifnot(all(is.finite(model_matrix)), !anyDuplicated(colnames(model_matrix)))
  model_matrix
}

# Read the clean data once, with every column as text (as the models expect).
model_data <- read.csv(CLEAN_DATA_PATH, colClasses = "character", na.strings = c("", "NA"))
model_data_raw_features <- build_raw_features(model_data)
model_data_start_utc <- parse_utc_time(model_data$start_time)
model_data_end_utc <- parse_utc_time(model_data$end_time)
model_data_local_year <- as.integer(format(model_data_start_utc, "%Y", tz = TIMEZONE))
model_data_duration <- as.numeric(model_data$duration_minutes)

# Build training, validation and test sets for a chronological split.
# Test outcomes stay hidden (NA) unless include_test_outcomes = TRUE, which is
# only used once, after the model choice is frozen (section 9).
prepare_split <- function(train_years, validation_year, test_year = TEST_YEAR,
                          include_test_outcomes = FALSE) {
  stopifnot(max(train_years) < validation_year, validation_year < test_year)
  split_label <- rep("outside_requested_years", nrow(model_data))
  split_label[model_data_local_year %in% train_years] <- "train"
  split_label[model_data_local_year == validation_year] <- "validation"
  split_label[model_data_local_year == test_year] <- "test"
  # A training disruption that was still going when the validation year began
  # would leak validation-time information: it is left out.
  validation_start <- as.POSIXct(sprintf("%d-01-01 00:00:00", validation_year), tz = TIMEZONE)
  attr(validation_start, "tzone") <- "UTC"     # same moment, written in UTC like the end times
  still_running_at_boundary <- split_label == "train" & model_data_end_utc >= validation_start
  split_label[still_running_at_boundary] <- "excluded_boundary"

  class_id <- assign_duration_class(model_data_duration)
  outcome_visible <- split_label %in% c("train", "validation") |
                     (include_test_outcomes & split_label == "test")
  class_id[!outcome_visible] <- NA_integer_

  training_rows <- which(split_label == "train")
  preprocessors <- list(
    time_only = fit_preprocessor(model_data_raw_features, training_rows, "time_only"),
    archived_context = fit_preprocessor(model_data_raw_features, training_rows, "archived_context"))
  build_part <- function(part_name) {
    rows <- which(split_label == part_name)
    # Cause group as the model sees it (training vocabulary, missing/unseen tokens).
    cause_levels <- preprocessors$archived_context$categorical_levels$cause_group
    cause_group <- model_data_raw_features$archived_context$cause_group[rows]
    cause_group[!cause_group %in% cause_levels] <- "__UNSEEN__"
    list(ids = model_data$rdt_id[rows],
         X = lapply(preprocessors, function(preprocessor) {
           apply_preprocessor(model_data_raw_features, rows, preprocessor)
         }),
         class_id = class_id[rows],
         duration_minutes = ifelse(outcome_visible[rows], model_data_duration[rows], NA_real_),
         start_date = format(model_data_start_utc[rows], "%Y-%m-%d", tz = TIMEZONE),
         cause_group = cause_group,
         raw_cause_group = ifelse(is.na(model_data$cause_group[rows]), "unknown",
                                  model_data$cause_group[rows]))
  }
  list(train = build_part("train"), validation = build_part("validation"), test = build_part("test"),
       boundary_exclusions = sum(still_running_at_boundary), preprocessors = preprocessors)
}


# =============================================================================
# 5. EVALUATION MEASURES  (report Step 5 "Training and evaluation")
# =============================================================================
# Every model returns a probability for each of the 102 classes. The primary
# measure is log loss: the average of -log(probability given to the class that
# occurred). It punishes a confident wrong forecast far more than an honest
# uncertain one. exp(-log loss) is the geometric-mean probability on the true
# class (random guessing: 1/102 = 0.98%).

THRESHOLDS_MINUTES <- c(30L, 60L, 120L)

# Area under the ROC curve (AUC, Session 5; 0.5 = no ranking ability). The rank
# formula gives the area under the ROC curve over all thresholds: the AUC equals
# the Mann-Whitney-Wilcoxon measure (course book, chapter 8).
compute_auc <- function(score, is_positive) {
  score_ranks <- rank(score)
  n_positive <- sum(is_positive)
  n_negative <- sum(!is_positive)
  (sum(score_ranks[is_positive]) - n_positive * (n_positive + 1) / 2) / (n_positive * n_negative)
}

# Evaluate one probability matrix (rows = disruptions, columns = 102 classes)
# against the true class ids (0 to 101) and the true durations.
evaluate_forecast <- function(probabilities, true_class_id, true_duration) {
  stopifnot(ncol(probabilities) == N_CLASSES, nrow(probabilities) == length(true_class_id),
            !anyNA(true_class_id), all(probabilities >= 0),
            all(abs(rowSums(probabilities) - 1) < 1e-8))
  n_cases <- nrow(probabilities)
  true_column <- true_class_id + 1L
  predicted_column <- max.col(probabilities, ties.method = "first")   # most likely class
  class_offset <- predicted_column - true_column                       # < 0: forecast too short
  probability_on_truth <- probabilities[cbind(seq_len(n_cases), true_column)]
  log_loss_per_case <- -log(probability_on_truth)

  # Cumulative distribution: P(duration falls in class 1..k).
  cumulative <- t(apply(probabilities, 1, cumsum))
  cumulative[, N_CLASSES] <- 1
  observed_cumulative <- outer(true_column, 1:(N_CLASSES - 1), `<=`) * 1
  # Ranked probability score: squared error of the cumulative forecast.
  rps_per_case <- rowMeans((cumulative[, 1:(N_CLASSES - 1)] - observed_cumulative)^2)

  # Central 80% range: from the class where the cumulative probability first
  # reaches 10% to the class where it first reaches 90%.
  lower_column <- apply(cumulative, 1, function(row) which(row >= 0.1)[1])
  upper_column <- apply(cumulative, 1, function(row) which(row >= 0.9)[1])
  range_width <- duration_classes$upper_exclusive_minutes[upper_column] -
                 duration_classes$lower_inclusive_minutes[lower_column]
  range_covers_truth <- true_column >= lower_column & true_column <= upper_column
  # Predicted median class, to see whether forecasts lean short or long.
  median_column <- apply(cumulative, 1, function(row) which(row >= 0.5)[1])

  # Decision level: P(the disruption ends before 30, 60, 120 minutes).
  threshold_results <- do.call(rbind, lapply(THRESHOLDS_MINUTES, function(threshold) {
    probability_ends_before <- cumulative[, threshold / 10]
    ended_before <- true_duration < threshold
    data.frame(threshold_minutes = threshold,
               predicted_rate = mean(probability_ends_before),
               observed_rate = mean(ended_before),
               brier_score = mean((probability_ends_before - ended_before)^2),
               auc = compute_auc(probability_ends_before, ended_before))
  }))

  summary <- data.frame(
    n = n_cases,
    log_loss = mean(log_loss_per_case),
    geometric_mean_probability_on_truth = exp(-mean(log_loss_per_case)),
    exact_class = mean(class_offset == 0),
    within_one_class = mean(abs(class_offset) <= 1),
    rps = mean(rps_per_case),
    central80_coverage = mean(range_covers_truth),
    mean_finite_80pct_width_minutes = mean(range_width[is.finite(range_width)]),
    median_too_short = mean(median_column < true_column),
    median_too_long = mean(median_column > true_column))
  list(summary = summary, thresholds = threshold_results,
       per_case = data.frame(log_loss = log_loss_per_case, rps = rps_per_case,
                             exact = class_offset == 0))
}

# 95% interval for a difference in log loss, resampling whole calendar days
# (disruptions on the same day are not independent). 500 resamples.
bootstrap_by_day <- function(loss_difference, dates, n_resamples = 500) {
  daily_sums <- tapply(loss_difference, dates, sum)
  daily_counts <- table(factor(dates, levels = names(daily_sums)))
  set.seed(RANDOM_SEED)
  resampled_means <- replicate(n_resamples, {
    sampled_days <- sample.int(length(daily_sums), replace = TRUE)
    sum(daily_sums[sampled_days]) / sum(daily_counts[sampled_days])
  })
  c(mean = mean(loss_difference),
    lower_95 = unname(quantile(resampled_means, 0.025)),
    upper_95 = unname(quantile(resampled_means, 0.975)))
}


# =============================================================================
# 6. MODELS  (report Step 5 "Models")
# =============================================================================
# Each model has a fit function and a predict function. Every predict function
# returns a matrix of 102 class probabilities per disruption. No model may give
# a class probability of exactly zero (log loss would be infinite), so each
# model has a small, fixed smoothing step that is part of the model itself.

PROBABILITY_FLOOR <- 1e-15

# Rescale each row so the 102 probabilities sum to 1.
normalise_rows <- function(probabilities) probabilities / rowSums(probabilities)

# Most likely class per row (first maximum), as a class label.
most_likely_class <- function(probabilities) CLASS_LABELS[max.col(probabilities, ties.method = "first")]

# 6.1 Frequency baselines: what NS knows without a model. They predict the base
# rate of every class (course book, chapter 7: baseline performance), overall or
# within the cause group.
# Global: the historical share of each class (Laplace smoothing, +1 per class).
fit_global_baseline <- function(class_id, smoothing = 1) {
  class_counts <- tabulate(class_id + 1L, nbins = N_CLASSES)
  (class_counts + smoothing) / (length(class_id) + N_CLASSES * smoothing)
}
predict_global_baseline <- function(class_shares, n_rows) {
  matrix(class_shares, nrow = n_rows, ncol = N_CLASSES, byrow = TRUE)
}

# Cause group: the historical share of each class within the cause group,
# shrunk towards the global shares with a prior weight of 102 disruptions:
# P(class k | group g) = (n_gk + 102 * P_global(k)) / (n_g + 102).
fit_cause_baseline <- function(class_id, cause_group, prior_weight = 102) {
  global_shares <- fit_global_baseline(class_id)
  groups <- sort(unique(cause_group))
  shares_by_group <- t(vapply(groups, function(group) {
    group_counts <- tabulate(class_id[cause_group == group] + 1L, nbins = N_CLASSES)
    (group_counts + prior_weight * global_shares) / (sum(group_counts) + prior_weight)
  }, numeric(N_CLASSES)))
  list(global_shares = global_shares, shares_by_group = shares_by_group)
}
predict_cause_baseline <- function(baseline, cause_group) {
  probabilities <- predict_global_baseline(baseline$global_shares, length(cause_group))
  group_row <- match(cause_group, rownames(baseline$shares_by_group))
  known <- which(!is.na(group_row))      # a cause not seen in training keeps the global shares
  probabilities[known, ] <- baseline$shares_by_group[group_row[known], , drop = FALSE]
  probabilities
}

# 6.2 Multinomial logistic regression with a ridge penalty (glmnet, alpha = 0).
# Logistic regression is a classification model of Session 4; the ridge penalty
# is the L2 regularization of Session 5, which limits overfitting.
# glmnet needs every class in the response: one extra pseudo-row at the mean of
# the features carries one count for each of the 102 classes.
fit_logistic <- function(features, class_id, lambdas) {
  response <- matrix(0, nrow(features) + 1L, N_CLASSES, dimnames = list(NULL, CLASS_LABELS))
  response[cbind(seq_len(nrow(features)), class_id + 1L)] <- 1
  response[nrow(response), ] <- 1
  augmented_features <- rbind(features, colMeans(features))
  # Convergence settings: glmnet 5 takes them as a control list, glmnet 4 as arguments.
  convergence_settings <- list(thresh = 1e-7, maxit = 100000)
  if (utils::packageVersion("glmnet") >= "5.0") convergence_settings <- list(control = convergence_settings)
  set.seed(RANDOM_SEED)
  fitted_model <- do.call(glmnet::glmnet, c(list(
    x = augmented_features, y = response, family = "multinomial", alpha = 0,
    lambda = sort(lambdas, decreasing = TRUE), standardize = FALSE, intercept = TRUE,
    type.multinomial = "ungrouped"), convergence_settings))
  stopifnot(fitted_model$jerr == 0)
  fitted_model
}
predict_logistic <- function(fitted_model, features, lambda) {
  predicted <- predict(fitted_model, newx = features, s = lambda, type = "response")
  probabilities <- matrix(predicted[, , 1], nrow = nrow(features), ncol = N_CLASSES)
  normalise_rows(pmax(probabilities, PROBABILITY_FLOOR))
}

# 6.3 Random forest of probability trees (ranger). 200 trees, depth at most 12.
# A random forest is an ensemble of decision trees (Session 4; ensemble methods
# in the course book, chapter 12).
# The forest is mixed 99/1 with the smoothed training class shares, so that
# classes the trees never predict keep a small probability.
FOREST_PRIOR_WEIGHT <- 0.01
fit_forest <- function(features, class_id, setting) {
  class_counts <- tabulate(class_id + 1L, nbins = N_CLASSES)
  # Only classes that occur in the training data can be a ranger outcome.
  response <- factor(CLASS_LABELS[class_id + 1L], levels = CLASS_LABELS[class_counts > 0])
  variables_per_split <- if (setting$mtry_rule == "sqrt") floor(sqrt(ncol(features))) else floor(ncol(features) / 2)
  forest <- ranger::ranger(x = features, y = response, probability = TRUE, num.trees = 200L,
                           mtry = max(1L, variables_per_split), min.node.size = setting$min_node_size,
                           max.depth = 12L, num.threads = 2L, seed = RANDOM_SEED,
                           importance = "none", write.forest = TRUE, oob.error = FALSE)
  list(forest = forest,
       training_shares = (class_counts + 1) / (sum(class_counts) + N_CLASSES))
}
predict_forest <- function(model, features) {
  forest_probabilities <- predict(model$forest, data = features, num.threads = 2L)$predictions
  probabilities <- matrix(0, nrow(features), N_CLASSES, dimnames = list(NULL, CLASS_LABELS))
  probabilities[, colnames(forest_probabilities)] <- forest_probabilities
  probabilities <- (1 - FOREST_PRIOR_WEIGHT) * probabilities +
                   FOREST_PRIOR_WEIGHT * matrix(model$training_shares, nrow(features), N_CLASSES, byrow = TRUE)
  unname(normalise_rows(probabilities))
}

# 6.4 Multiclass XGBoost (softmax over the 102 classes). Boosting is another
# ensemble of decision trees (course book, chapter 12).
fit_multiclass_xgboost <- function(features, class_id, setting) {
  training_matrix <- xgboost::xgb.DMatrix(features, label = class_id, nthread = 2L)
  parameters <- list(objective = "multi:softprob", num_class = N_CLASSES, eval_metric = "mlogloss",
                     tree_method = "hist", max_depth = setting$max_depth, eta = setting$eta,
                     min_child_weight = 5, subsample = 0.8, colsample_bytree = 0.8,
                     lambda = 1, nthread = 2L, seed = RANDOM_SEED)
  xgboost::xgb.train(params = parameters, data = training_matrix, nrounds = setting$nrounds, verbose = 0)
}
predict_multiclass_xgboost <- function(booster, features) {
  predicted <- predict(booster, xgboost::xgb.DMatrix(features, nthread = 2L))
  if (is.null(dim(predicted))) predicted <- matrix(predicted, nrow = nrow(features), byrow = TRUE)
  unname(normalise_rows(pmax(predicted, PROBABILITY_FLOOR)))
}

# 6.5 Discrete-time survival model.
# Instead of 102 unordered classes, the model learns for each ten-minute
# interval the chance that a disruption that is still going ends in that
# interval (the "hazard"). Each disruption becomes one row per interval it
# survived ("person-period" data): event = 1 in the interval where it ended,
# 0 before. A binary XGBoost model learns the hazard from the features plus
# the interval number. The hazards multiply into the full distribution:
#   P(ends in interval j) = hazard_j * product over earlier intervals (1 - hazard).

# Person-period rows for disruptions with class columns 1..102.
expand_to_person_period <- function(class_column) {
  intervals_at_risk <- pmin(class_column, N_CLASSES - 1L)   # the open class has no own hazard
  disruption_index <- rep(seq_along(intervals_at_risk), intervals_at_risk)
  interval_number <- sequence(intervals_at_risk)
  list(disruption_index = disruption_index, interval_number = interval_number,
       event = as.integer(interval_number == class_column[disruption_index]))
}
# Repeat each disruption's features once per interval and add the interval number.
person_period_matrix <- function(features, disruption_index, interval_number) {
  expanded <- cbind(Matrix::Matrix(features, sparse = TRUE)[disruption_index, , drop = FALSE],
                    interval_index = as.numeric(interval_number))
  as(expanded, "dgCMatrix")
}
# Hazards (one column per interval) to class probabilities.
hazards_to_probabilities <- function(hazards) {
  probabilities <- matrix(0, nrow(hazards), ncol(hazards) + 1L)
  still_going <- rep(1, nrow(hazards))
  for (interval in seq_len(ncol(hazards))) {
    probabilities[, interval] <- still_going * hazards[, interval]
    still_going <- still_going * (1 - hazards[, interval])
  }
  probabilities[, ncol(probabilities)] <- still_going     # still going after 1,010 minutes
  probabilities
}
fit_survival <- function(features, class_id, setting) {
  class_column <- class_id + 1L
  # Starting point for every interval: the smoothed historical hazard.
  smoothed_counts <- tabulate(class_column, nbins = N_CLASSES) + 1
  baseline_hazard <- head(smoothed_counts / rev(cumsum(rev(smoothed_counts))), -1L)
  baseline_log_odds <- qlogis(baseline_hazard)
  person_period <- expand_to_person_period(class_column)
  training_matrix <- xgboost::xgb.DMatrix(
    person_period_matrix(features, person_period$disruption_index, person_period$interval_number),
    label = person_period$event, base_margin = baseline_log_odds[person_period$interval_number],
    nthread = 2L)
  parameters <- list(objective = "binary:logistic", eval_metric = "logloss", tree_method = "hist",
                     max_depth = setting$max_depth, eta = setting$eta, min_child_weight = 20,
                     lambda = 10, subsample = 1, colsample_bytree = 1, nthread = 2L, seed = RANDOM_SEED)
  booster <- xgboost::xgb.train(params = parameters, data = training_matrix,
                                nrounds = setting$nrounds, verbose = 0)
  list(booster = booster, baseline_log_odds = baseline_log_odds)
}
predict_survival <- function(model, features, batch_size = 300L) {
  probabilities <- matrix(NA_real_, nrow(features), N_CLASSES)
  for (batch_start in seq.int(1L, nrow(features), by = batch_size)) {
    batch_rows <- seq.int(batch_start, min(nrow(features), batch_start + batch_size - 1L))
    disruption_index <- rep(seq_along(batch_rows), each = N_CLASSES - 1L)
    interval_number <- rep(seq_len(N_CLASSES - 1L), times = length(batch_rows))
    prediction_matrix <- xgboost::xgb.DMatrix(
      person_period_matrix(features[batch_rows, , drop = FALSE], disruption_index, interval_number),
      base_margin = model$baseline_log_odds[interval_number], nthread = 2L)
    hazards <- matrix(predict(model$booster, prediction_matrix), nrow = length(batch_rows), byrow = TRUE)
    probabilities[batch_rows, ] <- hazards_to_probabilities(hazards)
  }
  normalise_rows(pmax(probabilities, PROBABILITY_FLOOR))
}

# The tuning grids of report Table C2 (three candidates per model; in a tie
# the first candidate wins).
tuning_grids <- list(
  random_forest = data.frame(candidate = c("sqrt_leaf100", "sqrt_leaf30", "half_leaf100"),
                             mtry_rule = c("sqrt", "sqrt", "half"), min_node_size = c(100L, 30L, 100L)),
  multiclass_xgboost = data.frame(candidate = c("depth2_round80", "depth3_round80", "depth2_round160"),
                                  max_depth = c(2L, 3L, 2L), eta = 0.1, nrounds = c(80L, 80L, 160L)),
  survival = data.frame(candidate = c("depth2_round100", "depth3_round100", "depth2_round250"),
                        max_depth = c(2L, 3L, 2L), eta = 0.05, nrounds = c(100L, 100L, 250L)))
LOGISTIC_LAMBDAS <- c(0.1, 0.01, 0.001)

# The same fit/predict interface for the three tree-based models.
tree_models <- list(
  random_forest = list(fit = fit_forest, predict = predict_forest),
  multiclass_xgboost = list(fit = fit_multiclass_xgboost, predict = predict_multiclass_xgboost),
  survival = list(fit = fit_survival, predict = predict_survival))
FEATURE_SETS <- c("time_only", "archived_context")


# =============================================================================
# 7. TUNING ON TWO FORWARD FOLDS  (report Step 5, Appendix C Table C2)
# =============================================================================
# Every model is tuned on a small fixed grid with two forward folds:
#   fold 1: train 2011-2021, predict 2022
#   fold 2: train 2011-2022, predict 2023
# The setting with the lowest mean log loss over the two folds is chosen.
# 2024 and 2025 are not used here. This is the cross-validation of Session 5,
# adapted to time: each fold trains only on earlier years, because a forecast
# can only learn from the past.
print_section("7. Tuning on forward folds")

# Log loss only, for fast tuning.
mean_log_loss <- function(probabilities, class_id) {
  mean(-log(probabilities[cbind(seq_len(nrow(probabilities)), class_id + 1L)]))
}

tuning_results <- data.frame()
for (last_training_year in c(2021L, 2022L)) {
  fold <- prepare_split(train_years = 2011:last_training_year,
                        validation_year = last_training_year + 1L)
  for (feature_set in FEATURE_SETS) {
    training_features <- fold$train$X[[feature_set]]
    fold_features <- fold$validation$X[[feature_set]]

    # Logistic regression: one fit gives the whole lambda path.
    logistic_path <- fit_logistic(training_features, fold$train$class_id, LOGISTIC_LAMBDAS)
    for (lambda in LOGISTIC_LAMBDAS) {
      tuning_results <- rbind(tuning_results, data.frame(
        model = "logistic_regression", feature_set = feature_set, candidate = paste0("lambda_", lambda),
        lambda = lambda, fold_year = last_training_year + 1L,
        log_loss = mean_log_loss(predict_logistic(logistic_path, fold_features, lambda),
                                 fold$validation$class_id)))
    }

    # Forest, multiclass XGBoost and survival: one fit per candidate.
    for (model_name in names(tree_models)) {
      grid <- tuning_grids[[model_name]]
      for (candidate_index in seq_len(nrow(grid))) {
        setting <- grid[candidate_index, ]
        fitted_model <- tree_models[[model_name]]$fit(training_features, fold$train$class_id, setting)
        fold_probabilities <- tree_models[[model_name]]$predict(fitted_model, fold_features)
        tuning_results <- rbind(tuning_results, data.frame(
          model = model_name, feature_set = feature_set, candidate = setting$candidate,
          lambda = NA_real_, fold_year = last_training_year + 1L,
          log_loss = mean_log_loss(fold_probabilities, fold$validation$class_id)))
        cat(sprintf("  fold %d  %-20s %-16s %-16s log loss %.4f\n", last_training_year + 1L,
                    model_name, feature_set, setting$candidate, tail(tuning_results$log_loss, 1)))
      }
    }
  }
  rm(fold); invisible(gc(FALSE))
}
save_table(tuning_results, "tuning_fold_results.csv")

# Mean log loss over the two folds, and the chosen setting per model and feature set.
tuning_summary <- aggregate(log_loss ~ model + feature_set + candidate, data = tuning_results, FUN = mean)
names(tuning_summary)[names(tuning_summary) == "log_loss"] <- "mean_log_loss"
candidate_order <- function(model, candidate) {
  if (model == "logistic_regression") {
    # Logistic: a tie goes to the stronger penalty (larger lambda).
    -as.numeric(sub("lambda_", "", candidate))
  } else match(candidate, tuning_grids[[model]]$candidate)
}
tuning_summary$tie_order <- mapply(candidate_order, tuning_summary$model, tuning_summary$candidate)
selected_settings <- do.call(rbind, lapply(split(tuning_summary, list(tuning_summary$model,
                                                                       tuning_summary$feature_set)),
  function(candidates) candidates[order(candidates$mean_log_loss, candidates$tie_order), ][1, ]))
rownames(selected_settings) <- NULL
selected_settings$tie_order <- NULL
save_table(selected_settings, "C2_selected_settings.csv")
print(selected_settings, row.names = FALSE)

selected_candidate <- function(model_name, feature_set) {
  selected_settings$candidate[selected_settings$model == model_name &
                              selected_settings$feature_set == feature_set]
}
selected_setting <- function(model_name, feature_set) {
  grid <- tuning_grids[[model_name]]
  grid[grid$candidate == selected_candidate(model_name, feature_set), ]
}
selected_lambda <- function(feature_set) {
  as.numeric(sub("lambda_", "", selected_candidate("logistic_regression", feature_set)))
}


# =============================================================================
# 8. VALIDATION ON 2024  (report Step 5 "Validation 2024", Appendix C)
# =============================================================================
# All models are trained on 2011-2023 with their chosen setting and compared on
# 2024. Because of the registration break in 2017 (report Step 2), the
# survival model is also trained on 2017-2023 only, with the same setting.
# That gives 12 combinations (Table C1).
print_section("8. Validation on 2024")

split_full_history <- prepare_split(train_years = TRAINING_YEARS, validation_year = VALIDATION_YEAR)
split_since_2017 <- prepare_split(train_years = 2017:2023, validation_year = VALIDATION_YEAR)
stopifnot(identical(split_full_history$validation$ids, split_since_2017$validation$ids))
cat("Training disruptions 2011-2023:", length(split_full_history$train$ids),
    "| 2017-2023:", length(split_since_2017$train$ids),
    "| validation 2024:", length(split_full_history$validation$ids), "\n")

validation_probabilities <- list()
fitted_models <- list()

# Baselines (trained on 2011-2023).
global_baseline_full <- fit_global_baseline(split_full_history$train$class_id)
cause_baseline_full <- fit_cause_baseline(split_full_history$train$class_id,
                                          split_full_history$train$cause_group)
validation_probabilities$global_baseline.time_only <-
  predict_global_baseline(global_baseline_full, length(split_full_history$validation$ids))
validation_probabilities$cause_baseline.archived_context <-
  predict_cause_baseline(cause_baseline_full, split_full_history$validation$cause_group)

for (feature_set in FEATURE_SETS) {
  training_features <- split_full_history$train$X[[feature_set]]
  validation_features <- split_full_history$validation$X[[feature_set]]
  training_classes <- split_full_history$train$class_id

  # Logistic regression, refitted with only the chosen lambda.
  lambda <- selected_lambda(feature_set)
  logistic_model <- fit_logistic(training_features, training_classes, lambda)
  validation_probabilities[[paste0("logistic_regression.", feature_set)]] <-
    predict_logistic(logistic_model, validation_features, lambda)

  # Forest, multiclass XGBoost and survival on 2011-2023.
  for (model_name in names(tree_models)) {
    key <- paste0(model_name, ".", feature_set)
    fitted_models[[key]] <- tree_models[[model_name]]$fit(training_features, training_classes,
                                                          selected_setting(model_name, feature_set))
    validation_probabilities[[key]] <- tree_models[[model_name]]$predict(fitted_models[[key]],
                                                                         validation_features)
  }

  # Survival on 2017-2023 with the same setting (preprocessing relearned on 2017-2023).
  key <- paste0("survival_since_2017.", feature_set)
  fitted_models[[key]] <- fit_survival(split_since_2017$train$X[[feature_set]],
                                       split_since_2017$train$class_id,
                                       selected_setting("survival", feature_set))
  validation_probabilities[[key]] <- predict_survival(fitted_models[[key]],
                                                      split_since_2017$validation$X[[feature_set]])
  cat("  validation models fitted for", feature_set, "\n")
}

# Evaluate all 12 combinations on 2024.
validation_evaluations <- lapply(validation_probabilities, evaluate_forecast,
                                 true_class_id = split_full_history$validation$class_id,
                                 true_duration = split_full_history$validation$duration_minutes)
model_display_names <- c(global_baseline = "Global frequency baseline",
  cause_baseline = "Cause-group baseline", logistic_regression = "Logistic regression",
  random_forest = "Random forest", multiclass_xgboost = "Multiclass XGBoost",
  survival = "Survival, 2011-2023", survival_since_2017 = "Survival, 2017-2023")
validation_table <- do.call(rbind, lapply(names(validation_evaluations), function(key) {
  key_parts <- strsplit(key, ".", fixed = TRUE)[[1]]
  data.frame(key = key, model = model_display_names[[key_parts[1]]], feature_set = key_parts[2],
             validation_evaluations[[key]]$summary)
}))
baseline_log_loss <- c(time_only = validation_table$log_loss[validation_table$key == "global_baseline.time_only"],
                       archived_context = validation_table$log_loss[validation_table$key == "cause_baseline.archived_context"])
validation_table$gain_over_baseline <- baseline_log_loss[validation_table$feature_set] - validation_table$log_loss
validation_table <- validation_table[order(validation_table$feature_set != "time_only",
                                           validation_table$log_loss), ]
table_C1 <- data.frame(information = validation_table$feature_set, model = validation_table$model,
                       log_loss = round(validation_table$log_loss, 4),
                       gain_over_baseline = round(validation_table$gain_over_baseline, 4),
                       exact_class = round(validation_table$exact_class, 3),
                       within_one_class = round(validation_table$within_one_class, 3),
                       rps = round(validation_table$rps, 5))
save_table(table_C1, "C1_validation_2024.csv")
print(table_C1, row.names = FALSE)


# =============================================================================
# 9. MODEL CHOICE AND FINAL TEST ON 2025  (report Step 5, Appendices D and E)
# =============================================================================
# Rule fixed before the test: per information scenario, the model with the
# lowest 2024 log loss. The two chosen models are NOT compared with each other,
# because they use different information. Each is compared with a frequency
# baseline trained on the same years. 2025 outcomes are opened only here: 2025
# is the holdout test set (Session 5), used once, after the choice.
print_section("9. Model choice and final test on 2025")

chosen_keys <- vapply(FEATURE_SETS, function(feature_set) {
  candidates <- validation_table[validation_table$feature_set == feature_set &
                                 !grepl("baseline", validation_table$key), ]
  candidates$key[which.min(candidates$log_loss)]
}, character(1))
print(chosen_keys)
# The report's choice: survival on 2017-2023 (time-only), random forest (context).
stopifnot(identical(unname(chosen_keys), c("survival_since_2017.time_only", "random_forest.archived_context")))

# Open the 2025 outcomes, with the same training years as each chosen model.
test_split_since_2017 <- prepare_split(train_years = 2017:2023, validation_year = VALIDATION_YEAR,
                                       include_test_outcomes = TRUE)
test_split_full_history <- prepare_split(train_years = TRAINING_YEARS, validation_year = VALIDATION_YEAR,
                                         include_test_outcomes = TRUE)
stopifnot(identical(test_split_since_2017$test$ids, test_split_full_history$test$ids),
          !anyNA(test_split_full_history$test$class_id))
test_part <- test_split_full_history$test
cat("Test disruptions 2025:", length(test_part$ids), "\n")

# Forecasts of the two frozen models and their matched baselines.
test_probabilities <- list(
  survival_since_2017 = predict_survival(fitted_models[["survival_since_2017.time_only"]],
                                         test_split_since_2017$test$X$time_only),
  global_baseline_since_2017 = predict_global_baseline(
    fit_global_baseline(test_split_since_2017$train$class_id), length(test_part$ids)),
  random_forest = predict_forest(fitted_models[["random_forest.archived_context"]],
                                 test_split_full_history$test$X$archived_context),
  cause_baseline = predict_cause_baseline(
    fit_cause_baseline(test_split_full_history$train$class_id, test_split_full_history$train$cause_group),
    test_part$cause_group))
test_evaluations <- lapply(test_probabilities, evaluate_forecast,
                           true_class_id = test_part$class_id,
                           true_duration = test_part$duration_minutes)

# Gain over the matched baseline with a 95% calendar-day bootstrap interval.
model_baseline_pairs <- list(survival_since_2017 = "global_baseline_since_2017",
                             random_forest = "cause_baseline")
test_gains <- do.call(rbind, lapply(names(model_baseline_pairs), function(model_key) {
  baseline_key <- model_baseline_pairs[[model_key]]
  # Model minus baseline log loss per disruption; negative favours the model.
  difference <- test_evaluations[[model_key]]$per_case$log_loss -
                test_evaluations[[baseline_key]]$per_case$log_loss
  interval <- bootstrap_by_day(difference, test_part$start_date)
  data.frame(model = model_key, baseline = baseline_key, gain = -interval[["mean"]],
             gain_95ci_low = -interval[["upper_95"]], gain_95ci_high = -interval[["lower_95"]])
}))
print(test_gains, row.names = FALSE)


# =============================================================================
# 10. REPORT TABLES AND FIGURES  (report Step 5, Appendices C, D and E)
# =============================================================================
print_section("10. Report tables and figures")

test_display_names <- c(global_baseline_since_2017 = "Frequency baseline (2017-2023)",
                        survival_since_2017 = "Survival (2017-2023)",
                        cause_baseline = "Cause-group baseline (2011-2023)",
                        random_forest = "Random forest (2011-2023)")
test_information <- c(global_baseline_since_2017 = "time_only", survival_since_2017 = "time_only",
                      cause_baseline = "archived_context", random_forest = "archived_context")
test_order <- names(test_display_names)

# Report Table 1: final test on 2025.
table_1 <- do.call(rbind, lapply(test_order, function(key) {
  summary <- test_evaluations[[key]]$summary
  gain_row <- test_gains[test_gains$model == key, ]
  data.frame(information = test_information[[key]], model = test_display_names[[key]],
             log_loss = round(summary$log_loss, 4),
             geometric_mean_probability_on_true_class = round(summary$geometric_mean_probability_on_truth, 4),
             gain_over_baseline = if (nrow(gain_row)) round(gain_row$gain, 4) else NA,
             gain_95ci_low = if (nrow(gain_row)) round(gain_row$gain_95ci_low, 4) else NA,
             gain_95ci_high = if (nrow(gain_row)) round(gain_row$gain_95ci_high, 4) else NA,
             exact_class = round(summary$exact_class, 3),
             within_one_class = round(summary$within_one_class, 3),
             rps = round(summary$rps, 5),
             central80_coverage = round(summary$central80_coverage, 3),
             mean_80pct_width_minutes = round(summary$mean_finite_80pct_width_minutes, 1),
             median_forecast_too_short = round(summary$median_too_short, 3),
             median_forecast_too_long = round(summary$median_too_long, 3))
}))
save_table(table_1, "table_1_final_test_2025.csv")
print(table_1[, 1:9], row.names = FALSE)

# Report Table D1: does the disruption end before 30, 60 or 120 minutes?
table_D1 <- do.call(rbind, lapply(test_order, function(key) {
  data.frame(model = test_display_names[[key]], round(test_evaluations[[key]]$thresholds, 4))
}))
save_table(table_D1, "D1_decision_level_2025.csv")
print(table_D1, row.names = FALSE)

# Report Tables E1 and E2: errors of the context forest and its cause baseline,
# per cause group and per month of 2025.
error_breakdown <- function(group_values) {
  do.call(rbind, lapply(sort(unique(group_values)), function(group) {
    in_group <- group_values == group
    data.frame(group = group, cases = sum(in_group),
               forest_log_loss = round(mean(test_evaluations$random_forest$per_case$log_loss[in_group]), 3),
               cause_baseline_log_loss = round(mean(test_evaluations$cause_baseline$per_case$log_loss[in_group]), 3),
               forest_exact_class = round(mean(test_evaluations$random_forest$per_case$exact[in_group]), 3))
  }))
}
table_E1 <- error_breakdown(test_part$raw_cause_group)
table_E2 <- error_breakdown(substr(test_part$start_date, 1, 7))
save_table(table_E1, "E1_errors_per_cause_group_2025.csv")
save_table(table_E2, "E2_errors_per_month_2025.csv")
print(table_E1, row.names = FALSE)

# Shared chart style: blue = time-only, orange = archived context; baselines
# hollow, models filled, so the meaning never depends on colour alone.
colour_time_only <- "#2a78d6"
colour_context <- "#eb6834"
colour_text <- "#0b0b0b"
colour_axis <- "#52514e"
colour_grid <- "#e4e3df"
open_figure <- function(file_name, width = 1800, height = 1050) {
  png(file.path(OUTPUT_DIR, file_name), width = width, height = height, res = 200, bg = "#fcfcfb")
  par(family = "sans", col.axis = colour_axis, col.lab = colour_text, col.main = colour_text,
      fg = colour_axis, cex.main = 1.05, font.main = 2, las = 1, mgp = c(2.4, 0.6, 0), tcl = -0.25)
}
format_number <- function(value, digits = 4) formatC(value, format = "f", digits = digits)

# Figure C1: gain over the baseline on the validation year 2024 (in validation
# both baselines are trained on 2011-2023, also for the 2017-2023 survival models).
open_figure("figure_C1_validation_gain_2024.png", width = 2000, height = 1050)
par(mfrow = c(1, 2), mar = c(4.2, 10.5, 3.4, 1))
draw_validation_panel <- function(feature_set, colour, title) {
  rows <- validation_table[validation_table$feature_set == feature_set &
                           !grepl("baseline", validation_table$key), ]
  rows <- rows[order(rows$gain_over_baseline), ]
  x_range <- c(min(0, rows$gain_over_baseline) - 0.008, max(rows$gain_over_baseline) + 0.010)
  positions <- seq_len(nrow(rows))
  plot(NA, xlim = x_range, ylim = c(0.5, nrow(rows) + 0.5), axes = FALSE,
       xlab = "Gain over baseline (higher = better)", ylab = "", main = title)
  abline(v = pretty(x_range), col = colour_grid); abline(v = 0, col = colour_axis, lwd = 1.5)
  segments(0, positions, rows$gain_over_baseline, positions, col = colour, lwd = 2)
  points(rows$gain_over_baseline, positions, pch = 21, bg = colour, col = "#fcfcfb", cex = 1.5, lwd = 1.5)
  text(rows$gain_over_baseline, positions, format_number(rows$gain_over_baseline),
       pos = ifelse(rows$gain_over_baseline < 0, 2, 4), cex = 0.7, col = colour_text)
  axis(1, at = pretty(x_range, n = 5), labels = format_number(pretty(x_range, n = 5), 2), cex.axis = 0.85)
  axis(2, at = positions, labels = rows$model, tick = FALSE, cex.axis = 0.85)
  mtext("0 = baseline", side = 3, line = 0.2, adj = 0, cex = 0.7, col = colour_axis)
}
draw_validation_panel("time_only", colour_time_only, "Time-only (validation 2024)")
draw_validation_panel("archived_context", colour_context, "Archived context (validation 2024)")
invisible(dev.off())

# Figure D1: gain over the matched baseline on the final test 2025, with 95% interval.
open_figure("figure_D1_test_gain_2025.png", width = 1800, height = 800)
par(mar = c(4.2, 14, 3.4, 1.5))
figure_rows <- test_gains[match(c("random_forest", "survival_since_2017"), test_gains$model), ]
row_colours <- c(colour_context, colour_time_only)
plot(NA, xlim = c(-0.005, 0.115), ylim = c(0.5, 2.5), axes = FALSE, ylab = "",
     xlab = "Log-loss gain over matched baseline (higher = better)",
     main = "Final test 2025: both frozen models beat their baseline")
abline(v = seq(0, 0.07, 0.01), col = colour_grid); abline(v = 0, col = colour_axis, lwd = 1.5)
segments(figure_rows$gain_95ci_low, 1:2, figure_rows$gain_95ci_high, 1:2, col = row_colours, lwd = 3)
points(figure_rows$gain, 1:2, pch = 21, bg = row_colours, col = "#fcfcfb", cex = 1.8, lwd = 1.5)
text(figure_rows$gain_95ci_high, 1:2,
     sprintf("%s  (95%% CI %s to %s)", format_number(figure_rows$gain),
             format_number(figure_rows$gain_95ci_low), format_number(figure_rows$gain_95ci_high)),
     pos = 4, cex = 0.75, col = colour_text)
axis(1, at = seq(0, 0.10, 0.02))
axis(2, at = 1:2, tick = FALSE, cex.axis = 0.85,
     labels = c("Random forest vs cause baseline\n(archived context)",
                "Survival vs global baseline\n(time-only)"))
mtext("Interval: 500 resamples of calendar days. 0 = no improvement.",
      side = 3, line = 0.2, adj = 0, cex = 0.7, col = colour_axis)
invisible(dev.off())

# Report Figure 2: Brier score and AUC for "ends before 30, 60, 120 minutes".
# Knowing the cause moves the scores far more than the choice of model.
open_figure("figure_2_information_vs_algorithm.png", width = 2000, height = 1100)
par(mfrow = c(1, 2), mar = c(4.2, 4.6, 3.6, 1), oma = c(2.4, 0, 0, 0))
draw_decision_panel <- function(measure, y_label, title, y_range, reference_line = NULL) {
  plot(NA, xlim = c(0.6, 3.4), ylim = y_range, axes = FALSE,
       xlab = "Question: does the disruption end before ...", ylab = y_label, main = title)
  abline(h = pretty(y_range), col = colour_grid)
  if (!is.null(reference_line)) {
    abline(h = reference_line, col = colour_axis, lty = 2)
    text(1.5, reference_line, "0.5 = no ranking ability", adj = c(0.5, 1.6), cex = 0.7, col = colour_axis)
  }
  horizontal_offsets <- c(global_baseline_since_2017 = -0.18, survival_since_2017 = -0.06,
                          cause_baseline = 0.06, random_forest = 0.18)
  for (key in test_order) {
    values <- test_evaluations[[key]]$thresholds[[measure]]
    colour <- if (test_information[[key]] == "time_only") colour_time_only else colour_context
    is_model <- !grepl("baseline", key)
    points(seq_along(values) + horizontal_offsets[[key]], values, pch = if (is_model) 21 else 1,
           bg = if (is_model) colour else NA, col = colour, cex = 1.6, lwd = 2)
  }
  axis(1, at = 1:3, labels = c("30 min", "60 min", "120 min")); axis(2)
}
draw_decision_panel("brier_score", "Brier score (lower = better)", "Prediction error", c(0.12, 0.26))
draw_decision_panel("auc", "AUC (higher = better)", "Ranking short vs long disruptions",
                    c(0.45, 0.85), reference_line = 0.5)
par(fig = c(0, 1, 0, 1), oma = c(0, 0, 0, 0), mar = c(0, 0, 0, 0), new = TRUE)
plot(0, 0, type = "n", axes = FALSE, xlab = "", ylab = "")
legend("bottom", horiz = TRUE, bty = "n", cex = 0.72, pt.cex = 1.3, pt.lwd = 2, xpd = NA, inset = 0.005,
       legend = c("Time-only: global baseline", "Time-only: survival model",
                  "Context: cause baseline", "Context: random forest"),
       pch = c(1, 21, 1, 21), col = c(colour_time_only, colour_time_only, colour_context, colour_context),
       pt.bg = c(NA, colour_time_only, NA, colour_context), text.col = colour_text)
invisible(dev.off())

# Report Figure E1: confusion matrix of the two frozen models on 2025.
# A 102 x 102 matrix is unreadable, so each forecast is summed into the bands of
# Table D1 (0-30, 30-60, 60-120, 120+ minutes) and the band with the highest
# probability counts as the prediction. A coarser view to read the errors: not
# the target, and not used for any choice. As in Session 5, the actual band is
# in the rows and the predicted band in the columns.
band_lower_minutes <- c(0L, THRESHOLDS_MINUTES)
band_labels <- c("0-30 min", "30-60 min", "60-120 min", "120+ min")
stopifnot(length(band_labels) == length(band_lower_minutes))
class_band <- findInterval(duration_classes$lower_inclusive_minutes, band_lower_minutes)
actual_band <- factor(findInterval(test_part$duration_minutes, band_lower_minutes),
                      levels = seq_along(band_labels), labels = band_labels)
confusion_keys <- c("survival_since_2017", "random_forest")
confusion_matrices <- lapply(setNames(nm = confusion_keys), function(key) {
  band_probabilities <- sapply(seq_along(band_labels), function(band) {
    rowSums(test_probabilities[[key]][, class_band == band, drop = FALSE])
  })
  predicted_band <- factor(max.col(band_probabilities, ties.method = "first"),
                           levels = seq_along(band_labels), labels = band_labels)
  table(actual = actual_band, predicted = predicted_band)
})
confusion_table <- do.call(rbind, lapply(confusion_keys, function(key) {
  counts <- confusion_matrices[[key]]
  data.frame(model = test_display_names[[key]], actual_band = band_labels,
             matrix(counts, nrow = length(band_labels),
                    dimnames = list(NULL, paste("predicted", band_labels))),
             correct_in_row_pct = round(100 * diag(counts) / rowSums(counts), 1),
             check.names = FALSE)
}))
stopifnot(all(vapply(confusion_matrices, sum, numeric(1)) == length(test_part$ids)))
save_table(confusion_table, "confusion_matrix_2025.csv")
print(confusion_table, row.names = FALSE)

open_figure("figure_E1_confusion_matrix_2025.png", width = 2000, height = 950)
par(mfrow = c(1, 2), mar = c(4.2, 6.6, 3.4, 1))
draw_confusion_panel <- function(counts, colour, title) {
  row_share <- counts / rowSums(counts)   # share of each actual band
  plot(NA, xlim = c(0.5, 4.5), ylim = c(4.5, 0.5), xaxs = "i", yaxs = "i", axes = FALSE,
       xlab = "Predicted band (highest probability)", ylab = "", main = title)
  for (actual in 1:4) for (predicted in 1:4) {
    share <- row_share[actual, predicted]
    rect(predicted - 0.5, actual - 0.5, predicted + 0.5, actual + 0.5,
         col = adjustcolor(colour, alpha.f = share), border = "#fcfcfb", lwd = 2)
    text(predicted, actual, sprintf("%d\n%.0f%%", counts[actual, predicted], 100 * share),
         cex = 0.75, col = if (share > 0.5) "white" else colour_text)
  }
  axis(1, at = 1:4, labels = band_labels, tick = FALSE, cex.axis = 0.8)
  axis(2, at = 1:4, labels = band_labels, tick = FALSE, cex.axis = 0.8)
  title(ylab = "Actual band", line = 5)
  mtext(sprintf("Band correct: %.1f%%. Percentages per row (actual band).",
                100 * sum(diag(counts)) / sum(counts)),
        side = 3, line = 0.2, adj = 0, cex = 0.7, col = colour_axis)
}
draw_confusion_panel(confusion_matrices$survival_since_2017, colour_time_only,
                     "Time-only: survival (2017-2023)")
draw_confusion_panel(confusion_matrices$random_forest, colour_context,
                     "Context: random forest (2011-2023)")
invisible(dev.off())


# =============================================================================
# 11. EXTRA REPORT NUMBERS  (numbers in the text and notes of the report)
# =============================================================================
# Numbers the report quotes in its text, or in the notes under its tables and
# figures, that sections 1 to 10 do not save. Every number is saved in
# report_extra_numbers.csv with the place in the report where it is used.
# Nothing here changes a model or the model choice; 2025 is only used to
# evaluate the two models chosen in section 9.
print_section("11. Extra report numbers")

report_numbers <- data.frame(number = character(), value = numeric(), used_in = character())
add_report_number <- function(number, value, used_in) {
  report_numbers[nrow(report_numbers) + 1, ] <<- list(number, value, used_in)
  invisible(NULL)
}

# 11.1 Step 2: the duration check (cleaning rule 12) and the newer label
# "technisch onderzoek". For the records the duration check removes: reported
# duration minus (end time minus start time).
is_removed_by_duration_check <- first_exclusion_reason %in% "duration_mismatch"
add_report_number("Duration check (rule 12): median of reported minus computed duration (minutes)",
                  median(duration_difference[is_removed_by_duration_check]), "Step 2; Figure F3 note")
add_report_number("Duration check (rule 12): removed records with a longer reported duration",
                  sum(duration_difference[is_removed_by_duration_check] > 0), "Figure F3 note")
add_report_number("technisch onderzoek in the training years 2011-2023",
                  sum(disruptions$cause_nl %in% "technisch onderzoek" & disruptions$start_year %in% TRAINING_YEARS),
                  "Step 2")

# 11.2 Step 4: missing station codes (a missing value for every raw record
# before 2017), the long tail of the target, night starts and the features.
is_raw_before_2017 <- source_year %in% 2011:2016
add_report_number("Raw records before 2017: share of all raw records", round(mean(is_raw_before_2017), 4),
                  "Step 4, missing values")
add_report_number("Raw records before 2017: share without station codes",
                  round(mean(is.na(records$rdt_station_codes[is_raw_before_2017])), 4), "Step 4, missing values")
add_report_number("Share of disruptions of 300 minutes or longer", round(mean(duration >= 300), 4),
                  "Step 3; Step 4; Figure 1")
add_report_number("Largest ten-minute class: share of the disruptions", round(max(class_counts) / number_of_disruptions, 4),
                  "Step 4")
add_report_number("Night starts (01:00-05:59): share of the disruptions", round(mean(is_night_start), 4),
                  "Step 4; Figure 1")
add_report_number("Night starts (01:00-05:59): share longer than 60 minutes",
                  round(share_over_60(duration[is_night_start]) / 100, 4), "Step 4")
add_report_number("Features, time-only", ncol(split_full_history$train$X$time_only), "Step 4, features")
add_report_number("Features, archived context", ncol(split_full_history$train$X$archived_context), "Step 4, features")

# 11.3 Step 5: random guessing, the Brier score at 60 minutes, the 80% interval
# and the most likely class of the time-only survival model.
# Random guessing gives each of the 102 classes the same probability.
add_report_number("Random guessing: probability on the true class", round(1 / N_CLASSES, 4), "Step 5")
brier_score_at_60 <- vapply(test_evaluations, function(evaluation) {
  evaluation$thresholds$brier_score[THRESHOLDS_MINUTES == 60]
}, numeric(1))
add_report_number("Brier score at 60 minutes: reduction from time-only survival to the cause baseline (share)",
                  round(1 - brier_score_at_60[["cause_baseline"]] / brier_score_at_60[["survival_since_2017"]], 4),
                  "Step 5, information matters more than the algorithm")
# The 80% interval runs over whole classes, from the class where the cumulative
# probability first reaches 10% to the class where it first reaches 90%
# (section 5), so it holds more than 80% of the probability.
for (model_key in c("random_forest", "survival_since_2017")) {
  probabilities <- test_probabilities[[model_key]]
  cumulative <- t(apply(probabilities, 1, cumsum))
  cumulative[, N_CLASSES] <- 1
  lower_column <- apply(cumulative, 1, function(row) which(row >= 0.1)[1])
  upper_column <- apply(cumulative, 1, function(row) which(row >= 0.9)[1])
  held_probability <- vapply(seq_len(nrow(probabilities)), function(row) {
    sum(probabilities[row, lower_column[row]:upper_column[row]])
  }, numeric(1))
  add_report_number(paste0("Mean probability held by the 80% interval, ", model_key),
                    round(mean(held_probability), 4), "Step 5, prediction errors")
}
add_report_number("Survival: share of test disruptions with 0-10 minutes as the most likely class",
                  round(mean(most_likely_class(test_probabilities$survival_since_2017) == CLASS_LABELS[1]), 4),
                  "Step 5, prediction errors")

# 11.4 Note under Table E1: exact-class accuracy is misleading for two cause groups.
test_cause_nl <- model_data$cause_nl[match(test_part$ids, model_data$rdt_id)]
forest_most_likely_class <- most_likely_class(test_probabilities$random_forest)
is_staff <- test_part$raw_cause_group == "staff"
add_report_number("Staff disruptions in 2025", sum(is_staff), "Note under Table E1")
add_report_number("Staff disruptions in 2025 of 1,010 minutes or more",
                  sum(is_staff & test_part$duration_minutes >= 1010), "Note under Table E1")
add_report_number("Of these, NS strikes (staking bij NS)",
                  sum(is_staff & test_part$duration_minutes >= 1010 & test_cause_nl %in% "staking bij NS"),
                  "Note under Table E1")
add_report_number("Staff disruptions for which the forest predicts the open final class",
                  sum(is_staff & forest_most_likely_class == CLASS_LABELS[N_CLASSES]), "Note under Table E1")
is_unknown <- test_part$raw_cause_group == "unknown"
is_technical_investigation <- test_cause_nl %in% "technisch onderzoek"
add_report_number("Unknown-cause disruptions in 2025", sum(is_unknown), "Note under Table E1")
add_report_number("Of these, technisch onderzoek", sum(is_unknown & is_technical_investigation),
                  "Note under Table E1")
add_report_number("Median duration of technisch onderzoek in 2025 (minutes)",
                  median(test_part$duration_minutes[is_unknown & is_technical_investigation]), "Note under Table E1")
add_report_number("Unknown-cause disruptions for which the forest predicts 0-10 minutes",
                  sum(is_unknown & forest_most_likely_class == CLASS_LABELS[1]), "Note under Table E1")

# 11.5 Notes under Figures E1, F1 and F2.
# Figure E1: how often the survival model predicts the band 0-30 minutes, and the
# share of the test disruptions in the right band (as drawn on the figure).
survival_band_counts <- confusion_matrices$survival_since_2017
add_report_number("Survival: share of test disruptions predicted in the band 0-30 minutes",
                  round(sum(survival_band_counts[, band_labels[1]]) / sum(survival_band_counts), 4), "Figure E1 note")
for (model_key in names(confusion_matrices)) {
  band_counts <- confusion_matrices[[model_key]]
  add_report_number(paste0("Share of test disruptions in the right band, ", model_key),
                    round(sum(diag(band_counts)) / sum(band_counts), 4), "Figure E1 note")
}
# Figure F1: the four largest cause groups. Figure F2: the entropy of "longer
# than 60 minutes" in bits, and the information gain of the cause group on the
# 102 classes in nats, the unit of log loss (1 bit = log(2) nats).
add_report_number("Four largest cause groups: share of the cleaned disruptions",
                  round(sum(head(duration_by_cause$disruptions, 4)) / number_of_disruptions, 4), "Figure F1 note")
add_report_number("Entropy of 'longer than 60 minutes', all disruptions (bits)", round(entropy_over_60, 2),
                  "Figure F2 note")
add_report_number("102 classes: entropy (nats)", round(entropy_102_classes * log(2), 3), "Figure F2 note")
add_report_number("102 classes: information gain of the cause group (nats)", round(gain_102_classes_cause * log(2), 3),
                  "Figure F2 note")
add_report_number("102 classes: share of the entropy removed by the cause group",
                  round(gain_102_classes_cause / entropy_102_classes, 4), "Figure F2 note")

# 11.6 The pilot of first NS messages (Steps 2 and 5, recommendation 1). The
# pilot itself is Python code in moddeling/15_koppelpilot/: it downloads the
# messages of three days and links them to the disruptions. Here we only count
# from its saved results, so this part is skipped when they are not there.
PILOT_LINKS_PATH <- "moddeling/15_koppelpilot/output/linkage_results.csv"
PILOT_MESSAGES_PATH <- "moddeling/15_koppelpilot/output/first_message_features_REVIEW_ONLY.csv"
if (file.exists(PILOT_LINKS_PATH) && file.exists(PILOT_MESSAGES_PATH)) {
  pilot_links <- read.csv(PILOT_LINKS_PATH, colClasses = "character", fileEncoding = "UTF-8")
  pilot_messages <- read.csv(PILOT_MESSAGES_PATH, colClasses = "character", fileEncoding = "UTF-8")
  # The causes that differ between the first message and the stored (final)
  # cause, judged by hand as in moddeling/15_koppelpilot/README.md: two differ
  # only in wording, three in substance.
  changed_cause_judgement <- data.frame(
    first_cause = c("eerdere verstoring", "onbekende oorzaak", "object op het spoor",
                    "storing in tunnel", "object op het spoor"),
    stored_cause = c("seinstoring", "defecte trein", "aanrijding",
                     "storing in een tunnel", "rommel op het spoor"),
    differs_in_substance = c(TRUE, TRUE, TRUE, FALSE, FALSE))
  is_changed_cause <- pilot_messages$cause_changed == "True"
  changed_pairs <- paste(pilot_messages$cause_first, "->", pilot_messages$cause_final_for_audit_only)[is_changed_cause]
  judged_pairs <- paste(changed_cause_judgement$first_cause, "->", changed_cause_judgement$stored_cause)
  # Stop if the saved pilot results no longer match the judgement above.
  stopifnot(length(changed_pairs) == length(judged_pairs), setequal(changed_pairs, judged_pairs))
  linked_messages <- nrow(pilot_messages)
  changed_in_substance <- sum(changed_cause_judgement$differs_in_substance)
  add_report_number("Pilot: clean disruptions on the three pilot days", nrow(pilot_links), "Step 2")
  add_report_number("Pilot: disruptions linked one-to-one to a first NS message",
                    sum(pilot_links$status == "unique_provisional"), "Steps 2 and 5; recommendation 1")
  add_report_number("Pilot: linked first messages that contain a cause",
                    sum(nzchar(trimws(pilot_messages$cause_first))), "Step 5; recommendation 1")
  add_report_number("Pilot: first cause differs from the stored cause", sum(is_changed_cause), "Step 2")
  add_report_number("Pilot: of these, differs in substance (judged by hand)", changed_in_substance, "Step 2")
  add_report_number("Pilot: first cause matches the stored cause in substance",
                    linked_messages - changed_in_substance, "Step 5; recommendation 1")
} else {
  message("The saved pilot results are not in ", dirname(PILOT_LINKS_PATH), ": the pilot numbers are skipped.")
}

save_table(report_numbers, "report_extra_numbers.csv")
print(report_numbers, row.names = FALSE)

# Final overview of the headline numbers quoted in the report.
print_section("Headline numbers")
cat(sprintf("Validation 2024 - best time-only: %s, gain %.4f | best context: %s, gain %.4f\n",
            chosen_keys[["time_only"]], validation_table$gain_over_baseline[validation_table$key == chosen_keys[["time_only"]]],
            chosen_keys[["archived_context"]], validation_table$gain_over_baseline[validation_table$key == chosen_keys[["archived_context"]]]))
for (row_index in seq_len(nrow(test_gains))) {
  cat(sprintf("Test 2025 - %s: gain %.4f (95%% CI %.4f to %.4f)\n", test_gains$model[row_index],
              test_gains$gain[row_index], test_gains$gain_95ci_low[row_index], test_gains$gain_95ci_high[row_index]))
}
auc_60 <- function(key) test_evaluations[[key]]$thresholds$auc[THRESHOLDS_MINUTES == 60]
brier_60 <- function(key) test_evaluations[[key]]$thresholds$brier_score[THRESHOLDS_MINUTES == 60]
cat(sprintf("Ends within 60 min - AUC: survival %.2f, cause table %.2f, forest %.2f | Brier: survival %.3f, cause table %.3f, forest %.3f\n",
            auc_60("survival_since_2017"), auc_60("cause_baseline"), auc_60("random_forest"),
            brier_60("survival_since_2017"), brier_60("cause_baseline"), brier_60("random_forest")))
cat("Runtime:", round(as.numeric(difftime(Sys.time(), run_started_at, units = "mins")), 1), "minutes\n")
cat("All outputs are in", OUTPUT_DIR, "\n")
