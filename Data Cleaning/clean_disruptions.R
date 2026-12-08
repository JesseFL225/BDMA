##### Data cleaning: a reproducible, conservative selection of domestic disruptions #####
# Reads the raw Rijden de Treinen file, applies 12 exclusion rules in a fixed
# order and writes the clean data set that all models use. Base R only.
# Run from the repository root:
#   Rscript "Data Cleaning/clean_disruptions.R"
# The raw input is never overwritten. Every excluded record is logged with its
# reasons in Data Cleaning/output/. An exclusion is not necessarily an error:
# scope and uncertainty are separate questions.
# The committed clean file data/disruptions_2011_2025_clean.csv is replaced
# only if the cleaned data differ from it (section 8), so running this script
# on another machine keeps the hash that run_all.R checks.


##### 1. Settings #####

max_duration_minutes <- 1440   # Analysis scope: at most 24 hours; not proof of error.
max_difference_minutes <- 1    # Allows rounding to whole minutes.
local_timezone <- "Europe/Amsterdam"
raw_data_path <- "data/disruptions_2011_2025_raw.csv"
output_folder <- "Data Cleaning/output"
clean_data_path <- "data/disruptions_2011_2025_clean.csv"
expected_raw_rows <- 62540     # The raw file is never changed; fewer rows mean an incomplete read.


##### 2. Read the raw data #####

stopifnot(file.exists(raw_data_path))
dir.create(output_folder, recursive = TRUE, showWarnings = FALSE)
# Every column is read as text, so nothing is converted before it is checked.
raw_data <- read.csv(raw_data_path, colClasses = "character", na.strings = c("", "NA"),
                     check.names = FALSE, fileEncoding = "UTF-8")
expected_columns <- c("rdt_id", "ns_lines", "rdt_lines", "rdt_lines_id",
 "rdt_station_names", "rdt_station_codes", "cause_nl", "cause_en",
 "statistical_cause_nl", "statistical_cause_en", "cause_group",
 "start_time", "end_time", "duration_minutes", "source_year")
stopifnot(identical(names(raw_data), expected_columns), nrow(raw_data) > 0)
# In a non-UTF-8 locale read.csv() stops at the first accented character and only warns.
if (nrow(raw_data) != expected_raw_rows) {
  stop("Read ", nrow(raw_data), " of ", expected_raw_rows,
       " raw records. Run R in a UTF-8 locale, for example with LC_ALL=C.UTF-8.")
}

records <- raw_data
for (column_name in names(records)) {
  records[[column_name]] <- trimws(gsub("[[:space:]]+", " ", records[[column_name]]))
  records[[column_name]][!is.na(records[[column_name]]) &
                           tolower(records[[column_name]]) %in% c("", "na", "nan", "null", "n/a")] <- NA
}
number_of_records <- nrow(records)

# A missing value becomes an empty text, so text functions never return NA.
empty_if_missing <- function(values) {
  return(ifelse(is.na(values), "", values))
}

# Split a comma-separated text into a list with one character vector per record.
split_comma_list <- function(values) {
  return(lapply(empty_if_missing(values), function(text) {
    if (!nzchar(text)) character() else trimws(strsplit(text, ",", fixed = TRUE)[[1]])
  }))
}


##### 3. Rules 5 and 6: domestic routes only #####

# Explicit endpoint allowlist: unknown future endpoints are quarantined, never
# silently assumed to be Dutch. Bad Nieuweschans and Oldenzaal are Dutch.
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
route_lists <- split_comma_list(records$rdt_lines)
# A route "A - B" has two endpoints, A and B.
route_endpoints <- lapply(route_lists, function(routes) unlist(strsplit(routes, " - ", fixed = TRUE)))
all_endpoints <- sort(unique(unlist(route_endpoints)))
endpoint_audit <- data.frame(endpoint = all_endpoints,
 classification = ifelse(all_endpoints %in% dutch_endpoints, "NL",
                  ifelse(all_endpoints %in% foreign_endpoints, "foreign", "unresolved")))

