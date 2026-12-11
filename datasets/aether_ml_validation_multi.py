# ═══════════════════════════════════════════════════════════════════════════════
# AETHER - multi-source, multi-pollutant forecasting validation (Colab-friendly)
#
# Sources (any that are missing are skipped):
#   UCI Italy (CO)  |  Manila (CO, PM2.5, PM10, O3)  |  Beijing  |  India station_hour  |  Delhi
#
# Folder layout under --root:
#   AirQualityUCI.csv
#   202601_CombinedData.csv
#   beijing/PRSA_Data_*.csv        <- the 12 station files from the INNER zip (not data.csv/test.csv)
#   india/station_hour.csv
#   delhi/*_Hourly.csv             <- AshokVihar_Hourly.csv, DCStadium_Hourly.csv, ...
#
# Method (same rules as before, plus one change):
#   * lag features are built inside each station/city series, then rows are pooled
#   * features = [WMA(t), WMA(t-1), ... WMA(t-11)], target = raw value at t+1  (index 0 = latest)
#   * chronological 80/20 split inside every series
#   * Four models are compared on every source's held-out final 20%:
#       1. WMA lags, own data      - the original method (OLS on the 12 smoothed values)
#       2. Anchored, own data      - forecast = now + sum(b[i] * (smoothed[i] - now))
#       3. Anchored, pooled        - same form, one set of b fitted on ALL sources (relative errors)
#       4. Anchored, all EXCEPT X  - pooled model that never saw the test source (transfer test)
#     'Anchored' means the model starts from the current reading (persistence) and only learns a
#     correction, so it cannot do much worse than the naive baseline. It is still a plain linear
#     formula:  forecast = (1 - sum(b)) * now + sum(b[i] * smoothed[i]).
#   * every model is compared with the naive baseline "next hour = this hour"
#
# Run:   python aether_ml_validation_multi.py --root /content/drive/MyDrive/aether_data
# Check: python aether_ml_validation_multi.py --root ... --peek     (shows columns it detects)
# ═══════════════════════════════════════════════════════════════════════════════
import argparse, glob, os, re
import numpy as np
import pandas as pd
from sklearn.linear_model import LinearRegression
from sklearn.metrics import r2_score, mean_absolute_error
import warnings
warnings.filterwarnings('ignore')

ap = argparse.ArgumentParser()
ap.add_argument('--root', default='.')
ap.add_argument('--max-hours', type=int, default=20000, help='keep only the latest N hours per station')
ap.add_argument('--min-rows', type=int, default=600, help='skip a station with fewer usable rows')
ap.add_argument('--peek', action='store_true', help='only print detected columns for each source')
args, _ = ap.parse_known_args()
ROOT, W, L = args.root, 6, 12

POLLS  = ['co_ppm', 'pm25', 'pm10', 'o3_ppb']
NAME   = {'co_ppm': 'CO (ppm)', 'pm25': 'PM2.5 (ug/m3)', 'pm10': 'PM10 (ug/m3)', 'o3_ppb': 'O3 (ppb)'}
EDGES  = {'co_ppm': [4.4, 9.4, 12.4], 'pm25': [12.0, 35.4, 55.4], 'pm10': [54, 154, 254], 'o3_ppb': [54, 70, 85]}
LIMITS = {'co_ppm': 100, 'pm25': 1500, 'pm10': 2000, 'o3_ppb': 600}     # above this = sensor junk
CLASSES = ['Good', 'Moderate', 'Unhealthy', 'Hazardous']
METRO_MANILA = ['Quezon City','Manila','Caloocan City','Pasig City','Makati City','Taguig','Paranaque City',
                'Marikina','Pasay','Mandaluyong','San Juan','Valenzuela','Malabon','Navotas','Las Pinas',
                'Muntinlupa','Pateros','Quezon','Caloocan','Paranaque','Makati']
PAT = {'pm25': r'^pm25', 'pm10': r'^pm10',
       'co':   r'^(co|carbonmonoxide)(mgm3|ugm3|ppm|ppb)?$',
       'o3':   r'^(o3|ozone)(ugm3|ppb|ppm)?$'}

def norm(s): return re.sub(r'[^a-z0-9]', '', str(s).lower())
def read_csv(path, **kw):
    try: return pd.read_csv(path, **kw)
    except UnicodeDecodeError: return pd.read_csv(path, encoding='latin-1', **kw)
def find_col(df, key):
    for c in df.columns:
        if re.match(PAT[key], norm(c)): return c
    return None
def parse_dt(s):
    s = s.astype(str).str.strip()
    out = pd.to_datetime(s, errors='coerce') if s.str.match(r'^\d{4}-\d{2}-\d{2}').mean() > 0.9 \
          else pd.to_datetime(s, errors='coerce', dayfirst=True)
    if getattr(out.dt, 'tz', None) is not None:
        out = out.dt.tz_convert('UTC').dt.tz_localize(None)
    return out
