##### Step 11: history features (functions) #####
# Builds "point-in-time" history features for every disruption: what was
# known about earlier disruptions at the moment this one started. A feature
# may only use disruptions that started before it, and durations only of
# disruptions that had already ENDED before it started. The input must not
# contain 2025 outcomes.
# Sourced by validate_history.R, which run_history_regression.R sources.

source("moddeling/02_voorbereiding/prepare_data.R")

# moment:       a time in seconds.
# sorted_times: times in increasing order.
# Returns the number of sorted_times that are strictly earlier than moment.
strictly_before <- function(moment, sorted_times) {
  position <- findInterval(moment, sorted_times)
  # findInterval also counts equal times; step back over them.
  while (position > 0L && sorted_times[position] >= moment) position <- position - 1L
  return(position)
}

# events: one row per disruption with rdt_id, start_time, end_time,
#         duration_minutes, rdt_lines_id and cause_group.
make_history_features <- function(events) {
  required_columns <- c(
    "rdt_id", "start_time", "end_time", "duration_minutes", "rdt_lines_id", "cause_group"
  )
  stopifnot(all(required_columns %in% names(events)), !anyDuplicated(events$rdt_id))

  start_seconds <- as.numeric(parse_utc(events$start_time))
  end_seconds <- as.numeric(parse_utc(events$end_time))
  duration <- as.numeric(events$duration_minutes)
  stopifnot(
    all(is.finite(start_seconds)), all(is.finite(end_seconds)), all(end_seconds > start_seconds),
    all(is.finite(duration)), all(duration > 0)
  )

  routes <- list_tokens(events$rdt_lines_id)
  # Route and cause are the stored (archived) values, so these features stay retrospective.
  disruptions_per_route <- split(rep(seq_len(nrow(events)), lengths(routes)), unlist(routes))
  causes <- ifelse(is.na(events$cause_group), "__MISSING__", events$cause_group)
  disruptions_per_cause <- split(seq_len(nrow(events)), causes)

  sorted_starts <- sort(start_seconds)
  end_order <- order(end_seconds)
  sorted_ends <- end_seconds[end_order]
  feature_rows <- vector("list", nrow(events))
  audit_rows <- vector("list", nrow(events))

  for (row in seq_len(nrow(events))) {
    now <- start_seconds[row]
    one_day <- 86400
    starts_before_now <- strictly_before(now, sorted_starts)
    network_starts_24h <- starts_before_now - strictly_before(now - one_day, sorted_starts)
    network_starts_7d <- starts_before_now - strictly_before(now - 7 * one_day, sorted_starts)

    # Disruptions on the whole network that ended in the 90 days before now.
    last_end_index <- strictly_before(now, sorted_ends)
    first_end_index <- strictly_before(now - 90 * one_day, sorted_ends)
    completed_90d <- if (last_end_index > first_end_index) {
      end_order[seq.int(first_end_index + 1L, last_end_index)]
    } else {
      integer()
    }

    # Earlier disruptions on the same routes, and those that already ended.
    same_route <- unique(unlist(disruptions_per_route[routes[[row]]], use.names = FALSE))
    route_started_before <- same_route[start_seconds[same_route] < now]
    route_completed_90d <- route_started_before[
      end_seconds[route_started_before] < now &
        end_seconds[route_started_before] >= now - 90 * one_day
    ]

    # Earlier disruptions in the same cause group that already ended.
    same_cause <- disruptions_per_cause[[causes[row]]]
    cause_completed_90d <- same_cause[
      start_seconds[same_cause] < now &
        end_seconds[same_cause] < now &
        end_seconds[same_cause] >= now - 90 * one_day
    ]

    median_or_missing <- function(disruption_indices) {
      if (length(disruption_indices)) median(duration[disruption_indices]) else NA_real_
    }
    feature_rows[[row]] <- data.frame(
      hist_network_starts_24h = network_starts_24h,
      hist_network_starts_7d = network_starts_7d,
      hist_global_completed_90d = length(completed_90d),
      hist_global_median_90d = median_or_missing(completed_90d),
      hist_route_starts_7d = sum(start_seconds[route_started_before] >= now - 7 * one_day),
      hist_route_starts_30d = sum(start_seconds[route_started_before] >= now - 30 * one_day),
      hist_route_completed_90d = length(route_completed_90d),
      hist_route_median_90d = median_or_missing(route_completed_90d),
      hist_cause_completed_90d = length(cause_completed_90d),
      hist_cause_median_90d = median_or_missing(cause_completed_90d)
    )

    # Audit: no feature may use this disruption itself or anything later.
    used_disruptions <- unique(c(completed_90d, route_completed_90d, cause_completed_90d))
    audit_rows[[row]] <- data.frame(
      rdt_id = events$rdt_id[row],
      no_self_or_future_outcome = !row %in% used_disruptions &&
        all(end_seconds[used_disruptions] < now) &&
        all(start_seconds[used_disruptions] < now),
      no_self_or_simultaneous_route_start = !row %in% route_started_before &&
        all(start_seconds[route_started_before] < now)
    )
  }

  feature_values <- do.call(rbind, feature_rows)
  for (column_name in grep("median", names(feature_values), value = TRUE)) {
    feature_values[[paste0(column_name, "_missing")]] <- as.integer(is.na(feature_values[[column_name]]))
  }
  history <- list(
    ids = as.character(events$rdt_id),
    values = feature_values,
    checks = do.call(rbind, audit_rows)
  )
  return(history)
}