foreign_pattern <- paste0("(?i)(?<![[:alpha:]])(", paste(c(
 "Aachen", "Antwerpen", "Antwerp", "Basel", "Berlin", "Berlijn", "Bielefeld",
 "Brussel", "Brussels", "Bruxelles", "Zaventem", "Dortmund", "Düsseldorf", "Dusseldorf",
 "Frankfurt", "Gronau", "Hamm", "Innsbruck", "Leer", "Liège", "Liege", "Luik",
 "Münster", "Munster", "Paris", "Parijs", "Wien", "Vienna", "Wenen", "Zürich", "Zurich",
 "London", "Londen", "St\\.? Pancras", "Ebbsfleet", "Ashford", "Calais", "Lille",
 "Köln", "Koln", "Keulen", "Hannover", "Bad Bentheim", "Emmerich", "Mönchengladbach",
 "Monchengladbach", "Kaldenkirchen", "Herzogenrath", "Hasselt", "Puurs", "Essen",
 "Duisburg", "Oberhausen", "Duitsland", "België", "Belgie", "Engeland", "Frankrijk",
 "Germany", "Belgium", "England", "France", "Oostenrijk", "Zwitserland"), collapse = "|"),
 ")(?![[:alpha:]])")
location_text <- paste(empty_if_missing(records$ns_lines), empty_if_missing(records$rdt_lines),
                       empty_if_missing(records$rdt_station_names))
is_foreign <- vapply(route_endpoints, function(endpoints) any(endpoints %in% foreign_endpoints), logical(1)) |
              grepl(foreign_pattern, location_text, perl = TRUE)
# The foreign names found per record, logged with every exclusion.
foreign_evidence <- vapply(seq_len(number_of_records), function(record_number) {
  names_found <- regmatches(location_text[record_number],
                            gregexpr(foreign_pattern, location_text[record_number], perl = TRUE))[[1]]
  return(paste(unique(c(intersect(route_endpoints[[record_number]], foreign_endpoints), names_found)),
               collapse = "; "))
}, character(1))

# No route, a route without exactly two endpoints, an endpoint on neither list,
# or a different number of route names and route IDs.
unresolved_route <- vapply(seq_len(number_of_records), function(record_number) {
  routes <- route_lists[[record_number]]
  return(!length(routes) || any(lengths(strsplit(routes, " - ", fixed = TRUE)) != 2) ||
    any(!route_endpoints[[record_number]] %in% c(dutch_endpoints, foreign_endpoints)) ||
    is.na(records$rdt_lines_id[record_number]) ||
    length(routes) != length(split_comma_list(records$rdt_lines_id[record_number])[[1]]))
}, logical(1))


##### 4. Rules 3 and 4: test and information messages #####

# Explicit test and information-only patterns, not generic words like "werkzaamheden".
message_text <- apply(records[, c("ns_lines", "rdt_lines", "cause_nl", "cause_en",
                                  "statistical_cause_nl", "statistical_cause_en")], 1, paste, collapse = " ")
test_message <- grepl("(?i)\\b(testbericht(en)?|testmelding(en)?|test message(s)?|dummy|proefbericht)\\b",
                      message_text, perl = TRUE)
information_message <- grepl(paste(c("reisplanner", "reisinformatie", "vertrektijd",
 "meer info", "extra info", "aanvullende info", "extra uitleg", "toelichting",
 "app en site", "storingen-informatie", "tijdelijk geen actuele informatie"), collapse = "|"),
 empty_if_missing(records$ns_lines), ignore.case = TRUE)


##### 5. Rules 7 to 12: times, durations and years #####

# Detect ambiguous and nonexistent local times rather than silently picking a
# daylight-saving fold.
parse_local_time <- function(time_text) {
  return(as.POSIXct(time_text, format = "%Y-%m-%d %H:%M:%S", tz = local_timezone))
}
start_moment <- parse_local_time(records$start_time)
end_moment <- parse_local_time(records$end_time)
# A time is bad if it is missing, does not parse back to the same text, or
# exists twice (one hour earlier or later gives the same local text).
is_bad_time <- function(time_text, parsed_time) {
  rendered <- format(parsed_time, "%Y-%m-%d %H:%M:%S", tz = local_timezone)
  ambiguous <- empty_if_missing(format(parsed_time - 3600, "%Y-%m-%d %H:%M:%S", tz = local_timezone)) ==
                 empty_if_missing(time_text) |
               empty_if_missing(format(parsed_time + 3600, "%Y-%m-%d %H:%M:%S", tz = local_timezone)) ==
                 empty_if_missing(time_text)
  return(is.na(time_text) | is.na(parsed_time) | empty_if_missing(rendered) != empty_if_missing(time_text) |
           ambiguous)
}

reported_duration <- suppressWarnings(as.numeric(records$duration_minutes))
calculated_duration <- as.numeric(difftime(end_moment, start_moment, units = "mins"))
duration_difference <- reported_duration - calculated_duration
source_year <- suppressWarnings(as.integer(records$source_year))
start_year <- as.integer(format(start_moment, "%Y", tz = local_timezone))