def get_datetime(df):
    cols = {norm(c): c for c in df.columns}
    if all(k in cols for k in ('year', 'month', 'day', 'hour')):
        return pd.to_datetime(dict(year=df[cols['year']], month=df[cols['month']],
                                   day=df[cols['day']], hour=df[cols['hour']]), errors='coerce'), 'year/month/day/hour'
    for k in ('datetime', 'timestamp', 'fromdate', 'dateandtime'):
        if k in cols: return parse_dt(df[cols[k]]), cols[k]
    if 'date' in cols and 'time' in cols:
        return parse_dt(df[cols['date']].astype(str) + ' ' + df[cols['time']].astype(str)), 'date+time'
    if 'date' in cols: return parse_dt(df[cols['date']]), cols['date']
    raise ValueError('no date/time column found; columns are: %s' % list(df.columns))

LOG = []
def extract(df, dt, co_unit=None):
    """Hourly frame in app units (CO ppm, PM ug/m3, O3 ppb) + a description of what was detected."""
    found = {k: find_col(df, k) for k in PAT}
    d = pd.DataFrame({'dt': dt.values})
    for k, c in found.items():
        if c is not None: d[k] = pd.to_numeric(df[c], errors='coerce').values
    h = d.dropna(subset=['dt']).set_index('dt').sort_index().resample('h').mean()
    out, unit = pd.DataFrame(index=h.index), None
    for k in ('pm25', 'pm10'):
        if k in h: out[k] = h[k]
    if 'co' in h:
        unit = co_unit or ('ugm3' if np.nanmedian(h['co']) > 50 else 'mgm3')
        out['co_ppm'] = h['co'] / 1145.0 if unit == 'ugm3' else h['co'] * 0.873
    if 'o3' in h: out['o3_ppb'] = h['o3'] / 2.0
    for k in out: out.loc[(out[k] < 0) | (out[k] > LIMITS[k]), k] = np.nan
    return out, found, unit

SERIES, FIRST_FILE = [], {}
def add(source, sid, frame):
    if frame.dropna(how='all').empty: return
    SERIES.append((source, sid, frame.iloc[-args.max_hours:]))
def describe(source, path, found, unit, dtname, frame):
    if source in FIRST_FILE: return
    FIRST_FILE[source] = path
    print(f"[{source}] {os.path.basename(path)}  datetime<-{dtname}  matched:",
          {k: v for k, v in found.items() if v}, " CO unit assumed:", unit)
    print(f"          hours {frame.index.min()} -> {frame.index.max()}")

# ── Loaders ──────────────────────────────────────────────────────────────────
def load_uci():
    p = os.path.join(ROOT, 'AirQualityUCI.csv')
    if not os.path.exists(p): return print('[UCI] not found - skipped')
    u = read_csv(p, sep=';', decimal=',', na_values=[-200, '-200'])
    u['dt'] = pd.to_datetime(u['Date'] + ' ' + u['Time'], format='%d/%m/%Y %H.%M.%S', errors='coerce')
    u = u.dropna(subset=['dt']).drop_duplicates('dt')
    f, found, unit = extract(pd.DataFrame({'CO': u['CO(GT)']}), u['dt'], 'mgm3')
    describe('UCI', p, found, unit, 'Date+Time', f); add('UCI', 'Italy', f)

def load_manila():
    p = os.path.join(ROOT, '202601_CombinedData.csv')
    if not os.path.exists(p): return print('[Manila] not found - skipped')
    m = read_csv(p); m['dt'] = parse_dt(m['datetime'])
    m = m[m['city_name'].str.strip().isin(METRO_MANILA)]
    for city, g in m.groupby('city_name'):
        d = pd.DataFrame({'CO': g['components.co'], 'PM2.5': g['components.pm2_5'],
                          'PM10': g['components.pm10'], 'O3': g['components.o3']})
        f, found, unit = extract(d, g['dt'], 'ugm3')
        describe('Manila', p, found, unit, 'datetime', f); add('Manila', city, f)

def load_beijing():
    files = sorted(glob.glob(os.path.join(ROOT, 'beijing', '**', 'PRSA_Data_*.csv'), recursive=True))
    if not files: return print('[Beijing] no PRSA_Data_*.csv under beijing/ - skipped')
    for p in files:
        d = read_csv(p); dt, dtn = get_datetime(d)
        f, found, unit = extract(d, dt, 'ugm3')
        describe('Beijing', p, found, unit, dtn, f); add('Beijing', os.path.basename(p), f)

