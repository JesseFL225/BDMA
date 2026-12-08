##### Step 11: synthetic checks of the history features #####
# A history feature of a disruption may only use disruptions that had already
# ENDED before it started. These checks use five hand-made disruptions; no
# real data and no test outcomes. A failed check stops the script.
# Sourced by run_history_regression.R.

source("moddeling/11_historische_kenmerken/history_features.R")

# Disruptions 3 and 4 start at the same moment; disruption 2 is still going
# when 3 and 4 start.
history_fixture <- data.frame(
  rdt_id = as.character(1:5),
  start_time = c("2020-01-01T00:00:00Z", "2020-01-01T01:00:00Z", "2020-01-01T02:00:00Z",
                 "2020-01-01T02:00:00Z", "2020-01-02T02:00:00Z"),
  end_time = c("2020-01-01T00:30:00Z", "2020-01-01T03:00:00Z", "2020-01-01T02:30:00Z",
               "2020-01-01T03:00:00Z", "2020-01-02T03:00:00Z"),
  duration_minutes = c(30, 120, 30, 60, 60),
  rdt_lines_id = c("1,2", "1", "1,2", "1,2", "2"),
  cause_group = "technical"
)
fixture_history <- make_history_features(history_fixture)

stopifnot(
  all(fixture_history$checks[-1]),
  # Equal start times are excluded, and a route shared twice is counted once.
  fixture_history$values$hist_route_starts_7d[3] == 2,
  fixture_history$values$hist_route_starts_7d[4] == 2,
  fixture_history$values$hist_route_completed_90d[3] == 1,
  # The outcome of the disruption that is still going is not yet available.
  fixture_history$values$hist_route_median_90d[3] == 30,
  fixture_history$values$hist_global_median_90d_missing[1] == 1,
  # The lower bound of the 24-hour window is included.
  fixture_history$values$hist_network_starts_24h[5] == 2
)

# A disruption that ends exactly when another starts does not count as ended.
equal_end_fixture <- history_fixture
equal_end_fixture$end_time[1] <- "2020-01-01T02:00:00Z"
equal_end_history <- make_history_features(equal_end_fixture)
stopifnot(equal_end_history$values$hist_route_completed_90d[3] == 0)

# Dropping the later disruptions gives the same features for the first three.
first_three_history <- make_history_features(history_fixture[1:3, ])
stopifnot(identical(fixture_history$values[1:3, ], first_three_history$values))

# Changing the durations of later or ongoing disruptions does not change the
# features of disruptions 1 to 3.
changed_fixture <- history_fixture
changed_fixture$duration_minutes[2:5] <- c(900, 800, 700, 600)
changed_history <- make_history_features(changed_fixture)
stopifnot(
  identical(fixture_history$values[1:2, ], changed_history$values[1:2, ]),
  identical(fixture_history$values[3, ], changed_history$values[3, ])
)

# The order of the input rows does not matter.
shuffled_order <- c(5, 3, 1, 4, 2)
shuffled_history <- make_history_features(history_fixture[shuffled_order, ])
stopifnot(isTRUE(all.equal(
  fixture_history$values,
  shuffled_history$values[match(fixture_history$ids, shuffled_history$ids), ],
  check.attributes = FALSE
)))
cat(paste0("History checks passed: chronology, concurrent starts, unfinished outcomes, ",
           "multi-route deduplication, cold starts, future-outcome invariance and row-order ",
           "invariance.\n"))
