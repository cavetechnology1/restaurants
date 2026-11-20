import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/router.dart';
import '../../core/providers/providers.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/services/analytics_service.dart';
import '../shared/app_shell.dart';
import '../shared/recorded_analytics_widgets.dart';

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key, this.calendarToday});

  /// Optional displayed civil date for deterministic embedded/test reporting.
  final DateTime? calendarToday;
  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  late SavedDateRange _range;
  RecordedSavedDatePeriod? _period;
  RecordedLeaders? _leaders;
  bool _loading = true, _failed = false, _leadersLocked = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _range = SavedDateRange.trailingDays(
      widget.calendarToday ?? DateTime.now(),
      30,
    );
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    // A request owns its exact bounds. A later picker/refresh cannot relabel
    // an older response, including a late failure, as the current period.
    final range = _range;
    final service = ref.read(analyticsServiceProvider);
    setState(() {
      _loading = true;
      _failed = false;
      _leadersLocked = false;
      _period = null;
      _leaders = null;
    });
    try {
      final period = await service.recordedSavedDatePeriod(range);
      if (!mounted || generation != _generation) return;
      RecordedLeaders? leaders;
      var leadersLocked = false;
      try {
        leaders = await service.recordedLeaders();
      } on FullOfflineAnalyticsRequired {
        leadersLocked = true;
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _period = period;
        _leaders = leaders;
        _leadersLocked = leadersLocked;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _period = null;
        _leaders = null;
        _failed = true;
        _loading = false;
      });
    }
  }

  Future<void> _pickRange() async {
    // Capture once per open, not once per screen lifetime. A clock rollback
    // changes only the picker preview, never the selected report without OK.
    final today = SavedCalendarDate.fromDateTime(
      widget.calendarToday ?? DateTime.now(),
    );
    final end = _range.end.compareTo(today) > 0 ? today : _range.end;
    final start = _range.start.compareTo(end) > 0 ? end : _range.start;
    final earliest = SavedCalendarDate(2020, 1, 1);
    final first = start.compareTo(earliest) < 0 ? start : earliest;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: first.toLocalDateTime(),
      lastDate: today.toLocalDateTime(),
      initialDateRange: DateTimeRange(
        start: start.toLocalDateTime(),
        end: end.toLocalDateTime(),
      ),
    );
    if (!mounted || picked == null) return;
    _range = SavedDateRange.fromDateTimes(picked.start, picked.end);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AppShell(
      currentRoute: Routes.analytics,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  t.tr('analytics'),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                OutlinedButton.icon(
                  key: const ValueKey('analytics-range'),
                  onPressed: _pickRange,
                  icon: const Icon(Icons.calendar_today, size: 16),
                  label: Text('${_range.start.key} - ${_range.end.key}'),
                ),
                IconButton(
                  key: const ValueKey('analytics-refresh'),
                  onPressed: _load,
                  tooltip: t.tr('retry'),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 24),
            if (_loading)
              const Center(
                child: CircularProgressIndicator(
                  key: ValueKey('analytics-loading'),
                ),
              )
            else if (_failed) ...[
              Text(
                t.tr('recordedSummaryLoadFailed'),
                key: const ValueKey('analytics-error'),
              ),
              TextButton(
                key: const ValueKey('analytics-retry'),
                onPressed: _load,
                child: Text(t.tr('retry')),
              ),
            ] else if (_period != null) ...[
              RecordedPeriodPanel(
                period: _period!.period,
                savedDates: _period,
                prefix: 'analytics',
                showMethods: true,
              ),
              const SizedBox(height: 24),
              if (_leaders case final leaders?)
                RecordedLeadersPanel(leaders: leaders, prefix: 'analytics'),
              if (_leadersLocked)
                Text(
                  t.tr('fullOfflineAnalyticsRequired'),
                  key: const ValueKey('analytics-full-offline-required'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
