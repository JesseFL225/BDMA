##### Step 05: random forest #####
# Trains the random forest for both feature sets with the shared tree workflow:
# the hyperparameters are chosen on the validation folds 2022 and 2023, the
# chosen settings are refitted on 2011-2023 and scored on the validation set 2024.
# Run from the repository root:
#   Rscript moddeling/05_random_forest/run_random_forest.R
# Writes predictions, metrics and the fitted models to moddeling/05_random_forest/output/.
# Two of these files are frozen for the 2025 test (Step 09, frozen_manifest.csv):
# run this script only in a separate copy of the repository.

# tree_workflow.R adds the project's own package folder (.R-library) if it
# exists, so it is sourced before the package is loaded.
source("moddeling/05_random_forest/tree_workflow.R")
source("moddeling/05_random_forest/random_forest.R")

# install.packages("ranger")
library(ranger)

# Three candidates: the number of feature variables tried at each split
# (square root or half of all features) and the minimum node size: the
# number of disruptions a node needs to be split further (100 or 30).
# "leaf" in the candidate names refers to this node size.
hyperparameter_grid <- data.frame(
  candidate = c("sqrt_leaf100", "sqrt_leaf30", "half_leaf100"),
  mtry_rule = c("sqrt", "sqrt", "half"),
  min_node_size = c(100L, 30L, 100L)
)

run_tree_workflow(
  "random_forest_prior_smoothed",
  hyperparameter_grid,
  fit_forest,
  predict_forest,
  "moddeling/05_random_forest/output",
  "ranger"
)
