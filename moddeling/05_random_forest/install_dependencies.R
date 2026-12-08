##### Optional setup: install the tree-model packages #####
# Installs ranger and xgboost into a project folder (.R-library) that Git
# ignores, so the system library is not changed. Nothing is installed when a
# model script is sourced; run this once by hand if the packages are missing:
#   Rscript moddeling/05_random_forest/install_dependencies.R

# Use the project folder first, so packages installed there are found.
dir.create(".R-library", showWarnings = FALSE)
.libPaths(c(normalizePath(".R-library"), .libPaths()))

# Install only the packages that cannot be loaded yet.
required_packages <- c("ranger", "xgboost")
is_installed <- vapply(required_packages, requireNamespace, logical(1), quietly = TRUE)
missing_packages <- required_packages[!is_installed]
if (length(missing_packages)) {
  install.packages(missing_packages, lib = ".R-library", repos = "https://cloud.r-project.org")
}

# Print the installed versions, so they can be reported with the results.
for (package_name in required_packages) {
  cat(package_name, as.character(packageVersion(package_name)), "\n")
}
