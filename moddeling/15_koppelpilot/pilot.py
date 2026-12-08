"""Offline, conservative linkage audit. Does not train models or score 2025.

Links disruptions of the clean data on the three pilot days to the first NS
travel-information message about them (from the files of download.py), and
records what that first message knew: cause, impact and forecast. The links
use only time and stations, never the cause, the end time or the duration.
Run from the repository root, after download.py:
    python3 moddeling/15_koppelpilot/pilot.py
"""
from datetime import datetime, timezone
from zoneinfo import ZoneInfo
from collections import defaultdict, Counter
import csv, lzma, xml.etree.ElementTree as ET, hashlib, json, re
from download import ROOT, OUT, DATES
# Some planned-work XML payloads exceed Python's small default CSV field limit.
csv.field_size_limit(5_000_000)
UTC = timezone.utc
LOCAL = ZoneInfo('Europe/Amsterdam')


##### 1. Small helpers for times, text and files #####

def stamp(value):
    """A timestamp text as a UTC moment; a timestamp without a time zone is refused."""
    if not value:
        return None
    moment = datetime.fromisoformat(value.strip().replace('Z', '+00:00'))
    if moment.tzinfo is None:
        raise ValueError('Ambiguous timestamp without timezone')
    return moment.astimezone(UTC)


def iso_text(moment):
    return moment.isoformat() if moment else ''


def normalize_cause(value):
    """Lower case, single spaces, and no leading 'door' or 'een', for comparing causes."""
    return re.sub(r"^(?:door\s+)?(?:een\s+)?", "", " ".join(value.casefold().split())).strip(" .")


def element_text(node, path):
    """The text of the first XML element at path, or '' if there is none."""
    element = node.find(path)
    return (element.text or '').strip() if element is not None else ''


def element_values(node, path):
    """The sorted, unique, upper-case texts of all XML elements at path."""
    return sorted({(element.text or '').strip().upper() for element in node.findall(path)
                   if (element.text or '').strip()})


