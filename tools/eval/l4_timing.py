#!/usr/bin/env python3
"""l4_timing.py <run-dir>...: the intervals of L4 MRM scenario runs (tools/eval/l4_run.sh).

All times are UTC wall clock; the Orin follows the laptop by chrony (clock.txt has
the offset at the end of the run, a few ms). Per run:

  ref      the fault's reference: the LAST heartbeat published (S1, hpc-lost; L4
           measures detection from it) or the last new trajectory (S3b), on the Orin
  t0       the freeze took effect (cgroup.events: frozen 1), on the Orin
  detect   the island's EMERGENCY_STOP reached the laptop's command gate
  brake    the first island control_cmd the gate forwarded to the vehicle
  stop     the island's MRM_SUCCEEDED reached the gate (standstill, by the island)

and prints ref->detect, ref->brake, t0->brake and brake->stop in ms. With several
runs, the median, 95th percentile and maximum of each.
"""
import datetime
import re
import statistics
import sys
from pathlib import Path


def utc(hms, day):
    h, m, s = hms.split(':')
    return day + int(h) * 3600 + int(m) * 60 + float(s)


def run(d):
    d = Path(d)
    act = (d / 'act.log').read_text() if (d / 'act.log').exists() else ''
    arb = (d / 'arbiter.log').read_text() if (d / 'arbiter.log').exists() else ''
    tko = (d / 'takeover.log').read_text() if (d / 'takeover.log').exists() else ''
    # the run's own UTC day (its files' mtime), not today's: a run read on a later day
    # would otherwise come out 86,400 s long
    stamp = max((f.stat().st_mtime for f in d.iterdir() if f.is_file()), default=None)
    when = (datetime.datetime.fromtimestamp(stamp, datetime.timezone.utc) if stamp
            else datetime.datetime.now(datetime.timezone.utc))
    day = when.replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    r = {'run': d.name, 'junit': (d / 'junit.txt').read_text().strip() if (d / 'junit.txt').exists() else '?'}
    m = re.search(r'act_listener (\S+) mono=\S+: (\S+): frozen \(t0\)', act)
    if m:
        r['t0'] = utc(m.group(1), day)
        r['verb'] = m.group(2)
    m = re.search(r'last heartbeat published mono=\S+ wall=(\S+)', act)
    if m:
        r['ref'] = float(m.group(1))
        r['ref_kind'] = 'last heartbeat'
    m = re.search(r'no new trajectory for 0\.5 s; the last at wall=(\S+)', tko)
    if m and 'ref' not in r:
        r['ref'] = float(m.group(1))
        r['ref_kind'] = 'last trajectory'
    for key, pat in (('detect', r'island EMERGENCY_STOP.* wall=(\S+)'),
                     ('brake', r'first island control_cmd forwarded.* wall=(\S+)'),
                     ('stop', r'island MRM_SUCCEEDED.* wall=(\S+)')):
        m = re.search(pat, arb)
        if m:
            r[key] = utc(m.group(1), day)
    # a run that crossed midnight UTC: bring the laptop's stamps next to t0
    for k in ('detect', 'brake', 'stop'):
        if k in r and 't0' in r and r[k] < r['t0'] - 43200:
            r[k] += 86400
    return r


def ms(r, a, b):
    return (r[b] - r[a]) * 1000.0 if a in r and b in r else None


ROWS = (('ref->detect', 'ref', 'detect'), ('ref->brake', 'ref', 'brake'),
        ('t0->brake', 't0', 'brake'), ('brake->stop', 'brake', 'stop'))


def main():
    runs = [run(d) for d in sys.argv[1:]]
    for r in runs:
        cells = '  '.join(f'{name} {v:8.1f}' if (v := ms(r, a, b)) is not None else f'{name}      n/a'
                          for name, a, b in ROWS)
        print(f"{r['run']:<14} {r.get('verb', '?'):<20} ref={r.get('ref_kind', 'none'):<15} {cells}  {r['junit']}")
    if len(runs) > 1:
        print()
        for name, a, b in ROWS:
            v = sorted(x for r in runs if (x := ms(r, a, b)) is not None)
            if not v:
                continue
            p95 = v[min(len(v) - 1, int(round(0.95 * (len(v) - 1))))]
            print(f'{name:<12} n={len(v):<3} median {statistics.median(v):8.1f}  p95 {p95:8.1f}  max {v[-1]:8.1f} ms')


if __name__ == '__main__':
    main()
