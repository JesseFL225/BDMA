##### Steps 05, 06 and 08: the tree models and the first model comparison #####
# Retrains the random forest (Step 05) and multiclass XGBoost (Step 06), then
# compares all models on the validation set (Step 08).
# Needs the saved baseline and logistic-regression predictions of Steps 03
# and 04, and the packages ranger and xgboost:
#   Rscript moddeling/05_random_forest/install_dependencies.R
# Run from the repository root, in a separate copy of the repository: Step 05
# overwrites a prediction file and a model file that are frozen for the 2025
# test, and run_all.R then stops.
#   Rscript moddeling/run_tree_models.R
# The full run order of all steps is in moddeling/README.md.

# Synthetic checks of the tree-model code first, then the three steps.
source("moddeling/05_random_forest/validate_tree_models.R")
source("moddeling/05_random_forest/run_random_forest.R")
source("moddeling/06_gradient_boosting/run_gradient_boosting.R")
source("moddeling/08_foutanalyse/run_error_analysis.R")
