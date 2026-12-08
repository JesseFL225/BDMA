##### Step 13: synthetic checks of the survival model #####
# Checks the two building blocks of the survival model on small hand-made
# examples, before any real data is used:
#   - the expansion of each disruption into one "not yet ended" row per
#     ten-minute interval it survived, followed by one "ended" row;
#   - the conversion of the interval hazards back into 102 class probabilities.
# A failed check stops the script. Sourced by run_survival.R.

source("moddeling/13_survival/survival.R")

# Disruptions in class 1, 2, 101 and 102 (the open final class, which has no
# "ended" row because it never ends inside a ten-minute interval).
risk_set <- risk_rows(c(1L, 2L, 101L, 102L))
stopifnot(
  identical(as.integer(table(risk_set$person)), c(1L, 2L, 101L, 101L)),
  identical(as.integer(tapply(risk_set$event, risk_set$person, sum)), c(1L, 1L, 1L, 0L))
)

# A hazard is the probability of ending in an interval, given that the
# disruption was still going at its start.
hazards <- rbind(c(.2, .5), c(0, 0), c(1, .8))
expected_probabilities <- rbind(c(.2, .4, .4), c(0, 0, 1), c(1, 0, 0))
stopifnot(isTRUE(all.equal(hazard_to_probability(hazards), expected_probabilities)))

# The product of the likelihood terms of the expanded rows must equal the
# probability of the observed class, also for the open final class.
long_hazards <- matrix(seq(.01, .3, length.out = 404), nrow = 4)
class_probabilities <- hazard_to_probability(long_hazards)
long_risk_set <- risk_rows(c(1L, 2L, 101L, 102L))
likelihood_terms <- long_hazards[cbind(long_risk_set$person, long_risk_set$interval)]
likelihood_terms <- ifelse(long_risk_set$event == 1, likelihood_terms, 1 - likelihood_terms)
log_likelihood_per_person <- as.numeric(tapply(log(likelihood_terms), long_risk_set$person, sum))
stopifnot(max(abs(log_likelihood_per_person -
  log(class_probabilities[cbind(1:4, c(1, 2, 101, 102))]))) < 1e-10)

# The offset on its own (the smoothed training hazards) must give back the
# smoothed training distribution of the classes.
class_mass <- seq_len(102) + 1
offset_hazards <- head(class_mass / rev(cumsum(rev(class_mass))), -1)
stopifnot(max(abs(hazard_to_probability(matrix(offset_hazards, nrow = 1)) -
  class_mass / sum(class_mass))) < 1e-12)

# These checks prevent predictions that look plausible but belong to the
# wrong rows or columns.
set.seed(42)
feature_matrix <- matrix(rnorm(240), ncol = 3, dimnames = list(NULL, c("a", "b", "c")))
class_levels <- sprintf("class_%03d", 1:102)
class_labels <- class_levels[rep(c(1, 2, 10, 102), each = 20)]
model <- fit_survival(
  feature_matrix, class_labels, class_levels,
  data.frame(max_depth = 2L, eta = .05, nrounds = 3L)
)
probabilities <- predict_survival(model, feature_matrix[1:5, ], 2L)
stopifnot(
  # every row sums to 1
  max(abs(rowSums(probabilities) - 1)) < 1e-12,
  # reversing the rows and changing the batch size gives the same predictions
  max(abs(probabilities[5:1, ] - predict_survival(model, feature_matrix[5:1, ], 3L))) < 1e-12,
  # columns in the wrong order are refused
  inherits(try(predict_survival(model, feature_matrix[, 3:1]), silent = TRUE), "try-error")
)

# Remove the synthetic objects, so they cannot be mistaken for real data later.
rm(
  risk_set, hazards, expected_probabilities, long_hazards, class_probabilities,
  long_risk_set, likelihood_terms, log_likelihood_per_person, class_mass,
  offset_hazards, feature_matrix, class_levels, class_labels, model, probabilities
)
message("Survival risk-set, tail, likelihood, offset and prediction checks passed.")
