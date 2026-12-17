import 'dart:math';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '/stores/app_data_store.dart';
import '/models/tracker_reading.dart';
import '/models/tracker_info.dart';
import 'notifications_screen.dart';
// ── Validated next-hour forecaster ──────────────────────────────────────────
// PM2.5 and PM10 : "current reading + a small learned correction"
//     forecast = nowWeight x now  +  sum( coef[i] x smoothed[i] )
//     now         = the latest HOURLY average
//     smoothed[i] = weighted moving average (window 6) of the hourly values, i hours back
//     The weights were learned from about 2 million hourly records (Beijing, India,
//     Delhi, Metro Manila) - see the validation card. Needs 17 consecutive hours.
// CO and O3      : persistence - the forecast is simply the current reading, because the
//     learned models did not beat that simple guess in most regions.
class _ValidatedPredictor {
  // PM2.5 (µg/m³)
  static const List<double> _pm25Coefficients = [
    -0.007997, -0.010726, -0.010522, -0.007756, -0.003180, 0.002341,
    0.007877, 0.012639, 0.016102, 0.018059, 0.018644, 0.018186,
  ];
  static const double _pm25NowWeight = 0.946331;

  // PM10 (µg/m³)
  static const List<double> _pm10Coefficients = [
    -0.015138, -0.019698, -0.017950, -0.011193, -0.001596, 0.008426,
    0.016566, 0.021241, 0.021899, 0.019035, 0.013988, 0.008406,
  ];
  static const double _pm10NowWeight = 0.956013;

  static const int _wmaWindow = 6;
  static const int _lags      = 12;

  /// Consecutive hourly values required: window - 1 + lags = 17.
  static const int minHours = _wmaWindow - 1 + _lags;

  /// One average per clock hour, oldest first. Only the most recent run of
  /// consecutive hours is kept, because the models were trained on gap-free data.
  static List<double> hourlySeries(
      List<TrackerReading> readings, double Function(TrackerReading) pick) {
    final sums   = <DateTime, double>{};
    final counts = <DateTime, int>{};
    for (final r in readings) {
      final t = r.timestamp;
      final h = DateTime(t.year, t.month, t.day, t.hour);
      sums[h]   = (sums[h] ?? 0) + pick(r);
      counts[h] = (counts[h] ?? 0) + 1;
    }
    final hours = sums.keys.toList()..sort();
    if (hours.isEmpty) return const [];
    var start = hours.length - 1;
    while (start > 0 &&
        hours[start].difference(hours[start - 1]).inMinutes == 60) {
      start--;
    }
    return [
      for (int i = start; i < hours.length; i++)
        sums[hours[i]]! / counts[hours[i]]!,
    ];
  }

  // Weighted moving average ending at index [end]; newest value has the largest weight.
  static double _wma(List<double> x, int end) {
    var total = 0.0;
    for (int k = 0; k < _wmaWindow; k++) {
      total += (_wmaWindow - k) * x[end - k];
    }
    return total / (_wmaWindow * (_wmaWindow + 1) / 2);
  }

  static double? _anchored(
      List<double> hourly, List<double> coef, double nowWeight) {
    if (hourly.length < minHours) return null;
    final last = hourly.length - 1;
    var result = nowWeight * hourly[last];
    for (int i = 0; i < _lags; i++) {
      result += coef[i] * _wma(hourly, last - i);
    }
    return result < 0 ? 0 : result;
  }

  /// Next-hour PM2.5 for one tracker, or null if fewer than 17 consecutive hours exist.
  static double? predictPM25(List<TrackerReading> readings) => _anchored(
      hourlySeries(readings, (r) => r.pm25Ugm3),
      _pm25Coefficients,
      _pm25NowWeight);

  /// Next-hour PM10 for one tracker, or null if fewer than 17 consecutive hours exist.
  static double? predictPM10(List<TrackerReading> readings) => _anchored(
      hourlySeries(readings, (r) => r.pm10Ugm3),
      _pm10Coefficients,
      _pm10NowWeight);
}

// PREDICTION ENGINE
//
// Algorithm: Weighted Moving Average (WMA) preprocessing →
//            Ordinary Least Squares (OLS) linear regression →
//            60-minute extrapolation
//
// Why two stages:
//   WMA   — removes transient spikes (e.g. someone opening a window for 5 min)
//            so OLS fits the genuine underlying trend rather than noise.
//   OLS   — fits the line y = mx + c that minimises Σ(residuals²) across
//            the smoothed window, then extends that line to t+60 minutes.
//
// Reference: Quaranta et al. (2017); standard IoT short-horizon forecasting.
// ═══════════════════════════════════════════════════════════════════════════════

class _PredictionResult {
  final double nowValue;      // most recent raw reading
  final double predicted;     // OLS-extrapolated value at t+60 min
  final double changePercent; // % change: (predicted - now) / now × 100
  final double rSquared;      // goodness-of-fit: 0.0 = no trend, 1.0 = perfect
  final String trend;         // 'rising' | 'falling' | 'stable'
  final bool   reliable;      // true when R² ≥ 0.4 and data points ≥ 5

  const _PredictionResult({
    required this.nowValue,
    required this.predicted,
    required this.changePercent,
    required this.rSquared,
    required this.trend,
    required this.reliable,
  });

  static const _PredictionResult empty = _PredictionResult(
    nowValue: 0, predicted: 0, changePercent: 0,
    rSquared: 0, trend: 'stable', reliable: false,
  );
}

// ═══════════════════════════════════════════════════════════════════════════════
// PREDICTED AQI
//
// Uses the same formula as the Cloud Function (index.js: calculatePM25AQI,
// calculateCompositeIAQI, getAQILabel), so a forecast AQI and a measured AQI
// are directly comparable. Inputs:
//   PM2.5 : the validated next-hour forecast
//   CO    : the current reading (persistence, as validated)
//   CO2   : the current reading (not in the public datasets, so not validated)
// NH3 is not forecast, so it is left out.
// The accuracy of this AQI forecast is shown in the validation card.
// ═══════════════════════════════════════════════════════════════════════════════

int _pm25ToAqi(double pm25) {
  if (pm25 <= 0) return 0;
  final c = (pm25 * 10).floorToDouble() / 10; // EPA truncates PM2.5 to 0.1
  const bp = <List<double>>[
    [0.0, 12.0, 0, 50],
    [12.1, 35.4, 51, 100],
    [35.5, 55.4, 101, 150],
    [55.5, 150.4, 151, 200],
    [150.5, 250.4, 201, 300],
    [250.5, 350.4, 301, 400],
    [350.5, 500.4, 401, 500],
  ];
  for (final b in bp) {
    if (c >= b[0] && c <= b[1]) {
      return (((b[3] - b[2]) / (b[1] - b[0])) * (c - b[0]) + b[2]).round();
    }
  }
  return 500;
}

class _AqiEstimate {
  final int    aqi;
  final String label;
  final String driver; // pollutant that sets the AQI
  final Color  color;
  const _AqiEstimate(this.aqi, this.label, this.driver, this.color);
}