def load_india():
    p = os.path.join(ROOT, 'india', 'station_hour.csv')
    if not os.path.exists(p): return print('[India] india/station_hour.csv not found - skipped')
    keep = lambda c: norm(c) in ('stationid', 'datetime', 'pm25', 'pm10', 'co', 'o3')
    d = read_csv(p, usecols=keep); sid = [c for c in d.columns if norm(c) == 'stationid'][0]
    for st, g in d.groupby(sid):
        dt, dtn = get_datetime(g)
        f, found, unit = extract(g, dt, 'mgm3')
        describe('India', p, found, unit, dtn, f); add('India', str(st), f)

def load_delhi():
    files = sorted(glob.glob(os.path.join(ROOT, 'delhi', '*.csv')))
    if not files:
        files = [x for x in glob.glob(os.path.join(ROOT, '**', '*_Hourly.csv'), recursive=True)]
    if not files: return print('[Delhi] no *_Hourly.csv files - skipped')
    for p in sorted(files):
        d = read_csv(p); dt, dtn = get_datetime(d)
        f, found, unit = extract(d, dt, None)            # CO unit guessed from the values
        describe('Delhi', p, found, unit, dtn, f); add('Delhi', os.path.basename(p), f)

for fn in (load_uci, load_manila, load_beijing, load_india, load_delhi): fn()
if not SERIES: raise SystemExit('No data loaded - check --root and the folder layout in the header.')

print('\nLOADED SERIES')
summ = pd.DataFrame([(s, i, len(f), ', '.join(NAME[c].split()[0] for c in POLLS if c in f and f[c].notna().any()))
                     for s, i, f in SERIES], columns=['source', 'series', 'hours', 'pollutants'])
print(summ.groupby('source').agg(series=('series', 'size'), hours=('hours', 'sum'),
                                 pollutants=('pollutants', 'first')).to_string())
if args.peek:
    print('\n--peek finished: check the "matched" lines above.'); raise SystemExit(0)

# ── Features ─────────────────────────────────────────────────────────────────
def wma_np(x):
    n = len(x); out = np.full(n, np.nan)
    if n < W: return out
    acc = np.zeros(n - W + 1)
    for k in range(W): acc += (W - k) * x[W - 1 - k: n - k]
    out[W - 1:] = acc / (W * (W + 1) / 2)
    return out

def make_rows(x):
    n, t0 = len(x), (W - 1) + (L - 1)
    if n < t0 + 2: return None
    sm, ts = wma_np(x), np.arange(t0, n - 1)
    F = np.stack([sm[ts - k] for k in range(L)], axis=1)
    y, now = x[ts + 1], x[ts]
    ok = ~(np.isnan(F).any(1) | np.isnan(y) | np.isnan(now)) & (F.mean(1, where=~np.isnan(F)) > 1e-9)
    if ok.sum() < args.min_rows: return None
    F, y, now = F[ok].astype(np.float32), y[ok].astype(np.float32), now[ok].astype(np.float32)
    cut = int(len(y) * 0.8)
    return (F[:cut], y[:cut], now[:cut]), (F[cut:], y[cut:], now[cut:])

def classify(v, p): return np.digitize(v, EDGES[p], right=True)
def cat(parts, i): return np.concatenate([q[i] for q in parts])

def score(y, pred, now, p):
    ct, cp = classify(y, p), classify(pred, p)
    ng = ct > 0
    return dict(r2=r2_score(y, pred), mae=mean_absolute_error(y, pred),
                naive_r2=r2_score(y, now), naive_mae=mean_absolute_error(y, now),
                acc=float(np.mean(ct == cp)), recall_notgood=float(np.mean(cp[ng] > 0)) if ng.any() else np.nan,
                n=len(y), n_notgood=int(ng.sum()))

def local_norm(F, y):
    m = F.mean(1); return F / m[:, None], y / m, m

def anchored_xy(F, y, now, relative):
    D, d = F - now[:, None], y - now
    if relative:
        m = F.mean(1); D, d = D / m[:, None], d / m
    return D, d
def anchored_fit(parts, relative):
    X, Y = zip(*[anchored_xy(F, y, n, relative) for F, y, n in parts])
    return LinearRegression(fit_intercept=False).fit(np.concatenate(X), np.concatenate(Y))
def anchored_predict(model, F, now):
    return np.clip(now + (F - now[:, None]) @ model.coef_, 0, None)

