import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/ingredient_loyalty_effect.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';

void main() {
  late Directory root;
  late Database db;
  final frozen = IngredientLoyaltyContext(
    customerId: 7,
    phoneKey: 'fake-phone',
    eligible: true,
    settings: const LoyaltySettings(
      enabled: true,
      stampsRequired: 10,
      minOrderAmount: 5,
    ),
  );
  Future<void> apply([IngredientLoyaltyContext? context]) => db.transaction(
    (tx) => IngredientLoyaltyEffect.apply(
      tx,
      orderId: 1,
      context: context ?? frozen,
    ),
  );
  Future<String> cards() async =>
      (await db.query(
            'app_settings',
            where: 'key=?',
            whereArgs: ['loyalty_cards'],
          )).single['value']
          as String;
  setUp(() async {
    sqfliteFfiInit();
    root = await Directory.systemTemp.createTemp('restaurants-loyalty-replay-');
    db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
    await db.execute(
      'CREATE TABLE orders(id INTEGER PRIMARY KEY, customer_id INTEGER, total_amount REAL, loyalty_redeemed INTEGER)',
    );
    await db.execute(
      'CREATE TABLE app_settings(key TEXT PRIMARY KEY, value TEXT)',
    );
    await db.insert('orders', {
      'id': 1,
      'customer_id': 7,
      'total_amount': 5,
      'loyalty_redeemed': 1,
    });
    await db.insert('app_settings', {
      'key': 'loyalty_cards',
      'value': jsonEncode({
        'fake-phone': {'id': 'card-7', 'stamps': 12},
        'unrelated': {'id': 'card-8', 'stamps': 99, 'extra': 'preserve'},
      }),
    });
    await IngredientLoyaltyEffect.ensureSchema(db);
  });
  tearDown(() async {
    await db.close();
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });

  test(
    'concurrent replay and reopened retry redeem once using frozen settings',
    () async {
      final before = jsonDecode(await cards()) as Map;
      // Current preferences contradict the frozen sale, but must not reinterpret it.
      await db.insert('app_settings', {
        'key': 'loyalty_settings',
        'value': jsonEncode(
          const LoyaltySettings(
            enabled: false,
            stampsRequired: 100,
            minOrderAmount: 999,
          ).toJson(),
        ),
      });
      await Future.wait(List.generate(8, (_) => apply()));
      final first = await cards();
      expect((jsonDecode(first) as Map)['fake-phone']['stamps'], 3); // 12+1-10
      expect((jsonDecode(first) as Map)['unrelated'], before['unrelated']);
      final marker = (await db.query('ingredient_loyalty_effects_v1')).single;
      expect(marker['before_stamps'], 12);
      expect(marker['after_stamps'], 3);
      await db.close();
      db = await databaseFactoryFfi.openDatabase('${root.path}/fake.sqlite');
      await apply(
        IngredientLoyaltyContext.fromJson(
          jsonDecode(jsonEncode(frozen.toJson())) as Map<String, dynamic>,
        ),
      );
      expect(await cards(), first);
      expect(await db.query('ingredient_loyalty_effects_v1'), [marker]);
      await expectLater(
        apply(
          IngredientLoyaltyContext(
            customerId: 7,
            phoneKey: 'fake-phone',
            eligible: true,
            settings: const LoyaltySettings(enabled: true, stampsRequired: 9),
          ),
        ),
        throwsStateError,
      );
      expect(await cards(), first);
      await expectLater(
        db.delete('ingredient_loyalty_effects_v1'),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test(
    'failed marker persistence rolls back sale mutation and loyalty card update',
    () async {
      final before = await cards();
      final orderBefore = await db.query('orders');
      await db.execute(
        "CREATE TRIGGER qa_fail_marker BEFORE INSERT ON ingredient_loyalty_effects_v1 BEGIN SELECT RAISE(ABORT,'fake interrupted commit'); END",
      );
      await expectLater(
        db.transaction((tx) async {
          await tx.update('orders', {'total_amount': 6}, where: 'id=1');
          await IngredientLoyaltyEffect.apply(tx, orderId: 1, context: frozen);
        }),
        throwsA(isA<DatabaseException>()),
      );
      expect(await cards(), before);
      expect(await db.query('orders'), orderBefore);
      expect(await db.query('ingredient_loyalty_effects_v1'), isEmpty);
      await db.execute('DROP TRIGGER qa_fail_marker');
      await apply();
      expect((jsonDecode(await cards()) as Map)['fake-phone']['stamps'], 3);
    },
  );

  test(
    'ineligible context and malformed balance never infer new loyalty',
    () async {
      final before = await cards();
      await apply(
        IngredientLoyaltyContext(
          customerId: 7,
          phoneKey: 'fake-phone',
          eligible: false,
          settings: frozen.settings,
        ),
      );
      expect(await cards(), before);
      expect(
        (await db.query(
          'ingredient_loyalty_effects_v1',
        )).single['after_stamps'],
        isNull,
      );
      await db.insert('orders', {
        'id': 2,
        'customer_id': 7,
        'total_amount': 5,
        'loyalty_redeemed': 1,
      });
      final malformed = jsonEncode({
        'fake-phone': {'stamps': 1.5},
      });
      await db.update(
        'app_settings',
        {'value': malformed},
        where: 'key=?',
        whereArgs: ['loyalty_cards'],
      );
      await expectLater(
        db.transaction(
          (tx) =>
              IngredientLoyaltyEffect.apply(tx, orderId: 2, context: frozen),
        ),
        throwsStateError,
      );
      expect(await cards(), malformed);
      expect(await db.query('ingredient_loyalty_effects_v1'), hasLength(1));
    },
  );

  test(
    'historical absent context stays absent and byte-stable through decode',
    () {
      final payload = IngredientCheckoutPayload(
        items: [],
        userId: 1,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        decimalPlaces: 2,
        ingredientRecipeVersions: {},
      );
      final encoded = payload.encode();
      expect((jsonDecode(encoded) as Map).containsKey('loyaltyContext'), false);
      final restored = IngredientCheckoutPayload.decode(encoded);
      expect(restored.loyaltyContext, isNull);
      expect(restored.encode(), encoded);
      expect(restored.saleManifest('USD'), payload.saleManifest('USD'));
      expect(
        payload.saleManifest('USD'),
        '{"version":1,"items":[],"user":1,"customer":null,"discount":0.0,"tax":0.0,"paid":0.0,"paymentMethod":"cash","requestedCurrency":"USD","baseCurrency":"USD","exchangeRate":1.0,"tenders":[],"loyaltyRedeemed":false,"table":null,"tableExpected":[],"tableRemaining":[],"serviceCharge":0.0,"serviceChargePercent":0.0,"recipes":[]}',
      );
    },
  );
}