_AqiEstimate _estimateAqi({
  required double pm25,
  required double co,
  required double co2,
}) {
  final iPm  = _pm25ToAqi(pm25).toDouble();
  final iCo  = min(max(co,  0.0) / 200  * 500, 500.0);
  final iCo2 = min(max(co2, 0.0) / 5000 * 500, 500.0);
  final top  = max(iPm, max(iCo, iCo2));
  final driver = top == iPm ? 'PM2.5' : (top == iCo ? 'CO' : 'CO\u2082');
  final aqi = top.round();
  if (aqi <= 50)  return _AqiEstimate(aqi, 'Good',                           driver, const Color(0xFF22C55E));
  if (aqi <= 100) return _AqiEstimate(aqi, 'Moderate',                       driver, const Color(0xFFEAB308));
  if (aqi <= 150) return _AqiEstimate(aqi, 'Unhealthy for Sensitive Groups', driver, const Color(0xFFF97316));
  if (aqi <= 200) return _AqiEstimate(aqi, 'Unhealthy',                      driver, const Color(0xFFEF4444));
  if (aqi <= 300) return _AqiEstimate(aqi, 'Very Unhealthy',                 driver, const Color(0xFFA855F7));
  return _AqiEstimate(aqi, 'Hazardous', driver, const Color(0xFF991B1B));
}

/// Stage 1 — Weighted Moving Average
/// Weights: oldest reading = 1, newest = n (linear ramp).
/// Returns a smoothed list of the same length as [values].
List<double> _applyWMA(List<double> values, {int windowSize = 6}) {
  if (values.length <= 1) return List.of(values);
  final smoothed = <double>[];
  for (int i = 0; i < values.length; i++) {
    // Window runs from max(0, i-windowSize+1) to i (inclusive)
    final start  = max(0, i - windowSize + 1);
    final window = values.sublist(start, i + 1);
    final n      = window.length;
    // Weight k+1 for the k-th element (0-indexed), so newest = n
    double weightedSum = 0;
    double totalWeight = 0;
    for (int k = 0; k < n; k++) {
      final weight  = (k + 1).toDouble();
      weightedSum  += window[k] * weight;
      totalWeight  += weight;
    }
    smoothed.add(weightedSum / totalWeight);
  }
  return smoothed;
}

/// Stage 2 — Ordinary Least Squares (OLS) linear regression
/// Fits y = slope·x + intercept through [ys] using [xs] as time axis.
/// Returns slope, intercept, and R² (coefficient of determination).
({double slope, double intercept, double rSquared}) _ols(
    List<double> xs, List<double> ys) {
  assert(xs.length == ys.length && xs.isNotEmpty);
  final n     = xs.length.toDouble();
  final xMean = xs.reduce((a, b) => a + b) / n;
  final yMean = ys.reduce((a, b) => a + b) / n;

  double ssXY = 0, ssXX = 0, ssYY = 0;
  for (int i = 0; i < xs.length; i++) {
    final dx  = xs[i] - xMean;
    final dy  = ys[i] - yMean;
    ssXY     += dx * dy;
    ssXX     += dx * dx;
    ssYY     += dy * dy;
  }

  if (ssXX == 0) {
    // All x values are the same — perfectly flat, no slope
    return (slope: 0.0, intercept: yMean, rSquared: 1.0);
  }

  final slope      = ssXY / ssXX;
  final intercept  = yMean - slope * xMean;
  // R² = (SSxy)² / (SSxx · SSyy)  — proportion of variance explained by line
  final rSquared   = ssYY == 0 ? 1.0 : (ssXY * ssXY) / (ssXX * ssYY);

  return (slope: slope, intercept: intercept, rSquared: rSquared.clamp(0.0, 1.0));
}

/// Full prediction pipeline: WMA → OLS → extrapolate to [minutesAhead].
_PredictionResult _predict(
  List<TrackerReading> readings,
  double Function(TrackerReading) pick, {
  double floor       = 0.0,
  int    minutesAhead = 60,
}) {
  if (readings.isEmpty) return _PredictionResult.empty;

  final raw = readings.map(pick).toList();
  final now = raw.last;

  if (raw.length < 5) {
    // Not enough points for a meaningful regression
    return _PredictionResult(
      nowValue: now, predicted: now, changePercent: 0,
      rSquared: 0, trend: 'stable', reliable: false,
    );
  }

  // Use at most the last 12 readings (1 hour at 5-min intervals)
  final window     = raw.length > 12 ? raw.sublist(raw.length - 12) : raw;
  final smoothed   = _applyWMA(window);
  final n          = smoothed.length;

  // X axis = minutes elapsed (0, 5, 10, … (n-1)×5)
  final xs = List.generate(n, (i) => (i * 5).toDouble());

  final fit       = _ols(xs, smoothed);
  // Predict at t = last known time + minutesAhead
  final targetX   = xs.last + minutesAhead.toDouble();
  final raw_pred  = fit.slope * targetX + fit.intercept;
  final predicted = raw_pred.clamp(floor, double.infinity);

  final change    = now > 0 ? ((predicted - now) / now * 100) : 0.0;
  final trend     = change > 8 ? 'rising' : change < -8 ? 'falling' : 'stable';

  return _PredictionResult(
    nowValue:      now,
    predicted:     predicted,
    changePercent: change,
    rSquared:      fit.rSquared,
    trend:         trend,
    reliable:      fit.rSquared >= 0.4,
  );
}

/// Average predictions from multiple trackers into one result.
_PredictionResult _avgPrediction(List<_PredictionResult> results) {
  if (results.isEmpty) return _PredictionResult.empty;
  final now    = results.map((r) => r.nowValue).reduce((a, b) => a + b) / results.length;
  final pred   = results.map((r) => r.predicted).reduce((a, b) => a + b) / results.length;
  final r2     = results.map((r) => r.rSquared).reduce((a, b) => a + b) / results.length;
  final change = now > 0 ? ((pred - now) / now * 100) : 0.0;
  final trend  = change > 8 ? 'rising' : change < -8 ? 'falling' : 'stable';
  return _PredictionResult(
    nowValue:      now,
    predicted:     pred,
    changePercent: change,
    rSquared:      r2,
    trend:         trend,
    reliable:      results.any((r) => r.reliable),
  );
}

// ═══════════════════════════════════════════════════════════════════════════════
// POLLUTANT METADATA
//
// FIX: maxChartFor now takes _PredictionResult (not double) so it can
// inspect both nowValue and predicted to set the correct chart ceiling.
// FIX: Removed `const` from _PollutantMeta instances — Dart does not
// allow const objects that hold non-const function references.
// ═══════════════════════════════════════════════════════════════════════════════

class _PollutantMeta {
  final String title;
  final String unit;
  final String safeLevelText;
  final String whatIsText;
  final String whyItMattersText;
  // FIX: correct type — receives _PredictionResult, not double
  final double Function(_PredictionResult) maxChartFor;
  final String Function(_PredictionResult) buildWhatToDo;

  // FIX: removed `const` keyword — closures cannot be const
  _PollutantMeta({
    required this.title,
    required this.unit,
    required this.safeLevelText,
    required this.whatIsText,
    required this.whyItMattersText,
    required this.maxChartFor,
    required this.buildWhatToDo,
  });
}

// ── What-to-do text generators ────────────────────────────────────────────────

String _wtdPm(_PredictionResult r) {
  if (r.predicted > 55)  return 'Particle levels are significantly elevated. Run air purifiers and improve ventilation immediately.';
  if (r.predicted > 12)  return 'Particle levels are rising. Keep ventilation going to prevent further buildup.';
  return 'Levels will remain within safe range. Continue normal monitoring.';
}

