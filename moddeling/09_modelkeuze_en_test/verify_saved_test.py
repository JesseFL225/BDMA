"""Independently verify saved final predictions; never fit or select models.

Recomputes every score of the final test 2025 (log loss, accuracy, RPS and
the 80% intervals) in Python from the saved prediction files, and checks that
the probabilities equal those saved before the outcomes were attached.
Run from the repository root: python3 moddeling/09_modelkeuze_en_test/verify_saved_test.py
"""
from pathlib import Path
import csv
import gzip
import math

output_folder = Path('moddeling/09_modelkeuze_en_test/output')
with (output_folder / 'test_summary.csv').open() as handle:
    saved_scores = list(csv.DictReader(handle))
with (output_folder / 'frozen_test_ids.csv').open() as handle:
    expected_ids = [record['rdt_id'] for record in csv.DictReader(handle)]
checks = []
for saved_score in saved_scores:
    key = saved_score['key']
    with gzip.open(output_folder / (key + '_test_predictions.csv.gz'), 'rt') as handle:
        rows = list(csv.DictReader(handle))
    # The same predictions, saved before the test outcomes were opened.
    with gzip.open(output_folder / (key + '_before_labels.csv.gz'), 'rt') as handle:
        rows_before_labels = list(csv.DictReader(handle))
    assert [record['rdt_id'] for record in rows] == expected_ids
    assert [record['rdt_id'] for record in rows_before_labels] == expected_ids
    assert len(set(expected_ids)) == len(expected_ids) == int(saved_score['n'])
    loss = accuracy = rps = coverage = finite_count = finite_width = 0
    for row, row_before_labels in zip(rows, rows_before_labels):
        columns = [column for column in row if column.startswith('p_')]
        assert len(columns) == 102 and row['split'] == 'test'
        probabilities = [float(row[column]) for column in columns]
        assert probabilities == [float(row_before_labels[column]) for column in columns]
        assert all(math.isfinite(probability) and 0 <= probability <= 1 for probability in probabilities)
        assert abs(sum(probabilities) - 1) < 1e-10
        labels = [column[2:] for column in columns]
        true_index = labels.index(row['true_class'])
        predicted_index = probabilities.index(max(probabilities))
        assert labels[predicted_index] == row['predicted_class']
        loss -= math.log(probabilities[true_index])
        accuracy += predicted_index == true_index
        # Cumulative probabilities: for the RPS and for the 80% interval.
        cumulative = 0
        cumulative_probabilities = []
        for class_index, probability in enumerate(probabilities):
            cumulative += probability
            cumulative_probabilities.append(cumulative)
            if class_index < 101:
                rps += (cumulative - int(true_index <= class_index))**2 / 101
        cumulative_probabilities[-1] = 1
        # The 80% interval runs from the class where the cumulative probability
        # reaches 0.1 to the class where it reaches 0.9, both whole classes.
        lower_class = next(index for index, value in enumerate(cumulative_probabilities) if value >= .1)
        upper_class = next(index for index, value in enumerate(cumulative_probabilities) if value >= .9)
        coverage += lower_class <= true_index <= upper_class
        # Intervals that reach the open final class (1010 minutes or more) have no width.
        if upper_class < 101:
            finite_count += 1
            finite_width += (upper_class + 1 - lower_class) * 10
    number_of_rows = len(rows)
    for metric, value in [('log_loss', loss/number_of_rows), ('accuracy', accuracy/number_of_rows),
                          ('rps', rps/number_of_rows), ('central80_coverage', coverage/number_of_rows),
                          ('finite_interval_fraction', finite_count/number_of_rows),
                          ('mean_finite_width_minutes', finite_width/finite_count)]:
        assert math.isclose(value, float(saved_score[metric]), rel_tol=1e-9), (key, metric)
    checks.append({'model': key, 'check': 'IDs, pre-label probabilities, log loss, accuracy, RPS and intervals',
                   'passed': True})
with (output_folder / 'independent_checks.csv').open('w') as handle:
    writer = csv.DictWriter(handle, fieldnames=['model', 'check', 'passed'])
    writer.writeheader()
    writer.writerows(checks)
print('All four frozen test prediction tables independently verified.')
