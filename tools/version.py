#!/usr/bin/env python3
"""Print or stamp the app version.

The version is a date packed into semver: YEAR.MONTH.DDHHMM in UTC. For example
2026.12.191345 is 2026-12-19 13:45 UTC. Every field is a plain number, so the
version only ever moves forward, and the build time is readable at a glance.
"""
import argparse
import datetime
import json
import re
import sys
from pathlib import Path

SEMVER = re.compile(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')


def version_of(when):
    return f'{when.year}.{when.month}.{when.day * 10000 + when.hour * 100 + when.minute}'


def parse_moment(text):
    moment = datetime.datetime.fromisoformat(text)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=datetime.timezone.utc)
    return moment.astimezone(datetime.timezone.utc)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--date', help='UTC moment, e.g. 2026-12-19 or 2026-12-19T13:45')
    ap.add_argument('--version', help='use this semver verbatim')
    ap.add_argument('--stamp', nargs=2, metavar=('MANIFEST', 'OUT'), help='write MANIFEST to OUT with the version')
    args = ap.parse_args()
    if args.version:
        value = args.version
        if not SEMVER.match(value):
            sys.exit(f'not a semver version: {value!r}')
    elif args.date:
        value = version_of(parse_moment(args.date))
    else:
        value = version_of(datetime.datetime.now(datetime.timezone.utc))
    if args.stamp:
        src, dst = (Path(p) for p in args.stamp)
        manifest = json.loads(src.read_text())
        manifest['version'] = value
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(json.dumps(manifest, indent=2) + '\n')
    print(value)


if __name__ == '__main__':
    main()