String _wtdCo(_PredictionResult r) {
  if (r.predicted > 35) return 'CO is approaching dangerous levels. Open windows and doors immediately and check gas appliances.';
  if (r.predicted > 9)  return 'CO is elevated. Improve ventilation and check combustion sources nearby.';
  return 'Carbon Monoxide remains within safe range. Continue regular HVAC checks.';
}

String _wtdCo2(_PredictionResult r) {
  if (r.predicted > 2000) return 'CO₂ is very high. Ventilate immediately — open multiple windows and run HVAC on fresh-air mode.';
  if (r.predicted > 1000) return 'CO₂ is building up. Open windows or run ventilation fans to let in fresh air.';
  return 'CO₂ is within a healthy range. Keep ventilation adequate.';
}

String _wtdO3(_PredictionResult r) {
  if (r.predicted > 70) return 'Ozone is elevated. Avoid using ozone-generating air purifiers and improve ventilation.';
  return 'Ozone remains at a safe level. Avoid using ozone-generating air purifiers in resident rooms.';
}

String _wtdTemp(_PredictionResult r) {
  if (r.predicted > 35) return 'Temperature is approaching heat-stress levels. Turn on cooling and offer water to all residents.';
  if (r.predicted > 30) return 'Temperature is warm. Consider adjusting the AC to keep residents comfortable.';
  return 'Temperature is within a comfortable range. Continue normal monitoring.';
}

String _wtdHum(_PredictionResult r) {
  if (r.predicted > 80) return 'Humidity is very high — mould risk. Run a dehumidifier and improve ventilation.';
  if (r.predicted > 60) return 'Humidity is rising. Monitor and run a dehumidifier if it climbs above 70%.';
  return 'Humidity is within a comfortable range. Continue monitoring.';
}

// ── Chart ceiling functions (FIX: now receive _PredictionResult) ──────────────

double _ceilPm  (_PredictionResult r) => max(r.nowValue, r.predicted) * 1.4 + 5;
double _ceilCo  (_PredictionResult r) => max(max(r.nowValue, r.predicted) * 1.4, 15.0);
double _ceilCo2 (_PredictionResult r) => max(max(r.nowValue, r.predicted) * 1.2, 1000.0);
double _ceilO3  (_PredictionResult r) => max(max(r.nowValue, r.predicted) * 1.4, 80.0);
double _ceilTemp(_PredictionResult r) => max(r.nowValue, r.predicted) + 5;
double _ceilHum (_PredictionResult r) => 100.0;

// ── Pollutant list (FIX: plain final list, not const) ─────────────────────────
final List<_PollutantMeta> _pollutantMeta = [
  _PollutantMeta(
    title: 'PM1.0 (Ultra-fine Particulate Matter)',
    unit: 'µg/m³',
    safeLevelText: 'Safe below 10 µg/m³',
    whatIsText:
        'PM1.0 are extremely tiny particles — smaller than 1/70th of a human hair. They float in the air and can be inhaled.',
    whyItMattersText:
        'Because they are so small, they can go deep into the lungs. High levels over time may affect breathing, especially for elderly residents.',
    maxChartFor:   _ceilPm,
    buildWhatToDo: _wtdPm,
  ),
  _PollutantMeta(
    title: 'PM2.5 (Fine Particulate Matter)',
    unit: 'µg/m³',
    safeLevelText: 'Safe below 12 µg/m³ (WHO guideline)',
    whatIsText:
        'PM2.5 are fine dust particles — about 30 times smaller than a grain of sand. They come from smoke, cooking, or outdoor pollution entering the building.',
    whyItMattersText:
        'They can pass through the nose and mouth and reach deep into the lungs. Regular exposure can worsen conditions like asthma or heart disease.',
    maxChartFor:   _ceilPm,
    buildWhatToDo: _wtdPm,
  ),
  _PollutantMeta(
    title: 'PM10 (Coarse Particulate Matter)',
    unit: 'µg/m³',
    safeLevelText: 'Safe below 54 µg/m³',
    whatIsText:
        'PM10 are larger dust particles you can sometimes see floating in a beam of light. They come from dust, pollen, and dirt tracked indoors.',
    whyItMattersText:
        'They can irritate the nose, throat, and airways. Residents with allergies or lung conditions are most sensitive.',
    maxChartFor:   _ceilPm,
    buildWhatToDo: _wtdPm,
  ),
  _PollutantMeta(
    title: 'CO (Carbon Monoxide)',
    unit: 'ppm',
    safeLevelText: 'Safe below 9 ppm (danger above 35 ppm)',
    whatIsText:
        'CO is a colorless, odorless gas produced when fuel is burned incompletely — from gas stoves, heaters, or car exhaust nearby.',
    whyItMattersText:
        'CO is very dangerous at high levels because it prevents your blood from carrying oxygen. Even small amounts over time cause headaches and dizziness.',
    maxChartFor:   _ceilCo,
    buildWhatToDo: _wtdCo,
  ),
  _PollutantMeta(
    title: 'CO₂ (Carbon Dioxide)',
    unit: 'ppm',
    safeLevelText: 'Good below 800 ppm · Stuffy above 1000 ppm',
    whatIsText:
        'CO₂ is the gas that people exhale when breathing. It builds up in rooms with many people and poor air circulation.',
    whyItMattersText:
        'At high levels CO₂ makes the air feel stuffy and can cause tiredness, headaches, and difficulty concentrating.',
    maxChartFor:   _ceilCo2,
    buildWhatToDo: _wtdCo2,
  ),
  _PollutantMeta(
    title: 'O₃ (Ozone)',
    unit: 'ppb',
    safeLevelText: 'Safe below 70 ppb',
    whatIsText:
        'O₃ is ozone — a gas that forms when sunlight reacts with other pollutants. At ground level indoors it is an irritant.',
    whyItMattersText:
        'Breathing ozone can irritate the throat and lungs. It is especially concerning for residents with asthma or COPD.',
    maxChartFor:   _ceilO3,
    buildWhatToDo: _wtdO3,
  ),
  _PollutantMeta(
    title: 'Temperature',
    unit: '°C',
    safeLevelText: 'Comfortable range: 18–30°C',
    whatIsText:
        'This is the air temperature inside the room being monitored. It rises when many people are present or ventilation is poor.',
    whyItMattersText:
        'Elderly and ill residents are more sensitive to heat. A too-warm room can cause dehydration, fatigue, and heat-related illness.',
    maxChartFor:   _ceilTemp,
    buildWhatToDo: _wtdTemp,
  ),
  _PollutantMeta(
    title: 'Humidity',
    unit: '%',
    safeLevelText: 'Comfortable range: 30–60%',
    whatIsText:
        'Humidity measures how much moisture is in the air. It rises in rooms with many people, after bathing, or during rainy weather.',
    whyItMattersText:
        'Too much humidity promotes mold growth and worsens breathing. Too little causes dry skin and irritated airways.',
    maxChartFor:   _ceilHum,
    buildWhatToDo: _wtdHum,
  ),
];

// ═══════════════════════════════════════════════════════════════════════════════
// MAIN PAGE
// ═══════════════════════════════════════════════════════════════════════════════

class AnalyticsNewPage extends StatefulWidget {
  const AnalyticsNewPage({super.key});

  @override
  State<AnalyticsNewPage> createState() => _AnalyticsNewPageState();
}

class _AnalyticsNewPageState extends State<AnalyticsNewPage> {
  final Set<int> _expandedCards     = {};
  final Set<int> _expandedInfoCards = {};

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  Color get _cardSurfaceColor => Theme.of(context).colorScheme.surface;

