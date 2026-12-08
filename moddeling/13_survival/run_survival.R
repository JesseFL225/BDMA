##### Step 13: discrete-time survival model #####
# Trains the survival model (one binary classification per ten-minute
# interval: does a disruption that is still going end in this interval?) for
# both feature sets, then the 2017-2023 variant and the common diagnostics.
# No 2025 outcomes are read.
# Run from the repository root:
#   Rscript moddeling/13_survival/run_survival.R
# Writes predictions, metrics and diagnostics to moddeling/13_survival/output/.
# Two of these files are frozen for the 2025 test (Step 09, frozen_manifest.csv):
# run this script only in a separate copy of the repository.

# validate_survival.R loads survival.R (and through it the shared tree
# workflow) and first runs synthetic checks of the survival functions.
source("moddeling/13_survival/validate_survival.R")

# install.packages("xgboost")
library(xgboost)

# Three candidates: tree depth (2 or 3) and number of boosting rounds (100 or
# 250); the learning rate eta is fixed at 0.05.
hyperparameter_grid <- data.frame(
  candidate = c("depth2_round100", "depth3_round100", "depth2_round250"),
  max_depth = c(2L, 3L, 2L),
  eta = .05,
  nrounds = c(100L, 100L, 250L)
)

run_tree_workflow(
  "discrete_time_hazard_xgboost",
  hyperparameter_grid,
  fit_survival,
  predict_survival,
  "moddeling/13_survival/output",
  "xgboost"
)

# Same chosen settings, trained only on the years after the structural change
# in the registration around 2017.
source("moddeling/13_survival/run_recent.R")

# Log loss, RPS, 80% intervals, calibration and errors per group for all
# saved validation predictions.
source("moddeling/13_survival/evaluate_survival.R")
