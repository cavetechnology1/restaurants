// Explicitly invoked only by tool/qualify_ingredient_process_restart.py.
// Never launches the product UI or uses the user's application-support folder.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';

class _QaPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _QaPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  test(
    'isolated process restart boundary',
    runIngredientJournalRestartQa,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

Future<Map<String, Object?>> runIngredientJournalRestartQa() async {
  final rootValue = Platform.environment['CAVE_QA_CRASH_ROOT'];
  final token = Platform.environment['CAVE_QA_CRASH_TOKEN'];
  final mode = Platform.environment['CAVE_QA_CRASH_MODE'];
  final boundary = Platform.environment['CAVE_QA_CRASH_CASE'];
  if (rootValue == null ||
      token == null ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(token) ||
      !['seed', 'verify'].contains(mode) ||
      ![
        'begun',
        'recorded',
        'sale',
        'ack',
        'no_cash',
        'reviewed',
      ].contains(boundary)) {
    throw StateError('Explicit QA runner environment required');
  }
  if (!rootValue.startsWith('/') ||
      rootValue.split('/').contains('..') ||
      Directory(rootValue).resolveSymbolicLinksSync() != rootValue ||
      FileSystemEntity.isLinkSync(rootValue) ||
      FileSystemEntity.isLinkSync('$rootValue/qa-only')) {
    throw StateError('Refusing aliased QA storage');
  }
  final root = rootValue;
  final temp = Directory.systemTemp.resolveSymbolicLinksSync();
  if (!root.startsWith(
        '$temp${Platform.pathSeparator}restaurants-checkout-crash-',
      ) ||
      File('$root/qa-only').readAsStringSync() != token) {
    throw StateError('Refusing non-QA storage');
  }
  if (mode == 'verify' && !File('$root/cave_restaurants.db').existsSync()) {
    throw StateError('Original fake database is missing');
  }
  PathProviderPlatform.instance = _QaPaths(root);
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  await AppDatabase.instance.init();
  await PreferencesService().ensureTable();
  final db = AppDatabase.instance.db;
  final user = (await db.query('users', limit: 1)).single;
  final actor = UserSession(
    id: user['id'] as int,
    username: 'qa',
    displayName: 'Fake QA operator',
    role: 'owner',
  );
  final ingredients = RestaurantIngredientService(db);
  final journal = IngredientPaymentJournal(db);
  Future<void> readyForKill() async {
    final frozen = (await db.query(IngredientPaymentJournal.table)).single;
    File('$root/ready.tmp').writeAsStringSync(
      jsonEncode({
        'pid': pid,
        'executable':
            File(Platform.resolvedExecutable).resolveSymbolicLinksSync(),
        'sourceSha': Platform.environment['CAVE_QA_SOURCE_SHA'],
        'token': token,
        'boundary': boundary,
        'requestKey': frozen['request_key'],
        'basis': frozen['basis'],
        'finalPayload': frozen['final_payload'],
      }),
      flush: true,
    );
    File('$root/ready.tmp').renameSync('$root/ready.json');
    // Runner sends SIGKILL to this exact verified test child. No graceful close.
    await Completer<void>().future;
  }

  IngredientCheckoutCoordinator coordinator({bool crashAfterSale = false}) =>
      IngredientCheckoutCoordinator.forQualification(
        currentUser: () => actor,
        afterSaleCommit: crashAfterSale ? readyForKill : null,
      );
  if (mode == 'seed') {
    expect(await db.query('products'), isEmpty);
    final id = await db.insert('products', {
      'name': 'Fake tea',
      'sku': 'qa-only',
      'barcode': '',
      'sell_price': 2,
      'stock_qty': 20,
    });
    final product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
    await db.update('shop_profile', {'track_stock': 0}, where: 'id=1');
    final flour = await ingredients.createIngredient(
      'QA flour',
      IngredientMeasure.mass,
    );
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'QA opening only',
      idempotencyKey: 'opening',
    );
    final recipe = await ingredients.createRecipeVersion(id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('25', IngredientUnit.gram),
      ),
    ]);
    final p = IngredientCheckoutPayload(
      items: [CartItem(product: product, qty: 2, unitPrice: 2)],
      userId: actor.id,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 4,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      decimalPlaces: 2,
      ingredientRecipeVersions: {id: recipe},
      tenderRows: const [
        OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: 4,
          amountInBase: 4,
        ),
      ],
    );
    final c = coordinator(crashAfterSale: boundary == 'sale');
    final unpaidMap = jsonDecode(p.encode()) as Map<String, dynamic>;
    unpaidMap['paidAmount'] = 0;
    unpaidMap['tenderRows'] = [];
    final intent = await c.beginTender(
      IngredientCheckoutPayload.decode(jsonEncode(unpaidMap)),
    );
    if (boundary == 'begun') await readyForKill();
    if (boundary == 'no_cash') {
      await c.declareNoCash(
        expectedRequestKey: intent.requestKey,
        reason: 'QA operator declares no physical cash was collected',
      );
      await readyForKill();
    }
    final attempt = await c.recordTender(
      expectedRequestKey: intent.requestKey,
      payload: p,
    );
    expect(attempt.requestKey, intent.requestKey);
    if (boundary == 'recorded') await readyForKill();
    final receipt = await c.resume(expectedRequestKey: intent.requestKey);
    if (boundary == 'ack') await readyForKill();
    if (boundary == 'reviewed') {
      await c.acknowledgePaymentReceipt(
        expectedRequestKey: intent.requestKey,
        orderId: receipt.id,
        reason: 'QA operator explicitly reviewed receipt',
      );
      await readyForKill();
    }
    fail('Crash boundary was not reached');
  } else {
    await journal.ensureSchema();
    final entries = await db.query(IngredientPaymentJournal.table);
    expect(entries, hasLength(1));
    final entry = IngredientPaymentJournalEntry(entries.single);
    final announced =
        jsonDecode(File('$root/ready.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(announced['token'], token);
    expect(entry.requestKey, announced['requestKey']);
    expect(entry.basis, announced['basis']);
    expect(entry.finalPayload, announced['finalPayload']);
    final ingredient =
        (await db.query('restaurant_ingredients_v1')).single['id'] as String;
    final c = coordinator();
    if (boundary == 'begun' || boundary == 'no_cash') {
      expect(await db.query('orders'), isEmpty);
      expect(await db.query('ingredient_checkout_attempts_v1'), isEmpty);
      expect(await ingredients.balanceMicroUnits(ingredient), 1000000000);
      if (boundary == 'begun') {
        expect((await journal.active())?.requestKey, entry.requestKey);
        await c.declareNoCash(
          expectedRequestKey: entry.requestKey,
          reason:
              'QA operator explicitly declares no cash collected after restart',
        );
      }
      expect(await journal.active(), isNull);
      final map = jsonDecode(entry.basis) as Map<String, dynamic>;
      map['paidAmount'] = 4;
      map['tenderRows'] = [];
      final p = IngredientCheckoutPayload.decode(jsonEncode(map));
      await expectLater(
        p.commit(OrderService.forIngredientQualification(), entry.requestKey),
        throwsStateError,
      );
      expect(await db.query('orders'), isEmpty);
      expect(await db.query(IngredientPaymentJournal.events), hasLength(2));
    } else {
      final p = IngredientCheckoutPayload.decode(entry.finalPayload!);
      expect((await db.query('orders')).length, boundary == 'recorded' ? 0 : 1);
      if (boundary == 'reviewed') {
        expect(await journal.active(), isNull);
      } else {
        // Crucial: durable journal still blocks after checkout acknowledgement.
        expect((await journal.active())?.requestKey, entry.requestKey);
      }
      if (await c.pending() != null) {
        await c.resume(expectedRequestKey: entry.requestKey);
      }
      final replay =
          boundary == 'reviewed'
              ? OrderEntity.fromMap((await db.query('orders')).single)
              : (await c.reconcilePaymentReceipt(
                expectedRequestKey: entry.requestKey,
              ))!;
      if (boundary != 'reviewed') {
        expect(
          (await c.reconcilePaymentReceipt(
            expectedRequestKey: entry.requestKey,
          ))!.id,
          replay.id,
        );
      }
      expect((await db.query('orders')).single['id'], replay.id);
      expect(await db.query('order_tenders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(ingredient), 950000000);
      final consumption = await db.query('ingredient_sale_consumption_v1');
      expect(consumption, hasLength(1));
      expect(consumption.single['consumed_micro'], 50000000);
      expect(
        consumption.single['recipe_id'],
        p.ingredientRecipeVersions.values.single,
      );
      expect(await c.pending(), isNull);
      if (boundary != 'reviewed') {
        expect((await journal.active())?.requestKey, entry.requestKey);
        await c.acknowledgePaymentReceipt(
          expectedRequestKey: entry.requestKey,
          orderId: replay.id,
          reason: 'QA explicit receipt review after restart',
        );
      }
      expect(await journal.active(), isNull);
      expect(await db.query(IngredientPaymentJournal.events), hasLength(3));
    }
    expect(
      (await db.query(IngredientPaymentJournal.table)).single['basis'],
      announced['basis'],
    );
    expect((await db.query('products')).single['stock_qty'], 20);
    final evidence = <String, Object?>{
      'status': 'passed',
      'pid': pid,
      'token': token,
      'boundary': boundary,
      'executable':
          File(Platform.resolvedExecutable).resolveSymbolicLinksSync(),
      'sourceSha': Platform.environment['CAVE_QA_SOURCE_SHA'],
      'requestKey': entry.requestKey,
      'orders': (await db.query('orders')).length,
      'ingredientBalanceMicro': await ingredients.balanceMicroUnits(ingredient),
      'journalTerminal':
          (await db.query(
            IngredientPaymentJournal.table,
          )).single['terminal_kind'],
    };
    await AppDatabase.instance.close();
    stdout.writeln('QA_RESTART_VERIFIED:$boundary');
    return evidence;
  }
}