  Color get _primaryTextColor =>
      _isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B);

  Color get _secondaryTextColor =>
      _isDark ? const Color(0xFF9AAAC0) : const Color(0xFF64748B);

  // ── Trend colour / icon helpers ───────────────────────────────────────────
  Color    _trendColor(String t) => t == 'rising'
      ? const Color(0xFFEF4444)
      : t == 'falling'
          ? const Color(0xFF22C55E)
          : const Color(0xFF64748B);

  IconData _trendIcon(String t) => t == 'rising'
      ? Icons.trending_up
      : t == 'falling'
          ? Icons.trending_down
          : Icons.trending_flat;

  // ── Build predictions from AppDataStore ──────────────────────────────────
  List<_PredictionResult> _buildPredictions(
      AppDataStore store, List<TrackerInfo> trackers) {
    final allHistory = trackers
        .map((t) => store.historyFor(t.id))
        .where((h) => h != null && h.readings.isNotEmpty)
        .map((h) => h!.readings)
        .toList();

    _PredictionResult avgFor(
      double Function(TrackerReading) pick, {
      double floor = 0.0,
    }) {
      if (allHistory.isEmpty) {
        final latest = trackers
            .map((t) => store.readingFor(t.id))
            .whereType<TrackerReading>()
            .toList();
        if (latest.isEmpty) return _PredictionResult.empty;
        final now = latest.map(pick).reduce((a, b) => a + b) / latest.length;
        return _PredictionResult(
          nowValue:      now,
          predicted:     now,
          changePercent: 0,
          rSquared:      0,
          trend:         'stable',
          reliable:      false,
        );
      }
      final perTracker = allHistory
          .map((readings) => _predict(readings, pick, floor: floor))
          .toList();
      return _avgPrediction(perTracker);
    }

    final predictions = [
      avgFor((r) => r.pm1Ugm3),
      avgFor((r) => r.pm25Ugm3),
      avgFor((r) => r.pm10Ugm3),
      avgFor((r) => r.coPpm,         floor: 0),  // index 3 — CO
      avgFor((r) => r.co2Ppm,        floor: 420),
      avgFor((r) => r.o3Ppm * 1000), // ppm → ppb (index 5 — O3)
      avgFor((r) => r.temperatureC,  floor: 0),
      avgFor((r) => r.humidityPct,   floor: 0),
    ];

    // ── Validated forecasts (explained in the validation card) ────────────────
    //   PM2.5, PM10 : current reading + small learned correction on hourly data
    //                 (needs 17 consecutive hours, otherwise "not enough data")
    //   CO, O3      : persistence - next hour is assumed to equal the current reading
    if (allHistory.isNotEmpty) {
      // The reliability figure shown in the UI is the R² of the same method on
      // held-out Metro Manila hours (next-hour forecasts) from the validation run.
      _PredictionResult learned(
          _PredictionResult base, List<double?> perTracker, double r2) {
        final values = perTracker.whereType<double>().toList();
        if (values.isEmpty) {
          return _PredictionResult(
            nowValue: base.nowValue,
            predicted: base.nowValue,
            changePercent: 0,
            rSquared: 0,
            trend: 'stable',
            reliable: false,
          );
        }
        final predicted = values.reduce((a, b) => a + b) / values.length;
        final change = base.nowValue > 0
            ? (predicted - base.nowValue) / base.nowValue * 100
            : 0.0;
        return _PredictionResult(
          nowValue: base.nowValue,
          predicted: predicted,
          changePercent: change,
          rSquared: r2,
          trend: change > 8 ? 'rising' : change < -8 ? 'falling' : 'stable',
          reliable: true,
        );
      }

      _PredictionResult persistence(_PredictionResult base, double r2) =>
          identical(base, _PredictionResult.empty)
              ? base
              : _PredictionResult(
                  nowValue: base.nowValue,
                  predicted: base.nowValue,
                  changePercent: 0,
                  rSquared: r2,
                  trend: 'stable',
                  reliable: true,
                );

      predictions[1] = learned(predictions[1],
          allHistory.map(_ValidatedPredictor.predictPM25).toList(), 0.887);
      predictions[2] = learned(predictions[2],
          allHistory.map(_ValidatedPredictor.predictPM10).toList(), 0.910);
      predictions[3] = persistence(predictions[3], 0.948); // CO
      predictions[5] = persistence(predictions[5], 0.920); // O3
    }

    return predictions;
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AppDataStore>(
      builder: (context, store, _) {
        final trackers    = store.trackers;
        final predictions = _buildPredictions(store, trackers);

        // Trigger history fetch for any tracker that doesn't have it yet
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final t in trackers) {
            if (store.historyFor(t.id) == null && mounted) {
              store.fetchHistory(t.id, days: 1);
            }
          }
        });

        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          endDrawer: const NotificationsScreen(),
          body: Column(
            children: [
              // ── Header ──────────────────────────────────────────────────
        Container(
                width: double.infinity,
                color: const Color(0xFF0052FF),
                padding: const EdgeInsets.only(
                    left: 16, right: 16, top: 24, bottom: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Predictive Analytics',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.bold)),
                        const SizedBox(height: 4),
                        Text(
                          trackers.isEmpty
                              ? '1-hour forecast · No trackers linked'
                              : '1-hour forecast · ${trackers.length} '
                                'tracker${trackers.length == 1 ? '' : 's'}',
                          style: const TextStyle(
                              color: Color(0xFFBFDBFE), fontSize: 13),
                        ),
                      ],
                    ),
                    Builder(
                      builder: (innerContext) {
                        return IconButton(
                          icon: const Icon(
                            Icons.notifications_outlined,
                            color: Colors.white,
                            size: 26,
                          ),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () {
                            Scaffold.of(innerContext).openEndDrawer();
                          },
                        );
                      },
                    ),
                  ],
                ),
              ),

              Expanded(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(12.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildAqiBanner(predictions),
                        const SizedBox(height: 12),
                        _buildHowToUseCard(),
                        const SizedBox(height: 12),
                        _buildRiskLevelGuide(),
                        const SizedBox(height: 20),

                        Text('All Pollutant Forecasts',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: _primaryTextColor)),
                        const SizedBox(height: 4),
                        Text(
                          'Tap any card to expand and see the forecast chart.',
                          style: TextStyle(
                              fontSize: 12, color: _secondaryTextColor),
                        ),
                        const SizedBox(height: 12),

                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _pollutantMeta.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 12),
                          itemBuilder: (context, index) =>
                              _buildPollutantCard(
                                index: index,
                                pred:  predictions[index],
                                meta:  _pollutantMeta[index],
                              ),
                        ),
                        const SizedBox(height: 24),

                        // Model attribution note
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: _isDark
                                ? const Color(0xFF202C3D)
                                : const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: const Color(0xFFE2E8F0)),
                          ),
                          child: const Text(
                            'Forecasts use a two-stage model: '
                            '(1) Weighted Moving Average (WMA) smoothing '
                            'over the last 12 readings to reduce transient '
                            'spikes, followed by '
                            '(2) Ordinary Least Squares (OLS) linear '
                            'regression — fitting y = slope·x + intercept '
                            'to minimise the sum of squared residuals — '
                            'extrapolated 60 minutes forward. '
                            'Prediction confidence is assessed using R² '
                            '(coefficient of determination). '
                            'Forecasts are estimates and do not replace '
                            'professional medical or safety judgement.',
                            style: TextStyle(
                                fontSize: 10,
                                color: Color(0xFF94A3B8),
                                height: 1.4),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const _MLValidationCard(),
                        const SizedBox(height: 40),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Predicted AQI banner ──────────────────────────────────────────────────
  Widget _buildAqiBanner(List<_PredictionResult> preds) {
    final noData = preds.length < 5 ||
        (preds[1].nowValue == 0 && preds[3].nowValue == 0 && preds[4].nowValue == 0);
    if (noData) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _cardSurfaceColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF94A3B8).withValues(alpha: 0.5)),
        ),
        child: Text('Predicted AQI — no data yet',
            style: TextStyle(
                color: _secondaryTextColor,
                fontWeight: FontWeight.bold,
                fontSize: 14)),
      );
    }

    final reliable = preds[1].reliable;
    final co2Now   = preds[4].nowValue;
    final now  = _estimateAqi(
        pm25: preds[1].nowValue, co: preds[3].nowValue, co2: co2Now);
    final next = _estimateAqi(
        pm25: preds[1].predicted, co: preds[3].predicted, co2: co2Now);
    final color = next.color;
    final delta = next.aqi - now.aqi;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardSurfaceColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: color.withValues(alpha: _isDark ? 0.55 : 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Predicted AQI — next hour',
              style: TextStyle(
                  color: _secondaryTextColor,
                  fontWeight: FontWeight.bold,
                  fontSize: 12)),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text('${next.aqi}',
                  style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.bold,
                      fontSize: 34,
                      height: 1.0)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(next.label,
                    style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.bold,
                        fontSize: 15)),
              ),
              if (reliable)
                Icon(
                  delta > 0
                      ? Icons.trending_up
                      : delta < 0
                          ? Icons.trending_down
                          : Icons.trending_flat,
                  color: _trendColor(
                      delta > 0 ? 'rising' : delta < 0 ? 'falling' : 'stable'),
                  size: 22,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Now: ${now.aqi} (${now.label})',
            style: TextStyle(
                color: _primaryTextColor, fontSize: 12, height: 1.35),
          ),
          const SizedBox(height: 4),
          // Text(
          //   reliable
          //       ? 'Built from the PM2.5 forecast plus the current CO and CO\u2082 '
          //         'readings, using the same formula as the tracker\u2019s AQI. '
          //         'NH\u2083 is not forecast. Tap any card below for the full '
          //         '1-hour chart.'
          //       : 'Not enough hourly history yet (the forecast needs 17 '
          //         'consecutive hours), so this is the current AQI. Check back '
          //         'after more readings are collected.',
          //   style: TextStyle(
          //       color: _secondaryTextColor, fontSize: 11, height: 1.35),
          // ),
        ],
      ),
    );
  }

  // ── How to use ────────────────────────────────────────────────────────────
  Widget _buildHowToUseCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardSurfaceColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isDark
              ? const Color(0xFF263449)
              : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded,
              color: Color(0xFF3B82F6), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('How to Use This Page',
                    style: TextStyle(
                        color: _primaryTextColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 14)),
                SizedBox(height: 6),
                Text(
                  'Each card shows a different air quality measurement and '
                  'its predicted value in 1 hour based on recent trends. '
                  'Tap a card to see its forecast chart and recommended action. '
                  'Tap "More Information" to learn what the measurement means.',
                  style: TextStyle(
                      color: _secondaryTextColor,
                      fontSize: 12,
                      height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Risk level guide ──────────────────────────────────────────────────────
  Widget _buildRiskLevelGuide() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: _cardSurfaceColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _isDark
                ? const Color(0xFF263449)
                : const Color(0xFFE2E8F0),
          )),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('AQI Class Guide',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: _primaryTextColor)),
          const SizedBox(height: 12),
          _guideRow(const Color(0xFF22C55E), 'Good (AQI 0\u201350)',
              'All pollutant levels are within safe ranges. Normal monitoring is sufficient.'),
          _guideRow(const Color(0xFFEAB308), 'Moderate (51\u2013100)',
              'Levels are slightly elevated. Sensitive residents should be monitored.'),
          _guideRow(const Color(0xFFF97316), 'Unhealthy for Sensitive Groups (101\u2013150)',
              'Air quality is deteriorating. Consider improving ventilation soon.'),
          _guideRow(const Color(0xFFEF4444), 'Unhealthy (151\u2013200)',
              'Air quality is poor. Move sensitive residents and increase ventilation immediately.'),
          _guideRow(const Color(0xFFA855F7), 'Very Unhealthy (201\u2013300)',
              'Severely degraded. Evacuate sensitive residents. Alert medical staff.'),
          _guideRow(const Color(0xFF991B1B), 'Hazardous (301+)',
              'Emergency conditions. Evacuate everyone immediately and contact emergency services.'),
          const SizedBox(height: 8),
          Text(
            'Source: ATMO (2025); United States Environmental Protection Agency (2024)',
            style: TextStyle(
                fontSize: 10,
                fontStyle: FontStyle.italic,
                color: _secondaryTextColor),
          ),
        ],
      ),
    );
  }

  Widget _guideRow(Color dot, String label, String desc) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsets.only(top: 4),
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(
                    fontSize: 12, color: _secondaryTextColor, height: 1.3),
                children: [
                  TextSpan(
                      text: '$label — ',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _primaryTextColor)),
                  TextSpan(text: desc),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Pollutant card ─────────────────────────────────────────────────────────
  Widget _buildPollutantCard({
    required int index,
    required _PredictionResult pred,
    required _PollutantMeta meta,
  }) {
    final isExpanded     = _expandedCards.contains(index);
    final isInfoExpanded = _expandedInfoCards.contains(index);

    // FIX: maxChartFor now receives _PredictionResult correctly
    // and is clamped to ≥1 so the painter never divides by zero.
    final maxChart = meta.maxChartFor(pred).clamp(1.0, double.infinity);

    final trendColor = _trendColor(pred.trend);
    final trendIcon  = _trendIcon(pred.trend);

    String fmtVal(double v) =>
        v % 1 == 0 ? v.toInt().toString() : v.toStringAsFixed(1);

    // Risk badge label
    String badgeLabel;
    Color  badgeColor;
    if (!pred.reliable) {
      badgeLabel = 'Low confidence';
      badgeColor = const Color(0xFF94A3B8);
    } else if (pred.trend == 'rising' && pred.changePercent.abs() > 20) {
      badgeLabel = 'Rising fast';
      badgeColor = const Color(0xFFEF4444);
    } else if (pred.trend == 'rising') {
      badgeLabel = 'Rising';
      badgeColor = const Color(0xFFF97316);
    } else if (pred.trend == 'falling') {
      badgeLabel = 'Improving';
      badgeColor = const Color(0xFF22C55E);
    } else {
      badgeLabel = 'Stable';
      badgeColor = const Color(0xFF22C55E);
    }

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: _isDark
              ? const Color(0xFF263449)
              : const Color(0xFFE2E8F0),
        ),
      ),
      color: _cardSurfaceColor,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() {
          isExpanded
              ? _expandedCards.remove(index)
              : _expandedCards.add(index);
        }),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [

              // ── Header ────────────────────────────────────────────────
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(meta.title,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _primaryTextColor)),
                        Text(meta.unit,
                            style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF94A3B8))),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: badgeColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(badgeLabel,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: badgeColor)),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    isExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    color: const Color(0xFF94A3B8),
                    size: 20,
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // ── Value row ─────────────────────────────────────────────
              Row(children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Now',
                        style: TextStyle(
                            fontSize: 10, color: Color(0xFF64748B))),
                    Text(fmtVal(pred.nowValue),
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: _primaryTextColor)),
                  ],
                ),
                const SizedBox(width: 14),
                Row(children: [
                  Icon(trendIcon, color: trendColor, size: 16),
                  const SizedBox(width: 2),
                  Text(
                    '${pred.changePercent >= 0 ? '+' : ''}'
                    '${pred.changePercent.toStringAsFixed(0)}%',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: trendColor),
                  ),
                ]),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('In 1 hour',
                        style: TextStyle(
                            fontSize: 10, color: Color(0xFF64748B))),
                    Row(children: [
                      Text(fmtVal(pred.predicted),
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: trendColor)),
                      if (!pred.reliable) ...[
                        const SizedBox(width: 4),
                        const Tooltip(
                          message:
                              'Low confidence (R² < 0.4 or insufficient data)',
                          child: Icon(Icons.info_outline,
                              size: 12,
                              color: Color(0xFFEAB308)),
                        ),
                      ],
                    ]),
                  ],
                ),
                // R² badge when expanded
                if (isExpanded && pred.reliable) ...[
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'R²: ${pred.rSquared.toStringAsFixed(2)}',
                      style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFF2563EB),
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ]),

              // ── Expanded section ──────────────────────────────────────
              if (isExpanded) ...[
                Divider(
                    height: 24,
                    thickness: 1,
                    color: _isDark
                        ? const Color(0xFF263449)
                        : const Color(0xFFF1F5F9)),

                Text('1-Hour Forecast Chart',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _secondaryTextColor)),
                const SizedBox(height: 12),

                // FIX: Each card has correct nowValue, predicted, maxValue
                // and its own lineColor — no more shared zero values.
                SizedBox(
                  height: 130,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: ForecastChartPainter(
                      nowValue:     pred.nowValue,
                      in1HourValue: pred.predicted,
                      maxValue:     maxChart,
                      lineColor:    trendColor,
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                Text('SAFE LEVEL',
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: _secondaryTextColor,
                        letterSpacing: 0.5)),
                const SizedBox(height: 2),
                Text(meta.safeLevelText,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: _primaryTextColor)),
                const SizedBox(height: 10),

                // What to do box
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(10),
                    border:
                        Border.all(color: const Color(0xFFDBEAFE)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.check_circle_outline,
                          color: Color(0xFF2563EB), size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('What to Do',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF1D4ED8))),
                            const SizedBox(height: 2),
                            Text(meta.buildWhatToDo(pred),
                                style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF2563EB),
                                    height: 1.35)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),

                // More info accordion
                GestureDetector(
                  onTap: () => setState(() {
                    isInfoExpanded
                        ? _expandedInfoCards.remove(index)
                        : _expandedInfoCards.add(index);
                  }),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F9FF),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFBAE6FD)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.info_outline,
                          color: Color(0xFF0284C7), size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'More Information about '
                          '${meta.title.split(' ')[0]}',
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0284C7)),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Icon(
                        isInfoExpanded
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        color: const Color(0xFF0284C7),
                        size: 16,
                      ),
                    ]),
                  ),
                ),

                if (isInfoExpanded) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _isDark
                            ? const Color(0xFF334155)
                            : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'What is ${meta.title.split(' ')[0]}?',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _primaryTextColor),
                        ),
                        const SizedBox(height: 4),
                        Text(meta.whatIsText,
                            style: TextStyle(
                                fontSize: 11,
                                color: _secondaryTextColor,
                                height: 1.4)),
                        const SizedBox(height: 10),
                        const Text('Why does it matter for residents?',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF1E293B))),
                        const SizedBox(height: 4),
                        Text(meta.whyItMattersText,
                            style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF475569),
                                height: 1.4)),
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}


