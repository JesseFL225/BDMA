##### Step 06: multiclass XGBoost #####
# Trains gradient boosting (XGBoost) for both feature sets with the same shared
# tree workflow as the random forest: hyperparameters chosen on the validation
# folds 2022 and 2023, refit on 2011-2023, scored on the validation set 2024.
# Run from the repository root:
#   Rscript moddeling/06_gradient_boosting/run_gradient_boosting.R
# Writes predictions, metrics and the fitted models to moddeling/06_gradient_boosting/output/.

# tree_workflow.R adds the project's own package folder (.R-library) if it
# exists, so it is sourced before the package is loaded.
source("moddeling/05_random_forest/tree_workflow.R")
source("moddeling/06_gradient_boosting/gradient_boosting.R")

# install.packages("xgboost")
library(xgboost)

# Three candidates: tree depth (2 or 3) and number of boosting rounds (80 or
# 160); the learning rate eta is fixed at 0.1.
hyperparameter_grid <- data.frame(
  candidate = c("depth2_round80", "depth3_round80", "depth2_round160"),
  max_depth = c(2L, 3L, 2L),
  eta = c(0.1, 0.1, 0.1),
  nrounds = c(80L, 80L, 160L)
)

run_tree_workflow(
  "xgboost_multiclass",
  hyperparameter_grid,
  fit_boosting,
  predict_boosting,
  "moddeling/06_gradient_boosting/output",
  "xgboost"
)
