"""Independent standard-library verification of saved R model predictions.

Recomputes log loss, accuracy and the ranked probability score (RPS) of the
four survival models on the validation set 2024 from their saved prediction
files, in Python, and checks them against the scores R saved. Fits nothing.
Run from the repository root: python3 moddeling/13_survival/verify_predictions.py
"""
from pathlib import Path
import csv
import gzip
import math

output_folder = Path("moddeling/13_survival/output")
with (output_folder / "all_model_comparison.csv").open() as handle:
    expected_scores = {row["key"]: row for row in csv.DictReader(handle)}
# Model key in all_model_comparison.csv -> start of its prediction file name.
prediction_files = {
    "survival_time": "time_only",
    "survival_context": "archived_context",
    "survival_recent_time": "time_only_since2017",
    "survival_recent_context": "archived_context_since2017",
}
checks = []
for key, file_stem in prediction_files.items():
    with gzip.open(output_folder / (file_stem + "_validation_predictions.csv.gz"), "rt") as handle:
        rows = list(csv.DictReader(handle))
    losses, ranked_probability_scores, hits, disruption_ids = [], [], [], []
    for row in rows:
        # The 102 probability columns, in class order.
        probability_columns = [column for column in row if column.startswith("p_")]
        assert len(probability_columns) == 102
        labels = [column[2:] for column in probability_columns]
        probabilities = [float(row[column]) for column in probability_columns]
        true_index = labels.index(row["true_class"])
        # Every probability lies in [0, 1] and each row sums to 1.
        assert all(math.isfinite(probability) and 0 <= probability <= 1 for probability in probabilities)
        assert abs(sum(probabilities) - 1) < 1e-10
        # The predicted class is the first class with the highest probability.
        predicted_index = probabilities.index(max(probabilities))
        assert row["predicted_class"] == labels[predicted_index]
        losses.append(-math.log(probabilities[true_index]))
        hits.append(predicted_index == true_index)
        # RPS: mean squared error of the cumulative probabilities over the ordered classes.
        cumulative = squared_error = 0
        for class_index, probability in enumerate(probabilities[:-1]):
            cumulative += probability
            squared_error += (cumulative - int(true_index <= class_index)) ** 2
        ranked_probability_scores.append(squared_error / 101)
        disruption_ids.append(row["rdt_id"])
    # One row per validation disruption, and the three scores match R's to 1e-10.
    assert len(set(disruption_ids)) == len(disruption_ids) == 5296
    for metric, values in [("log_loss", losses), ("accuracy", hits), ("rps", ranked_probability_scores)]:
        assert math.isclose(sum(values) / len(values), float(expected_scores[key][metric]), rel_tol=1e-10)
    checks.append({"check": key + " independent probability/logloss/accuracy/RPS verification", "passed": True})
with (output_folder / "independent_checks.csv").open("w") as handle:
    writer = csv.DictWriter(handle, fieldnames=["check", "passed"])
    writer.writeheader()
    writer.writerows(checks)
print("Four survival prediction files independently verified.")