read_development_history <- function(path = "data/disruptions_2011_2025_clean.csv") {
  # Read only the columns needed; the outcome columns are read separately and
  # only for 2011-2024, so no 2025 outcome is imported.
  header <- names(read.csv(path, nrows = 0))
  column_classes <- setNames(rep("NULL", length(header)), header)
  column_classes[c("rdt_id", "start_time", "rdt_lines_id", "cause_group")] <- "character"
  metadata <- read.csv(path, colClasses = column_classes, na.strings = c("", "NA"))
  local_year <- as.integer(format(parse_utc(metadata$start_time), "%Y", tz = "Europe/Amsterdam"))
  development_rows <- which(local_year <= 2024)
  # Same selective reader as Step 02 (one CSV record per line is required).
  stopifnot(length(count.fields(path, sep = ",", quote = "\"", blank.lines.skip = FALSE)) ==
    nrow(metadata) + 1L)
  outcomes <- read_selected_outcomes(path, development_rows, header)
  events <- cbind(metadata[development_rows, ], outcomes)
  stopifnot(all(local_year[development_rows] <= 2024))
  return(events)
}

# prepared:    the result of prepare_data() for one fold or the final split.
# history:     the result of make_history_features().
# feature_set: "time_only" (network history only) or "archived_context" (all).
augment_history <- function(prepared, history, feature_set) {
  history_columns <- if (feature_set == "time_only") {
    grep("^hist_network_|^hist_global_", names(history$values), value = TRUE)
  } else {
    names(history$values)
  }
  train_history <- history$values[
    match(prepared$train$ids, history$ids), history_columns, drop = FALSE
  ]
  validation_history <- history$values[
    match(prepared$validation$ids, history$ids), history_columns, drop = FALSE
  ]
  stopifnot(
    !anyNA(match(prepared$train$ids, history$ids)),
    !anyNA(match(prepared$validation$ids, history$ids))
  )

  # Missing medians (no earlier disruption yet) are imputed with the median of
  # the training set; the missing-value indicator keeps the information.
  training_medians <- vapply(train_history, function(column_values) {
    if (all(is.na(column_values))) 0 else median(column_values, na.rm = TRUE)
  }, numeric(1))
  for (column_name in history_columns) {
    train_history[[column_name]][is.na(train_history[[column_name]])] <- training_medians[[column_name]]
    validation_history[[column_name]][is.na(validation_history[[column_name]])] <-
      training_medians[[column_name]]
  }
  train_matrix <- cbind(prepared$train$X[[feature_set]], as.matrix(train_history))
  validation_matrix <- cbind(prepared$validation$X[[feature_set]], as.matrix(validation_history))
  stopifnot(
    all(is.finite(train_matrix)),
    all(is.finite(validation_matrix)),
    identical(colnames(train_matrix), colnames(validation_matrix))
  )
  augmented <- list(
    train = train_matrix,
    validation = validation_matrix,
    imputation = training_medians,
    columns = history_columns
  )
  return(augmented)
}
