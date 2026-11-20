import 'package:uuid/uuid.dart';
import '../../core/database/app_database.dart';
import '../../core/services/local_kitchen_cashier.dart';
import '../../core/services/local_kitchen_fulfillment.dart';
import '../../core/models/offered_payment_snapshot.dart';
import '../../core/services/order_stock_provenance.dart';
import '../../core/services/whish_settings.dart';
import '../restaurant/ingredient_receipt_dialog.dart';
import '../../core/services/ingredient_loyalty_effect.dart';
import '../../core/utils/money.dart';
import 'dart:convert';
import '../restaurant/ingredient_checkout_adapter.dart';
import '../restaurant/ingredient_payment_recovery_panel.dart';
import 'dart:async';
import '../restaurant/ingredient_cashier_bridge.dart';
import '../restaurant/ingredient_checkout_ui.dart';
import '../../core/services/ingredient_checkout_coordinator.dart';
import '../restaurant/ingredient_inventory_screen.dart' show ingredientText;
import 'package:cave_restaurants/features/restaurant/table_session.dart';
import 'package:cave_restaurants/core/services/table_settlement.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/services/review_link.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_flow.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_providers.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/auth/permissions.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/barcode_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';
import 'package:cave_restaurants/core/utils/single_flight_action.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';
import 'package:cave_restaurants/features/shared/receipt_print_helpers.dart';
import 'cash_tender_dialog.dart';
import 'card_payment_dialog.dart';
import 'package:cave_restaurants/core/utils/payment_entry.dart';
import 'package:cave_restaurants/features/shared/cloud_error.dart';
import 'package:cave_restaurants/features/sales/whish_till_dialog.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/shared/whatsapp_receipt.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'package:cave_restaurants/core/utils/search_text.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class PosScreen extends ConsumerStatefulWidget {
  const PosScreen({super.key, this.table});

  /// Restaurants: the table whose bill this cart is (from Tables).
  final String? table;

  @override
  ConsumerState<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends ConsumerState<PosScreen>
    with WidgetsBindingObserver {
  final _searchCtrl = TextEditingController();
  final _searchFieldFocus = FocusNode();
  final _focusNode = FocusNode();
  late BarcodeService _barcodeService;

  // Checkout fields
  int? _selectedCustomerId;
  double _discountAmount = 0;

  /// Set only when the current discount came from a live-validated shop
  /// coupon (online-only, see _applyDiscountQuick) rather than the manual
  /// amount field - kept so the usage count can be incremented once the
  /// sale actually completes.
  DiscountCode? _appliedDiscountCode;
  double _taxAmount = 0;
  String _paymentMethod = 'cash';
  bool _isCheckoutPrinting = false;
  late final _checkoutFlight = SingleFlightAction(
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  // Loyalty card of the selected customer (from this computer's copy).
  LoyaltySettings _loyalty = const LoyaltySettings();
  LoyaltyCardInfo? _card;
  bool _useReward = false;
  bool _isShiftWorking = false;

  // Category filter (null = All)
  int? _selectedCategoryId;

  List<ProductEntity> _visibleProducts(List<ProductEntity> allProducts) {
    var results = allProducts;

    // Filter by category
    if (_selectedCategoryId != null) {
      results =
          results.where((p) => p.categoryId == _selectedCategoryId).toList();
    }

    // Filter by search query
    final query = _searchCtrl.text.trim().toLowerCase();
    if (query.isNotEmpty) {
      results =
          results
              .where((p) => matchesSearch(query, [p.name, p.sku, p.barcode]))
              .toList();
    }

    return results;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadRestaurant();
    _barcodeService = BarcodeService(onBarcodeScanned: _onBarcode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFieldFocus.requestFocus();
      _checkIngredientRecovery();
    });
  }

  late final _tabs = ref.read(ingredientCashierTableServiceProvider);
  bool get _ingredientEnabled => ref.read(ingredientCashierEnabledProvider);
  bool _ingredientChecked = false,
      _ingredientBlocked = true,
      _ingredientChecking = false;
  bool _ingredientFinishing = false;
  bool _ingredientRefreshPending = false;
  IngredientPaymentRecovery? _paymentJournal;
  String? _ingredientDisplayedReceipt;
  bool _paymentActionBusy = false;
  bool get _ingredientRecovered =>
      ref.read(ingredientCashierReviewProvider) != null;
  IngredientCashierBridge get _ingredientBridge {
    final review = ref.read(ingredientCashierReviewProvider.notifier);
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    final uncertain = ref.read(ingredientCashierUncertainProvider.notifier);
    return IngredientCashierBridge(
      ref.read(ingredientCashierAdapterProvider),
      _tabs,
      onRecovered: (attempt) {
        review.state = attempt;
        uncertain.state = false;
      },
      onAbandoned: () => uncertain.state = false,
      acquireLease: () {
        if (lease.state) return false;
        lease.state = true;
        return true;
      },
      releaseLease: () => lease.state = false,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _tableLoadGeneration++;
    _tableLoading = false; // Invalidated load no longer owns the loading slot.
    _ingredientChecked = false;
    _ingredientBlocked = true;
    if (mounted) setState(() {});
    if (state == AppLifecycleState.resumed) _checkIngredientRecovery();
  }

  bool get _ingredientLocked =>
      !ref.read(ingredientCashierModeReadyProvider) ||
      !_ingredientChecked ||
      _ingredientBlocked;
  Future<void> _checkIngredientRecovery({
    bool allowDuringCheckout = false,
  }) async {
    if (!mounted) return;
    if (_ingredientChecking) {
      _ingredientRefreshPending = true;
      return;
    }
    if (!allowDuringCheckout && ref.read(tableCheckoutBusyProvider)) return;
    final actor = ref.read(currentUserProvider);
    setState(() {
      _ingredientChecking = true;
      _ingredientBlocked = true;
    });
    try {
      if (!_ingredientEnabled) {
        final unresolved =
            await ref.read(ingredientCashierPendingProbeProvider)();
        if (!mounted || !identical(actor, ref.read(currentUserProvider))) {
          return;
        }
        if (!unresolved) {
          setState(() {
            _paymentJournal = null;
            _ingredientChecked = true;
            _ingredientBlocked =
                _ingredientRecovered ||
                ref.read(ingredientCashierUncertainProvider);
          });
          if (!_ingredientBlocked) await _enterTable();
          return;
        }
      }
      final journal =
          await ref.read(ingredientCashierAdapterProvider).paymentJournal();
      final pending =
          journal == null ? await _ingredientBridge.pending() : null;
      if (!mounted || !identical(actor, ref.read(currentUserProvider))) return;
      setState(() {
        _paymentJournal = journal;
        _ingredientChecked = true;
        _ingredientBlocked =
            journal != null ||
            pending != null ||
            _ingredientRecovered ||
            ref.read(ingredientCashierUncertainProvider);
      });
      if (journal?.receipt != null &&
          journal!.entry.actorId == actor?.id &&
          _ingredientDisplayedReceipt != journal.entry.requestKey &&
          ModalRoute.of(context)?.isCurrent == true &&
          TickerMode.valuesOf(context).enabled &&
          _cdOn) {
        // Receipt-only terminal presentation, no loyalty/provider/printing effects.
        ref
            .read(customerDisplayFlowProvider)
            .thanks(
              DisplaySnapshot(
                stage: DisplayStage.thanks,
                receiptNumber: journal.receipt!.receiptNumber,
              ),
            );
        _ingredientDisplayedReceipt = journal.entry.requestKey;
      }
      if (!_ingredientBlocked) await _enterTable();
    } catch (_) {
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        setState(() {
          _paymentJournal = null; // Never expose the prior actor's journal.
          _ingredientBlocked = true;
          _ingredientChecked = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _ingredientChecking = false);
        if (_ingredientRefreshPending ||
            !identical(actor, ref.read(currentUserProvider))) {
          _ingredientRefreshPending = false;
          Future.microtask(
            () => _checkIngredientRecovery(
              allowDuringCheckout: allowDuringCheckout,
            ),
          );
        }
      }
    }
  }

  Future<void> _paymentAction(
    String key,
    Future<void> Function(LocalIngredientCheckoutAdapter adapter) action,
  ) async {
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    if (_paymentActionBusy ||
        lease.state ||
        _paymentJournal?.entry.requestKey != key) {
      return;
    }
    final actor = ref.read(currentUserProvider);
    final adapter = ref.read(ingredientCashierAdapterProvider);
    setState(() => _paymentActionBusy = true);
    lease.state = true;
    try {
      final current = await adapter.paymentJournal();
      if (!mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          current?.entry.requestKey != key) {
        throw StateError('PAYMENT_CHANGED');
      }
      await action(adapter);
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        final remaining = await adapter.paymentJournal();
        if (mounted &&
            identical(actor, ref.read(currentUserProvider)) &&
            remaining == null) {
          ref.read(ingredientCashierUncertainProvider.notifier).state = false;
        }
      }
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Payment remains blocked. Verify the original request and try again.',
            'يبقى الدفع محظوراً. تحقق من الطلب الأصلي وحاول مجدداً.',
          ),
        );
      }
    } finally {
      lease.state = false;
      if (mounted) {
        setState(() => _paymentActionBusy = false);
        await _checkIngredientRecovery();
      }
    }
  }

  Future<void> _declareJournalNoCash(
    IngredientPaymentRecovery payment,
    String reason,
  ) => _paymentAction(payment.entry.requestKey, (adapter) async {
    await adapter.declareNoCash(
      expectedRequestKey: payment.entry.requestKey,
      reason: reason,
    );
    // Durable state is checked by the caller before any unlock.
  });
  Future<void> _recordJournalCash(
    IngredientPaymentRecovery payment,
    double received,
    double change,
  ) => _paymentAction(payment.entry.requestKey, (adapter) async {
    final precision = MoneyPrecision(payment.basis.decimalPlaces);
    final method = payment.basis.paymentMethod;
    if ((method == 'due' && (received != 0 || change != 0)) ||
        (['card', 'whish'].contains(method) && change != 0) ||
        (!['due', 'card'].contains(method) &&
            precision.units(received) - precision.units(change) !=
                precision.units(double.parse(payment.summary.amount)))) {
      throw ArgumentError(
        'Recorded payment must match the frozen method and amount',
      );
    }
    final map = jsonDecode(payment.basis.encode()) as Map<String, dynamic>;
    map['paidAmount'] = received - change;
    map['tenderRows'] =
        method == 'due'
            ? []
            : [
              OrderTenderEntity(
                id: 0,
                orderId: 0,
                kind: 'tender',
                currencyCode: payment.basis.currencyCode,
                amount: received,
                amountInBase: received,
              ).toMap(),
              if (change > 0)
                OrderTenderEntity(
                  id: 0,
                  orderId: 0,
                  kind: 'change',
                  currencyCode: payment.basis.currencyCode,
                  amount: change,
                  amountInBase: change,
                ).toMap(),
            ];
    await adapter.recordTender(
      expectedRequestKey: payment.entry.requestKey,
      payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
    );
    // Recording a declared prior tender never automatically executes a sale.
  });
  Future<void> _recordJournalRows(
    IngredientPaymentRecovery payment,
    List<OrderTenderEntity> rows,
    double paid,
  ) => _paymentAction(payment.entry.requestKey, (adapter) async {
    final offered = payment.basis.offeredPayment;
    if (offered == null) throw StateError('Original offer required');
    offered.validateSettlement(rows, paid);
    final map = jsonDecode(payment.basis.encode()) as Map<String, dynamic>;
    map['paidAmount'] = paid;
    map['tenderRows'] = rows.map((r) => r.toMap()).toList();
    if (offered.method == 'cash') {
      map['paymentMethod'] =
          rows.map((r) => r.currencyCode).toSet().length > 1 ? 'mixed' : 'cash';
    }
    await adapter.recordTender(
      expectedRequestKey: payment.entry.requestKey,
      payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
    );
  });
  Future<void> _retryJournal(IngredientPaymentRecovery payment) =>
      _paymentAction(payment.entry.requestKey, (adapter) async {
        Future<void> run() async {
          try {
            await adapter.resume(expectedRequestKey: payment.entry.requestKey);
          } finally {
            if (payment.summary.tableNumber != null) {
              _tabs.invalidatePendingWrites(payment.summary.tableNumber!);
            }
          }
        }

        if (payment.summary.tableNumber == null) {
          await run();
        } else {
          await _tabs.exclusive(payment.summary.tableNumber!, run);
        }
      });
  Future<void> _viewIngredientReceipt(IngredientPaymentRecovery payment) async {
    final actor = ref.read(currentUserProvider);
    final key = payment.entry.requestKey;
    if (actor?.id != payment.entry.actorId ||
        payment.receipt == null ||
        _paymentJournal?.entry.requestKey != key) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder:
          (_) => IngredientReceiptDialog(
            requestKey: key,
            actorId: actor!.id,
            actorSession: actor,
            printReceipt: (receipt) async {
              if (!mounted ||
                  !identical(actor, ref.read(currentUserProvider)) ||
                  _paymentJournal?.entry.requestKey != key) {
                throw StateError('Receipt session changed');
              }
              final shop = await ref.read(shopServiceProvider).getProfile();
              if (!mounted ||
                  !identical(actor, ref.read(currentUserProvider)) ||
                  _paymentJournal?.entry.requestKey != key) {
                throw StateError('Receipt session changed');
              }
              final printer = ref.read(printServiceProvider);
              final selection = await ref.read(
                receiptPrinterSelectionProvider.future,
              );
              if (!mounted ||
                  !identical(actor, ref.read(currentUserProvider)) ||
                  _paymentJournal?.entry.requestKey != key) {
                throw StateError('Receipt session changed');
              }
              final printResult = await printer.printReceiptResult(
                allowOsPrintFallback: false,
                authorizeOutput:
                    () =>
                        mounted &&
                        identical(actor, ref.read(currentUserProvider)) &&
                        _paymentJournal?.entry.requestKey == key,
                sale: receipt.sale,
                items: receipt.items,
                tenders: receipt.tenders,
                shop: shop,
                receiptTexts: localizedReceiptTexts(context),
                preferredPrinterName: selection.name,
                preferredPrinterId: selection.id,
              );
              if (mounted &&
                  identical(actor, ref.read(currentUserProvider)) &&
                  _paymentJournal?.entry.requestKey == key &&
                  printResult.hasExport) {
                await showGeneratedReceiptDialog(
                  context,
                  pdfPath: printResult.pdfPath,
                  imagePath: printResult.imagePath,
                );
              }
              if (!printResult.submitted) throw StateError(printResult.message);
            },
          ),
    );
  }

  Future<void> _reviewJournal(IngredientPaymentRecovery payment) async {
    if (payment.receipt == null ||
        _paymentActionBusy ||
        ref.read(tableCheckoutBusyProvider)) {
      return;
    }
    ref.read(ingredientCashierReviewProvider.notifier).state = payment.summary;
    if (payment.summary.tableNumber == null) {
      await _newCartAfterIngredientRecovery();
    } else {
      await _finishIngredientRecovery();
    }
  }

  void _ingredientResolved(OrderEntity receipt) {
    if (!mounted) return;
    setState(() => _ingredientBlocked = true);
    unawaited(_finishIngredientRecovery());
  }

  void _resetReviewedSaleFields() {
    _discountAmount = 0;
    _taxAmount = 0;
    _selectedCustomerId = null;
    _card = null;
    _useReward = false;
    _paymentMethod = 'cash';
    _appliedDiscountCode = null;
  }

  Future<void> _finishIngredientRecovery() async {
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    if (_ingredientFinishing || lease.state) return;
    _ingredientFinishing = true;
    lease.state = true;
    try {
      final recovered = ref.read(ingredientCashierReviewProvider);
      if (recovered == null) return;
      final table = recovered.tableNumber;
      if (table == null) {
        return; // An untabled cart requires explicit operator review.
      }
      final actor = ref.read(currentUserProvider);
      if (actor?.id != recovered.userId) return;
      final active = ref.read(activeTableProvider);
      if (active == table) {
        final originalCart = ref.read(cartProvider);
        final tableGeneration = _tabs.generation(table);
        ref.read(tableConflictProvider.notifier).state = true;
        _tableReady = false;
        try {
          final authoritative = await _tabs.load(table);
          if (!mounted ||
              !identical(actor, ref.read(currentUserProvider)) ||
              ref.read(activeTableProvider) != active ||
              !identical(originalCart, ref.read(cartProvider)) ||
              tableGeneration != _tabs.generation(table) ||
              ref.read(ingredientCashierReviewProvider)?.requestKey !=
                  recovered.requestKey) {
            return;
          }
          _settlingTable = true;
          ref.read(cartProvider.notifier).replaceAll(authoritative);
          _splitRest = null;
          ref.read(tableConflictProvider.notifier).state = false;
          _settlingTable = false;
        } catch (_) {
          return;
        }
      }
      // Keep journal durable until this explicit original receipt review.
      if (_paymentJournal?.entry.requestKey == recovered.requestKey) {
        final payment = _paymentJournal!;
        if (payment.receipt == null) return;
        await ref
            .read(ingredientCashierAdapterProvider)
            .reviewReceipt(
              expectedRequestKey: recovered.requestKey,
              orderId: payment.receipt!.id,
              reason: 'Operator reviewed receipt and authoritative table',
            );
        if (!mounted ||
            !identical(actor, ref.read(currentUserProvider)) ||
            ref.read(ingredientCashierReviewProvider)?.requestKey !=
                recovered.requestKey) {
          return;
        }
      }
      // Reset only the same original table, never unrelated cart fields.
      if (active == table) _resetReviewedSaleFields();
      // A different current cart stays untouched. Only the original table was recovered.
      ref.read(ingredientCashierUncertainProvider.notifier).state = false;
      ref.read(ingredientCashierReviewProvider.notifier).state = null;
    } catch (_) {
      return; // Durable journal remains blocked if acknowledgement failed.
    } finally {
      _ingredientFinishing = false;
      lease.state = false;
    }
    if (mounted) await _checkIngredientRecovery();
  }

  Future<void> _newCartAfterIngredientRecovery() async {
    final recovered = ref.read(ingredientCashierReviewProvider);
    final actor = ref.read(currentUserProvider);
    if (recovered == null ||
        actor?.id != recovered.userId ||
        ref.read(activeTableProvider) != null) {
      return;
    }
    final reviewedCart = ref.read(cartProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(
              ingredientText(
                ctx,
                'Start a new empty cart?',
                'بدء سلة فارغة جديدة؟',
              ),
            ),
            content: Text(
              ingredientText(
                ctx,
                'The recovered sale is already recorded. This clears the current unsaved cart, which may contain different items. Cancel to keep it for review.',
                'عملية البيع المستعادة مسجلة بالفعل. سيؤدي هذا إلى مسح السلة الحالية غير المحفوظة، وقد تحتوي عناصر أخرى. ألغِ للاحتفاظ بها للمراجعة.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(
                  ingredientText(ctx, 'Keep for review', 'الاحتفاظ للمراجعة'),
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  ingredientText(
                    ctx,
                    'Clear current cart',
                    'مسح السلة الحالية',
                  ),
                ),
              ),
            ],
          ),
    );
    if (confirmed != true ||
        !mounted ||
        !identical(actor, ref.read(currentUserProvider)) ||
        ref.read(ingredientCashierReviewProvider)?.requestKey !=
            recovered.requestKey ||
        ref.read(activeTableProvider) != null ||
        !identical(reviewedCart, ref.read(cartProvider))) {
      return;
    }
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    if (lease.state) return;
    lease.state = true;
    try {
      if (_paymentJournal?.entry.requestKey == recovered.requestKey) {
        final payment = _paymentJournal!;
        if (payment.receipt == null) return;
        await ref
            .read(ingredientCashierAdapterProvider)
            .reviewReceipt(
              expectedRequestKey: recovered.requestKey,
              orderId: payment.receipt!.id,
              reason:
                  'Operator reviewed receipt and explicitly cleared current cart',
            );
      }
      if (!mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          ref.read(ingredientCashierReviewProvider)?.requestKey !=
              recovered.requestKey ||
          ref.read(activeTableProvider) != null ||
          !identical(reviewedCart, ref.read(cartProvider))) {
        return;
      }
      ref.read(cartProvider.notifier).clear();
      _resetReviewedSaleFields();
      ref.read(ingredientCashierUncertainProvider.notifier).state = false;
      ref.read(ingredientCashierReviewProvider.notifier).state = null;
    } catch (_) {
      return;
    } finally {
      lease.state = false;
    }
    await _checkIngredientRecovery();
  }

  bool _tableReady = false;
  bool _tableLoading = false;
  bool _tableLoadFailed = false;
  bool _tableSaveFailed = false;
  bool _leavingTable = false;
  bool _settlingTable = false;
  bool _sendingKitchen = false;
  int _tableLoadGeneration = 0;
  int _tablePendingSaves = 0;

  List<CartItem> _wholeTableBill(List<CartItem> now) =>
      wholeTableBill(now, _splitRest);

  Future<void> _persistTable(String table, List<CartItem> items) async {
    _tablePendingSaves++;
    try {
      await _tabs.save(table, items);
      if (mounted) setState(() => _tableSaveFailed = false);
    } catch (_) {
      if (mounted) setState(() => _tableSaveFailed = true);
      rethrow;
    } finally {
      _tablePendingSaves--;
      if (mounted) setState(() {});
    }
  }

  Future<bool> _flushCurrentTable() async {
    if (_ingredientLocked) return false;
    final table = ref.read(activeTableProvider);
    if (_tableConflict) return false;
    if (table == null) return true;
    try {
      await _persistTable(table, _wholeTableBill(ref.read(cartProvider)));
      await _tabs.flush(table);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _leaveTable() async {
    if (_leavingTable ||
        _tableLoading ||
        !_tableReady ||
        _checkoutBusy ||
        _sendingKitchen) {
      return;
    }
    setState(() => _leavingTable = true);
    final saved = await _flushCurrentTable();
    if (!mounted) return;
    if (!saved) {
      setState(() => _leavingTable = false);
      return;
    }
    _settlingTable = true;
    _splitRest = null;
    ref.read(activeTableProvider.notifier).state = null;
    ref.read(cartProvider.notifier).clear();
    Navigator.pushReplacementNamed(context, Routes.tables);
  }

  // Split bill by items: what stays on the table while a part is paid.
  List<CartItem>? get _splitRest => ref.read(tableSplitRestProvider);
  set _splitRest(List<CartItem>? value) =>
      ref.read(tableSplitRestProvider.notifier).state = value;
  bool get _tableConflict => ref.read(tableConflictProvider);
  bool get _checkoutBusy =>
      _checkoutFlight.busy || ref.read(tableCheckoutBusyProvider);

  // Restaurants: the service charge on a table's bill and one-tap notes.
  double _serviceChargePercent = 0;
  List<String> _quickNotes = const [];

  Future<void> _loadRestaurant() async {
    final percent = await RestaurantSettings.serviceChargePercent();
    final notes = await RestaurantSettings.quickNotes();
    if (!mounted) return;
    setState(() {
      _serviceChargePercent = percent;
      _quickNotes = notes;
    });
  }

  /// The service charge on this bill: only for a table.
  double _serviceChargeFor(double subtotal) {
    if (widget.table == null) return 0;
    final precision = ref.read(cartProvider.notifier).precision;
    return serviceChargeFor(
      precision.round(subtotal - precision.round(_discountAmount)),
      _serviceChargePercent,
      decimalPlaces: precision.places,
    );
  }

  /// Back to the whole bill after starting a split.
  void _cancelSplit() {
    final rest = _splitRest;
    if (rest == null) return;
    final now = ref.read(cartProvider);
    final merged = wholeTableBill(now, rest);
    setState(() => _splitRest = null);
    ref.read(cartProvider.notifier).replaceAll(merged);
  }

  /// Split a table's bill: pay some items now (the rest stays on the
  /// table), or see each person's share when splitting equally.
  Future<void> _splitBill() async {
    final t = AppLocalizations.of(context);
    if (!_tableReady || _leavingTable || _checkoutBusy || _ingredientLocked) {
      return;
    }
    _ensureKitchenCartIds();
    if (!await _flushCurrentTable() || !mounted) return;
    final items = ref.read(cartProvider);
    if (items.isEmpty) return;
    final money = ref.read(moneyFormatterProvider);
    final take = <String, double>{};
    var people = 2;
    var tab = 0;
    final result = await showDialog<bool>(
      context: context,
      builder:
          (c) => StatefulBuilder(
            builder: (c, setDialog) {
              final part = TableTabService.splitByLineIds(items, take).now;
              final totals = ref.read(cartProvider.notifier);
              final partSubtotal = totals.subtotalFor(part);
              final allSubtotal = totals.subtotalFor(items);
              final allTotal = totals.total(
                subtotal: allSubtotal,
                discount: _discountAmount,
                tax: _taxAmount,
                serviceCharge: _serviceChargeFor(allSubtotal),
              );
              return AlertDialog(
                title: Text(t.tr('splitBill')),
                content: SizedBox(
                  width: 460,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SegmentedButton<int>(
                        segments: [
                          ButtonSegment(
                            value: 0,
                            label: Text(t.tr('splitByItems')),
                          ),
                          ButtonSegment(
                            value: 1,
                            label: Text(t.tr('splitEqually')),
                          ),
                        ],
                        selected: {tab},
                        onSelectionChanged:
                            (v) => setDialog(() => tab = v.first),
                      ),
                      const SizedBox(height: 12),
                      if (tab == 0) ...[
                        Text(t.tr('splitByItemsHint')),
                        const SizedBox(height: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 320),
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final i in items)
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(i.product.name),
                                  subtitle: Text(
                                    '${_formatCartQty(i)} · ${money(i.lineTotal)}',
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.remove),
                                        onPressed:
                                            (take[i.kitchenLineId!] ?? 0) <= 0
                                                ? null
                                                : () => setDialog(
                                                  () =>
                                                      take[i.kitchenLineId!] =
                                                          ((take[i.kitchenLineId!] ??
                                                                      0) -
                                                                  1)
                                                              .clamp(0, i.qty)
                                                              .toDouble(),
                                                ),
                                      ),
                                      SizedBox(
                                        width: 36,
                                        child: Text(
                                          _qtyText(take[i.kitchenLineId!] ?? 0),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.add),
                                        onPressed:
                                            (take[i.kitchenLineId!] ?? 0) >=
                                                    i.qty
                                                ? null
                                                : () => setDialog(
                                                  () =>
                                                      take[i.kitchenLineId!] =
                                                          ((take[i.kitchenLineId!] ??
                                                                      0) +
                                                                  1)
                                                              .clamp(0, i.qty)
                                                              .toDouble(),
                                                ),
                                      ),
                                      TextButton(
                                        onPressed:
                                            () => setDialog(
                                              () =>
                                                  take[i.kitchenLineId!] =
                                                      i.qty,
                                            ),
                                        child: Text(t.tr('splitAll')),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const Divider(),
                        Text(
                          '${t.tr('splitThisPart')}: ${money(partSubtotal + _serviceChargeFor(partSubtotal))}',
                          style: Theme.of(c).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(child: Text(t.tr('splitPeople'))),
                            IconButton(
                              icon: const Icon(Icons.remove_circle_outline),
                              onPressed:
                                  people <= 2
                                      ? null
                                      : () => setDialog(() => people--),
                            ),
                            Text(
                              '$people',
                              style: Theme.of(c).textTheme.titleLarge,
                            ),
                            IconButton(
                              icon: const Icon(Icons.add_circle_outline),
                              onPressed:
                                  people >= 30
                                      ? null
                                      : () => setDialog(() => people++),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        for (final share
                            in splitEqually(allTotal, people).asMap().entries)
                          Text(
                            '${t.tr('splitPerson').replaceAll('{n}', '${share.key + 1}')}: ${money(share.value)}',
                            style: const TextStyle(fontSize: 16),
                          ),
                        const SizedBox(height: 8),
                        Text(
                          t.tr('splitEquallyHint'),
                          style: Theme.of(c).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(t.tr(tab == 0 ? 'cancel' : 'close')),
                  ),
                  if (tab == 0)
                    FilledButton(
                      onPressed:
                          part.isEmpty ? null : () => Navigator.pop(c, true),
                      child: Text(t.tr('splitPayThisPart')),
                    ),
                ],
              );
            },
          ),
    );
    if (result != true || !mounted) return;
    final split = TableTabService.splitByLineIds(items, take);
    // Everything chosen: an ordinary checkout.
    if (split.rest.isEmpty) return;
    setState(() => _splitRest = split.rest);
    ref.read(cartProvider.notifier).replaceAll(split.now);
  }

  static String _qtyText(double q) =>
      q == q.roundToDouble() ? '${q.toInt()}' : q.toStringAsFixed(2);

  /// A note for the kitchen on a line ("no onions").
  Future<void> _editNote(CartItem item) async {
    if (_splitRest != null) return;
    final t = AppLocalizations.of(context);
    final controller = TextEditingController(text: item.note ?? '');
    final note = await showDialog<String>(
      context: context,
      builder:
          (c) => StatefulBuilder(
            builder:
                (c, setDialog) => AlertDialog(
                  title: Text(item.product.name),
                  content: SizedBox(
                    width: 380,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: controller,
                          autofocus: true,
                          maxLength: 140,
                          decoration: InputDecoration(
                            labelText: t.tr('itemNote'),
                            hintText: t.tr('itemNoteHint'),
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (v) => Navigator.pop(c, v),
                        ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final q in _quickNotes)
                              ActionChip(
                                label: Text(q),
                                onPressed: () {
                                  final current = controller.text.trim();
                                  if (current.toLowerCase().contains(
                                    q.toLowerCase(),
                                  )) {
                                    return;
                                  }
                                  setDialog(
                                    () =>
                                        controller.text =
                                            current.isEmpty
                                                ? q
                                                : '$current, $q',
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(t.tr('cancel')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(c, controller.text),
                      child: Text(t.tr('save')),
                    ),
                  ],
                ),
          ),
    );
    controller.dispose();
    if (note == null || !mounted || _checkoutBusy || _splitRest != null) return;
    ref
        .read(cartProvider.notifier)
        .setNote(item.product.id, note, kitchenLineId: item.kitchenLineId);
  }

  /// Loads the table's bill into the cart (or leaves a table's bill when
  /// opening the till normally), so bills never mix.
  Future<void> _enterTable() async {
    if (!mounted ||
        _ingredientLocked ||
        _tableLoading ||
        ref.read(tableCheckoutBusyProvider)) {
      return;
    }
    final entryActor = ref.read(currentUserProvider);
    final generation = ++_tableLoadGeneration;
    final active = ref.read(activeTableProvider);
    if (active == widget.table && !_tableConflict) {
      setState(() {
        _tableReady = true;
        _tableLoadFailed = false;
      });
      return;
    }
    setState(() {
      _tableLoading = true;
      _tableLoadFailed = false;
    });
    try {
      // Do not clear the old cart until its last edit is durable and the new
      // table loads successfully. A failed load remains explicitly retryable.
      if (active != null && !_tableConflict && !await _flushCurrentTable()) {
        throw StateError('Save failed');
      }
      final loaded =
          widget.table == null ? <CartItem>[] : await _tabs.load(widget.table!);
      if (!mounted || generation != _tableLoadGeneration) return;
      if ((_ingredientLocked ||
          !identical(entryActor, ref.read(currentUserProvider)))) {
        return;
      }
      if (ref.read(activeTableProvider) != active) {
        setState(() => _tableLoadFailed = true);
        return;
      }
      _settlingTable = true;
      ref.read(activeTableProvider.notifier).state = widget.table;
      _splitRest = null;
      ref.read(tableConflictProvider.notifier).state = false;
      ref.read(cartProvider.notifier).replaceAll(loaded);
      _settlingTable = false;
      setState(() {
        _tableReady = true;
        _tableLoadFailed = false;
      });
    } catch (_) {
      if (mounted && generation == _tableLoadGeneration) {
        setState(() => _tableLoadFailed = true);
      }
    } finally {
      if (mounted && generation == _tableLoadGeneration) {
        setState(() => _tableLoading = false);
      }
    }
  }

  /// Prints a kitchen ticket with what's new on this table's bill.
  void _ensureKitchenCartIds() {
    final cart = ref.read(cartProvider);
    if (_splitRest != null) {
      if ([...cart, ..._splitRest!].any((i) => i.kitchenLineId == null)) {
        throw StateError(
          'Reload the unsplit table before kitchen synchronization',
        );
      }
      return;
    }
    if (cart.any((i) => i.kitchenLineId == null)) {
      ref.read(cartProvider.notifier).replaceAll([
        for (final item in cart)
          item.kitchenLineId == null
              ? item.copyWith(kitchenLineId: const Uuid().v4())
              : item,
      ]);
    }
  }

  LocalKitchenCashier _kitchenFor(Object actor, String table) {
    final epoch = _tabs.generation(table);
    return LocalKitchenCashier(
      LocalKitchenFulfillmentStore(
        AppDatabase.instance.db,
        authorize:
            () =>
                mounted &&
                identical(actor, ref.read(currentUserProvider)) &&
                ref.read(activeTableProvider) == table &&
                epoch == _tabs.generation(table),
      ),
    );
  }

  Future<bool> _hasLegacyKitchenSent(String table) async {
    final rows = await AppDatabase.instance.db.query(
      'table_tabs',
      columns: ['sent'],
      where: 'table_name=?',
      whereArgs: [table],
    );
    if (rows.isEmpty) return false;
    final value = jsonDecode(rows.single['sent'] as String? ?? '{}');
    if (value is! Map) throw StateError('Invalid legacy sent history');
    for (final qty in value.values) {
      if (qty is! num || !qty.isFinite || qty < 0) {
        throw StateError('Invalid legacy sent quantity');
      }
      if (qty > 0) return true;
    }
    return false;
  }

  Future<bool> _kitchenBeforePayment() async {
    final actor = ref.read(currentUserProvider);
    final table = widget.table;
    if (actor == null || table == null) return false;
    try {
      final active = await _kitchenFor(
        actor,
        table,
      ).store.active(tableLabel: table, actorId: actor.id);
      // No speculative adoption of old product-keyed physical-send history.
      if (active == null && await _hasLegacyKitchenSent(table)) {
        return mounted && identical(actor, ref.read(currentUserProvider));
      }
      return await _synchronizeKitchen() != null;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _kitchenReason() async {
    var value = '';
    return showDialog<String>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, update) => AlertDialog(
                  title: Text(
                    ingredientText(
                      ctx,
                      'Review kitchen amendment',
                      'مراجعة تعديل المطبخ',
                    ),
                  ),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ingredientText(
                            ctx,
                            'Previously sent food is not automatically cancelled or restocked. Record the reason and ask the kitchen to review the original ticket.',
                            'لا يُلغى الطعام المرسل ولا يُعاد للمخزون تلقائياً. سجّل السبب واطلب من المطبخ مراجعة التذكرة الأصلية.',
                          ),
                        ),
                        TextField(
                          maxLength: 500,
                          onChanged: (v) => update(() => value = v),
                          decoration: InputDecoration(
                            labelText: ingredientText(ctx, 'Reason', 'السبب'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                    ),
                    FilledButton(
                      onPressed:
                          value.trim().isEmpty
                              ? null
                              : () => Navigator.pop(ctx, value.trim()),
                      child: Text(
                        ingredientText(
                          ctx,
                          'Record amendment',
                          'تسجيل التعديل',
                        ),
                      ),
                    ),
                  ],
                ),
          ),
    );
  }

  Future<LocalKitchenFulfillment?> _synchronizeKitchen() async {
    try {
      return await _synchronizeKitchenBody();
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Kitchen state could not be verified. No new payment was started.',
            'تعذر التحقق من حالة المطبخ. لم تبدأ دفعة جديدة.',
          ),
        );
      }
      return null;
    }
  }

  Future<LocalKitchenFulfillment?> _synchronizeKitchenBody() async {
    final table = widget.table;
    final actor = ref.read(currentUserProvider);
    if (table == null || actor == null) return null;
    final bridge = _kitchenFor(actor, table);
    _ensureKitchenCartIds();
    final before = ref.read(cartProvider);
    final existing = await bridge.store.active(
      tableLabel: table,
      actorId: actor.id,
    );
    if (!mounted ||
        !identical(actor, ref.read(currentUserProvider)) ||
        !identical(before, ref.read(cartProvider))) {
      return null;
    }
    if (existing == null && await _hasLegacyKitchenSent(table)) {
      throw StateError(
        'Legacy kitchen sent history requires explicit adoption review',
      );
    }
    if (!mounted || !identical(actor, ref.read(currentUserProvider))) {
      return null;
    }
    final additions = <String, int>{};
    if (existing != null) {
      for (final item in before) {
        final id = item.kitchenLineId!;
        final qty = LocalKitchenCashier.micros(item.qty);
        final baseline = existing.baseline[id] ?? 0;
        if (existing.retiredLineIds.contains(id) && qty > baseline) {
          additions[id] = baseline;
        }
      }
    }
    if (additions.isNotEmpty) {
      if (_splitRest != null) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Cancel the split and review the additional kitchen quantity first.',
            'ألغِ التقسيم وراجع الكمية الإضافية للمطبخ أولاً.',
          ),
        );
        return null;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(
                ingredientText(
                  ctx,
                  'Send additional quantity as new food?',
                  'إرسال الكمية الإضافية كطلب جديد؟',
                ),
              ),
              content: Text(
                ingredientText(
                  ctx,
                  'This line was previously reduced after being sent. Keep its existing remaining quantity and give only the additional quantity a new kitchen identity. No earlier food is cancelled or restocked.',
                  'سبق تخفيض هذا السطر بعد إرساله. ستبقى كميته الحالية وستحصل الكمية الإضافية فقط على هوية جديدة للمطبخ. لن يُلغى طعام سابق أو يُعاد للمخزون.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    ingredientText(
                      ctx,
                      'Confirm additional food',
                      'تأكيد الطعام الإضافي',
                    ),
                  ),
                ),
              ],
            ),
      );
      if (confirmed != true ||
          !mounted ||
          !identical(actor, ref.read(currentUserProvider)) ||
          !identical(before, ref.read(cartProvider))) {
        return null;
      }
      final normalized = <CartItem>[];
      for (final item in before) {
        final kept = additions[item.kitchenLineId];
        if (kept == null) {
          normalized.add(item);
          continue;
        }
        normalized.addAll(
          LocalKitchenCashier.splitAdditional(
            item,
            kept,
            ref.read(cartProvider.notifier).precision,
          ),
        );
      }
      ref.read(cartProvider.notifier).replaceAll(normalized);
    }
    if (!await _flushCurrentTable() || !mounted) return null;
    final originalCart = ref.read(cartProvider);
    final full = _wholeTableBill(originalCart);
    final epoch = _tabs.generation(table);
    String reason =
        additions.isEmpty
            ? ''
            : 'Operator explicitly confirmed only additional quantity as new fulfillment';
    while (true) {
      try {
        return await _tabs.exclusive(table, () async {
          if (!mounted ||
              !identical(actor, ref.read(currentUserProvider)) ||
              !identical(originalCart, ref.read(cartProvider)) ||
              epoch != _tabs.generation(table)) {
            throw StateError('Kitchen session changed');
          }
          return bridge.synchronize(
            table: table,
            actorId: actor.id,
            cart: full,
            amendmentReason: reason,
          );
        });
      } on KitchenAmendmentRequired {
        final entered = await _kitchenReason();
        if (entered == null || !mounted) return null;
        reason = entered;
      } catch (_) {
        if (mounted) {
          CaveToast.show(
            context,
            ingredientText(
              context,
              'Kitchen review is required before continuing. Resolve the original pending Send or reopen the table; no payment was started.',
              'تلزم مراجعة المطبخ قبل المتابعة. عالج الإرسال المعلق الأصلي أو أعد فتح الطاولة؛ لم يبدأ أي دفع.',
            ),
          );
        }
        return null;
      }
    }
  }

  Future<void> _sendToKitchen() async {
    if (_sendingKitchen || !_tableReady || _leavingTable || _checkoutBusy) {
      return;
    }
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    final actor = ref.read(currentUserProvider);
    if (actor == null) return;
    lease.state = true;
    setState(() => _sendingKitchen = true);
    try {
      final state = await _synchronizeKitchen();
      if (state == null ||
          !mounted ||
          !identical(actor, ref.read(currentUserProvider))) {
        return;
      }
      final ticket = await _tabs.exclusive(widget.table!, () {
        if (!mounted || !identical(actor, ref.read(currentUserProvider))) {
          throw StateError('Kitchen session changed');
        }
        return _kitchenFor(
          actor,
          widget.table!,
        ).send(state: state, actorId: actor.id);
      });
      if (mounted && identical(actor, ref.read(currentUserProvider))) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            ticket == null
                ? 'Nothing new to send.'
                : 'Queued on the local kitchen board. No printing requested.',
            ticket == null
                ? 'لا توجد إضافات لإرسالها.'
                : 'أُضيفت إلى شاشة المطبخ المحلية. لم تُطلب طباعة.',
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        CaveToast.show(
          context,
          ingredientText(
            context,
            'Kitchen Send remains unresolved. Retry the original Send; no printing or payment was requested.',
            'إرسال المطبخ غير محسوم. أعد محاولة الإرسال الأصلي؛ لم تُطلب طباعة أو دفعة.',
          ),
        );
      }
    } finally {
      if (lease.mounted) lease.state = false;
      if (mounted) setState(() => _sendingKitchen = false);
    }
  }

  Widget _tableBar(AppLocalizations t) {
    final cs = Theme.of(context).colorScheme;
    final label = '${t.tr('tableLabel')} ${widget.table}';
    final actions = <Widget>[
      if (_splitRest != null)
        FilledButton.tonalIcon(
          onPressed: _cancelSplit,
          icon: const Icon(Icons.call_merge, size: 18),
          label: Text(t.tr('splitCancel')),
        )
      else
        FilledButton.tonalIcon(
          onPressed: _splitBill,
          icon: const Icon(Icons.call_split, size: 18),
          label: Text(t.tr('splitBill')),
        ),
      FilledButton.tonalIcon(
        onPressed: _splitRest != null || _sendingKitchen
            ? null
            : _sendToKitchen,
        icon: const Icon(Icons.soup_kitchen, size: 18),
        key: const Key('local-kitchen-send'),
        label: Text(t.tr('kitchenSend')),
      ),
      TextButton(
        style: TextButton.styleFrom(foregroundColor: cs.onPrimary),
        onPressed: _leavingTable || _checkoutBusy || _sendingKitchen
            ? null
            : _leaveTable,
        child: Text(t.tr('navTables')),
      ),
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: BoxDecoration(
        color: cs.primary,
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final title = Row(
            children: [
              Icon(Icons.table_restaurant, color: cs.onPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: label,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: cs.onPrimary,
                    ),
                  ),
                ),
              ),
            ],
          );
          // The cart is narrower than the window. Reserve its title width
          // and let actions wrap before their labels can squeeze it away.
          final compact =
              constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(600);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (compact) ...[
                title,
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: actions),
              ] else
                Row(
                  children: [
                    Expanded(child: title),
                    const SizedBox(width: 8),
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i != 0) const SizedBox(width: 6),
                      actions[i],
                    ],
                  ],
                ),
              if (_splitRest != null) ...[
                const SizedBox(height: 8),
                Text(
                  t.tr('tableSplitFrozen'),
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: cs.onPrimary),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<bool?> _addCartProduct(
    ProductEntity product, {
    double qty = 1,
    required bool validateStock,
  }) async {
    if (!_tableReady || _leavingTable || _checkoutBusy || _splitRest != null) {
      return null;
    }
    final profile = ref.read(shopProfileProvider).valueOrNull;
    final currencies = ref.read(currencyListProvider).valueOrNull;
    try {
      if (profile == null || currencies == null) {
        throw ArgumentError('Currency not loaded');
      }
      final activeTable = ref.read(activeTableProvider);
      await ref.read(productServiceProvider).assertCatalogPricing(product);
      if (!mounted ||
          !_tableReady ||
          _checkoutBusy ||
          _splitRest != null ||
          ref.read(activeTableProvider) != activeTable) {
        return null;
      }
      final canonical = productForBaseCurrency(
        product: product,
        baseCurrency: profile.baseCurrency,
        currencies: currencies,
      );
      return ref
          .read(cartProvider.notifier)
          .addItem(canonical, qty: qty, validateStock: validateStock);
    } on StateError {
      CaveToast.show(
        context,
        AppLocalizations.of(context).tr('catalogCurrencyReview'),
      );
      return null;
    } on ArgumentError {
      CaveToast.show(
        context,
        AppLocalizations.of(context).tr('currencyRateUnavailable'),
      );
      return null;
    }
  }

  void _onBarcode(String barcode) async {
    // Clear search text synchronously before the async gap so that
    // onSubmitted / CallbackShortcuts (which run after the key event
    // propagates) see an empty field and skip their own addItem call.
    _searchCtrl.clear();
    setState(() {});

    final match = await ref
        .read(productServiceProvider)
        .findByScannedCode(barcode);
    if (!mounted) return;
    if (match != null) {
      final validateStock =
          ref.read(stockValidationEnabledProvider).value ?? true;
      final added = await _addCartProduct(
        match.product,
        qty: match.decodedWeightKg ?? 1,
        validateStock: validateStock,
      );
      if (!mounted) return;
      if (added == false) {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('insufficientStock'),
        );
      }
    } else {
      CaveToast.show(
        context,
        '${AppLocalizations.of(context).tr('productNotFound')}: $barcode',
      );
    }
  }

  // A discount-code field only makes sense when linked (it validates
  // live against this shop's own coupons in Firestore - see
  // CloudSyncService.fetchDiscountCode's doc comment for why this isn't
  // synced down and cached like products/customers are). An unlinked
  // shop only ever sees the manual amount field, exactly as before;
  // a linked shop that happens to have no signal at the moment gets a
  // clear "check your connection" error instead of the field just
  // silently failing.
  Future<void> _applyDiscountQuick() async {
    if (_splitRest != null) return;
    final t = AppLocalizations.of(context);
    final cloudSync = ref.read(cloudSyncServiceProvider);
    final isOnline = await cloudSync.isSyncEnabled();
    final shopId = isOnline ? await cloudSync.getLinkedShopId() : null;
    final canTypeAmount = roleCan(
      ref.read(currentUserProvider)?.role,
      Permission.manualDiscount,
    );
    if (!mounted) return;

    final subtotal = ref.read(cartProvider.notifier).subtotal;
    final discountCtrl = TextEditingController(
      text: _discountAmount == 0 ? '' : _discountAmount.toStringAsFixed(2),
    );
    final codeCtrl = TextEditingController(
      text: _appliedDiscountCode?.code ?? '',
    );
    DiscountCode? appliedCode = _appliedDiscountCode;
    bool isApplyingCode = false;
    String? codeError;

    final result = await showDialog<({double amount, DiscountCode? code})?>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> applyCode() async {
              final code = codeCtrl.text.trim();
              if (code.isEmpty || shopId == null) return;
              setDialogState(() {
                isApplyingCode = true;
                codeError = null;
              });
              final lookup = await cloudSync.fetchDiscountCode(code, shopId);
              if (!ctx.mounted) return;

              if (lookup.code == null) {
                setDialogState(() {
                  isApplyingCode = false;
                  codeError =
                      lookup.error == null
                          ? t.tr('discountCodeInvalid')
                          : cloudErrorText(t, lookup.error);
                });
                return;
              }
              if (!lookup.code!.isValid()) {
                setDialogState(() {
                  isApplyingCode = false;
                  codeError = t.tr(
                    DiscountCode.reasonKey(lookup.code!.invalidReason()),
                  );
                });
                return;
              }
              if (subtotal < lookup.code!.minAmount) {
                setDialogState(() {
                  isApplyingCode = false;
                  codeError = t
                      .tr('discountCodeMinAmount')
                      .replaceAll('{amount}', '${lookup.code!.minAmount}');
                });
                return;
              }
              setDialogState(() {
                appliedCode = lookup.code;
                isApplyingCode = false;
                discountCtrl.clear();
              });
            }

            final effectiveAmount =
                appliedCode != null
                    ? appliedCode!.calculateDiscount(subtotal).toDouble()
                    : (double.tryParse(discountCtrl.text.trim()) ?? 0);

            return AlertDialog(
              title: Text(t.tr('setDiscount')),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isOnline) ...[
                    if (appliedCode != null)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              t
                                  .tr('discountCodeApplied')
                                  .replaceAll('{code}', appliedCode!.code),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed:
                                () => setDialogState(() {
                                  appliedCode = null;
                                  codeCtrl.clear();
                                }),
                          ),
                        ],
                      )
                    else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: codeCtrl,
                              textCapitalization: TextCapitalization.characters,
                              decoration: InputDecoration(
                                labelText: t.tr('discountCode'),
                                errorText: codeError,
                              ),
                              onSubmitted: (_) => applyCode(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          isApplyingCode
                              ? const Padding(
                                padding: EdgeInsets.only(top: 12),
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                              : Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: TextButton(
                                  onPressed: applyCode,
                                  child: Text(t.tr('apply')),
                                ),
                              ),
                        ],
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (appliedCode == null && canTypeAmount)
                    TextField(
                      controller: discountCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: t.tr('discountAmount'),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    )
                  else if (appliedCode == null)
                    Text(
                      t.tr('discountAmountNeedsManager'),
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(t.tr('cancel')),
                ),
                FilledButton(
                  onPressed:
                      () => Navigator.pop(ctx, (
                        amount: effectiveAmount,
                        code: appliedCode,
                      )),
                  child: Text(t.tr('confirm')),
                ),
              ],
            );
          },
        );
      },
    );

    if (result == null) return;
    if (!mounted) return;
    setState(() {
      _discountAmount = result.amount < 0 ? 0 : result.amount;
      _appliedDiscountCode = result.code;
    });
    CaveToast.show(context, t.tr('discountSaved'));
  }

  Future<void> _cancelSaleShortcut() async {
    if (_splitRest != null) return;
    final cart = ref.read(cartProvider);
    if (cart.isEmpty) {
      _searchCtrl.clear();
      _searchFieldFocus.requestFocus();
      setState(() {});
      return;
    }

    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('cancelCurrentOrder')),
            content: Text(t.tr('cancelOrderWarning')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('no')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('yes')),
              ),
            ],
          ),
    );

    if (confirmed == true && mounted) {
      ref.read(cartProvider.notifier).clear();
      setState(() {
        _discountAmount = 0;
        _taxAmount = 0;
        _appliedDiscountCode = null;
      });
    }
  }

  Future<void> _addFromSearchInput() async {
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) return;

    final productService = ref.read(productServiceProvider);
    ScannedProductMatch? match = await productService.findByScannedCode(query);

    if (match == null) {
      final products = ref.read(productListProvider).valueOrNull;
      if (products != null && products.isNotEmpty) {
        final q = query.toLowerCase();
        final candidates = products.where(
          (p) =>
              matchesSearch(q, [p.name]) ||
              p.sku.toLowerCase() == q ||
              p.barcode.toLowerCase() == q,
        );
        if (candidates.isNotEmpty) {
          match = ScannedProductMatch(product: candidates.first);
        }
      }
    }

    if (!mounted) return;

    if (match != null) {
      final validateStock =
          ref.read(stockValidationEnabledProvider).value ?? true;
      final added = await _addCartProduct(
        match.product,
        qty: match.decodedWeightKg ?? 1,
        validateStock: validateStock,
      );
      if (!mounted) return;
      if (added == true) {
        _searchCtrl.clear();
        _searchFieldFocus.requestFocus();
        setState(() {});
      } else {
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('insufficientStock'),
        );
      }
    } else {
      CaveToast.show(
        context,
        '${AppLocalizations.of(context).tr('productNotFound')}: $query',
      );
    }
  }

  /// Cart-row quantity display: a weight-based item shows its decoded/edited
  /// weight to 3 decimals with its unit (e.g. "0.348 kg"); a fixed-price
  /// item shows a plain whole number, same as before qty became a double.
  String _formatCartQty(CartItem item) {
    if (item.product.isWeightBased) {
      final unit = item.product.unit ?? 'kg';
      return '${item.qty.toStringAsFixed(3)} $unit';
    }
    return item.qty.toStringAsFixed(item.qty % 1 == 0 ? 0 : 2);
  }

  /// Manual correction for a weight-based cart line - the scale's decoded
  /// weight is usually right, but this lets the cashier fix a bad scan
  /// (e.g. the scale barcode misread) without rescanning.
  /// Which currency the cart, totals and checkout dialog are shown in. Only
  /// changes how amounts are displayed; sales are still recorded in the
  /// base currency. Choosing the base currency clears the preference.
  Future<void> _setDisplayCurrency(String code, String baseCurrency) async {
    await ref
        .read(preferencesServiceProvider)
        .setString('pos_display_currency', code == baseCurrency ? '' : code);
    ref.invalidate(posDisplayCurrencyProvider);
  }

  /// Type-to-search customer picker; "Walk-in" is the empty choice.
  Widget _customerPicker(List<CustomerEntity> customers, AppLocalizations t) {
    return DropdownMenu<int?>(
      key: ValueKey(_selectedCustomerId),
      initialSelection: _selectedCustomerId,
      label: Text(t.tr('selectCustomer')),
      expandedInsets: EdgeInsets.zero,
      enableFilter: true,
      requestFocusOnTap: true,
      menuHeight: 320,
      dropdownMenuEntries: [
        DropdownMenuEntry(value: null, label: t.tr('walkIn')),
        for (final c in customers)
          DropdownMenuEntry(
            value: c.id,
            label: c.name,
            labelWidget: Text(
              c.phone == null || c.phone!.isEmpty
                  ? c.name
                  : '${c.name}  \u2066${c.phone}\u2069',
            ),
          ),
      ],
      onSelected: _selectCustomer,
    );
  }

  /// The selected customer's stamps, when the shop has loyalty on.
  Future<void> _loadCard(int? customerId) async {
    final settings = await LoyaltySettings.load();
    final customers = ref.read(customerListProvider).valueOrNull ?? const [];
    final phone = customers.where((c) => c.id == customerId).firstOrNull?.phone;
    final card =
        customerId == null || !settings.enabled
            ? null
            : await LoyaltyCache.forPhone(phone);
    if (!mounted || customerId != _selectedCustomerId) return;
    setState(() {
      _loyalty = settings;
      _card = card;
      _useReward = false;
    });
  }

  bool get _rewardReady =>
      _card != null &&
      ref.read(premiumFeatureAvailableProvider('LOYALTY')) &&
      _loyalty.enabled &&
      _card!.stamps >= _loyalty.stampsRequired;

  Widget _loyaltyTile(AppLocalizations t) {
    final card = _card;
    if (card == null ||
        !_loyalty.enabled ||
        !ref.watch(premiumFeatureAvailableProvider('LOYALTY'))) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final reward = _loyalty.reward(arabic: t.locale.languageCode == 'ar');
    final inCard = card.stamps % _loyalty.stampsRequired;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color:
              _rewardReady
                  ? CaveStatus.success.withValues(alpha: 0.14)
                  : cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(
              _rewardReady ? Icons.card_giftcard : Icons.loyalty,
              size: 20,
              color: _rewardReady ? CaveStatus.success : cs.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _rewardReady
                    ? (reward.isEmpty
                        ? t.tr('loyaltyRewardReady')
                        : t
                            .tr('loyaltyRewardReadyNamed')
                            .replaceAll('{reward}', reward))
                    : t
                        .tr('loyaltyStamps')
                        .replaceAll('{stamps}', '$inCard')
                        .replaceAll('{required}', '${_loyalty.stampsRequired}'),
              ),
            ),
            if (_rewardReady) ...[
              Text(t.tr('loyaltyUseReward')),
              Switch(
                value: _useReward,
                onChanged: (v) => setState(() => _useReward = v),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _selectCustomer(int? id) {
    _loadCard(id);
    setState(() {
      _selectedCustomerId = id;
      _card = null;
      _useReward = false;
      if (id == null && _paymentMethod == 'due') {
        _paymentMethod = 'cash';
        CaveToast.show(
          context,
          AppLocalizations.of(context).tr('guestDueNotAllowed'),
        );
      }
    });
  }

  /// Opens the regular customer form without leaving the sale, then selects
  /// the new customer so checkout can continue straight away.
  Future<void> _addCustomerFromPos() async {
    final id = await Navigator.of(context).pushNamed(Routes.customerForm);
    ref.invalidate(localCustomerDataProvider);
    if (!mounted || id is! int) return;
    _selectCustomer(id);
  }

  Future<void> _editWeightQty(CartItem item) async {
    if (_splitRest != null) return;
    final t = AppLocalizations.of(context);
    final unit = item.product.unit ?? 'kg';
    final ctrl = TextEditingController(text: item.qty.toStringAsFixed(3));

    final result = await showDialog<double?>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('editQuantity')),
            content: TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '${t.tr('quantityInUnit')} ($unit)',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed:
                    () => Navigator.pop(ctx, double.tryParse(ctrl.text.trim())),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );

    if (result == null ||
        result <= 0 ||
        !mounted ||
        _checkoutBusy ||
        _splitRest != null) {
      return;
    }
    final validateStock =
        ref.read(stockValidationEnabledProvider).value ?? true;
    ref
        .read(cartProvider.notifier)
        .updateQty(
          item.product.id,
          result,
          kitchenLineId: item.kitchenLineId,
          maxQty: validateStock ? item.product.stockQty : null,
        );
  }

  // ---- Customer display: what the customer sees on the second screen.

  List<CartItem> _cdPrevCart = const [];
  int? _cdChanged;

  bool get _cdOn {
    if (!ref.read(customerDisplayAvailableProvider)) return false;
    final settings = ref.read(customerDisplaySettingsProvider);
    return settings.enabled || settings.tabletEnabled;
  }

  DisplaySnapshotBuilder _cdBuilder(String Function(double) money) =>
      DisplaySnapshotBuilder(
        money: money,
        showCustomerName:
            ref.read(customerDisplaySettingsProvider).showCustomerName,
      );

  String? _cdCustomerName() {
    final id = _selectedCustomerId;
    if (id == null) return null;
    return (ref.read(customerListProvider).valueOrNull ??
            const <CustomerEntity>[])
        .where((c) => c.id == id)
        .firstOrNull
        ?.name;
  }

  static bool _sameCart(List<CartItem> a, List<CartItem> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].product.id != b[i].product.id ||
          a[i].qty != b[i].qty ||
          a[i].unitPrice != b[i].unitPrice ||
          a[i].discount != b[i].discount ||
          a[i].note != b[i].note) {
        return false;
      }
    }
    return true;
  }

  DisplaySnapshot _cdBill({
    required List<CartItem> cart,
    required double subtotal,
    required double serviceCharge,
    required double total,
    required String Function(double) money,
  }) => _cdBuilder(money).selling(
    cart: cart,
    subtotal: subtotal,
    discount: _discountAmount,
    tax: _taxAmount,
    serviceCharge: serviceCharge,
    total: total,
    changed: _cdChanged,
    customerName: _cdCustomerName(),
  );

  /// Called on every rebuild of the till: tells the display about the bill.
  void _publishToCustomerDisplay({
    required List<CartItem> cart,
    required double subtotal,
    required double serviceCharge,
    required double total,
    required String Function(double) money,
  }) {
    if (!_cdOn) return;
    if (!_sameCart(_cdPrevCart, cart)) {
      _cdChanged = DisplaySnapshotBuilder.changedIndex(_cdPrevCart, cart);
      _cdPrevCart = cart;
    }
    final bill = _cdBill(
      cart: cart,
      subtotal: subtotal,
      serviceCharge: serviceCharge,
      total: total,
      money: money,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(customerDisplayFlowProvider).selling(bill);
    });
  }

  static DisplayPayment _cdPayment(String method) => switch (method) {
    'card' => DisplayPayment.card,
    'whish' => DisplayPayment.whish,
    'due' => DisplayPayment.due,
    'mixed' => DisplayPayment.mixed,
    _ => DisplayPayment.cash,
  };

  Future<void> _checkout() async {
    final lease = ref.read(tableCheckoutBusyProvider.notifier);
    if (lease.state || _checkoutBusy) return;
    lease.state = true;
    try {
      await _checkoutFlight.run(_completeCheckout);
    } finally {
      if (lease.mounted) lease.state = false;
      if (mounted && _ingredientLocked) {
        await _checkIngredientRecovery();
      }
    }
  }

  Future<void> _completeCheckout() async {
    final checkoutMethod = _paymentMethod;
    // Recovery is independent of new-sale activation, before any table write.
    await _checkIngredientRecovery(allowDuringCheckout: true);
    if (!mounted || _ingredientLocked) return;
    if (!_tableReady || _leavingTable || _sendingKitchen) return;
    if (widget.table != null) {
      try {
        _ensureKitchenCartIds();
      } catch (_) {
        return;
      }
    }
    if (widget.table != null && (!await _flushCurrentTable() || !mounted)) {
      return;
    }
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final shiftEnabled = ref.read(shiftFeatureEnabledProvider).value ?? false;

    var cart = ref.read(cartProvider);
    if (cart.isEmpty) return;

    final user = ref.read(currentUserProvider);
    if (user == null || !roleCan(user.role, Permission.sell)) return;
    final checkoutCustomerId = _selectedCustomerId;
    final checkoutDiscountAmount = _discountAmount;
    final checkoutTaxAmount = _taxAmount;
    bool checkoutContextCurrent() =>
        mounted &&
        identical(user, ref.read(currentUserProvider)) &&
        roleCan(user.role, Permission.sell) &&
        _paymentMethod == checkoutMethod &&
        _selectedCustomerId == checkoutCustomerId &&
        _discountAmount == checkoutDiscountAmount &&
        _taxAmount == checkoutTaxAmount &&
        identical(cart, ref.read(cartProvider));
    if (widget.table != null && !await _kitchenBeforePayment()) return;
    cart = ref.read(cartProvider);
    if (cart.isEmpty) return;
    if (!checkoutContextCurrent()) return;

    if (shiftEnabled) {
      final activeShift = ref.read(activeShiftProvider).value;
      if (activeShift == null) {
        CaveToast.showOn(messenger, t.tr('shiftOpenRequired'));
        return;
      }
    }

    WhishSettings? checkoutWhish;
    if (checkoutMethod == 'whish') {
      try {
        checkoutWhish = await ref.read(whishSettingsProvider.future);
        if (checkoutWhish?.usableAtTill != true) {
          throw StateError('WHISH_UNAVAILABLE');
        }
      } catch (_) {
        if (mounted && identical(user, ref.read(currentUserProvider))) {
          CaveToast.showOn(
            messenger,
            ingredientText(
              context,
              'Whish is unavailable. Check its settings or explicitly choose another payment method. No payment was started.',
              'ويش غير متاح. تحقق من إعداداته أو اختر وسيلة دفع أخرى بنفسك. لم يبدأ أي دفع.',
            ),
          );
        }
        return;
      }
      if (!checkoutContextCurrent()) return;
    }

    if (checkoutMethod == 'due' && checkoutCustomerId == null) {
      CaveToast.showOn(messenger, t.tr('guestDueNotAllowed'));
      return;
    }

    late final List<CurrencyEntity> currencies;
    late final ShopProfile shopProfile;
    String? selectedDisplayCurrency;
    try {
      // Pricing and payment share one fully loaded immutable currency context.
      currencies = List<CurrencyEntity>.unmodifiable(
        await ref.read(currencyListProvider.future),
      );
      if (!checkoutContextCurrent()) return;
      shopProfile = await ref.read(shopProfileProvider.future);
      if (!checkoutContextCurrent()) return;
      if (checkoutMethod != 'due') {
        selectedDisplayCurrency = await ref.read(
          posDisplayCurrencyProvider.future,
        );
      }
    } catch (_) {
      if (mounted) {
        CaveToast.showOn(messenger, t.tr('cashTenderCurrencyUnavailable'));
      }
      return;
    }
    if (!checkoutContextCurrent()) return;

    final subtotal = ref.read(cartProvider.notifier).subtotal;
    final serviceCharge = _serviceChargeFor(subtotal);
    final total = ref
        .read(cartProvider.notifier)
        .total(
          subtotal: subtotal,
          discount: _discountAmount,
          tax: _taxAmount,
          serviceCharge: serviceCharge,
        );
    if (!mounted) return;
    if (_ingredientEnabled &&
        (!['cash', 'card', 'due', 'whish'].contains(checkoutMethod) ||
            !identical(user, ref.read(currentUserProvider)))) {
      CaveToast.showOn(
        messenger,
        ingredientText(
          context,
          'This qualification path supports cash, manually confirmed card or Whish, or unpaid due with the original operator.',
          'يدعم مسار الاختبار النقد والبطاقة أو ويش المؤكدين يدوياً والآجل مع المستخدم الأصلي.',
        ),
      );
      return;
    }
    final baseCurrency = shopProfile.baseCurrency;
    late final List<CurrencyEntity> activeCurrencies;
    late final String paymentCurrency;
    String? whishAmountText;
    try {
      if (checkoutMethod == 'due') {
        // No physical collection or optional display-FX dependency for credit.
        activeCurrencies = const [];
        paymentCurrency = baseCurrency;
        final base =
            currencies
                .where((currency) => currency.code == baseCurrency)
                .toList();
        if (base.length != 1 ||
            base.single.decimalPlaces < 0 ||
            base.single.decimalPlaces > 4) {
          throw ArgumentError('Credit currency unavailable');
        }
      } else {
        final rawActive = await ref
            .read(preferencesServiceProvider)
            .getString('cloud_active_currency_codes');
        if (!checkoutContextCurrent()) return;
        activeCurrencies = List<CurrencyEntity>.unmodifiable(
          activeCurrenciesFromSettings(currencies, rawActive),
        );
        if (selectedDisplayCurrency != null) {
          paymentCurrency = selectedDisplayCurrency;
          if (!activeCurrencies.any(
            (currency) => currency.code == paymentCurrency,
          )) {
            throw ArgumentError('Selected physical currency is not available');
          }
        } else {
          // Choose an actual offered currency when no effective preference exists.
          // An inactive base remains accounting metadata, never a picker option.
          final preferred =
              activeCurrencies
                  .where((currency) => currency.code == baseCurrency)
                  .firstOrNull ??
              activeCurrencies.firstOrNull;
          if (preferred == null) {
            throw ArgumentError('No offered physical currency');
          }
          paymentCurrency = preferred.code;
        }

        final quote = physicalPaymentQuote(
          totalInBase: total,
          baseCurrency: baseCurrency,
          paymentCurrency: paymentCurrency,
          currencies: currencies,
        );
        if (checkoutMethod == 'whish') {
          whishAmountText = formatMoney(
            quote,
            requireCashCurrency(paymentCurrency, currencies),
          );
        }
      }
    } on ArgumentError {
      if (mounted) {
        CaveToast.showOn(messenger, t.tr('cashTenderCurrencyUnavailable'));
      }
      return;
    }
    if (!checkoutContextCurrent()) return;

    OfferedPaymentSnapshot? offeredPayment;
    if (_ingredientEnabled) {
      try {
        final allowed = [...activeCurrencies];
        if (!allowed.any((c) => c.code == baseCurrency)) {
          final base = currencyByCode(currencies, baseCurrency);
          if (base == null) throw StateError('BASE_CURRENCY_UNAVAILABLE');
          allowed.add(base);
        }
        String? qr;
        if (checkoutMethod == 'whish' && checkoutWhish!.hasQrFile) {
          final file = File(checkoutWhish.qrLocalPath!);
          if (await file.length() > 2 * 1024 * 1024) {
            throw StateError('QR_TOO_LARGE');
          }
          qr = base64Encode(await file.readAsBytes());
        }
        offeredPayment = OfferedPaymentSnapshot(
          baseCurrency: baseCurrency,
          displayCurrency: paymentCurrency,
          method: checkoutMethod,
          totalBase: total,
          currencies: allowed,
          whishPhone: checkoutMethod == 'whish' ? checkoutWhish!.phone : null,
          whishQrBase64: qr,
        );
      } catch (_) {
        if (mounted) {
          CaveToast.showOn(
            messenger,
            ingredientText(
              context,
              'Payment currency or recipient could not be verified. No payment was started.',
              'تعذر التحقق من عملة الدفع أو المستلم. لم يبدأ أي دفع.',
            ),
          );
        }
        return;
      }
      if (!checkoutContextCurrent()) return;
    }

    double paidAmount = total;
    if (checkoutMethod == 'due') paidAmount = 0;

    final frozenPrecision = ref.read(cartProvider.notifier).precision.places;
    final frozenGeneration =
        widget.table == null ? null : _tabs.generation(widget.table!);
    final frozenExpected =
        widget.table == null
            ? null
            : List<CartItem>.unmodifiable(_wholeTableBill(cart));
    final frozenRemaining =
        widget.table == null
            ? null
            : List<CartItem>.unmodifiable(_splitRest ?? const []);
    // Freeze all mutable screen fields before asking for payment.
    final frozenCustomer = checkoutCustomerId,
        frozenDiscount = _discountAmount,
        frozenTax = _taxAmount;
    final frozenReward = _useReward && _rewardReady;
    final IngredientLoyaltyContext? frozenLoyalty;
    if (_ingredientEnabled) {
      final eligible =
          frozenCustomer != null &&
          ref.read(premiumFeatureAvailableProvider('LOYALTY'));
      final phone =
          (ref.read(customerListProvider).valueOrNull ??
                  const <CustomerEntity>[])
              .where((c) => c.id == frozenCustomer)
              .firstOrNull
              ?.phone;
      final settings = await LoyaltyCache.settings();
      if (!mounted || !identical(user, ref.read(currentUserProvider))) {
        return;
      }
      frozenLoyalty = IngredientLoyaltyContext.fromCheckout(
        customerId: frozenCustomer,
        phone: phone,
        eligible: eligible,
        settings: settings,
      );
    } else {
      frozenLoyalty = null;
    }

    final frozenServicePercent =
        serviceCharge > 0 ? _serviceChargePercent : 0.0;
    Map<int, String>? ingredientRecipes;
    Map<int, OrderStockSelection>? ingredientSources;
    if (_ingredientEnabled) {
      try {
        ingredientSources = await ref
            .read(ingredientCashierAdapterProvider)
            .resolveStockSources(cart.map((i) => i.product.id).toSet());
      } catch (_) {
        if (mounted && identical(user, ref.read(currentUserProvider))) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                Localizations.localeOf(context).languageCode == 'ar'
                    ? 'تعذر التحقق من إعداد المخزون. لم يتم بدء الدفع.'
                    : 'Unable to verify stock configuration. Payment has not started.',
              ),
            ),
          );
        }
        return;
      }
      if (!checkoutContextCurrent()) return;
      final pinned = {
        for (final e in ingredientSources.entries)
          if (e.value.source == OrderStockSource.recipe)
            e.key: e.value.recipeVersionId!,
      };
      if (pinned.isEmpty) {
        ingredientRecipes = <int, String>{};
      } else {
        if (!mounted) return;
        ingredientRecipes = await showDialog<Map<int, String>>(
          context: context,
          builder:
              (_) => ProviderScope(
                overrides: [
                  ingredientCheckoutUiAdapterProvider.overrideWithValue(
                    _ingredientBridge,
                  ),
                ],
                child: IngredientRecipeSelectionDialog(
                  products:
                      cart
                          .where((i) => pinned.containsKey(i.product.id))
                          .map((i) => i.product)
                          .toList(),
                  pinnedRecipes: pinned,
                ),
              ),
        );
      }
      if (ingredientRecipes == null ||
          ingredientRecipes.length != pinned.length ||
          pinned.entries.any((e) => ingredientRecipes![e.key] != e.value) ||
          !mounted ||
          !identical(user, ref.read(currentUserProvider))) {
        return;
      }
    }
    String? ingredientJournalKey;
    if (ingredientRecipes != null) {
      try {
        if (widget.table != null &&
            _tabs.generation(widget.table!) != frozenGeneration) {
          throw TableSettlementConflict();
        }
        final basis = IngredientCheckoutPayload(
          items: cart,
          userId: user.id,
          customerId: frozenCustomer,
          discountAmount: frozenDiscount,
          taxAmount: frozenTax,
          paidAmount: 0,
          paymentMethod: checkoutMethod,
          currencyCode: baseCurrency,
          exchangeRate: 1,
          decimalPlaces: frozenPrecision,
          loyaltyRedeemed: frozenReward,
          loyaltyContext: frozenLoyalty,
          offeredPayment: offeredPayment,
          tableNumber: widget.table,
          expectedTableItems: frozenExpected,
          tableRemainingItems: frozenRemaining,
          serviceCharge: serviceCharge,
          serviceChargePercent: frozenServicePercent,
          ingredientRecipeVersions: const {},
          stockSources: ingredientSources,
        );
        final entry = await ref
            .read(ingredientCashierAdapterProvider)
            .beginTender(basis);
        ingredientJournalKey = entry.requestKey;
        if (!checkoutContextCurrent()) return;
        setState(() => _ingredientBlocked = true);
      } catch (_) {
        if (mounted) await _checkIngredientRecovery(allowDuringCheckout: true);
        return; // Existing or ambiguous intent never authorizes a new collection.
      }
    }
    // The customer screen: what they are paying, until the sale is done or
    // cancelled.
    String payMoney(double amount) => displayMoney(
      amount: amount,
      baseCode: baseCurrency,
      displayCode: paymentCurrency,
      currencies: offeredPayment?.currencies ?? currencies,
    );
    String lineMoney(MoneyLine l) => formatMoney(
      l.amount,
      currencyByCode(activeCurrencies, l.currencyCode),
      code: l.currencyCode,
    );
    String joinLines(List<MoneyLine> lines) =>
        lines.where((l) => l.amount > 0).map(lineMoney).join(' + ');
    final displayFlow = _cdOn ? ref.read(customerDisplayFlowProvider) : null;
    final displayBuilder = displayFlow == null ? null : _cdBuilder(payMoney);
    final displayBill =
        displayFlow == null
            ? null
            : _cdBuilder(payMoney).selling(
              cart: cart,
              subtotal: subtotal,
              discount: _discountAmount,
              tax: _taxAmount,
              serviceCharge: serviceCharge,
              total: total,
              customerName: _cdCustomerName(),
            );
    final displayWhish = checkoutWhish;
    if (!checkoutContextCurrent()) return;
    DisplaySnapshot paying({String? tendered, String? change}) =>
        displayBuilder!.paying(
          displayBill!,
          payment: _cdPayment(checkoutMethod),
          totalText: payMoney(total),
          tenderedText: tendered,
          changeText: change,
          whishQrPath:
              offeredPayment == null &&
                      displayWhish != null &&
                      displayWhish.hasQrFile
                  ? displayWhish.qrLocalPath
                  : null,
          whishQrBase64: offeredPayment?.whishQrBase64,
          whishPhone:
              offeredPayment != null
                  ? offeredPayment.whishPhone
                  : displayWhish != null && displayWhish.phone.trim().isNotEmpty
                  ? displayWhish.phone.trim()
                  : null,
          customerName: _cdCustomerName(),
        );
    void backToBill() {
      if (displayFlow != null && displayBill != null) {
        displayFlow.cancelPaying(displayBill);
      }
    }

    if (displayFlow != null && checkoutMethod != 'due') {
      displayFlow.paying(paying());
    }

    List<MoneyLine> tenderLines = const [];
    List<MoneyLine> changeLines = const [];
    String effectivePaymentMethod = checkoutMethod;

    final ingredientUncertainty =
        ingredientRecipes == null
            ? null
            : ref.read(ingredientCashierUncertainProvider.notifier);
    if (checkoutMethod == 'cash') {
      // Mixed-currency tender only makes sense for cash - a card charges
      // one currency and there's no "change" to hand back.
      if (!mounted) return;
      final tenderResult = await showCashTenderDialog(
        context: context,
        totalInBase: total,
        baseCurrency: baseCurrency,
        defaultCurrency: paymentCurrency,
        currencies: activeCurrencies,
        baseCurrencyDefinition: requireCashCurrency(
          baseCurrency,
          offeredPayment?.currencies ?? currencies,
        ),
        onPreview:
            displayFlow == null
                ? null
                : (tenders, change) => displayFlow.paying(
                  paying(
                    tendered: joinLines(tenders),
                    change: joinLines(change),
                  ),
                ),
      );
      if (tenderResult == null) {
        backToBill();
        if (ingredientJournalKey != null && mounted) {
          await _checkIngredientRecovery(allowDuringCheckout: true);
        }
        return; // No inference that cash was not collected.
      }
      // Cash acceptance is already an ambiguous external outcome even if a
      // session/table guard or disposal prevents the subsequent durable prepare.
      // Capture the notifier before the dialog so a disposed route cannot lose it.
      ingredientUncertainty?.state = true;
      if (!checkoutContextCurrent()) return;
      paidAmount = tenderResult.paidAmountInBase;
      tenderLines = tenderResult.tenders;
      changeLines = tenderResult.change;
      if (isMixedCurrencyTender(tenderLines, changeLines)) {
        effectivePaymentMethod = 'mixed';
      }
    } else if (_ingredientEnabled && checkoutMethod == 'due') {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(
                ingredientText(
                  ctx,
                  'Confirm unpaid credit sale',
                  'تأكيد بيع آجل غير مدفوع',
                ),
              ),
              content: Text(
                ingredientText(
                  ctx,
                  'No money is collected. Record this amount as owed by the selected customer.',
                  'لا يتم تحصيل أي مبلغ. سجّل المبلغ كدين على العميل المحدد.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ingredientText(ctx, 'Cancel', 'إلغاء')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    ingredientText(
                      ctx,
                      'Confirm due sale',
                      'تأكيد البيع الآجل',
                    ),
                  ),
                ),
              ],
            ),
      );
      if (confirmed != true || !mounted) {
        if (mounted) await _checkIngredientRecovery(allowDuringCheckout: true);
        return;
      }
      paidAmount = 0;
    } else if (checkoutMethod == 'whish') {
      // The customer pays the shop's Whish (QR or number); the cashier
      // completes the sale once it shows in the shop's Whish app.
      final whish = checkoutWhish!;
      if (!mounted ||
          (ingredientJournalKey != null &&
              !identical(user, ref.read(currentUserProvider)))) {
        return;
      }
      final received = await showWhishTillDialog(
        context: context,
        settings:
            offeredPayment == null
                ? whish
                : WhishSettings(
                  enabled: true,
                  phone: offeredPayment.whishPhone ?? '',
                ),
        frozenRecipient: offeredPayment != null,
        frozenQrBytes:
            offeredPayment?.whishQrBase64 == null
                ? null
                : base64Decode(offeredPayment!.whishQrBase64!),
        amountText: whishAmountText!,
      );
      if (!received || !mounted) {
        if (mounted && ingredientJournalKey != null) {
          await _checkIngredientRecovery(allowDuringCheckout: true);
        } else if (mounted) {
          backToBill();
        }
        return;
      }
      // The durable intent remains unresolved until this observation commits.
      if (ingredientJournalKey != null &&
          !identical(user, ref.read(currentUserProvider))) {
        return;
      }
      paidAmount = total;
    } else if (checkoutMethod == 'due') {
      paidAmount = 0;
    } else {
      if (!mounted) return;
      final result = await showCardPaymentDialog(
        context: context,
        totalInBase: total,
        baseCurrency: baseCurrency,
        paymentCurrency: paymentCurrency,
        currencies: offeredPayment?.currencies ?? currencies,
        title:
            _ingredientEnabled
                ? ingredientText(
                  context,
                  'Record confirmed card payment',
                  'تسجيل دفع بطاقة مؤكد',
                )
                : null,
        guidance:
            _ingredientEnabled
                ? ingredientText(
                  context,
                  'Confirm only after checking the original terminal transaction. This app does not charge the card. Cancel leaves the outcome unresolved.',
                  'أكد بعد مراجعة العملية الأصلية على الجهاز. التطبيق لا يخصم من البطاقة. الإلغاء يبقي النتيجة غير محسومة.',
                )
                : null,
      );
      if (result == null) {
        backToBill();
        if (ingredientJournalKey != null && mounted) {
          await _checkIngredientRecovery(allowDuringCheckout: true);
        }
        return;
      }
      ingredientUncertainty?.state = true;
      if (!checkoutContextCurrent()) return;
      paidAmount = result.paidAmountInBase;
      if (offeredPayment != null) {
        tenderLines = [
          MoneyLine(
            currencyCode: paymentCurrency,
            amount: result.originalAmount,
          ),
        ];
      }
    }

    if (!checkoutContextCurrent()) return;
    late final OrderEntity sale;
    final table = widget.table;
    final settlementGeneration =
        ingredientRecipes != null
            ? frozenGeneration
            : (table == null ? null : _tabs.generation(table));
    final expectedTable =
        ingredientRecipes != null
            ? frozenExpected
            : (table == null ? null : _wholeTableBill(cart));
    final remainingTable =
        ingredientRecipes != null
            ? frozenRemaining
            : table == null
            ? null
            : List<CartItem>.unmodifiable(_splitRest ?? const []);
    final orderService = ref.read(orderServiceProvider);
    final cartState = ref.read(cartProvider.notifier);
    final tableState = ref.read(activeTableProvider.notifier);
    final splitState = ref.read(tableSplitRestProvider.notifier);
    final conflictState = ref.read(tableConflictProvider.notifier);
    _settlingTable = table != null;
    try {
      Future<OrderEntity> commitSale() async {
        if (!checkoutContextCurrent()) {
          throw StateError('CHECKOUT_CONTEXT_CHANGED');
        }
        if (table != null && _tabs.generation(table) != settlementGeneration) {
          throw TableSettlementConflict();
        }
        if (_ingredientEnabled &&
            (!mounted || !identical(user, ref.read(currentUserProvider)))) {
          throw StateError('CHECKOUT_ACTOR_CHANGED');
        }
        final committed =
            ingredientRecipes != null
                ? await (() async {
                  final adapter = ref.read(ingredientCashierAdapterProvider);
                  final draft = IngredientCheckoutPayload(
                    items: cart,
                    userId: user.id,
                    customerId: frozenCustomer,
                    discountAmount: frozenDiscount,
                    taxAmount: frozenTax,
                    paidAmount: paidAmount,
                    paymentMethod: effectivePaymentMethod,
                    currencyCode: baseCurrency,
                    exchangeRate: 1,
                    decimalPlaces: frozenPrecision,
                    tenderRows:
                        effectivePaymentMethod == 'due'
                            ? const []
                            : ['card', 'whish'].contains(effectivePaymentMethod)
                            ? [
                              OrderTenderEntity(
                                id: 0,
                                orderId: 0,
                                kind: 'tender',
                                currencyCode:
                                    offeredPayment?.displayCurrency ??
                                    baseCurrency,
                                amount:
                                    offeredPayment == null
                                        ? paidAmount
                                        : effectivePaymentMethod == 'whish'
                                        ? double.parse(
                                          offeredPayment.offeredTotal
                                              .toStringAsFixed(
                                                currencyByCode(
                                                  offeredPayment.currencies,
                                                  offeredPayment
                                                      .displayCurrency,
                                                )!.decimalPlaces,
                                              ),
                                        )
                                        : tenderLines.single.amount,
                                amountInBase:
                                    offeredPayment == null
                                        ? paidAmount
                                        : convertAmountStrict(
                                          amount:
                                              effectivePaymentMethod == 'whish'
                                                  ? double.parse(
                                                    offeredPayment.offeredTotal
                                                        .toStringAsFixed(
                                                          currencyByCode(
                                                            offeredPayment
                                                                .currencies,
                                                            offeredPayment
                                                                .displayCurrency,
                                                          )!.decimalPlaces,
                                                        ),
                                                  )
                                                  : tenderLines.single.amount,
                                          fromCode:
                                              offeredPayment.displayCurrency,
                                          toCode: baseCurrency,
                                          currencies: offeredPayment.currencies,
                                        ),
                              ),
                            ]
                            : buildTenderRows(
                              orderId: 0,
                              tenders: tenderLines,
                              change: changeLines,
                              currencies:
                                  offeredPayment?.currencies ?? currencies,
                              baseCurrencyCode: baseCurrency,
                            ),
                    loyaltyRedeemed: frozenReward,
                    loyaltyContext: frozenLoyalty,
                    offeredPayment: offeredPayment,
                    tableNumber: table,
                    expectedTableItems: expectedTable,
                    tableRemainingItems: remainingTable,
                    serviceCharge: serviceCharge,
                    serviceChargePercent: frozenServicePercent,
                    ingredientRecipeVersions: const {},
                    stockSources: ingredientSources,
                  );
                  // Persist before sale, and block all new cart writes until outcome is known.
                  ref.read(ingredientCashierUncertainProvider.notifier).state =
                      true;
                  setState(() => _ingredientBlocked = true);
                  final attempt = await adapter.recordTender(
                    expectedRequestKey: ingredientJournalKey!,
                    payload: draft,
                  );
                  return adapter.resume(expectedRequestKey: attempt.requestKey);
                })()
                : await orderService.createOrder(
                  items: cart,
                  userId: user.id,
                  customerId: checkoutCustomerId,
                  discountAmount: _discountAmount,
                  taxAmount: _taxAmount,
                  paidAmount: paidAmount,
                  paymentMethod: effectivePaymentMethod,
                  currencyCode: baseCurrency,
                  exchangeRate: 1.0,
                  tenderRows:
                      effectivePaymentMethod == 'due'
                          ? const []
                          : buildTenderRows(
                            orderId: 0,
                            tenders: tenderLines,
                            change: changeLines,
                            currencies:
                                offeredPayment?.currencies ?? currencies,
                            baseCurrencyCode: baseCurrency,
                          ),
                  loyaltyRedeemed: _useReward && _rewardReady,
                  tableNumber: widget.table,
                  expectedTableItems: expectedTable,
                  tableRemainingItems: remainingTable,
                  serviceCharge: serviceCharge,
                  serviceChargePercent:
                      serviceCharge > 0 ? _serviceChargePercent : 0,
                );
        // Durable table settlement is inside createOrder. Rotate the queue
        // generation before releasing its lock so old saves cannot reopen it.
        if (table != null) {
          _tabs.invalidatePendingWrites(table);
          if (tableState.mounted &&
              splitState.mounted &&
              cartState.mounted &&
              tableState.state == table) {
            splitState.state = null;
            cartState.replaceAll(remainingTable!);
          }
        }
        return committed;
      }

      sale =
          table == null
              ? await commitSale()
              : await _tabs.exclusive(table, commitSale);
    } on TableSettlementConflict {
      if (conflictState.mounted) conflictState.state = true;
      if (mounted) {
        setState(() {
          _tableReady = false;
          _tableLoadFailed = true;
        });
      }
      backToBill();
      if (mounted) CaveToast.showOn(messenger, t.tr('tableChanged'));
      return;
    } on ArgumentError {
      backToBill();
      if (mounted) {
        CaveToast.showOn(messenger, t.tr('invalidOrderAmounts'));
      }
      return;
    } catch (_) {
      if (ingredientRecipes != null) {
        if (table != null) {
          _tabs.invalidatePendingWrites(table);
          if (conflictState.mounted) conflictState.state = true;
        }
        if (mounted) {
          setState(() {
            _ingredientBlocked = true;
            _tableReady = false;
          });
          unawaited(_checkIngredientRecovery());
        }
        return;
      }
      if (table == null) rethrow;
      // Never re-save a possibly settled snapshot after an ambiguous storage
      // or post-commit UI failure. Reload the authoritative table first.
      if (conflictState.mounted) conflictState.state = true;
      if (mounted) {
        setState(() {
          _tableReady = false;
          _tableLoadFailed = true;
        });
        CaveToast.showOn(messenger, t.tr('tableCheckoutReview'));
      }
      return;
    } finally {
      _settlingTable = false;
    }
    if (!mounted) return;
    if (ingredientRecipes != null) {
      // Qualification path: no implicit printing or remote/loyalty side effects.
      // Journal remains active even after sale acknowledgement. Fresh success
      // also requires explicit receipt/cart review; never unlock automatically.
      ref
          .read(ingredientCashierReviewProvider.notifier)
          .state = IngredientCheckoutRecovery(
        requestKey: ingredientJournalKey!,
        userId: user.id,
        amount: sale.totalAmount.toString(),
        currencyCode: sale.currencyCode,
        itemsSummary: cart.map((i) => i.product.name).join(', '),
        tableNumber: table,
      );
      setState(() => _ingredientBlocked = true);
      await _checkIngredientRecovery(allowDuringCheckout: true);
      CaveToast.showOn(messenger, '${t.tr('receipt')}: ${sale.receiptNumber}');
      return;
    }

    // Best-effort, matching CloudSyncService's own stance elsewhere: never
    // blocks or undoes an already-completed sale if this fails.
    if (_appliedDiscountCode != null) {
      ref
          .read(cloudSyncServiceProvider)
          .incrementDiscountCodeUsage(
            _appliedDiscountCode!.id,
            _appliedDiscountCode!.usageCount + 1,
          );
    }

    // The customer's card after this sale (kept on this computer until the
    // next sync brings the cloud's count), for the WhatsApp receipt.
    final customerPhone =
        (ref.read(customerListProvider).valueOrNull ?? const <CustomerEntity>[])
            .where((c) => c.id == sale.customerId)
            .firstOrNull
            ?.phone;
    final cardAfter =
        sale.customerId == null ||
                !ref.read(premiumFeatureAvailableProvider('LOYALTY'))
            ? null
            : await LoyaltyCache.recordSale(
              phone: customerPhone,
              total: sale.totalAmount,
              redeemed: sale.loyaltyRedeemed,
            );
    if (!mounted) return;

    if (table == null) ref.read(cartProvider.notifier).clear();
    if (displayFlow != null) {
      // Thank the customer: the change, the receipt number, loyalty points and,
      // when the sale will reach the cloud, a QR code to rate the visit.
      String? points;
      final required = _loyalty.stampsRequired;
      if (cardAfter != null && _loyalty.enabled && required > 0) {
        points = '${cardAfter.stamps % required}/$required';
      }
      String? review;
      if (ref.read(cloudSyncEnabledProvider).valueOrNull == true) {
        review = await ReviewLink.linkForSale(
          sale.id,
          sale.createdAt,
          savedId: sale.cloudId,
        );
      }
      displayFlow.thanks(
        displayBuilder!.thanks(
          changeText: changeLines.isEmpty ? null : joinLines(changeLines),
          receiptNumber: sale.receiptNumber,
          pointsText: points,
          reviewUrl: review,
        ),
      );
    }
    setState(() {
      _discountAmount = 0;
      _taxAmount = 0;
      _selectedCustomerId = null;
      _card = null;
      _useReward = false;
      _paymentMethod = 'cash';
      _appliedDiscountCode = null;
    });

    // Print receipt — use the entity returned by createOrder directly,
    // no second DB round-trip needed.
    final receiptActor = user;
    bool receiptAuthorized() =>
        mounted &&
        receiptActor.id == sale.userId &&
        identical(receiptActor, ref.read(currentUserProvider));
    final items = await ref.read(orderServiceProvider).getItems(sale.id);
    final saleTenders = await ref
        .read(orderServiceProvider)
        .getTenders(sale.id);
    final shop = shopProfile;
    if (!mounted) return;
    {
      setState(() => _isCheckoutPrinting = true);
      final printService = ref.read(printServiceProvider);
      try {
        final selection = await ref.read(
          receiptPrinterSelectionProvider.future,
        );
        if (mounted && receiptAuthorized()) {
          final result = await printService.printReceiptResult(
            sale: sale,
            items: items,
            shop: shop,
            tenders: saleTenders,
            receiptTexts: localizedReceiptTexts(context),
            preferredPrinterName: selection.name,
            preferredPrinterId: selection.id,
            authorizeOutput: receiptAuthorized,
          );
          if (mounted && receiptAuthorized()) {
            CaveToast.show(
              context,
              result.messageFor(
                Localizations.localeOf(context).languageCode == 'ar',
              ),
            );
            if (result.hasExport) {
              await showGeneratedReceiptDialog(
                context,
                pdfPath: result.pdfPath,
                imagePath: result.imagePath,
              );
            }
          }
        }
      } catch (_) {
        if (mounted && receiptAuthorized()) {
          CaveToast.show(
            context,
            ingredientText(
              context,
              'Sale saved. Receipt status unavailable; check the printer before any manual reprint.',
              'حفظ البيع. حالة الإيصال غير متاحة؛ افحص الطابعة قبل أي إعادة طباعة يدوية.',
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isCheckoutPrinting = false);
        }
      }
    }

    ref.invalidate(productListProvider);
    ref.invalidate(localOrderDataProvider);
    ref.invalidate(dueOrdersProvider);

    // Fire-and-forget cloud sync push (no await — never blocks checkout UX)
    unawaited(
      ref
          .read(cloudSyncServiceProvider)
          .pushOrderToCloud(sale, items, saleTenders)
          .then((_) {
            ref.invalidate(cloudSyncSyncStatusProvider);
            ref.invalidate(cloudSyncPendingCountProvider);
          }),
    );
    // The server commits cloud stock together with the order.

    if (mounted) {
      final t = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t.tr('orderCompleted')),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: t.tr('waReceiptAction'),
            onPressed:
                () => sendReceiptOnWhatsApp(
                  context,
                  ref,
                  sale: sale,
                  items: items,
                  tenders: saleTenders,
                  phone: customerPhone,
                  card: cardAfter,
                ),
          ),
        ),
      );
    }
  }

  Future<void> _openShift() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;

    final t = AppLocalizations.of(context);
    final baseCurrency =
        (await ref.read(shopServiceProvider).getProfile()).baseCurrency;
    if (!mounted) return;
    final openingCtrl = TextEditingController(text: '0');
    final opening = await showDialog<double?>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('openShift')),
            content: TextField(
              controller: openingCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: '${t.tr('openingCash')} ($baseCurrency)',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed:
                    () => Navigator.pop(
                      ctx,
                      double.tryParse(openingCtrl.text.trim()) ?? 0,
                    ),
                child: Text(t.tr('confirm')),
              ),
            ],
          ),
    );
    if (opening == null) return;

    setState(() => _isShiftWorking = true);
    try {
      await ref
          .read(shiftServiceProvider)
          .openShift(userId: user.id, openingCash: opening);
      ref.invalidate(activeShiftProvider);
      if (mounted) {
        CaveToast.show(context, t.tr('shiftOpenedSuccess'));
      }
    } finally {
      if (mounted) setState(() => _isShiftWorking = false);
    }
  }

  Future<void> _closeShift(ShiftSessionEntity shift) async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;

    final t = AppLocalizations.of(context);
    setState(() => _isShiftWorking = true);
    try {
      final summary = await ref
          .read(shiftServiceProvider)
          .buildCloseSummary(userId: user.id, shift: shift);
      final baseCurrency =
          (await ref.read(shopServiceProvider).getProfile()).baseCurrency;
      final money = ref.read(moneyFormatterProvider);

      if (!mounted) return;

      final actualCtrl = TextEditingController(
        text: formatAmount(
          summary.expectedCash,
          currency: currencyByCode(
            ref.read(currencyListProvider).valueOrNull ?? const [],
            baseCurrency,
          ),
        ),
      );
      final notesCtrl = TextEditingController();

      final result = await showDialog<(double, String?)?>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.tr('closeShift')),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t.tr('openingCash')}: ${money(summary.openingCash)}',
                    ),
                    Text('${t.tr('cashSales')}: ${money(summary.cashOrders)}'),
                    Text(
                      '${t.tr('cashDuePayments')}: ${money(summary.cashDuePayments)}',
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${t.tr('expectedCash')}: ${money(summary.expectedCash)}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: actualCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '${t.tr('actualCash')} ($baseCurrency)',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: notesCtrl,
                      decoration: InputDecoration(
                        labelText: t.tr('shiftNotes'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(t.tr('cancel')),
                ),
                FilledButton(
                  onPressed:
                      () => Navigator.pop(ctx, (
                        double.tryParse(actualCtrl.text.trim()) ??
                            summary.expectedCash,
                        notesCtrl.text.trim().isEmpty
                            ? null
                            : notesCtrl.text.trim(),
                      )),
                  child: Text(t.tr('confirm')),
                ),
              ],
            ),
      );

      if (result == null) return;

      final closed = await ref
          .read(shiftServiceProvider)
          .closeShift(
            userId: user.id,
            shift: shift,
            actualCash: result.$1,
            notes: result.$2,
          );

      final shop = await ref.read(shopServiceProvider).getProfile();
      if (!mounted) return;

      final printService = ref.read(printServiceProvider);
      final preferredPrinter =
          ref.read(preferredPrinterNameProvider).valueOrNull;
      await printService.printShiftReport(
        shift: closed,
        summary: summary,
        actualCash: result.$1,
        shop: shop,
        cashierName: user.username,
        texts: localizedShiftReportTexts(context),
        preferredPrinterName: preferredPrinter,
      );

      if (mounted && printService.lastUsedFallback) {
        await showGeneratedReceiptDialog(
          context,
          pdfPath: printService.lastFallbackPdfPath,
          imagePath: printService.lastFallbackImagePath,
        );
      }

      ref.invalidate(activeShiftProvider);

      if (mounted) {
        CaveToast.show(
          context,
          '${t.tr('shiftClosedSuccess')} ${t.tr('shiftReportPrinted')}',
        );
      }
    } finally {
      if (mounted) setState(() => _isShiftWorking = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tableLoadGeneration++;
    _searchCtrl.dispose();
    _searchFieldFocus.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(ingredientCashierModeReadyProvider);
    ref.listen(ingredientCashierModeReadyProvider, (_, next) {
      _tableLoadGeneration++;
      _tableLoading = false;
      _ingredientChecked = false;
      _ingredientBlocked = true;
      Future.microtask(_checkIngredientRecovery);
    });
    ref.watch(ingredientCashierEnabledProvider);
    ref.listen(ingredientCashierEnabledProvider, (_, next) {
      _tableLoadGeneration++;
      _tableLoading = false;
      _ingredientChecked = false;
      _ingredientBlocked = true;
      Future.microtask(_checkIngredientRecovery);
    });
    ref.watch(ingredientCashierReviewProvider);
    ref.watch(ingredientCashierUncertainProvider);
    ref.listen(currentUserProvider, (_, next) {
      _tableLoadGeneration++;
      _tableLoading =
          false; // A new actor may start a fresh authoritative load.
      _paymentJournal = null;
      _ingredientChecked = false;
      _ingredientBlocked = true;
      Future.microtask(_checkIngredientRecovery);
    });
    final paymentJournal =
        _paymentJournal?.entry.actorId == ref.watch(currentUserProvider)?.id
            ? _paymentJournal
            : null;
    if (_ingredientLocked) {
      return AppShell(
        currentRoute: Routes.pos,
        body: Center(
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (paymentJournal != null)
                    IngredientPaymentRecoveryPanel(
                      payment: paymentJournal,
                      busy:
                          _paymentActionBusy ||
                          _ingredientFinishing ||
                          ref.watch(tableCheckoutBusyProvider),
                      onNoCash:
                          (reason) =>
                              _declareJournalNoCash(paymentJournal, reason),
                      onRecordTenderRows:
                          (rows, paid) =>
                              _recordJournalRows(paymentJournal, rows, paid),
                      onRecordReceived:
                          (received, change) => _recordJournalCash(
                            paymentJournal,
                            received,
                            change,
                          ),
                      onRetry: () => _retryJournal(paymentJournal),
                      onReview: () => _reviewJournal(paymentJournal),
                      onViewReceipt:
                          () => _viewIngredientReceipt(paymentJournal),
                    )
                  else
                    ProviderScope(
                      overrides: [
                        ingredientCheckoutUiAdapterProvider.overrideWithValue(
                          _ingredientBridge,
                        ),
                      ],
                      child: IngredientCheckoutRecoveryPanel(
                        onResolved: _ingredientResolved,
                      ),
                    ),
                  Text(
                    ingredientText(
                      context,
                      'Checkout is blocked until the original request is reviewed. No new payment will be collected.',
                      'الدفع محظور حتى مراجعة الطلب الأصلي. لن يتم تحصيل دفعة جديدة.',
                    ),
                  ),
                  if (ref.read(ingredientCashierUncertainProvider))
                    Text(
                      ingredientText(
                        context,
                        'Payment outcome needs manual review. Do not collect again.',
                        'تحتاج نتيجة الدفع إلى مراجعة يدوية. لا تحصّل المبلغ مجدداً.',
                      ),
                    ),
                  if (_ingredientRecovered && _paymentJournal == null)
                    TextButton(
                      onPressed:
                          ref
                                      .read(ingredientCashierReviewProvider)
                                      ?.tableNumber !=
                                  null
                              ? _finishIngredientRecovery
                              : _newCartAfterIngredientRecovery,
                      child: Text(
                        ingredientText(
                          context,
                          'Review recovered checkout',
                          'مراجعة الدفع المستعاد',
                        ),
                      ),
                    ),
                  TextButton(
                    onPressed:
                        _ingredientChecking ? null : _checkIngredientRecovery,
                    child: Text(
                      ingredientText(
                        context,
                        'Check recovery state',
                        'التحقق من حالة الاستعادة',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    ref.watch(tableCheckoutBusyProvider);
    ref.listen<bool>(tableCheckoutBusyProvider, (previous, next) {
      if (previous == true && !next && !_tableReady && mounted) {
        _enterTable();
      }
    });
    // A table's bill is saved as it changes (works offline) - not while
    // a split part is being paid.
    ref.listen<List<CartItem>>(cartProvider, (_, next) {
      final table = widget.table;
      if (table != null &&
          _tableReady &&
          !_ingredientLocked &&
          (!_ingredientEnabled || !_checkoutBusy) &&
          !_tableConflict &&
          !_settlingTable &&
          ref.read(activeTableProvider) == table) {
        unawaited(
          _persistTable(table, _wholeTableBill(next)).catchError((_) {}),
        );
      }
    });
    final cart = ref.watch(cartProvider);
    final cartNotifier = ref.read(cartProvider.notifier);
    final subtotal = cartNotifier.subtotal;
    final serviceCharge = _serviceChargeFor(subtotal);
    final total = ref
        .read(cartProvider.notifier)
        .total(
          subtotal: subtotal,
          discount: _discountAmount,
          tax: _taxAmount,
          serviceCharge: serviceCharge,
        );
    final customersAsync = ref.watch(customerListProvider);
    final productsAsync = ref.watch(productListProvider);
    final categoriesAsync = ref.watch(categoryListProvider);
    final currenciesAsync = ref.watch(currencyListProvider);
    final activeCurrencies =
        ref.watch(activeCurrencyListProvider).valueOrNull ??
        const <CurrencyEntity>[];
    // Whish is offered at the till once the shop has a Whish number or QR.
    final whishAtTill =
        ref.watch(whishSettingsProvider).valueOrNull?.usableAtTill ?? false;
    // Keep the operator selection through loading/error refreshes.
    // Checkout validates availability before creating any payment intent.
    final posDisplayCurrencyAsync = ref.watch(posDisplayCurrencyProvider);
    final shopProfileAsync = ref.watch(shopProfileProvider);
    final shiftEnabledAsync = ref.watch(shiftFeatureEnabledProvider);
    final imagesEnabledAsync = ref.watch(productImagesEnabledProvider);
    final imageOnlyAsync = ref.watch(posImageOnlyModeProvider);
    final stockValidationAsync = ref.watch(stockValidationEnabledProvider);
    final shiftEnabled = shiftEnabledAsync.value ?? false;
    final showImages = imagesEnabledAsync.value ?? true;
    final imageOnly = imageOnlyAsync.value ?? false;
    final validateStock = stockValidationAsync.value ?? true;
    final shiftAsync = ref.watch(activeShiftProvider);
    final currentUser = ref.watch(currentUserProvider);
    final t = AppLocalizations.of(context);
    final baseCurrency = shopProfileAsync.valueOrNull?.baseCurrency ?? 'USD';
    final currencies = currenciesAsync.valueOrNull ?? const <CurrencyEntity>[];
    final selectedDisplayCurrency = posDisplayCurrencyAsync.valueOrNull;
    final effectiveDisplayCurrency =
        (selectedDisplayCurrency == null ||
                selectedDisplayCurrency == baseCurrency)
            ? baseCurrency
            : activeCurrencies.any(
              (currency) => currency.code == selectedDisplayCurrency,
            )
            ? selectedDisplayCurrency
            : baseCurrency;

    _publishToCustomerDisplay(
      cart: cart,
      subtotal: subtotal,
      serviceCharge: serviceCharge,
      total: total,
      money:
          (amount) => displayMoney(
            amount: amount,
            baseCode: baseCurrency,
            displayCode: effectiveDisplayCurrency,
            currencies: currencies,
          ),
    );

    return AppShell(
      currentRoute: Routes.pos,
      body: Stack(
        children: [
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.f2): () {
                _searchFieldFocus.requestFocus();
              },
              const SingleActivator(LogicalKeyboardKey.f4): () {
                _applyDiscountQuick();
              },
              const SingleActivator(LogicalKeyboardKey.f8): () {
                if (ref.read(cartProvider).isNotEmpty) {
                  _checkout();
                }
              },
              const SingleActivator(LogicalKeyboardKey.escape): () {
                _cancelSaleShortcut();
              },
              const SingleActivator(LogicalKeyboardKey.enter): () {
                if (_searchFieldFocus.hasFocus &&
                    _searchCtrl.text.trim().isNotEmpty) {
                  _addFromSearchInput();
                }
              },
              const SingleActivator(LogicalKeyboardKey.numpadEnter): () {
                if (_searchFieldFocus.hasFocus &&
                    _searchCtrl.text.trim().isNotEmpty) {
                  _addFromSearchInput();
                }
              },
            },
            child: KeyboardListener(
              focusNode: _focusNode,
              autofocus: true,
              onKeyEvent: _barcodeService.handleKeyEvent,
              child: Row(
                children: [
                  // LEFT: product search + quick add
                  Expanded(
                    flex: 3,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: TextField(
                            focusNode: _searchFieldFocus,
                            controller: _searchCtrl,
                            decoration: InputDecoration(
                              hintText: t.tr('scanBarcode'),
                              prefixIcon: const Icon(Icons.qr_code_scanner),
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              t.tr('shortcutHintPos'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ),
                        // ── Category filter chips ───────────────
                        categoriesAsync.maybeWhen(
                          data: (categories) {
                            if (categories.isEmpty) {
                              return const SizedBox(height: 6);
                            }
                            return SizedBox(
                              height: 44,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: FilterChip(
                                      label: Text(t.tr('allCategories')),
                                      selected: _selectedCategoryId == null,
                                      onSelected:
                                          (_) => setState(
                                            () => _selectedCategoryId = null,
                                          ),
                                    ),
                                  ),
                                  ...categories.map(
                                    (c) => Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: FilterChip(
                                        label: Text(c.name),
                                        selected: _selectedCategoryId == c.id,
                                        onSelected:
                                            (_) => setState(
                                              () =>
                                                  _selectedCategoryId =
                                                      _selectedCategoryId ==
                                                              c.id
                                                          ? null
                                                          : c.id,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                          orElse: () => const SizedBox(height: 6),
                        ),
                        Expanded(
                          child: productsAsync.when(
                            loading:
                                () => const Center(
                                  child: CircularProgressIndicator(),
                                ),
                            error:
                                (e, _) => CaveEmptyState(
                                  icon: Icons.error_outline,
                                  title: '${t.tr('error')}: $e',
                                ),
                            data: (products) {
                              final visibleProducts = _visibleProducts(
                                products,
                              );
                              if (visibleProducts.isEmpty) {
                                return CaveEmptyState(
                                  icon: Icons.inbox_outlined,
                                  title: t.tr('noProducts'),
                                );
                              }
                              return GridView.builder(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                gridDelegate:
                                    SliverGridDelegateWithMaxCrossAxisExtent(
                                      maxCrossAxisExtent: 220,
                                      mainAxisSpacing: 12,
                                      crossAxisSpacing: 12,
                                      childAspectRatio:
                                          imageOnly
                                              ? 1.0
                                              : showImages
                                              ? 0.78
                                              : 1.28,
                                    ),
                                itemCount: visibleProducts.length,
                                itemBuilder: (_, i) {
                                  final p = visibleProducts[i];
                                  final priceLabel = productPriceLabel(
                                    product: p,
                                    currencies: currencies,
                                    displayCode: effectiveDisplayCurrency,
                                  );
                                  void handleAddItem(
                                    ProductEntity product,
                                  ) async {
                                    final added = await _addCartProduct(
                                      product,
                                      validateStock: validateStock,
                                    );
                                    if (added == false && context.mounted) {
                                      CaveToast.show(
                                        context,
                                        t.tr('insufficientStock'),
                                      );
                                    }
                                  }

                                  if (imageOnly) {
                                    return _HoverProductCard(
                                      product: p,
                                      priceLabel: priceLabel,
                                      onTap: () => handleAddItem(p),
                                    );
                                  }
                                  return Card(
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: () => handleAddItem(p),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (showImages)
                                            Expanded(
                                              flex: 3,
                                              child: _ProductImage(
                                                path: p.imagePath,
                                              ),
                                            ),
                                          Expanded(
                                            flex: showImages ? 2 : 3,
                                            child: Padding(
                                              padding: const EdgeInsets.all(8),
                                              child:
                                                  showImages
                                                      ? Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Text(
                                                            p.name,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style:
                                                                const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                          ),
                                                          const SizedBox(
                                                            height: 4,
                                                          ),
                                                          Text(
                                                            priceLabel,
                                                            style: TextStyle(
                                                              color:
                                                                  Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                            ),
                                                          ),
                                                          const Spacer(),
                                                          Row(
                                                            children: [
                                                              const Icon(
                                                                Icons
                                                                    .inventory_2,
                                                                size: 14,
                                                              ),
                                                              const SizedBox(
                                                                width: 4,
                                                              ),
                                                              Text(
                                                                productQtyLabel(
                                                                  p,
                                                                ),
                                                                style: TextStyle(
                                                                  color:
                                                                      p.isLowStock
                                                                          ? Colors
                                                                              .orange
                                                                          : null,
                                                                ),
                                                              ),
                                                              const Spacer(),
                                                              const Icon(
                                                                Icons
                                                                    .add_shopping_cart,
                                                                size: 16,
                                                              ),
                                                            ],
                                                          ),
                                                        ],
                                                      )
                                                      : Row(
                                                        children: [
                                                          Expanded(
                                                            child: Column(
                                                              crossAxisAlignment:
                                                                  CrossAxisAlignment
                                                                      .start,
                                                              mainAxisAlignment:
                                                                  MainAxisAlignment
                                                                      .center,
                                                              children: [
                                                                Text(
                                                                  p.name,
                                                                  maxLines: 1,
                                                                  overflow:
                                                                      TextOverflow
                                                                          .ellipsis,
                                                                  style: const TextStyle(
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .bold,
                                                                  ),
                                                                ),
                                                                const SizedBox(
                                                                  height: 4,
                                                                ),
                                                                Text(
                                                                  priceLabel,
                                                                  style: TextStyle(
                                                                    color:
                                                                        Theme.of(
                                                                          context,
                                                                        ).colorScheme.primary,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .bold,
                                                                  ),
                                                                ),
                                                                const SizedBox(
                                                                  height: 4,
                                                                ),
                                                                Row(
                                                                  children: [
                                                                    Icon(
                                                                      Icons
                                                                          .inventory_2,
                                                                      size: 13,
                                                                      color:
                                                                          p.isLowStock
                                                                              ? CaveStatus.warning
                                                                              : Theme.of(
                                                                                context,
                                                                              ).colorScheme.onSurfaceVariant,
                                                                    ),
                                                                    const SizedBox(
                                                                      width: 4,
                                                                    ),
                                                                    Text(
                                                                      productQtyLabel(
                                                                        p,
                                                                      ),
                                                                      style: TextStyle(
                                                                        color:
                                                                            p.isLowStock
                                                                                ? CaveStatus.warning
                                                                                : Theme.of(
                                                                                  context,
                                                                                ).colorScheme.onSurfaceVariant,
                                                                      ),
                                                                    ),
                                                                  ],
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                          const Icon(
                                                            Icons
                                                                .add_shopping_cart,
                                                            size: 18,
                                                          ),
                                                        ],
                                                      ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),

                  // RIGHT: Cart
                  Expanded(
                    flex: 2,
                    child: LayoutBuilder(
                      builder:
                          (context, constraints) => Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: Row(
                                  children: [
                                    const Icon(Icons.shopping_cart),
                                    const SizedBox(width: 8),
                                    Text(
                                      '${t.tr('cart')} (${cart.length})',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium?.copyWith(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const Spacer(),
                                    TextButton(
                                      onPressed:
                                          cart.isEmpty
                                              ? null
                                              : _splitRest != null
                                              ? null
                                              : () => cartNotifier.clear(),
                                      child: Text(t.tr('delete')),
                                    ),
                                  ],
                                ),
                              ),
                              // Cart items
                              Expanded(
                                child:
                                    cart.isEmpty
                                        ? CaveEmptyState(
                                          icon: Icons.inbox_outlined,
                                          title: t.tr('cartEmpty'),
                                        )
                                        : ListView.builder(
                                          itemCount: cart.length,
                                          itemBuilder: (_, i) {
                                            final item = cart[i];
                                            final isWeight =
                                                item.product.isWeightBased;
                                            return AbsorbPointer(
                                              absorbing: _splitRest != null,
                                              child: ListTile(
                                                dense: true,
                                                title: Text(
                                                  item.product.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                subtitle: Text(
                                                  [
                                                    '${displayMoney(amount: item.unitPrice, baseCode: baseCurrency, displayCode: effectiveDisplayCurrency, currencies: currencies)} × ${_formatCartQty(item)}',
                                                    if (item.note != null)
                                                      '✎ ${item.note}',
                                                  ].join('\n'),
                                                ),
                                                // Tap a line to add a note for
                                                // the kitchen ("no onions").
                                                onTap: () => _editNote(item),
                                                trailing: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      displayMoney(
                                                        amount: item.lineTotal,
                                                        baseCode: baseCurrency,
                                                        displayCode:
                                                            effectiveDisplayCurrency,
                                                        currencies: currencies,
                                                      ),
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    if (isWeight)
                                                      InkWell(
                                                        onTap:
                                                            () =>
                                                                _editWeightQty(
                                                                  item,
                                                                ),
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 4,
                                                              ),
                                                          child: Row(
                                                            mainAxisSize:
                                                                MainAxisSize
                                                                    .min,
                                                            children: [
                                                              Text(
                                                                _formatCartQty(
                                                                  item,
                                                                ),
                                                                style: const TextStyle(
                                                                  decoration:
                                                                      TextDecoration
                                                                          .underline,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                ),
                                                              ),
                                                              const SizedBox(
                                                                width: 2,
                                                              ),
                                                              const Icon(
                                                                Icons.edit,
                                                                size: 14,
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      )
                                                    else ...[
                                                      IconButton(
                                                        icon: const Icon(
                                                          Icons.remove_circle,
                                                          size: 18,
                                                        ),
                                                        onPressed:
                                                            () => cartNotifier
                                                                .updateQty(
                                                                  item
                                                                      .product
                                                                      .id,
                                                                  item.qty - 1,
                                                                  kitchenLineId:
                                                                      item.kitchenLineId,
                                                                ),
                                                      ),
                                                      IconButton(
                                                        icon: const Icon(
                                                          Icons.add_circle,
                                                          size: 18,
                                                        ),
                                                        onPressed:
                                                            () => cartNotifier.updateQty(
                                                              item.product.id,
                                                              item.qty + 1,
                                                              kitchenLineId:
                                                                  item.kitchenLineId,
                                                              maxQty:
                                                                  validateStock
                                                                      ? item
                                                                          .product
                                                                          .stockQty
                                                                      : null,
                                                            ),
                                                      ),
                                                    ],
                                                    IconButton(
                                                      icon: const Icon(
                                                        Icons.delete,
                                                        size: 18,
                                                      ),
                                                      onPressed:
                                                          () => cartNotifier
                                                              .removeItem(
                                                                item.product.id,
                                                                kitchenLineId:
                                                                    item.kitchenLineId,
                                                              ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                              ),
                              const Divider(height: 1),

                              // Keep split/table controls reachable without collapsing
                              // the cart or overflowing shorter desktop windows.
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: constraints.maxHeight * 0.7,
                                ),
                                child: SingleChildScrollView(
                                  primary: false,
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                      children: [
                                        // Customer selector
                                        if (shiftEnabled) ...[
                                          Card(
                                            child: Padding(
                                              padding: const EdgeInsets.all(10),
                                              child: shiftAsync.when(
                                                loading:
                                                    () => const SizedBox(
                                                      height: 24,
                                                      child: Center(
                                                        child: SizedBox(
                                                          width: 18,
                                                          height: 18,
                                                          child:
                                                              CircularProgressIndicator(
                                                                strokeWidth: 2,
                                                              ),
                                                        ),
                                                      ),
                                                    ),
                                                error:
                                                    (_, __) =>
                                                        Text(t.tr('error')),
                                                data: (shift) {
                                                  if (shift == null) {
                                                    return Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          t.tr(
                                                            'shiftOpenRequired',
                                                          ),
                                                          style:
                                                              const TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                        ),
                                                        const SizedBox(
                                                          height: 8,
                                                        ),
                                                        SizedBox(
                                                          width:
                                                              double.infinity,
                                                          child: FilledButton.icon(
                                                            onPressed:
                                                                (_isShiftWorking ||
                                                                        currentUser ==
                                                                            null)
                                                                    ? null
                                                                    : _openShift,
                                                            icon: const Icon(
                                                              Icons
                                                                  .play_circle_outline,
                                                            ),
                                                            label: Text(
                                                              t.tr('openShift'),
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    );
                                                  }

                                                  return Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Row(
                                                        children: [
                                                          const Icon(
                                                            Icons.badge,
                                                            size: 18,
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          Expanded(
                                                            child: Text(
                                                              '${t.tr('shift')}: #${shift.id}',
                                                              style: const TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                              ),
                                                            ),
                                                          ),
                                                          Chip(
                                                            visualDensity:
                                                                VisualDensity
                                                                    .compact,
                                                            label: Text(
                                                              t.tr(
                                                                'shiftStatusOpen',
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 6),
                                                      Text(
                                                        '${t.tr('openingCash')}: ${ref.watch(moneyFormatterProvider)(shift.openingCash)}',
                                                      ),
                                                      Text(
                                                        '${t.tr('shiftOpenedAt')}: ${shift.openedAt}',
                                                      ),
                                                      const SizedBox(height: 8),
                                                      SizedBox(
                                                        width: double.infinity,
                                                        child: OutlinedButton.icon(
                                                          onPressed:
                                                              (_isShiftWorking ||
                                                                      currentUser ==
                                                                          null)
                                                                  ? null
                                                                  : () =>
                                                                      _closeShift(
                                                                        shift,
                                                                      ),
                                                          icon: const Icon(
                                                            Icons
                                                                .stop_circle_outlined,
                                                          ),
                                                          label: Text(
                                                            t.tr('closeShift'),
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  );
                                                },
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                        ],

                                        if (widget.table != null) _tableBar(t),
                                        customersAsync.when(
                                          data:
                                              (customers) => Row(
                                                children: [
                                                  Expanded(
                                                    child: _customerPicker(
                                                      customers,
                                                      t,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  IconButton.filledTonal(
                                                    tooltip: t.tr(
                                                      'addCustomer',
                                                    ),
                                                    icon: const Icon(
                                                      Icons.person_add,
                                                    ),
                                                    onPressed:
                                                        _addCustomerFromPos,
                                                  ),
                                                ],
                                              ),
                                          loading:
                                              () => const SizedBox.shrink(),
                                          error:
                                              (_, __) =>
                                                  const SizedBox.shrink(),
                                        ),
                                        _loyaltyTile(t),
                                        const SizedBox(height: 8),
                                        // Payment method
                                        if (activeCurrencies.length > 1) ...[
                                          Text(
                                            t.tr('displayCurrency'),
                                            style:
                                                Theme.of(
                                                  context,
                                                ).textTheme.labelMedium,
                                          ),
                                          const SizedBox(height: 4),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            children: [
                                              for (final c in activeCurrencies)
                                                ChoiceChip(
                                                  label: Text(c.code),
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  selected:
                                                      c.code ==
                                                      effectiveDisplayCurrency,
                                                  onSelected:
                                                      (_) =>
                                                          _setDisplayCurrency(
                                                            c.code,
                                                            baseCurrency,
                                                          ),
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                        ],
                                        DropdownButtonFormField<String>(
                                          initialValue: _paymentMethod,
                                          decoration: InputDecoration(
                                            labelText: t.tr('paymentMethod'),
                                          ),
                                          items: [
                                            DropdownMenuItem(
                                              value: 'cash',
                                              child: Text(t.tr('cash')),
                                            ),
                                            DropdownMenuItem(
                                              value: 'card',
                                              child: Text(t.tr('card')),
                                            ),
                                            if (whishAtTill ||
                                                _paymentMethod == 'whish')
                                              DropdownMenuItem(
                                                value: 'whish',
                                                child: Text(t.tr('whish')),
                                              ),
                                            DropdownMenuItem(
                                              value: 'due',
                                              child: Text(t.tr('due')),
                                            ),
                                          ],
                                          onChanged: (v) {
                                            final selected = v ?? 'cash';
                                            if (selected == 'due' &&
                                                _selectedCustomerId == null) {
                                              CaveToast.show(
                                                context,
                                                t.tr('guestDueNotAllowed'),
                                              );
                                              return;
                                            }
                                            setState(
                                              () => _paymentMethod = selected,
                                            );
                                          },
                                        ),
                                        const SizedBox(height: 12),
                                        _totalRow(
                                          t.tr('subtotal'),
                                          displayMoney(
                                            amount: subtotal,
                                            baseCode: baseCurrency,
                                            displayCode:
                                                effectiveDisplayCurrency,
                                            currencies: currencies,
                                          ),
                                        ),
                                        _totalRow(
                                          t.tr('discount'),
                                          displayMoney(
                                            amount: -_discountAmount,
                                            baseCode: baseCurrency,
                                            displayCode:
                                                effectiveDisplayCurrency,
                                            currencies: currencies,
                                          ),
                                        ),
                                        _totalRow(
                                          t.tr('tax'),
                                          displayMoney(
                                            amount: _taxAmount,
                                            baseCode: baseCurrency,
                                            displayCode:
                                                effectiveDisplayCurrency,
                                            currencies: currencies,
                                          ),
                                        ),
                                        if (serviceCharge > 0)
                                          _totalRow(
                                            '${t.tr('serviceCharge')} (${_serviceChargePercent == _serviceChargePercent.roundToDouble() ? _serviceChargePercent.toInt() : _serviceChargePercent}%)',
                                            displayMoney(
                                              amount: serviceCharge,
                                              baseCode: baseCurrency,
                                              displayCode:
                                                  effectiveDisplayCurrency,
                                              currencies: currencies,
                                            ),
                                          ),
                                        const Divider(),
                                        _totalRow(
                                          t.tr('grandTotal'),
                                          displayMoney(
                                            amount: total,
                                            baseCode: baseCurrency,
                                            displayCode:
                                                effectiveDisplayCurrency,
                                            currencies: currencies,
                                          ),
                                          bold: true,
                                        ),
                                        const SizedBox(height: 12),
                                        SizedBox(
                                          width: double.infinity,
                                          height: 48,
                                          child: FilledButton.icon(
                                            onPressed:
                                                (cart.isEmpty ||
                                                        _isShiftWorking ||
                                                        _checkoutBusy)
                                                    ? null
                                                    : _checkout,
                                            icon: const Icon(Icons.payment),
                                            label: Text(t.tr('checkout')),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_isCheckoutPrinting)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black26,
                child: Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Text(t.tr('printingReceipt')),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!_tableReady || _leavingTable || _checkoutBusy)
            Positioned.fill(
              child: Material(
                color: Theme.of(
                  context,
                ).colorScheme.surface.withValues(alpha: .96),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_tableLoadFailed) const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(
                        t.tr(
                          _tableConflict
                              ? 'tableChanged'
                              : (_tableLoadFailed
                                  ? 'tableLoadFailed'
                                  : 'tableSaving'),
                        ),
                      ),
                      if (_tableLoadFailed)
                        TextButton(
                          onPressed: _enterTable,
                          child: Text(t.tr('tableRetry')),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (_tableReady && (_tableSaveFailed || _tablePendingSaves > 0))
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: Material(
                elevation: 6,
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(12),
                child: ListTile(
                  title: Text(
                    t.tr(_tableSaveFailed ? 'tableSaveFailed' : 'tableSaving'),
                  ),
                  trailing:
                      _tableSaveFailed
                          ? TextButton(
                            onPressed: _flushCurrentTable,
                            child: Text(t.tr('tableRetry')),
                          )
                          : const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _totalRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style:
                bold
                    ? const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)
                    : null,
          ),
          Text(
            value,
            style:
                bold
                    ? const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)
                    : null,
          ),
        ],
      ),
    );
  }
}

class _HoverProductCard extends StatefulWidget {
  const _HoverProductCard({
    required this.product,
    required this.priceLabel,
    required this.onTap,
  });

  final ProductEntity product;
  final String priceLabel;
  final VoidCallback onTap;

  @override
  State<_HoverProductCard> createState() => _HoverProductCardState();
}

class _HoverProductCardState extends State<_HoverProductCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: InkWell(
          onTap: widget.onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _ProductImage(path: p.imagePath),
              AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 150),
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                      stops: [0.3, 1.0],
                    ),
                  ),
                  padding: const EdgeInsets.all(8),
                  alignment: Alignment.bottomLeft,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.priceLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(
                            Icons.inventory_2,
                            size: 12,
                            color:
                                p.isLowStock
                                    ? CaveStatus.warning
                                    : Colors.white60,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            productQtyLabel(p),
                            style: TextStyle(
                              color:
                                  p.isLowStock
                                      ? CaveStatus.warning
                                      : Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProductImage extends StatelessWidget {
  const _ProductImage({this.path});

  final String? path;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (path == null || path!.isEmpty) {
      return _placeholder(cs);
    }
    if (path!.startsWith('assets/')) {
      return Image.asset(
        path!,
        fit: BoxFit.cover,
        // Width only: giving both width and height forces every photo to
        // decode at exactly 440x440, squashing non-square images before
        // BoxFit.cover can crop them.
        cacheWidth: 440,
        errorBuilder: (_, __, ___) => _placeholder(cs),
      );
    }
    return Image.file(
      File(path!),
      fit: BoxFit.cover,
      cacheWidth: 440,
      errorBuilder: (_, __, ___) => _placeholder(cs),
    );
  }

  Widget _placeholder(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Icon(Icons.image_outlined, size: 40, color: cs.outline),
    );
  }
}
