import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/services/cloud_commercial_status.dart';

/// Informational only. The composing screen must restrict local access and supply
/// a fresh verified Cloud session key. Local user IDs are not Cloud credentials.
class CloudCommercialStatusCard extends StatefulWidget {
  const CloudCommercialStatusCard({
    super.key,
    this.client,
    this.binding,
    this.sessionKey,
  });
  final CloudCommercialStatusClient? client;
  final CloudProductBinding? binding;
  final Object? sessionKey;
  @override
  State<CloudCommercialStatusCard> createState() =>
      _CloudCommercialStatusCardState();
}

class _CloudCommercialStatusCardState extends State<CloudCommercialStatusCard> {
  CloudCommercialStatus? status;
  bool busy = false, failed = false;
  int generation = 0;
  Timer? expiry;
  String t(String en, String ar) =>
      Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
  bool get configured =>
      widget.client?.enabled == true &&
      widget.binding != null &&
      widget.sessionKey != null;
  @override
  void didUpdateWidget(covariant CloudCommercialStatusCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client) ||
        !identical(oldWidget.sessionKey, widget.sessionKey) ||
        oldWidget.binding != widget.binding) {
      generation++;
      expiry?.cancel();
      status = null;
      busy = false;
      failed = false;
    }
  }

  @override
  void dispose() {
    generation++;
    expiry?.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    if (!configured || busy) return;
    final run = ++generation;
    expiry?.cancel();
    setState(() {
      busy = true;
      failed = false;
      status = null;
    });
    try {
      final value = await widget.client!.read(widget.binding!);
      if (!mounted || run != generation) return;
      if (value == null) throw StateError('Unavailable status');
      final now = DateTime.now();
      var end = value.evaluatedAt.add(const Duration(minutes: 5));
      if (value.reason == 'active' &&
          value.paidUntil != null &&
          value.paidUntil!.isBefore(end)) {
        end = value.paidUntil!;
      }
      if (!end.isAfter(now)) throw StateError('Expired status');
      setState(() {
        status = value;
      });
      expiry = Timer(end.difference(now), () {
        if (mounted && generation == run) {
          setState(() {
            status = null;
            failed = true;
          });
        }
      });
    } catch (_) {
      if (mounted && generation == run) {
        setState(() {
          failed = true;
        });
      }
    } finally {
      if (mounted && generation == run) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final reason = status?.reason;
    final label = switch (reason) {
      'active' => t(
        'Active subscription reported',
        'اشتراك نشط حسب الحالة الواردة',
      ),
      'pending' => t('Subscription pending', 'الاشتراك قيد الانتظار'),
      'canceled' => t('Subscription canceled', 'تم إلغاء الاشتراك'),
      'expired' => t('Subscription expired', 'انتهى الاشتراك'),
      _ => t('Not checked yet', 'لم يتم التحقق بعد'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Cave Cloud', 'سحابة كهف'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(
              !configured
                  ? t(
                    'Cloud connection is not configured yet.',
                    'اتصال سحابة كهف غير مهيأ بعد.',
                  )
                  : busy
                  ? t('Checking…', 'جارٍ التحقق…')
                  : failed
                  ? t(
                    'Status unavailable. Continue offline.',
                    'الحالة غير متاحة. تابع دون اتصال.',
                  )
                  : label,
            ),
            const SizedBox(height: 12),
            Text(
              t(
                'Free offline operation remains available. This status does not activate paid features.',
                'يبقى العمل المجاني دون اتصال متاحاً. هذه الحالة لا تفعّل الميزات المدفوعة.',
              ),
            ),
            if (configured) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const Key('cloud-check-status'),
                onPressed: busy ? null : refresh,
                child: Text(t('Check Cloud status', 'تحقق من حالة السحابة')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
