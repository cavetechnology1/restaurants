import 'package:flutter/material.dart';
import '../../../core/services/cloud_product_access.dart';
import 'cloud_plan_journey_card.dart';

class CloudAccountsConnectionCard extends StatefulWidget {
  const CloudAccountsConnectionCard({super.key, this.access});
  final CloudProductAccess? access;
  @override
  State<CloudAccountsConnectionCard> createState() =>
      _CloudAccountsConnectionCardState();
}

class _CloudAccountsConnectionCardState
    extends State<CloudAccountsConnectionCard> {
  bool busy = false,
      connecting = false,
      failed = false,
      revocationUnconfirmed = false;
  int generation = 0;
  String t(String en, String ar) =>
      Localizations.localeOf(context).languageCode == 'ar' ? ar : en;
  @override
  void didUpdateWidget(covariant CloudAccountsConnectionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.access != widget.access) {
      if (connecting) oldWidget.access?.cancelConnecting();
      generation++;
      busy = false;
      connecting = false;
      failed = false;
      revocationUnconfirmed = false;
    }
  }

  @override
  void dispose() {
    generation++;
    if (connecting) widget.access?.cancelConnecting();
    super.dispose();
  }

  Future<void> act(bool login) async {
    final access = widget.access;
    if (access == null || busy) return;
    final run = ++generation;
    setState(() {
      busy = true;
      connecting = login;
      failed = false;
      revocationUnconfirmed = false;
    });
    final result = await (login ? access.connect() : access.disconnect());
    if (!mounted || generation != run) return;
    setState(() {
      busy = false;
      connecting = false;
      failed = login && !result;
      revocationUnconfirmed = !login && !result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final access = widget.access;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (access != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    t('Cave Accounts', 'حسابات كهف'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    t(
                      'Online plans are optional. Free offline use never requires signing in.',
                      'الخطط عبر الإنترنت اختيارية. الاستخدام المجاني دون اتصال لا يتطلب تسجيل الدخول.',
                    ),
                  ),
                  if (failed)
                    Text(
                      t(
                        'Could not connect. Continue offline.',
                        'تعذر الاتصال. تابع دون اتصال.',
                      ),
                    ),
                  if (revocationUnconfirmed)
                    Text(
                      t(
                        'Disconnected on this device. Remote session revocation could not be confirmed.',
                        'تم قطع الاتصال على هذا الجهاز. تعذر تأكيد إلغاء الجلسة عن بُعد.',
                      ),
                    ),
                  if (busy) const LinearProgressIndicator(),
              if (connecting) TextButton(key: const Key('cloud-cancel-connect'), onPressed: () {
                generation++; access.cancelConnecting();
                setState(() { busy=false; connecting=false; failed=false; });
              }, child: Text(t('Cancel sign-in', 'إلغاء تسجيل الدخول'))),
                  OutlinedButton(
                    key: const Key('cloud-account-action'),
                    onPressed: busy ? null : () => act(!access.connected),
                    child: Text(
                      access.connected
                          ? t('Disconnect', 'قطع الاتصال')
                          : t('Connect Cave Accounts', 'ربط حسابات كهف'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        CloudPlanJourneyCard(
          journey: access?.plans,
          sessionGeneration: access?.sessions.currentSessionKey,
        ),
      ],
    );
  }
}