##### 6. Apply the 12 rules in a fixed order #####

is_invalid_id <- is.na(records$rdt_id) | !grepl("^[1-9][0-9]*$", empty_if_missing(records$rdt_id))
exact_duplicate <- duplicated(records)
# Conflicting duplicate IDs are all quarantined; of exact duplicate copies the first is kept.
unique_records <- !exact_duplicate & !is_invalid_id
conflicting_ids <- names(which(table(records$rdt_id[unique_records]) > 1))

exclusion_flags <- data.frame(
 exact_duplicate = exact_duplicate,
 invalid_or_conflicting_id = is_invalid_id | records$rdt_id %in% conflicting_ids,
 test_message = test_message,
 information_message = information_message,
 international_route = is_foreign,
 unresolved_route = unresolved_route,
 invalid_or_ambiguous_time = is_bad_time(records$start_time, start_moment) | is_bad_time(records$end_time, end_moment),
 invalid_duration = !is.finite(reported_duration) | reported_duration <= 0,
 end_not_after_start = is.finite(calculated_duration) & calculated_duration <= 0,
 invalid_source_year = is.na(source_year) | is.na(start_year) | source_year != start_year |
   source_year < 2011 | source_year > 2025,
 duration_over_limit = (is.finite(reported_duration) & reported_duration > max_duration_minutes) |
                       (is.finite(calculated_duration) & calculated_duration > max_duration_minutes),
 duration_mismatch = is.finite(duration_difference) & abs(duration_difference) > max_difference_minutes
)
exclusion_flags[is.na(exclusion_flags)] <- TRUE   # Fail closed for unresolved validity checks.
rule_descriptions <- c("Exact duplicate rows", "Invalid or conflicting IDs", "Test messages",
 "Information and follow-up messages", "Foreign route or station",
 "Route cannot be classified reliably", "Missing/invalid/ambiguous time",
 "Missing, non-finite or non-positive duration", "End not after start",
 "Invalid or inconsistent source year", "Reported or calculated duration above 24 hours",
 "Duration difference above 1 minute")

# Each record is counted once, at the first rule it matches.
is_kept <- rep(TRUE, number_of_records)
first_exclusion_reason <- rep(NA_character_, number_of_records)
filter_audit <- data.frame()
for (rule_number in seq_along(exclusion_flags)) {
  removed_now <- is_kept & exclusion_flags[[rule_number]]
  filter_audit <- rbind(filter_audit, data.frame(step = rule_number, rule = names(exclusion_flags)[rule_number],
    description = rule_descriptions[rule_number],
    input_rows = sum(is_kept), matching_all_raw = sum(exclusion_flags[[rule_number]]),
    removed_this_step = sum(removed_now), remaining_rows = sum(is_kept) - sum(removed_now)))
  first_exclusion_reason[removed_now] <- names(exclusion_flags)[rule_number]
  is_kept[removed_now] <- FALSE
}
all_exclusion_reasons <- apply(exclusion_flags, 1, function(record_flags) {
  return(paste(names(exclusion_flags)[record_flags], collapse = ";"))
})


##### 7. Build the clean data set and the logs #####

