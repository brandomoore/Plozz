#!/usr/bin/env python3
"""Generate deterministic bundled station identity and recognized guide mappings."""
import argparse
import json
from pathlib import Path

COUNTRIES = {'US', 'CA', 'GB', 'UK'}
SITES = {'PlutoTV/us': 'pluto', 'SamsungTVPlus/us': 'samsung', 'Plex/us': 'plex'}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--from', dest='source', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=Path('Sources/FeatureLiveTVCore/Resources/iptv-org-stations.json'))
    args = parser.parse_args()
    channels = [row for row in json.loads((args.source / 'api_channels.json').read_text())
                if row.get('country') in COUNTRIES]
    by_id = {row['id']: row for row in channels}
    feeds = {}
    for feed in json.loads((args.source / 'api_feeds.json').read_text()):
        if feed.get('channel') in by_id:
            feeds.setdefault(feed['channel'], set()).add(feed['id'])
    guides = {}
    for row in json.loads((args.source / 'api_guides.json').read_text()):
        site_id = row.get('site_id', '')
        for prefix, provider in SITES.items():
            marker = prefix + '#'
            if row.get('site') == 'i.mjh.nz' and site_id.startswith(marker) and row.get('channel') in by_id:
                guides.setdefault(row['channel'], set()).add((row.get('feed') or '*', provider, site_id[len(marker):]))
                break
    stations = []
    for ident, row in sorted(by_id.items()):
        # The Swift directory derives hints with LiveTVGuideStationIndex.callSign(ofStem:),
        # keeping this generator independent of a second call-sign parser.
        hints = []
        country = 'GB' if row['country'] == 'UK' else row['country']
        stations.append({'id': ident, 'country': country, 'name': row['name'],
                         'altNames': sorted(set(row.get('alt_names') or []) - {row['name']}),
                         'feeds': sorted(feeds.get(ident, set())), 'callSigns': hints,
                         'guides': [{'feed': feed, 'provider': provider, 'id': guide_id}
                                    for feed, provider, guide_id in sorted(guides.get(ident, set()))]})
    payload = json.dumps({'version': 1, 'stations': stations}, ensure_ascii=False,
                         sort_keys=True, separators=(',', ':')) + '\n'
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(payload)
    print(f'{args.output}: {len(stations)} US/CA/GB stations, {len(payload.encode())} bytes')


if __name__ == '__main__':
    main()
