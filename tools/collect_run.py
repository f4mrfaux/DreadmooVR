"""Collect one headset run's logs and print a frame-time report.

Run after closing the game:  python -I tools/collect_run.py [name]
Copies (never moves) into build/run_<perf stamp>[_name]/ and writes report.txt there. Reads only;
nothing in the UEVR profile or the Steam logs folder is changed.
"""
import bisect, csv, datetime as dt, glob, os, re, shutil, sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROFILE = os.path.join(os.environ.get('APPDATA', ''), 'UnrealVRMod', 'Dreadmoor-Win64-Shipping')
STEAM_LOGS = r'C:\Program Files (x86)\Steam\logs'
STALL_MS = 70


def pct(values, p):
    v = sorted(values)
    return v[min(len(v) - 1, int(len(v) * p / 100))] if v else 0.0


def load_ticks(path):
    """Rows as (begin_ms, gap_ms, tick_ms, log_ms). A half-written last line is skipped."""
    out = []
    with open(path, newline='') as f:
        for r in csv.reader(f):
            try:
                end, gap, tick, log = (float(x) for x in r)
            except ValueError:
                continue
            out.append((end - tick / 1000, gap / 1000, tick / 1000, log / 1000))
    return out


def parse_log(path, t0, t1):
    """(epoch_ms, text) for UEVR log lines inside the run."""
    stamp = re.compile(r'^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3})\] (.*)$')
    out = []
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            m = stamp.match(line)
            if not m:
                continue
            ms = dt.datetime.strptime(m[1], '%Y-%m-%d %H:%M:%S.%f').timestamp() * 1000
            if t0 - 1000 <= ms <= t1 + 1000:
                out.append((ms, m[2]))
    return out


def stalls_of(ticks):
    """gap_ms is begin-to-begin, so a long gap on row i is charged to row i-1's tick (or the wait after it)."""
    out = []
    for prev, cur in zip(ticks, ticks[1:]):
        if cur[1] > STALL_MS:
            out.append({'begin': prev[0], 'end': cur[0], 'gap': cur[1], 'tick': prev[2], 'log': cur[3]})
    return out