clean <- records[is_kept, ]
clean$duration_minutes <- reported_duration[is_kept]
clean$source_year <- source_year[is_kept]
clean$start_time <- format(start_moment[is_kept], "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
clean$end_time <- format(end_moment[is_kept], "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
clean$calculated_minutes <- calculated_duration[is_kept]
clean$difference_minutes <- duration_difference[is_kept]
clean$start_year <- start_year[is_kept]
clean$start_month <- as.integer(format(start_moment[is_kept], "%m", tz = local_timezone))
clean$start_weekday <- as.integer(format(start_moment[is_kept], "%u", tz = local_timezone))
clean$start_hour <- as.integer(format(start_moment[is_kept], "%H", tz = local_timezone))
clean$long_disruption <- as.integer(reported_duration[is_kept] > 60)
# Preserve missingness; these indicators are not a mandatory model feature set.
clean$stations_missing <- is.na(clean$rdt_station_codes)
clean$cause_missing <- is.na(clean$cause_nl)
clean$cause_group[is.na(clean$cause_group)] <- "unknown"

excluded <- cbind(raw_data[!is_kept, ], source_csv_row = which(!is_kept) + 1L,
 first_exclusion_reason = first_exclusion_reason[!is_kept], all_exclusion_reasons = all_exclusion_reasons[!is_kept],
 foreign_evidence = foreign_evidence[!is_kept], calculated_minutes = calculated_duration[!is_kept],
 difference_minutes = duration_difference[!is_kept])

rows_per_year <- function(is_selected) {
  return(as.integer(table(factor(source_year[is_selected], levels = 2011:2025))))
}
yearly_retention <- data.frame(year = 2011:2025, raw_rows = rows_per_year(rep(TRUE, number_of_records)),
                               clean_rows = rows_per_year(is_kept))
yearly_retention$removed_rows <- yearly_retention$raw_rows - yearly_retention$clean_rows
yearly_retention$retained_pct <- round(100 * yearly_retention$clean_rows / yearly_retention$raw_rows, 2)
remaining_missingness <- data.frame(column = names(clean),
                                    missing = vapply(clean, function(values) sum(is.na(values)), integer(1)))
# How many records the duration rules would keep with other limits.
non_duration_rules <- setdiff(names(exclusion_flags), c("duration_over_limit", "duration_mismatch"))
otherwise_eligible <- rowSums(exclusion_flags[, non_duration_rules]) == 0
threshold_sensitivity <- expand.grid(max_duration_minutes = c(1440, 10080), max_difference_minutes = c(1, 5, 60))
threshold_sensitivity$retained_rows <- vapply(seq_len(nrow(threshold_sensitivity)), function(limit_number) {
  return(sum(otherwise_eligible & is.finite(duration_difference) &
               abs(duration_difference) <= threshold_sensitivity$max_difference_minutes[limit_number] &
               reported_duration <= threshold_sensitivity$max_duration_minutes[limit_number] &
               calculated_duration <= threshold_sensitivity$max_duration_minutes[limit_number], na.rm = TRUE))
}, integer(1))

stopifnot(nrow(clean) + nrow(excluded) == number_of_records, !anyDuplicated(clean$rdt_id),
 sum(filter_audit$removed_this_step) == nrow(excluded), !any(rowSums(exclusion_flags[is_kept, ]) > 0),
 all(clean$duration_minutes > 0 & clean$duration_minutes <= max_duration_minutes),
 all(abs(clean$difference_minutes) <= max_difference_minutes),
 all(clean$long_disruption == as.integer(clean$duration_minutes > 60)))


##### 8. Save the clean data, the logs and the report #####

# On another machine or R version a few values of difference_minutes are
# written with one digit more or less. The data are the same, but the file's
# hash would change and run_all.R would stop. The clean data are therefore
# written to a temporary file first, and the committed file is replaced only if
# all.equal() finds a difference larger than the tolerance 1e-9.
temporary_clean_file <- tempfile(fileext = ".csv")
write.csv(clean, temporary_clean_file, row.names = FALSE, na = "NA", fileEncoding = "UTF-8")
clean_data_unchanged <- file.exists(clean_data_path) &&
  isTRUE(all.equal(read.csv(temporary_clean_file), read.csv(clean_data_path), tolerance = 1e-9))
if (!clean_data_unchanged) file.copy(temporary_clean_file, clean_data_path, overwrite = TRUE)
unlink(temporary_clean_file)

save_output <- function(table, file_name) {
  write.csv(table, file.path(output_folder, file_name), row.names = FALSE, na = "NA", fileEncoding = "UTF-8")
  return(invisible(NULL))
}
save_output(excluded, "excluded_disruptions.csv")
save_output(filter_audit, "filter_audit.csv")
save_output(yearly_retention, "yearly_retention.csv")
save_output(remaining_missingness, "remaining_missingness.csv")
save_output(endpoint_audit, "endpoint_classification.csv")
save_output(threshold_sensitivity, "threshold_sensitivity.csv")
# Read the saved clean file back: it must hold the same records in the same order.
saved_clean <- read.csv(clean_data_path, colClasses = "character")
stopifnot(nrow(saved_clean) == nrow(clean), identical(saved_clean$rdt_id, clean$rdt_id))

report_lines <- c("# Cleaning of Dutch train disruptions", "",
 sprintf("Source: `%s` (MD5: `%s`).", raw_data_path, unname(tools::md5sum(raw_data_path))),
 sprintf("From **%s** raw rows to **%s** selected disruptions. **%s** rows set aside.",
         number_of_records, nrow(clean), nrow(excluded)), "",
 "## Steps and counts", "",
 "| Step | Rule | Removed in this step | Remaining |", "|---|---|---:|---:|",
 vapply(seq_len(nrow(filter_audit)), function(row_number) {
   return(sprintf("| %s | %s | %s | %s |", row_number, filter_audit$description[row_number],
                  filter_audit$removed_this_step[row_number], filter_audit$remaining_rows[row_number]))
 }, character(1)), "",
 paste0("A row can match several rules. The table counts each row once, at the first rule it ",
        "matches. `excluded_disruptions.csv` keeps the original values, CSV row number, ",
        "first reason, all reasons and any foreign names found."), "",
 "## Choices and limitations", "",
 paste0("- This is a strict, reproducible analysis selection, not proof that every excluded ",
        "record is wrong. The raw data are preserved; the clean CSV in data/ is rebuilt."),
 sprintf(paste0("- Maximum duration: %s minutes. Both the reported and the calculated duration must ",
                "be within the limit. Long bridge damage, strikes and weather problems can be ",
                "genuine incidents. This selection only predicts within the selected duration ",
                "population; at onset you do not yet know whether a disruption will last longer than ",
                "24 hours. For deployment, also evaluate on all valid durations."), max_duration_minutes),
 sprintf(paste0("- A duration difference above %s minute leads to exclusion, not to an invented ",
                "correction. This mainly removes early years and changes the population. See ",
                "`yearly_retention.csv`, `yearly_profile.csv` and `threshold_sensitivity.csv`."), max_difference_minutes),
 paste0("- Domestic means: all standardised route endpoints are on the explicit Dutch list, ",
        "and no foreign name is found in the location fields. A mixed domestic/international ",
        "record is excluded entirely. This is a deliberate, conservative scope; it does not ",
        "prove that the actual disruption was across the border."),
 paste0("- Missing or unknown standardised routes are set aside: the free NS text is not ",
        "reliable enough to guarantee domestic endpoints automatically. Unknown future ",
        "endpoints are never automatically treated as Dutch."),
 paste0("- Test messages are recognised explicitly. Journey-planner problems, information ",
        "messages and explanations are set aside, because they could otherwise be counted ",
        "twice next to an original disruption. The exact patterns are in the script. ",
        "Unrecognisable test messages cannot be guaranteed to be detected without further ",
        "source information."),
 paste0("- Missing station and cause data remain NA, with indicators. No stations or causes ",
        "are invented. Only a missing cause_group becomes unknown. Removing all rows with NA ",
        "would needlessly discard historical data."),
 paste0("- Local source times are interpreted as Europe/Amsterdam. Non-existent and ",
        "ambiguous daylight-saving moments are set aside for checking. Output timestamps are ",
        "in UTC; month, weekday (Monday=1) and hour remain local."),
 paste0("- `long_disruption` (duration_minutes > 60) is a helper column from the original ",
        "binary plan; the final modelling target is 102 duration classes (see ",
        "moddeling/01_target and docs/PROCESS.md, decision 2). The original statistical ",
        "cause is kept for inspection but must not be a model predictor. End time and all ",
        "duration fields are not predictors either. The last recorded cause may also contain ",
        "information from after the start."),
 paste0("- No automatic removal of genuine disruption groups such as engineering work, ",
        "strikes or unknown causes. No IQR filter: that would remove exactly the long ",
        "disruptions in the class we want to predict."), "",
 "## Run", "", "```sh", "Rscript \"Data Cleaning/clean_disruptions.R\"", "```", "",
 paste0("Only base R is needed. Limits and lists are at the top of / in the script. The ",
        "script checks totals, IDs, filters, target and the saved CSV. Outputs are replaced ",
        "when re-run. data/disruptions_2011_2025_clean.csv is replaced only if the cleaned ",
        "data differ from it by more than a tolerance of 1e-9, so a re-run on another ",
        "machine keeps its hash; the raw source is never changed."), "",
 "Source definitions and limitations: https://www.rijdendetreinen.nl/open-data/treinstoringen",
 "Dataset attribution: Rijden de Treinen, CC BY 4.0. Cleaning script prepared with AI assistance.")
writeLines(report_lines, file.path(output_folder, "cleaning_report.md"), useBytes = TRUE)
print(filter_audit, row.names = FALSE)
cat("\nSaved", nrow(clean), "rows to", output_folder, "\n")
cat(if (clean_data_unchanged) "The committed clean file was kept: the cleaned data are equal to it.\n" else
      paste("The clean file", clean_data_path, "was written.\n"))