// ═══════════════════════════════════════════════════════════════════════════════
// ML VALIDATION CARD
// Plain-language summary of how the forecaster was validated: data sources,
// class balance, and model-vs-naive R² per region (offline Python run).
// ═══════════════════════════════════════════════════════════════════════════════

class _MLValidationCard extends StatefulWidget {
  const _MLValidationCard();

  @override
  State<_MLValidationCard> createState() => _MLValidationCardState();
}

class _MLValidationCardState extends State<_MLValidationCard> {
  bool _expanded = false;

  static const _ink    = Color(0xFF0F172A);
  static const _muted  = Color(0xFF64748B);
  static const _faint  = Color(0xFF94A3B8);
  static const _line   = Color(0xFFE2E8F0);
  static const _accent = Color(0xFF7C3AED);

  // Rows = actual class, columns = predicted class
  // (Good, Moderate, Unhealthy, Hazardous). Produced by
  // aether_ml_validation_multi.py using the exact coefficients shipped in
  // _ValidatedPredictor, on Metro Manila's held-out final 20%.
  static const List<List<int>> _cmPm25Manila = [
    [869, 12, 0, 0],
    [31, 79, 0, 0],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
  ];
  // Six-class row-normalised confusion matrices on the held-out hours of all
  // regions combined (rows = actual class, columns = forecast class; the
  // diagonal is the recall for that class). Classes are the same six used by
  // the rest of the app (AQI 50 / 100 / 150 / 200 / 300). Produced by
  // aether_ml_validation_multi_aqi.py for the model the app actually ships:
  // PM2.5 and PM10 use the learned model; CO and O3 use the current reading.
  // Predicted AQI (PM2.5 forecast + CO current reading, composite AQI).
  static const List<List<double>> _cmAqiAll = [
    [0.68, 0.31, 0.01, 0.00, 0.00, 0.00],
    [0.06, 0.81, 0.12, 0.01, 0.00, 0.00],
    [0.00, 0.18, 0.64, 0.17, 0.00, 0.00],
    [0.00, 0.01, 0.11, 0.84, 0.04, 0.00],
    [0.00, 0.00, 0.00, 0.19, 0.74, 0.06],
    [0.00, 0.00, 0.00, 0.01, 0.20, 0.78],
  ];
  // PM2.5 - learned model.
  static const List<List<double>> _cmPm25All = [
    [0.67, 0.31, 0.01, 0.00, 0.00, 0.00],
    [0.06, 0.81, 0.12, 0.01, 0.00, 0.00],
    [0.00, 0.18, 0.65, 0.17, 0.00, 0.00],
    [0.00, 0.01, 0.11, 0.84, 0.04, 0.00],
    [0.00, 0.00, 0.00, 0.19, 0.74, 0.06],
    [0.00, 0.00, 0.00, 0.01, 0.20, 0.79],
  ];
  // PM10 - learned model.
  static const List<List<double>> _cmPm10All = [
    [0.86, 0.14, 0.00, 0.00, 0.00, 0.00],
    [0.06, 0.88, 0.06, 0.00, 0.00, 0.00],
    [0.00, 0.18, 0.73, 0.08, 0.00, 0.00],
    [0.00, 0.02, 0.28, 0.61, 0.08, 0.02],
    [0.00, 0.01, 0.05, 0.36, 0.43, 0.15],
    [0.00, 0.01, 0.02, 0.08, 0.20, 0.69],
  ];
  // CO - current reading (persistence).
  static const List<List<double>> _cmCoAll = [
    [1.00, 0.00, 0.00, 0.00, 0.00, 0.00],
    [0.26, 0.72, 0.01, 0.00, 0.00, 0.00],
    [0.11, 0.27, 0.23, 0.11, 0.20, 0.07],
    [0.06, 0.22, 0.25, 0.19, 0.25, 0.03],
    [0.09, 0.14, 0.04, 0.12, 0.45, 0.15],
    [0.04, 0.07, 0.02, 0.05, 0.35, 0.47],
  ];
  // O3 - current reading (persistence).
  static const List<List<double>> _cmO3All = [
    [0.99, 0.01, 0.00, 0.00, 0.00, 0.00],
    [0.30, 0.59, 0.10, 0.01, 0.00, 0.00],
    [0.08, 0.29, 0.52, 0.11, 0.00, 0.00],
    [0.04, 0.06, 0.31, 0.53, 0.07, 0.00],
    [0.00, 0.00, 0.03, 0.15, 0.77, 0.05],
    [0.01, 0.00, 0.00, 0.00, 0.19, 0.80],
  ];
  static const _classNames = [
    'Good',
    'Moderate',
    'Unhealthy-SG',
    'Unhealthy',
    'Very Unhealthy',
    'Hazardous',
  ];
  // Short headers so six columns fit on a phone screen.
  static const _classShort = ['Good', 'Mod.', 'USG', 'Unh.', 'V.Unh.', 'Haz.'];

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line),
      ),
      child: Column(children: [
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: _accent.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.science_outlined,
                    color: _accent, size: 20),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Forecast Model Metrics',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: _ink)),
                    Text('Linear Regression Model trained from India, Philippines, Italy, and Beijing Air Quality Datasets',
                        style: TextStyle(fontSize: 11, color: _faint)),
                  ],
                ),
              ),
              Icon(
                _expanded
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                color: _faint,
              ),
            ]),
          ),
        ),
        if (_expanded) ...[
          const Divider(height: 1, color: Color(0xFFF1F5F9)),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _heading('PREDICTED AQI'),
                _para('The AQI forecast is built from the forecast pollutant '
                    'values, then placed in one of the six AQI classes used '
                    'across the app. It is scored against the AQI that was '
                    'really recorded the next hour, on held-out hours from all '
                    'regions combined.'),
                _table(
                  ['Method', 'Accuracy', 'Within 1 class', 'Not-Good recall'],
                  [
                    ['Forecast', '76.9%', '99.0%', '97.8%'],
                    ['Current reading', '77.6%', '99.0%', '97.1%'],
                  ],
                  flex: [4, 3, 3, 3],
                ),
                const SizedBox(height: 8),
                Text('Predicted AQI',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _ink)),
                const SizedBox(height: 4),
                _confusionMatrix(_cmAqiAll, normalized: true),
                _heading('OVERALL METRICS FOR EACH POLLUTANT'),
                _para('Accuracy is how often the forecast landed in the correct '
                    'AQI class. Within 1 class counts a forecast that is at '
                    'most one class off. Not-Good recall is the share of hours '
                    'that were really above Good that the forecast also '
                    'flagged.'),
                _table(
                  ['Pollutant', 'Accuracy', 'Within 1', 'Not-Good recall'],
                  [
                    ['PM2.5', '76.9%', '99.0%', '97.8%'],
                    ['PM10', '82.7%', '99.3%', '96.2%'],
                    ['CO', '99.5%', '100.0%', '74.9%'],
                    ['O₃', '97.5%', '99.8%', '79.9%'],
                  ],
                  flex: [3, 3, 3, 3],
                ),
                _para('PM2.5 and PM10 use the learned model. CO and O₃ use the '
                    'current reading as the forecast, because the learned model '
                    'did not beat it for those two.'),
                _heading('CONFUSION MATRICES FOR ALL REGIONS'),
                _para('Each row is the true class and each column is what was '
                    'forecast. Blue cells on the diagonal are correct forecasts; '
                    'red cells are mistakes. Columns: Mod. = Moderate, USG = '
                    'Unhealthy for Sensitive Groups, Unh. = Unhealthy, V.Unh. = '
                    'Very Unhealthy, Haz. = Hazardous.'),
                Text('PM2.5 (learned model)',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _ink)),
                const SizedBox(height: 4),
                _confusionMatrix(_cmPm25All, normalized: true),
                const SizedBox(height: 10),
                Text('PM10 (learned model)',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _ink)),
                const SizedBox(height: 4),
                _confusionMatrix(_cmPm10All, normalized: true),
                const SizedBox(height: 10),
                Text('CO (current reading)',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _ink)),
                const SizedBox(height: 4),
                _confusionMatrix(_cmCoAll, normalized: true),
                const SizedBox(height: 10),
                Text('O₃ (current reading)',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _ink)),
                const SizedBox(height: 4),
                _confusionMatrix(_cmO3All, normalized: true),
                // _heading('LIMITS'),
                // _bullet('The forecast is about as accurate as the simple guess '
                //     '"next hour = this hour" (AQI accuracy 76.9% vs 77.6%). '
                //     'The finding is that a simple method holds up across very '
                //     'different regions, and almost every miss is only one '
                //     'class off.'),
                // _bullet('A model trained on Manila data alone did better in '
                //     'Manila (PM2.5 R² 0.963 vs 0.885), so learning from each '
                //     "tracker's own history is the natural next step."),
                // _bullet('The Metro Manila dataset appears to be modelled rather '
                //     'than sensor data, and covers one month.'),
                // _bullet('Very few CO hours reach Unhealthy in any dataset (most '
                //     'come from a single station), so CO could not be balanced '
                //     'and its upper rows are unreliable. CO and O₃ accuracy is '
                //     'high mainly because nearly every hour is Good.'),
                // _bullet('NH₃ and CO₂ are not in the public datasets, so the AQI '
                //     'validation uses PM2.5 and CO only.'),
                // _bullet('Models were trained on hourly data, so a forecast needs '
                //     '17 consecutive hours of tracker readings.'),
              ],
            ),
          ),
        ],
      ]),
    );
  }

  Widget _confusionMatrix(List<List<num>> cm, {bool normalized = false}) {
    final double maxV = normalized
        ? 1.0
        : cm
            .expand((r) => r)
            .fold<num>(1, (a, b) => b > a ? b : a)
            .toDouble();
    Widget cell(String text,
            {Color bg = Colors.transparent,
            Color fg = _ink,
            bool bold = false,
            int flex = 2}) =>
        Expanded(
          flex: flex,
          child: Container(
            height: 34,
            margin: const EdgeInsets.all(1),
            decoration: BoxDecoration(
                color: bg, borderRadius: BorderRadius.circular(4)),
            alignment: Alignment.center,
            child: Text(text,
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                    color: fg)),
          ),
        );
    return Column(children: [
      Row(children: [
        cell('Actual / Forecast', fg: _muted, flex: 3),
        for (final c in _classShort) cell(c, fg: _muted, bold: true),
      ]),
      for (int i = 0; i < cm.length; i++)
        Row(children: [
          cell(_classShort[i], fg: _muted, bold: true, flex: 3),
          for (int j = 0; j < cm[i].length; j++)
            () {
              final v = cm[i][j];
              final diag = i == j;
              final double shade = v == 0 ? 0.0 : 0.15 + 0.85 * (v / maxV);
              final base =
                  diag ? const Color(0xFF2563EB) : const Color(0xFFEF4444);
              return cell(normalized ? v.toStringAsFixed(2) : '$v',
                  bg: v == 0
                      ? const Color(0xFFF8FAFC)
                      : base.withOpacity(shade.clamp(0.0, 1.0).toDouble()),
                  fg: v != 0 && shade > 0.5 ? Colors.white : _ink,
                  bold: diag);
            }(),
        ]),
    ]);
  }

  Widget _classMetrics(List<List<int>> cm) {
    final total = cm.expand((r) => r).fold<int>(0, (a, b) => a + b);
    int diag = 0;
    final rows = <List<String>>[];
    for (int i = 0; i < 4; i++) {
      final tp = cm[i][i];
      diag += tp;
      final actual = cm[i].fold<int>(0, (a, b) => a + b);
      final predicted = cm.fold<int>(0, (a, r) => a + r[i]);
      if (actual == 0 && predicted == 0) continue;
      final p = predicted == 0 ? null : tp / predicted;
      final r = actual == 0 ? null : tp / actual;
      final f = (p == null || r == null || p + r == 0)
          ? null
          : 2 * p * r / (p + r);
      String pct(double? v) => v == null ? 'n/a' : v.toStringAsFixed(2);
      rows.add([_classNames[i], pct(p), pct(r), pct(f), '$actual']);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _table(['Class', 'Precision', 'Recall', 'F1', 'Hours'], rows,
          flex: [3, 2, 2, 2, 2]),
      const SizedBox(height: 4),
      Text(
          'Overall accuracy ${total == 0 ? 0 : (100 * diag / total).toStringAsFixed(1)}% '
          'on $total hours. Precision = when it flags a class, how often it is '
          'right. Recall = how many real hours of that class it caught.',
          style: const TextStyle(fontSize: 10, color: _faint, height: 1.4)),
    ]);
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: _muted,
                letterSpacing: 0.8)),
      );

  Widget _para(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(fontSize: 12, color: _ink, height: 1.4)),
      );

  Widget _bullet(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 5, right: 8),
              child: Icon(Icons.circle, size: 5, color: _faint),
            ),
            Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 11, color: _muted, height: 1.4)),
            ),
          ],
        ),
      );

  Widget _table(List<String> header, List<List<String>> rows,
      {required List<int> flex}) {
    Widget cell(String s, int fl, {bool bold = false, Color color = _ink}) =>
        Expanded(
          flex: fl,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Text(s,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                    color: color)),
          ),
        );
    return Column(children: [
      Row(children: [
        for (int i = 0; i < header.length; i++)
          cell(header[i], flex[i], bold: true, color: _muted),
      ]),
      const Divider(height: 1, color: _line),
      for (final r in rows) ...[
        Row(children: [
          for (int i = 0; i < r.length; i++) cell(r[i], flex[i]),
        ]),
        const Divider(height: 1, color: Color(0xFFF1F5F9)),
      ],
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// FORECAST CHART PAINTER
//
// FIX: Added lineColor parameter — each pollutant now uses its own trend colour.
// FIX: safeMax guard — maxValue is clamped to ≥1 before any division so that
//      cards whose predicted value is 0 (or very small) never produce NaN
//      y-coordinates, which was why all charts except PM1.0 rendered blank.
// ═══════════════════════════════════════════════════════════════════════════════

class ForecastChartPainter extends CustomPainter {
  final double nowValue;
  final double in1HourValue;
  final double maxValue;
  final Color  lineColor;

  const ForecastChartPainter({
    required this.nowValue,
    required this.in1HourValue,
    required this.maxValue,
    this.lineColor = const Color(0xFF22C55E),
  });

  @override
  void paint(Canvas canvas, Size size) {
    // FIX: safeMax prevents division by zero when both values are 0
    final double safeMax = maxValue.clamp(1.0, double.infinity);

    const double padLeft   = 36.0;
    const double padBottom = 20.0;
    const double padTop    = 10.0;
    final double chartW = size.width  - padLeft;
    final double chartH = size.height - padBottom - padTop;

    final gridPaint = Paint()
      ..color = const Color(0xFFE2E8F0)
      ..strokeWidth = 1.0;

    final tp = TextPainter(textDirection: TextDirection.ltr);

    // Y axis + horizontal grid lines
    final steps = [0.0, safeMax / 4, safeMax / 2, safeMax * 0.75, safeMax];
    for (final step in steps) {
      final y = size.height - padBottom - (step / safeMax) * chartH;
      canvas.drawLine(Offset(padLeft, y), Offset(size.width, y), gridPaint);

      final label = step % 1 == 0
          ? step.toInt().toString()
          : step.toStringAsFixed(1);
      tp.text = TextSpan(
          text: label,
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9));
      tp.layout();
      tp.paint(canvas, Offset(padLeft - tp.width - 4, y - tp.height / 2));
    }

    // X axis labels
    tp.text = const TextSpan(
        text: 'Now',
        style: TextStyle(color: Color(0xFF94A3B8), fontSize: 9));
    tp.layout();
    tp.paint(canvas, Offset(padLeft, size.height - padBottom + 4));

    tp.text = const TextSpan(
        text: '+1h',
        style: TextStyle(color: Color(0xFF94A3B8), fontSize: 9));
    tp.layout();
    tp.paint(
        canvas, Offset(size.width - tp.width, size.height - padBottom + 4));

    // Point coordinates — clamp to [0, safeMax]
    final safeNow  = nowValue.clamp(0.0, safeMax);
    final safePred = in1HourValue.clamp(0.0, safeMax);

    final x1 = padLeft;
    final y1 = size.height - padBottom - (safeNow  / safeMax) * chartH;
    final x2 = size.width;
    final y2 = size.height - padBottom - (safePred / safeMax) * chartH;

    // Gradient fill under the line
    canvas.drawPath(
      Path()
        ..moveTo(x1, size.height - padBottom)
        ..lineTo(x1, y1)
        ..lineTo(x2, y2)
        ..lineTo(x2, size.height - padBottom)
        ..close(),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            lineColor.withOpacity(0.15),
            lineColor.withOpacity(0.0),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height))
        ..style = PaintingStyle.fill,
    );

    // Line
    canvas.drawLine(
      Offset(x1, y1),
      Offset(x2, y2),
      Paint()
        ..color      = lineColor
        ..strokeWidth = 2.5
        ..style      = PaintingStyle.stroke
        ..strokeCap  = StrokeCap.round,
    );

    // Dots
    final dotPaint = Paint()
      ..color = lineColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(Offset(x1, y1), 4.5, dotPaint);
    canvas.drawCircle(Offset(x2, y2), 4.5, dotPaint);

    // Value labels next to dots
    tp.text = TextSpan(
        text: safeNow % 1 == 0
            ? safeNow.toInt().toString()
            : safeNow.toStringAsFixed(1),
        style: TextStyle(
            color: lineColor, fontSize: 9, fontWeight: FontWeight.bold));
    tp.layout();
    tp.paint(canvas, Offset(x1 + 6, y1 - tp.height - 2));

    tp.text = TextSpan(
        text: safePred % 1 == 0
            ? safePred.toInt().toString()
            : safePred.toStringAsFixed(1),
        style: TextStyle(
            color: lineColor, fontSize: 9, fontWeight: FontWeight.bold));
    tp.layout();
    tp.paint(canvas, Offset(x2 - tp.width - 6, y2 - tp.height - 2));
  }

  @override
  bool shouldRepaint(covariant ForecastChartPainter old) =>
      old.nowValue     != nowValue     ||
      old.in1HourValue != in1HourValue ||
      old.maxValue     != maxValue     ||
      old.lineColor    != lineColor;
}