##### Checks of the data cleaning #####
# Runs the cleaning script, then checks geographic and clock edge cases,
# known exclusions, missing values and that no record is lost.
# A failed check stops the script.
# Run from the repository root:
#   Rscript "Data Cleaning/test_clean_disruptions.R"

# This rebuilds the logs; the committed clean file is kept if the data are equal.
source("Data Cleaning/clean_disruptions.R")

foreign_examples <- c("Amsterdam-London St Pancras", "Heerlen-Aachen Hbf",
 "Roosendaal-Antwerpen-C.", "Groningen-Leer (Ostfriesland)",
 "Maastricht-Liège-Guillemins", "Amsterdam-Parijs", "Arnhem-Köln Hbf",
 "Utrecht-Amsterdam; Amsterdam-Brussel", "Van en naar België")
domestic_examples <- c("Groningen-Bad Nieuweschans", "Hengelo-Oldenzaal",
 "Heerlen-Landgraaf", "Amsterdam-Haarlem", "Venlo-Roermond", "Zwijndrecht-Dordrecht")
stopifnot(all(grepl(foreign_pattern, foreign_examples, perl = TRUE)),
 !any(grepl(foreign_pattern, domestic_examples, perl = TRUE)),
 all(c("Bad Nieuweschans", "Oldenzaal", "Venlo") %in% dutch_endpoints),
 !"London St Pancras" %in% dutch_endpoints)

# 27 October 2024, 02:30 exists twice; 31 March 2024, 02:30 does not exist.
ambiguous_time <- "2024-10-27 02:30:00"
nonexistent_time <- "2024-03-31 02:30:00"
valid_times <- c("2024-03-31 01:30:00", "2024-03-31 03:30:00")
stopifnot(is_bad_time(ambiguous_time, parse_local_time(ambiguous_time)),
 is_bad_time(nonexistent_time, parse_local_time(nonexistent_time)),
 !any(is_bad_time(valid_times, parse_local_time(valid_times))),
 as.numeric(difftime(parse_local_time(valid_times[2]), parse_local_time(valid_times[1]), units = "mins")) == 60)

stopifnot("5672" %in% excluded$rdt_id,    # Explicit test message.
 "5016" %in% excluded$rdt_id,             # 64,927-minute event.
 "40522" %in% excluded$rdt_id,            # Mixed German and Dutch routes.
 !any(c("5672", "5016", "40522") %in% clean$rdt_id),
 setequal(c(clean$rdt_id, excluded$rdt_id), raw_data$rdt_id),
 all(is.na(clean$rdt_station_codes[clean$stations_missing])),
 !any(endpoint_audit$classification == "unresolved"),
 all(vapply(route_endpoints[is_kept], function(endpoints) all(endpoints %in% dutch_endpoints), logical(1))))
cat("\nGeography, DST, known exclusions, missingness and row preservation checks passed.\n")
