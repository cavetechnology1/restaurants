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
import 'package:cave_restaurants/core/services/ingredient_checkout_attempt.dart';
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
  test('isolated process restart boundary', () async {
    final rootValue = Platform.environment['CAVE_QA_CRASH_ROOT'];
    final token = Platform.environment['CAVE_QA_CRASH_TOKEN'];
    final mode = Platform.environment['CAVE_QA_CRASH_MODE'];
    final boundary = Platform.environment['CAVE_QA_CRASH_CASE'];
    if (rootValue == null ||
        token == null ||
        token.length != 32 ||
        !['seed', 'verify'].contains(mode) ||
        !['prepared', 'sale', 'ack', 'abandoned'].contains(boundary)) {
      throw StateError('Explicit QA runner environment required');
    }
    final root = Directory(rootValue).resolveSymbolicLinksSync();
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
    Future<void> readyForKill() async {
      final frozen = (await db.query('ingredient_checkout_attempts_v1')).single;
      File('$root/ready.tmp').writeAsStringSync(
        jsonEncode({
          'pid': pid,
          'token': token,
          'boundary': boundary,
          'requestKey': frozen['request_key'],
          'payload': frozen['payload'],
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
    final store = IngredientCheckoutAttemptStore(db);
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
      final attempt = await c.prepare(p);
      if (boundary == 'prepared') await readyForKill();
      if (boundary == 'abandoned') {
        await c.abandon(
          expectedRequestKey: attempt.requestKey,
          reason: 'Fake sale never completed',
        );
        await readyForKill();
      }
      await c.resume(expectedRequestKey: attempt.requestKey);
      if (boundary == 'ack') await readyForKill();
      fail('Crash boundary was not reached');
    } else {
      await store.ensureSchema();
      final attempts = await db.query('ingredient_checkout_attempts_v1');
      expect(attempts, hasLength(1));
      final attempt = IngredientCheckoutAttempt.fromMap(attempts.single);
      final announced =
          jsonDecode(File('$root/ready.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(announced['token'], token);
      expect(attempt.requestKey, announced['requestKey']);
      expect(attempt.payload, announced['payload']);
      final originalPayload = attempt.payload;
      final p = IngredientCheckoutPayload.decode(originalPayload);
      final ingredient =
          (await db.query('restaurant_ingredients_v1')).single['id'] as String;
      final c = coordinator();
      if (boundary == 'abandoned') {
        expect(await c.pending(), isNull);
        expect(attempt.abandonedAt, isNotNull);
        await expectLater(
          p.commit(
            OrderService.forIngredientQualification(),
            attempt.requestKey,
          ),
          throwsStateError,
        );
        expect(await db.query('orders'), isEmpty);
        expect(await ingredients.balanceMicroUnits(ingredient), 1000000000);
      } else {
        expect(
          (await db.query('orders')).length,
          boundary == 'prepared' ? 0 : 1,
        );
        if (boundary == 'ack') {
          expect(await c.pending(), isNull);
          expect(attempt.orderId, isNotNull);
        } else {
          expect((await c.pending())?.requestKey, attempt.requestKey);
          await c.resume(expectedRequestKey: attempt.requestKey);
        }
        final replay = await p.commit(
          OrderService.forIngredientQualification(),
          attempt.requestKey,
        );
        expect((await db.query('orders')).single['id'], replay.id);
        expect(await ingredients.balanceMicroUnits(ingredient), 950000000);
        expect(await db.query('restaurant_sale_requests_v1'), hasLength(1));
        expect(await db.query('order_tenders'), hasLength(1));
        final consumption = await db.query('ingredient_sale_consumption_v1');
        expect(consumption, hasLength(1));
        expect(consumption.single['consumed_micro'], 50000000);
        expect(
          consumption.single['recipe_id'],
          p.ingredientRecipeVersions.values.single,
        );
        expect(
          (await db.query('ingredient_sale_batches_v1')).single['sealed'],
          1,
        );
        expect(await c.pending(), isNull);
      }
      expect(
        (await db.query('ingredient_checkout_attempts_v1')).single['payload'],
        originalPayload,
      );
      expect((await db.query('products')).single['stock_qty'], 20);
      await AppDatabase.instance.close();
      stdout.writeln('QA_RESTART_VERIFIED:$boundary');
    }
  }, timeout: const Timeout(Duration(seconds: 90)));
}