def period_peaks(stalls, limit_ms=1500, bin_ms=10):
    """Lags at which stall starts repeat, strongest first, as (lag_ms, share of stalls)."""
    t = [s['begin'] for s in stalls]
    bins = [0] * (limit_ms // bin_ms)
    for i, a in enumerate(t):
        for b in t[i + 1:]:
            if b - a >= limit_ms:
                break
            bins[int((b - a) // bin_ms)] += 1
    order = sorted(range(len(bins)), key=lambda i: -bins[i])[:6]
    return [(i * bin_ms, bins[i] / len(t)) for i in order if bins[i]] if t else []


def attribute(stalls, slow):
    """Sections logged slow inside each stall. Logging happens when the section ends."""
    times = [x[0] for x in slow]
    totals = {}
    for s in stalls:
        lo, hi = bisect.bisect_left(times, s['begin'] - 2), bisect.bisect_right(times, s['end'] + 2)
        for name in {slow[i][1] for i in range(lo, hi)}:
            n = totals.setdefault(name, [0, 0.0])
            n[0] += 1
            n[1] += sum(slow[i][2] for i in range(lo, hi) if slow[i][1] == name)
    return totals


def report(folder):
    L = []
    tick_file = glob.glob(os.path.join(folder, '*_ticks.csv'))[0]
    ticks = load_ticks(tick_file)
    if len(ticks) < 2:
        return 'no ticks recorded'
    t0, t1 = ticks[0][0], ticks[-1][0]
    when = lambda ms: dt.datetime.fromtimestamp(ms / 1000).strftime('%H:%M:%S')
    gaps = [t[1] for t in ticks[1:]]
    L.append(f'run {when(t0)} to {when(t1)}, {(t1 - t0) / 1000:.0f} s, {len(ticks)} game ticks')
    L.append(f'game ticks/s {len(gaps) / ((t1 - t0) / 1000):.1f}; gap ms p50 {pct(gaps, 50):.1f} p90 {pct(gaps, 90):.1f} '
             f'p99 {pct(gaps, 99):.1f} max {max(gaps):.0f}')
    L.append(f'recorder own cost ms: max {max(t[3] for t in ticks):.2f}')
    L.append('')
    L.append('minute   ticks/s  p50   p90   p99   stalls')
    per = {}
    for t in ticks[1:]:
        per.setdefault(int(t[0] // 60000), []).append(t[1])
    for k in sorted(per):
        g = per[k]
        L.append(f'{when(k * 60000)} {len(g) / max(1e-3, sum(g) / 1000):6.1f} {pct(g, 50):6.1f}{pct(g, 90):6.1f}{pct(g, 99):6.1f} '
                 f'{sum(x > STALL_MS for x in g):6d}')

    stalls = stalls_of(ticks)
    L += ['', f'stalls over {STALL_MS} ms: {len(stalls)}, {sum(s["gap"] for s in stalls) / (t1 - t0) * 100:.1f}% of the run']
    if stalls:
        inside = sum(s['tick'] > 0.7 * s['gap'] for s in stalls)
        L.append(f'  time spent inside the engine tick (scripts + game): {inside}; waiting outside it: {len(stalls) - inside}')
        L.append('  repeat lags ms (share of stalls): ' + ', '.join(f'{a}-{a + 9} ({s:.0%})' for a, s in period_peaks(stalls)))

    log_file = os.path.join(folder, 'log.txt')
    if os.path.exists(log_file):
        lines = parse_log(log_file, t0, t1)
        slow, sums, seen = [], {}, 0
        for ms, text in lines:
            m = re.search(r'\[DreadmoorVR (M\d)\] perf slow: (\S+) (\d+)ms', text)
            if m:
                slow.append((ms, f'{m[1]} {m[2]}', float(m[3])))
            m = re.search(r'\[DreadmoorVR (M\d)\] perf 5s: (.*)', text)
            if m:
                seen += 1
                for name, n, total, worst in re.findall(r'(\w+)=(\d+)/(\d+)/(\d+)', m[2]):
                    e = sums.setdefault(f'{m[1]} {name}', [0, 0.0, 0.0])
                    e[0] += int(n); e[1] += float(total); e[2] = max(e[2], float(worst))
        L += ['', f'script sections ({seen} summaries; M3 tick contains find_*/get_widgets, M2 tick contains follow/solve/sample)',
              'section            calls   total_s  avg_ms  max_ms  % of run']
        for k, (n, total, worst) in sorted(sums.items(), key=lambda kv: -kv[1][1]):
            L.append(f'{k:18} {n:6d} {total / 1000:9.2f} {total / max(1, n):7.2f} {worst:7.0f} {total / (t1 - t0) * 100:8.1f}')
        if stalls:
            L += ['', 'sections logged slow (10 ms+) inside a stall: stalls, share, mean ms per stall']
            found = attribute(stalls, slow)
            for k, (n, total) in sorted(found.items(), key=lambda kv: -kv[1][0]):
                L.append(f'  {k:18} {n:5d} {n / len(stalls):5.0%} {total / n:7.1f}')
            if not found:
                L.append('  none: the stalls are not in the timed script sections')
        L.append('')
        totals = [t for _, t in lines if 'SteamVR totals' in t]
        L += totals[-1:]
        L.append(f'FAILED/error lines in UEVR log: {sum("FAILED" in t or "[error]" in t for _, t in lines)}')

    ff = glob.glob(os.path.join(folder, '*_frames.csv'))
    rows = []
    if ff:
        with open(ff[0], newline='') as f:
            for r in csv.DictReader(f):
                try:
                    rows.append({k: float(v) for k, v in r.items()})
                except (TypeError, ValueError):
                    continue
    if rows:
        L += ['', f'SteamVR frames recorded {len(rows)}; repeated presents {sum(r["presents"] > 1 for r in rows)}, '
              f'mispresented {sum(r["mispresented"] for r in rows):.0f}, dropped {sum(r["dropped"] for r in rows):.0f}']
        for key, label in (('total_gpu_ms', 'app+compositor GPU ms'), ('pre_gpu_ms', 'app GPU ms'), ('client_interval_ms', 'app frame interval ms'),
                           ('submit_ms', 'submit ms'), ('comp_cpu_ms', 'compositor CPU ms')):
            v = [r[key] for r in rows]
            L.append(f'  {label:24} p50 {pct(v, 50):6.2f} p90 {pct(v, 90):6.2f} p99 {pct(v, 99):6.2f}')
    else:
        L += ['', 'SteamVR frames recorded: none']

    link = os.path.join(folder, 'driver_vrlink.txt')
    if os.path.exists(link):
        L += ['', 'SteamVR link ProblemAttribution lines during the run:']
        with open(link, encoding='utf-8', errors='replace') as f:
            for line in f:
                m = re.match(r'^\w{3} (\w{3} \d\d \d{4} \d\d:\d\d:\d\d)\.\d+ .*\[ProblemAttribution\] (.*)', line)
                if m and t0 <= dt.datetime.strptime(m[1], '%b %d %Y %H:%M:%S').timestamp() * 1000 <= t1 + 20000:
                    L.append(f'  {m[1][-8:]} {m[2]}')
    return '\n'.join(L)


def main(argv):
    files = glob.glob(os.path.join(PROFILE, 'dreadmoorvr_perf_*_ticks.csv'))
    if not files:
        print('No dreadmoorvr_perf_*_ticks.csv in the UEVR profile: the recorder has not run.')
        return 1
    newest = max(files, key=os.path.getmtime)
    stamp = os.path.basename(newest)[len('dreadmoorvr_perf_'):-len('_ticks.csv')]
    start = dt.datetime.strptime(stamp, '%Y%m%d_%H%M%S').timestamp()
    folder = os.path.join(REPO, 'build', 'run_' + stamp + ''.join('_' + a for a in argv))
    os.makedirs(folder, exist_ok=True)
    wanted = [newest, newest.replace('_ticks', '_frames'), os.path.join(PROFILE, 'log.txt'), os.path.join(PROFILE, 'config.txt')]
    wanted += glob.glob(os.path.join(PROFILE, 'dreadmoorvr_*report*'))
    for pat in ('driver_vrlink*', 'vrserver*', 'vrcompositor*', 'vrclient_Dreadmoor*', 'vrlink_aftm*', 'vrlink_pa_*'):
        wanted += [p for p in glob.glob(os.path.join(STEAM_LOGS, pat)) if os.path.getmtime(p) >= start - 60]
    for p in wanted:
        if os.path.exists(p):
            shutil.copy2(p, folder)
    text = report(folder)
    with open(os.path.join(folder, 'report.txt'), 'w', encoding='utf-8') as f:
        f.write(text + '\n')
    print(text)
    print('\nsaved to', folder)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
