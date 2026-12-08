##### Step 11: synthetic checks of the history features #####
# A history feature of a disruption may only use disruptions that had already
# ENDED before it started. These checks use five hand-made disruptions; no
# real data and no test outcomes. A failed check stops the script.
# Sourced by run_history_regression.R; run_all.R also runs it.

source("moddeling/11_historische_kenmerken/history_features.R")

# Disruptions 3 and 4 start at the same moment; disruption 2 is still going
# when 3 and 4 start.
example_disruptions <- data.frame(
  rdt_id = as.character(1:5),
  start_time = c("2020-01-01T00:00:00Z", "2020-01-01T01:00:00Z", "2020-01-01T02:00:00Z",
                 "2020-01-01T02:00:00Z", "2020-01-02T02:00:00Z"),
  end_time = c("2020-01-01T00:30:00Z", "2020-01-01T03:00:00Z", "2020-01-01T02:30:00Z",
               "2020-01-01T03:00:00Z", "2020-01-02T03:00:00Z"),
  duration_minutes = c(30, 120, 30, 60, 60),
  rdt_lines_id = c("1,2", "1", "1,2", "1,2", "2"),
  cause_group = "technical"
)
example_features <- make_history_features(example_disruptions)

stopifnot(
  all(example_features$checks[-1]),
  # Equal start times are excluded, and a route shared twice is counted once.
  example_features$values$hist_route_starts_7d[3] == 2,
  example_features$values$hist_route_starts_7d[4] == 2,
  example_features$values$hist_route_completed_90d[3] == 1,
  # The outcome of the disruption that is still going is not yet available.
  example_features$values$hist_route_median_90d[3] == 30,
  example_features$values$hist_global_median_90d_missing[1] == 1,
  # The lower bound of the 24-hour window is included.
  example_features$values$hist_network_starts_24h[5] == 2
)

# A disruption that ends exactly when another starts does not count as ended.
equal_end_disruptions <- example_disruptions
equal_end_disruptions$end_time[1] <- "2020-01-01T02:00:00Z"
equal_end_features <- make_history_features(equal_end_disruptions)
stopifnot(equal_end_features$values$hist_route_completed_90d[3] == 0)

# Dropping the later disruptions gives the same features for the first three.
first_three_features <- make_history_features(example_disruptions[1:3, ])
stopifnot(identical(example_features$values[1:3, ], first_three_features$values))

# Changing the durations of later or ongoing disruptions does not change the
# features of disruptions 1 to 3.
changed_disruptions <- example_disruptions
changed_disruptions$duration_minutes[2:5] <- c(900, 800, 700, 600)
changed_features <- make_history_features(changed_disruptions)
stopifnot(
  identical(example_features$values[1:2, ], changed_features$values[1:2, ]),
  identical(example_features$values[3, ], changed_features$values[3, ])
)

# The order of the input rows does not matter.
shuffled_order <- c(5, 3, 1, 4, 2)
shuffled_features <- make_history_features(example_disruptions[shuffled_order, ])
stopifnot(isTRUE(all.equal(
  example_features$values,
  shuffled_features$values[match(example_features$ids, shuffled_features$ids), ],
  check.attributes = FALSE
)))
cat(paste0("History checks passed: chronology, concurrent starts, unfinished outcomes, ",
           "multi-route deduplication, cold starts, future-outcome invariance and row-order ",
           "invariance.\n"))