def write_csv(path, rows, fields=None):
    fields = fields or (list(rows[0]) if rows else ['no_records'])
    with path.open('w', newline='') as csv_file:
        writer = csv.DictWriter(csv_file, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


##### 2. Read one archived message #####

def parse_message(row, path, line):
    """One archive row as a dict of the fields the pilot uses, or (None, schema info)
    for messages that are not a national disruption message (PIL)."""
    if len(row) != 4:
        raise ValueError(f'Expected four fields, got {len(row)}')
    root = ET.fromstring(row[2])
    # Drop the XML namespaces from the tag names.
    for element in root.iter():
        element.tag = element.tag.split('}')[-1]
    record = root.find('.//LandelijkePatroonInformatie')
    if record is None:
        return None, {'file': path.name, 'line': line, 'root_types': '|'.join(sorted({element.tag for element in root.iter()}))}
    # The message is available at the latest of the moments it was received,
    # published and released: the strict clock for what was known when.
    received = stamp(row[0])
    published = stamp(element_text(root, './/ReisInformatieTijdstip'))
    released = stamp(element_text(record, 'VrijgaveTijd'))
    available = max(moment for moment in (received, published, released) if moment is not None)
    stations = element_values(record, './/BaanvakBeperking//StationCode')
    # Only affected-route sections, never detour/advisory station lists.
    endpoints = element_values(record, './/BaanvakBeperking/StationVan/StationCode') + \
        element_values(record, './/BaanvakBeperking/StationTot/StationCode')
    return dict(source_file=path.name, source_line=line, payload_sha256=hashlib.sha256(row[2].encode()).hexdigest(),
      dossier=element_text(record, 'DossierNummer'), sequence=element_text(record, 'DossierVolgNummer'),
      kind=element_text(record, 'VerstoringSoort'), phase=element_text(record, 'VerstoringFase'),
      change=element_text(record, 'WijzigingTypeBericht'),
      received=iso_text(received), published=iso_text(published), released=iso_text(released),
      available=iso_text(available),
      registered=element_text(record, 'RegistratieTijd'), incident_begin=element_text(record, './/EVBeginTijd'),
      cause=element_text(record, './/OorzaakKort'), impact=element_text(record, 'VerstoringImpact'),
      impact_text=element_text(record, './/ImpactOmschrijvingKort'),
      service_effects='|'.join(element_values(record, './/GevolgenTreindienst/Niveau')),
      station_codes='|'.join(stations), endpoints='|'.join(sorted(set(endpoints))),
      location=' | '.join((element.text or '').strip()
                          for element in record.findall('./PresentatieLocatie/Uitingen[@Taal="nl"]/Uiting')),
      forecast_code=element_text(record, './/Prognose/TreindienstNormaalCode'),
      situation_clear=element_text(record, './/Prognose/SituatieDuidelijk'),
      forecast_from=element_text(record, './/Prognose/PrognoseVanTijd'),
      forecast_to=element_text(record, './/Prognose/PrognoseTotTijd'),
      forecast_text=element_text(record, './/Prognose/Omschrijving/Lang'),
      situation_text=' | '.join((element.text or '').strip()
                                for element in record.findall('./PresentatieSituatie/Uitingen[@Taal="nl"]/Uiting'))), None


##### 3. The linkage rule #####

def candidates_for(disruption, messages, tolerance=120):
    """Return every first NS message within 10 minutes of an RDT disruption, with an
    `eligible` flag for the pre-registered linkage rules (time window, station overlap)."""
    rdt_start = stamp(disruption['start_time'])
    rdt_stations = {station.strip().upper() for station in disruption['rdt_station_codes'].split(',')
                    if station.strip() not in ('', 'NA')}
    candidates = []
    for message in messages:
        # Publication time is the linkage clock; the availability time (the latest of
        # receipt, publication and release, see parse_message()) is the strict feature clock.
        message_time = stamp(message['published']) or stamp(message['received'])
        delta_seconds = (message_time - rdt_start).total_seconds()
        message_stations = set(filter(None, message['station_codes'].split('|')))
        common_stations = rdt_stations & message_stations
        # Overlap = shared stations / stations of the smaller list; at least two
        # shared stations are needed when both lists have two or more.
        overlap = len(common_stations) / min(len(rdt_stations), len(message_stations)) \
            if rdt_stations and message_stations else 0
        required_common = min(2, len(rdt_stations), len(message_stations))
        eligible = bool(abs(delta_seconds) <= tolerance and common_stations and
                        len(common_stations) >= required_common and overlap >= .5)
        if abs(delta_seconds) <= 600:
            candidates.append(dict(rdt_id=disruption['rdt_id'], dossier=message['dossier'],
              publication_delta_seconds=round(delta_seconds, 3),
              available_delta_seconds=round((stamp(message['available']) - rdt_start).total_seconds(), 3),
              matched_station_codes='|'.join(sorted(common_stations)), rdt_station_codes='|'.join(sorted(rdt_stations)),
              first_station_codes=message['station_codes'], station_overlap_coefficient=overlap,
              first_sequence=message['sequence'], first_phase=message['phase'], eligible=eligible,
              source_file=message['source_file'], source_line=message['source_line']))
    return candidates


def verify_frozen(frozen):
    """Every file frozen for the 2025 test must be unchanged. Git-ignored model caches
    (output/models/) may be absent in a fresh clone; those are skipped, never other files."""
    for item in frozen:
        path = ROOT / item['path']
        if not path.exists() and '/output/models/' in item['path']:
            continue
        assert hashlib.md5(path.read_bytes()).hexdigest() == item['md5'], f"Frozen file changed: {item['path']}"


##### 4. The pilot #####

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    frozen = list(csv.DictReader(open(ROOT / 'moddeling/09_modelkeuze_en_test/output/frozen_manifest.csv')))
    verify_frozen(frozen)
    manifest = json.loads((OUT / 'download_manifest.json').read_text())
    if len(manifest) != 12:
        raise RuntimeError('Download inventory incomplete: finish the twelve-file pilot first')

    messages = []
    inventory = []
    errors = []
    other_schemas = []
    for item in manifest:
        if item['status'] != 'ok':
            continue
        path = ROOT / item['path']
        assert hashlib.sha256(path.read_bytes()).hexdigest() == item['sha256']
        rows_read = 0
        pil_rows = 0
        file_dossiers = set()
        receive_times = []
        with lzma.open(path, 'rt', encoding='utf-8-sig', newline='') as archive_file:
            for line_number, row in enumerate(csv.reader(archive_file), 1):
                rows_read += 1
                try:
                    received = stamp(row[0])
                    receive_times.append(received)
                    message, other_schema = parse_message(row, path, line_number)
                    if message:
                        messages.append(message)
                        pil_rows += 1
                        file_dossiers.add(message['dossier'])
                    elif other_schema:
                        other_schemas.append(other_schema)
                except (ET.ParseError, ValueError, IndexError) as error:
                    errors.append(dict(file=path.name, line=line_number, error=str(error)))
        inventory.append(dict(file=path.name, bytes=item['bytes'], rows=rows_read, pil_rows=pil_rows,
          dossiers=len(file_dossiers),
          min_received=iso_text(min(receive_times)) if receive_times else '',
          max_received=iso_text(max(receive_times)) if receive_times else ''))

    # Deduplicate exact payloads, retaining earliest observed availability. Grouping
    # uses source dossier, not a guessed equality between dossier and RDT IDs.
    unique_messages = {}
    for message in sorted(messages, key=lambda candidate_message: stamp(candidate_message['available'])):
        unique_messages.setdefault(message['payload_sha256'], message)
    messages_per_dossier = defaultdict(list)
    for message in unique_messages.values():
        if message['dossier'] and message['kind'] == 'EV':
            messages_per_dossier[message['dossier']].append(message)
    first_messages = []
    for dossier_messages in messages_per_dossier.values():
        first_message = min(dossier_messages, key=lambda candidate_message: (
            stamp(candidate_message['available']), candidate_message['payload_sha256'])).copy()
        first_message['observed_messages'] = len(dossier_messages)
        first_message['initial_sequence_one'] = first_message['sequence'] == '1'
        first_message['initial_phase'] = first_message['phase'] in ('1', '1A', '1B')
        first_message['is_initial_evidence'] = first_message['initial_sequence_one'] and \
            first_message['initial_phase'] and first_message['change'] != 'V'
        first_messages.append(first_message)

    # Only selected development dates are retained. No duration/end/outcome fields
    # are used for matching, and no 2024/2025 rows enter the pilot.
    cohort = []
    with (ROOT / 'data/disruptions_2011_2025_clean.csv').open() as clean_file:
        for disruption in csv.DictReader(clean_file):
            if stamp(disruption['start_time']).astimezone(LOCAL).date().isoformat() in DATES:
                cohort.append({column: disruption[column]
                               for column in ('rdt_id', 'start_time', 'rdt_station_codes', 'ns_lines', 'cause_nl')})
    candidates = [candidate for disruption in cohort for candidate in candidates_for(disruption, first_messages)]
    eligible = [candidate for candidate in candidates if candidate['eligible']]
    candidates_per_disruption = defaultdict(list)
    candidates_per_dossier = defaultdict(list)
    for candidate in eligible:
        candidates_per_disruption[candidate['rdt_id']].append(candidate)
        candidates_per_dossier[candidate['dossier']].append(candidate)
    first_message_of_dossier = {first_message['dossier']: first_message for first_message in first_messages}
    links = []
    features = []
    for disruption in cohort:
        # A link is accepted only one-to-one: one candidate for the disruption,
        # and that message is a candidate for no other disruption.
        disruption_candidates = candidates_per_disruption[disruption['rdt_id']]
        chosen = disruption_candidates[0] if len(disruption_candidates) == 1 and \
            len(candidates_per_dossier[disruption_candidates[0]['dossier']]) == 1 else None
        status = 'unique_provisional' if chosen else ('ambiguous' if disruption_candidates else 'no_candidate')
        links.append(dict(**disruption, status=status, candidate_count=len(disruption_candidates),
          dossier=chosen['dossier'] if chosen else '',
          **({key: chosen[key] for key in ('publication_delta_seconds', 'available_delta_seconds',
                                           'station_overlap_coefficient')} if chosen else
             dict(publication_delta_seconds='', available_delta_seconds='', station_overlap_coefficient=''))))
        if chosen:
            # What the first message knew, for review only (not used by any model).
            message = first_message_of_dossier[chosen['dossier']]
            start_moment = stamp(disruption['start_time'])
            available_moment = stamp(message['available'])
            forecast_moment = stamp(message['forecast_from'])
            delay_seconds = (available_moment - start_moment).total_seconds()
            features.append(dict(rdt_id=disruption['rdt_id'], dossier=message['dossier'],
              rdt_start=disruption['start_time'],
              initial_evidence=message['is_initial_evidence'], first_sequence=message['sequence'],
              first_phase=message['phase'],
              feature_available=iso_text(available_moment), available_at_exact_rdt_start=available_moment <= start_moment,
              publication_delta_seconds=chosen['publication_delta_seconds'], available_delta_seconds=delay_seconds,
              prediction_time_first_received=iso_text(max(start_moment, available_moment)),
              cause_first=message['cause'], cause_final_for_audit_only=disruption['cause_nl'],
              cause_text_different=message['cause'].casefold() != disruption['cause_nl'].casefold(),
              cause_changed=normalize_cause(message['cause']) != normalize_cause(disruption['cause_nl']),
              impact=message['impact'], impact_text=message['impact_text'], service_effects=message['service_effects'],
              first_station_codes=message['station_codes'], first_location=message['location'],
              forecast_code=message['forecast_code'], forecast_text=message['forecast_text'],
              forecast_from=message['forecast_from'], forecast_to=message['forecast_to'],
              forecast_minutes_from_receipt=(forecast_moment - max(start_moment, available_moment)).total_seconds() / 60
              if forecast_moment else '',
              incident_begin=message['incident_begin'], source_file=message['source_file'],
              source_line=message['source_line']))

    write_csv(OUT / 'message_inventory.csv', inventory)
    write_csv(OUT / 'parse_errors.csv', errors)
    write_csv(OUT / 'non_pil_schemas.csv', [dict(schema=schema, rows=count) for schema, count in
                                            Counter(other_item['root_types'] for other_item in other_schemas).items()])
    write_csv(OUT / 'first_observed_dossiers.csv', sorted(first_messages, key=lambda first_message: first_message['available']))
    write_csv(OUT / 'candidate_audit.csv', candidates)
    write_csv(OUT / 'linkage_results.csv', links)
    write_csv(OUT / 'first_message_features_REVIEW_ONLY.csv', features)
    summary = []
    for day in DATES:
        day_ids = {disruption['rdt_id'] for disruption in cohort
                   if stamp(disruption['start_time']).astimezone(LOCAL).date().isoformat() == day}
        day_links = [link for link in links if link['rdt_id'] in day_ids]
        day_features = [feature for feature in features if feature['rdt_id'] in day_ids]
        summary.append(dict(day=day, clean_disruptions=len(day_links),
          unique_provisional=sum(link['status'] == 'unique_provisional' for link in day_links),
          ambiguous=sum(link['status'] == 'ambiguous' for link in day_links),
          no_candidate=sum(link['status'] == 'no_candidate' for link in day_links),
          initial_evidence=sum(feature['initial_evidence'] for feature in day_features),
          cause_available=sum(bool(feature['cause_first']) for feature in day_features),
          impact_available=sum(bool(feature['impact']) for feature in day_features),
          forecast_time_available=sum(bool(feature['forecast_from']) for feature in day_features),
          exact_start_available=sum(feature['available_at_exact_rdt_start'] for feature in day_features),
          cause_changed=sum(feature['cause_changed'] for feature in day_features)))
    write_csv(OUT / 'coverage_summary.csv', summary)
    verify_frozen(frozen)
    write_csv(OUT / 'checks.csv', [dict(check='Frozen test source/model/data hashes unchanged', passed=True),
      dict(check='Only prespecified 2017/2020/2023 pilot dates retained',
           passed=all(stamp(disruption['start_time']).year in (2017, 2020, 2023) for disruption in cohort)),
      dict(check='Accepted links one-to-one', passed=len({feature['dossier'] for feature in features}) == len(features)),
      dict(check='Zero XML parse errors', passed=not errors)])
    print(json.dumps(summary, indent=2))
    print('Parse errors', len(errors), 'messages', len(messages), 'dossiers', len(first_messages))


if __name__ == '__main__':
    main()