RESULTS, BALANCE, COEFS, HI = [], [], {}, {}
for p in POLLS:
    data = {}                                           # source -> {'tr': [...], 'te': [...]}
    for src, sid, f in SERIES:
        if p not in f: continue
        r = make_rows(f[p].to_numpy(dtype=float))
        if r is None: continue
        data.setdefault(src, {'tr': [], 'te': []}); data[src]['tr'].append(r[0]); data[src]['te'].append(r[1])
        HI[(p, src, sid)] = int((classify(np.concatenate([r[0][1], r[1][1]]), p) >= 2).sum())
    if not data: continue
    print('\n' + '=' * 78); print(f'{NAME[p]}   sources: {", ".join(data)}'); print('=' * 78)

    # class balance of next-hour targets (train + test)
    bal = {}
    for src, d in data.items():
        y = np.concatenate([cat(d['tr'], 1), cat(d['te'], 1)]); bal[src] = np.bincount(classify(y, p), minlength=4)
    bal['MERGED'] = sum(bal.values())
    bt = pd.DataFrame(bal, index=CLASSES).T
    bt['% not Good'] = (100 * (bt.sum(1) - bt['Good']) / bt.sum(1)).round(1)
    print('Class balance (next-hour rows):'); print(bt.to_string())
    for s_, row in bt.iterrows(): BALANCE.append(dict(pollutant=p, source=s_, **row.to_dict()))

    # models
    tr_parts = {s: [(F, y, n) for (F, y, n) in d['tr']] for s, d in data.items()}
    own_wma  = {s: LinearRegression().fit(cat(d['tr'], 0), cat(d['tr'], 1)) for s, d in data.items()}
    own_anc  = {s: anchored_fit(tr_parts[s], False) for s in data}
    pooled   = anchored_fit([q for s in data for q in tr_parts[s]], True)
    COEFS[p] = pooled

    print('\nResults on each source\'s held-out final 20%  (naive = "next hour = this hour")')
    print(f"  {'Test source':<10}{'Trained on':<28}{'R2':>8}{'MAE':>10}{'NaiveR2':>9}{'NaiveMAE':>10}{'Acc%':>7}{'NotGoodRecall%':>16}{'n':>8}")
    for s, d in data.items():
        Fte, yte, nte = cat(d['te'], 0), cat(d['te'], 1), cat(d['te'], 2)
        rows = [('WMA lags, own data',  np.clip(own_wma[s].predict(Fte), 0, None)),
                ('Anchored, own data',  anchored_predict(own_anc[s], Fte, nte)),
                ('Anchored, pooled',    anchored_predict(pooled, Fte, nte))]
        others = [o for o in data if o != s]
        if others:
            lso = anchored_fit([q for o in others for q in tr_parts[o]], True)
            rows.append(('Anchored, all EXCEPT ' + s, anchored_predict(lso, Fte, nte)))
        for label, pred in rows:
            r = score(yte, pred, nte, p)
            rg = r['recall_notgood']
            print(f"  {s:<10}{label:<28}{r['r2']:>8.3f}{r['mae']:>10.4f}{r['naive_r2']:>9.3f}{r['naive_mae']:>10.4f}"
                  f"{r['acc']*100:>7.1f}{(rg*100 if rg == rg else float('nan')):>16.1f}{r['n']:>8}")
            RESULTS.append(dict(pollutant=p, test_source=s, trained_on=label, **r))

    # which stations produce the Unhealthy/Hazardous rows (catches sensor junk)
    if p == 'co_ppm':
        hi = sorted(((v, k[1], k[2]) for k, v in HI.items() if k[0] == p and v > 0), reverse=True)[:6]
        tot = sum(v for k, v in HI.items() if k[0] == p) or 1
        print('\nCO rows in the Unhealthy/Hazardous classes - top series (check these for sensor junk):')
        for v, s_, i_ in hi: print(f"  {s_:<8}{i_:<34}{v:>8} rows  ({100*v/tot:.0f}% of all)")

pd.DataFrame(RESULTS).to_csv(os.path.join(ROOT, 'results_multi.csv'), index=False)
pd.DataFrame(BALANCE).to_csv(os.path.join(ROOT, 'class_balance_multi.csv'), index=False)

print('\n' + '=' * 78)
print('FLUTTER COEFFICIENTS - anchored, pooled (index 0 = most recent smoothed reading)')
print('  forecast = nowWeight * now + sum_i coef[i] * smoothed[i]      (nowWeight = 1 - sum(coef))')
print('=' * 78)
for p, m in COEFS.items():
    k = p.split('_')[0]
    print(f"\n// {NAME[p]}")
    print(f"static const List<double> _{k}Coefficients = [" + ", ".join(f"{x:.6f}" for x in m.coef_) + "];")
    print(f"static const double _{k}NowWeight = {1 - m.coef_.sum():.6f};")
print(f"\nSaved: {os.path.join(ROOT, 'results_multi.csv')}  and  {os.path.join(ROOT, 'class_balance_multi.csv')}")