"""Synthetic unit tests for the Step 15 linkage rules: time window, station overlap,
shared-hub rejection, time zones, ambiguous candidates and exclusion of detour stations."""
import unittest
import csv, io
from pathlib import Path
from pilot import candidates_for, parse_message, stamp, normalize_cause


class LinkageChecks(unittest.TestCase):
    def setUp(self):
        # One made-up disruption and one made-up first NS message that should link.
        self.disruption = {'rdt_id': '1', 'start_time': '2023-11-10T12:00:00Z', 'rdt_station_codes': 'ASD, SHL'}
        self.first_message = dict(dossier='NS-99', published='2023-11-10T12:00:01Z', received='2023-11-10T12:00:02Z',
                      available='2023-11-10T12:00:02Z', station_codes='ASD|SHL', sequence='1', phase='1B',
                      source_file='fixture', source_line=1)

    def test_large_archive_xml_field(self):
        field = "x" * 200000
        self.assertEqual(next(csv.reader(io.StringIO("a,b," + field + ",d")))[2], field)

    def test_cause_wording_is_not_substantive_change(self):
        self.assertEqual(normalize_cause("een verstoring elders"), normalize_cause("verstoring elders"))
        self.assertNotEqual(normalize_cause("eerdere verstoring"), normalize_cause("seinstoring"))

    def test_time_and_station_evidence(self):
        self.assertTrue(candidates_for(self.disruption, [self.first_message])[0]['eligible'])
        # Other stations: not eligible.
        message = dict(self.first_message, station_codes='UT|AMF')
        self.assertFalse(candidates_for(self.disruption, [message])[0]['eligible'])
        # Published more than two minutes after the start: not eligible.
        message = dict(self.first_message, published='2023-11-10T12:02:01Z')
        self.assertFalse(candidates_for(self.disruption, [message])[0]['eligible'])

    def test_shared_hub_insufficient(self):
        message = dict(self.first_message, station_codes='ASD|UT')
        self.assertFalse(candidates_for(self.disruption, [message])[0]['eligible'])

    def test_boundary_and_timezone(self):
        message = dict(self.first_message, published='2023-11-10T13:02:00+01:00')
        self.assertTrue(candidates_for(self.disruption, [message])[0]['eligible'])
        with self.assertRaises(ValueError):
            stamp('2023-11-10T12:00:00')

    def test_multiple_candidates_remain_visible(self):
        candidates = candidates_for(self.disruption, [self.first_message, dict(self.first_message, dossier='NS-100')])
        self.assertEqual(sum(candidate['eligible'] for candidate in candidates), 2)

    def test_availability_and_advisory_exclusion(self):
        # The detour advice station (UT) must not count as an affected station.
        xml = '''<root><ReisInformatieTijdstip>2023-11-10T12:00:01Z</ReisInformatieTijdstip>
        <LandelijkePatroonInformatie><DossierNummer>9</DossierNummer><VrijgaveTijd>2023-11-10T12:00:03Z</VrijgaveTijd>
        <Situatie><BaanvakBeperking><StationVan><StationCode>ASD</StationCode></StationVan></BaanvakBeperking>
        <OmreisAdvies><StationCode>UT</StationCode></OmreisAdvies></Situatie></LandelijkePatroonInformatie></root>'''
        message, _ = parse_message(['2023-11-10T12:00:02+00:00', '', xml, 'hash'], Path('fixture'), 1)
        self.assertEqual(message['available'], '2023-11-10T12:00:03+00:00')
        self.assertEqual(message['station_codes'], 'ASD')


if __name__ == '__main__':
    unittest.main()
