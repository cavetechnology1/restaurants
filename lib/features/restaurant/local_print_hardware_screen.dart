import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entities.dart';
import '../../core/providers/providers.dart';
import '../../core/services/exact_local_printer.dart';
import '../../core/services/local_print_queue.dart';
import 'ingredient_inventory_screen.dart' show ingredientText;
import 'local_print_review_screen.dart';

/// Construction is inert; discovery is performed only by the explicit button.
final localPrintHardwareFactoryProvider =
    Provider<ExactLocalPrinter Function(bool Function())>(
      (ref) => (authorize) => ExactLocalPrinter.plugin(authorize: authorize),
    );

class LocalPrintHardwareScreen extends ConsumerStatefulWidget {
  const LocalPrintHardwareScreen({super.key});
  @override
  ConsumerState<LocalPrintHardwareScreen> createState() =>
      _LocalPrintHardwareScreenState();
}

class _LocalPrintHardwareScreenState
    extends ConsumerState<LocalPrintHardwareScreen> {
  UserSession? _owner;
  Set<String> _catalog = const {};
  Map<String, String> _labels = const {};
  LocalPrintOutput? _output;
  int _generation = 0;
  bool _busy = false;
  String? _error;
  String t(String en, String ar) => ingredientText(context, en, ar);
  bool _allowed(UserSession? actor) =>
      actor != null && const ['owner', 'manager'].contains(actor.role);

  Future<void> _discover() async {
    final actor = ref.read(currentUserProvider);
    if (_busy || !_allowed(actor)) return;
    final generation = ++_generation;
    bool valid() {
      if (!mounted || generation != _generation) return false;
      try {
        return identical(actor, ref.read(currentUserProvider));
      } on StateError {
        // A parent scope may retire before this outstanding OS read completes.
        return false;
      }
    }

    setState(() {
      _busy = true;
      _error = null;
      _output = null;
      _catalog = const {};
      _owner = actor;
    });
    try {
      // Persisted manager role is checked before requesting any OS catalog.
      await ref
          .read(localPrintQueueFactoryProvider)(valid, const {})
          .latestRoutes(actorId: actor!.id);
      if (!valid()) return;
      final adapter = ref.read(localPrintHardwareFactoryProvider)(valid);
      final devices = await adapter.catalog().timeout(
        const Duration(seconds: 15),
      );
      if (!valid()) return;
      setState(() {
        _catalog = Set.unmodifiable(devices.map((d) => d.id));
        _labels = Map.unmodifiable({for (final d in devices) d.id: d.label});
        _output = adapter.submit;
      });
    } catch (_) {
      if (valid()) {
        // Retire callbacks from a timed-out or failed discovery as well.
        _generation++;
        setState(() {
          _error = t(
            'Printer discovery failed. No output is enabled. You may retry explicitly.',
            'فشل البحث عن الطابعات. الطباعة غير مفعلة. يمكنك إعادة المحاولة صراحةً.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<UserSession?>(currentUserProvider, (previous, next) {
      if (!identical(previous, next)) {
        _generation++;
        _owner = null;
        _output = null;
        _catalog = const {};
        _error = null;
      }
    });
    final actor = ref.watch(currentUserProvider);
    if (!_allowed(actor)) {
      return Center(
        child: Text(t('Owner or manager required.', 'يلزم المالك أو المدير.')),
      );
    }
    final visible = identical(actor, _owner);
    return LayoutBuilder(
      builder:
          (context, constraints) => Column(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * .45,
                ),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('Local print queue', 'قائمة الطباعة المحلية'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          t(
                            'Discovery uses exact OS queue identities, not physical serial numbers. These local jobs do not replace existing receipt printing or preferences. Each output needs a separate confirmed attempt.',
                            'يستخدم البحث معرفات قوائم الطباعة في النظام، لا الأرقام التسلسلية للأجهزة. لا تستبدل هذه المهام طباعة الإيصالات أو تفضيلاتها الحالية. تتطلب كل طباعة محاولة مؤكدة منفصلة.',
                          ),
                        ),
                        FilledButton.icon(
                          key: const Key('local-print-discover'),
                          onPressed: _busy ? null : _discover,
                          icon: const Icon(Icons.search),
                          label: Text(
                            t(
                              'Discover printers for this session',
                              'البحث عن طابعات لهذه الجلسة',
                            ),
                          ),
                        ),
                        if (_busy) const LinearProgressIndicator(),
                        if (visible && _error != null)
                          Text(
                            _error!,
                            key: const Key('local-print-discovery-error'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ProviderScope(
                  overrides: [
                    localPrintLabelsProvider.overrideWithValue(
                      visible ? _labels : const {},
                    ),
                    localPrintCatalogProvider.overrideWithValue(
                      visible ? _catalog : const {},
                    ),
                    localPrintOutputProvider.overrideWithValue(
                      visible ? _output : null,
                    ),
                  ],
                  child: const LocalPrintReviewScreen(),
                ),
              ),
            ],
          ),
    );
  }
}
