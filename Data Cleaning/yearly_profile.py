"""Describe how the clean dataset differs by year (run from the repository root).

Reads data/disruptions_2011_2025_clean.csv and Data Cleaning/output/yearly_retention.csv.
Writes Data Cleaning/output/yearly_profile.csv. Descriptive only: no data are changed.
"""
import csv
import statistics
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Data Cleaning/output/yearly_profile.csv"

# Raw and kept records per year, from the cleaning script.
retention = {record["year"]: record for record in csv.DictReader(open(ROOT / "Data Cleaning/output/yearly_retention.csv"))}
# Durations and cause-group counts per start year of the clean data.
durations, causes = defaultdict(list), defaultdict(Counter)
with open(ROOT / "data/disruptions_2011_2025_clean.csv", encoding="utf-8") as clean_file:
    for record in csv.DictReader(clean_file):
        durations[record["start_year"]].append(float(record["duration_minutes"]))
        causes[record["start_year"]][record["cause_group"]] += 1

# One row per year: retention, median duration, share over 60 minutes and causes.
rows = []
for year in sorted(durations):
    year_durations, year_causes, number_of_disruptions = durations[year], causes[year], len(durations[year])
    top_cause, top_cause_count = year_causes.most_common(1)[0]
    rows.append(dict(
        year=year, raw_rows=retention[year]["raw_rows"], clean_rows=number_of_disruptions,
        retained_pct=retention[year]["retained_pct"],
        median_duration_min=statistics.median(year_durations),
        pct_over_60_min=round(100 * sum(duration > 60 for duration in year_durations) / number_of_disruptions, 1),
        top_cause_group=top_cause, top_cause_group_pct=round(100 * top_cause_count / number_of_disruptions, 1),
        pct_infrastructure=round(100 * year_causes["infrastructure"] / number_of_disruptions, 1),
        pct_rolling_stock=round(100 * year_causes["rolling stock"] / number_of_disruptions, 1),
        pct_unknown_cause=round(100 * year_causes["unknown"] / number_of_disruptions, 1),
    ))
with OUT.open("w", newline="") as output_file:
    writer = csv.DictWriter(output_file, fieldnames=list(rows[0]))
    writer.writeheader()
    writer.writerows(rows)
print(f"Wrote {OUT.relative_to(ROOT)} ({len(rows)} years)")
