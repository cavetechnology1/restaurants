import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/router.dart';
import '../../core/providers/providers.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/utils/recorded_money_aggregation.dart';
import '../shared/app_shell.dart';
import '../shared/recorded_analytics_widgets.dart';

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});
  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  DateTimeRange _range = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 30)),
    end: DateTime.now(),
  );
  RecordedPeriod? _period;
  RecordedLeaders? _leaders;
  bool _loading = true, _failed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    // A request owns its exact bounds. A later picker/refresh cannot relabel
    // an older response, including a late failure, as the current period.
    final range = DateTimeRange(start: _range.start, end: _range.end);
    final service = ref.read(analyticsServiceProvider);
    setState(() {
      _loading = true;
      _failed = false;
      _period = null;
      _leaders = null;
    });
    try {
      final period = await service.recordedPeriod(
        from: range.start,
        to: range.end,
      );
      if (!mounted || generation != _generation) return;
      // Leaders intentionally retain their existing ALL-TIME scope.
      final leaders = await service.recordedLeaders();
      if (!mounted || generation != _generation) return;
      setState(() {
        _period = period;
        _leaders = leaders;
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
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _range,
    );
    if (!mounted || picked == null) return;
    _range = picked;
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
                  label: Text(
                    '${_fmtDate(_range.start)} - ${_fmtDate(_range.end)}',
                  ),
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
            ] else if (_period != null && _leaders != null) ...[
              RecordedPeriodPanel(
                period: _period!,
                prefix: 'analytics',
                showMethods: true,
              ),
              const SizedBox(height: 24),
              RecordedLeadersPanel(leaders: _leaders!, prefix: 'analytics'),
            ],
          ],
        ),
      ),
    );
  }

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
