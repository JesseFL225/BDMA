"""Small, fixed-date feasibility sample. Cache downloads and record provenance.

Downloads the first NS travel-information messages (NDOV archive at
trein.fwrite.org) for three fixed pilot days and the day before each: 12
compressed files of about 172 KB in total. They are stored in the Git-ignored
folder data/external/ndov_pilot/, with a SHA-256 hash of every file in
moddeling/15_koppelpilot/output/download_manifest.json. Needs internet.
Run from the repository root: python3 -u moddeling/15_koppelpilot/download.py
"""
from pathlib import Path
from datetime import date, timedelta
import urllib.request, hashlib, json, time

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / 'data/external/ndov_pilot'      # downloaded files (Git-ignored)
OUT = ROOT / 'moddeling/15_koppelpilot/output'  # results of the pilot
DATES = ['2017-11-10', '2020-11-10', '2023-11-10']  # the three pilot days, fixed in advance


def run():
    CACHE.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    # Each pilot day plus the preceding UTC day as lookback, for both message types.
    targets = [(message_type, str(date.fromisoformat(pilot_day) - timedelta(days=days_back)))
               for pilot_day in DATES for days_back in (1, 0) for message_type in ('InfoPlusPIL', 'InfoPlusVTBL')]
    manifest = []
    for message_type, day in targets:
        url = f'https://trein.fwrite.org/dedup/{day[:7]}/{message_type}_{day}.csv.xz'
        path = CACHE / f'{message_type}_{day}.csv.xz'
        item = dict(kind=message_type, day=day, url=url, path=str(path.relative_to(ROOT)))
        try:
            # Download only files that are not cached yet, at most 5 MB each,
            # with a pause of one second between downloads.
            if not path.exists():
                with urllib.request.urlopen(url, timeout=40) as response:
                    body = response.read(5_000_001)
                if len(body) > 5_000_000:
                    raise ValueError('File exceeds 5 MB pilot budget')
                path.write_bytes(body)
                time.sleep(1)
            body = path.read_bytes()
            item.update(status='ok', bytes=len(body), sha256=hashlib.sha256(body).hexdigest())
        except Exception as error:
            item.update(status='failed', error=str(error))
        manifest.append(item)
        print(message_type, day, item['status'], item.get('bytes', ''), flush=True)
        (OUT / 'download_manifest.json').write_text(json.dumps(manifest, indent=2))


if __name__ == '__main__':
    run()
