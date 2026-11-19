import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';
import 'package:cave_restaurants/features/products/quick_add_dialog.dart';
import 'package:cave_restaurants/features/products/product_form_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _HeldShop extends ShopService {
  Completer<void>? hold;
  bool waiting = false;
  @override
  Future<ShopProfile> getProfile() async {
    final profile = await super.getProfile();
    if (hold != null) {
      waiting = true;
      await hold!.future;
    }
    return profile;
  }
}

class _ObservedProducts extends ProductService {
  _ObservedProducts() : super(CloudSyncService());
  final attempted = <ProductEntity>[], validated = <ProductEntity>[];
  bool throwAfterSecondCommit = false,
      categoriesUnavailable = false,
      stopAtLimit = false;
  Completer<void>? holdFirst;
  bool currencyChanged = false;
  Completer<void>? holdPreflight;
  String postCommitMessage = 'Fictional lost post-commit response';
  @override
  Future<void> assertCatalogPricing(ProductEntity product) async {
    validated.add(product);
    if (holdPreflight != null) await holdPreflight!.future;
    if (currencyChanged) throw StateError('CATALOG_CURRENCY_CHANGED');
    await super.assertCatalogPricing(product);
  }

  @override
  Future<List<CategoryEntity>> listCategories() async {
    if (categoriesUnavailable) {
      throw StateError('Fictional category read failure');
    }
    return super.listCategories();
  }

  @override
  Future<ProductCreateResult> create(
    ProductEntity product, {
    int? actorId,
  }) async {
    attempted.add(product);
    if (attempted.length == 1 && holdFirst != null) await holdFirst!.future;
    if (stopAtLimit && attempted.length == 2) {
      return const ProductCreateResult.limitReached();
    }
    final result = await super.create(product, actorId: actorId);
    if (throwAfterSecondCommit && attempted.length == 2) {
      throw StateError(postCommitMessage);
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previous;
  late _ObservedProducts service;
  late _HeldShop shop;
  ProviderContainer? container;
  var closed = false;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fictional-quick-add-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    ProductService.invalidateGlobalCache();
    service = _ObservedProducts();
    shop = _HeldShop();
    closed = false;
  });
  tearDown(() async {
    if (service.holdFirst?.isCompleted == false) service.holdFirst!.complete();
    if (service.holdPreflight?.isCompleted == false) {
      service.holdPreflight!.complete();
    }
    if (shop.hold?.isCompleted == false) shop.hold!.complete();
    container?.dispose();
    container = null;
    await AppDatabase.instance.close();
    ProductService.invalidateGlobalCache();
    PathProviderPlatform.instance = previous;
    await directory.delete(recursive: true);
  });
  Future<void> until(WidgetTester tester, bool Function() done) async {
    final watch = Stopwatch()..start();
    while (!done() && watch.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'Bounded real widget/SQLite completion');
  }

  Future<T> observe<T>(WidgetTester tester, Future<T> Function() action) async {
    T? result;
    Object? error;
    var done = false;
    action().then(
      (v) {
        result = v;
        done = true;
      },
      onError: (Object e) {
        error = e;
        done = true;
      },
    );
    await until(tester, () => done);
    if (error != null) throw error!;
    return result as T;
  }

  Future<void> mount(
    WidgetTester tester,
    String language, {
    bool productForm = false,
    int? productId,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1000);
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        productServiceProvider.overrideWithValue(service),
        shopServiceProvider.overrideWithValue(shop),
        currentUserProvider.overrideWith(
          (ref) => const UserSession(
            id: 1,
            username: 'owner',
            displayName: 'Fictional Owner',
            role: 'owner',
          ),
        ),
        isOnlineProvider.overrideWith((ref) => Stream.value(false)),
        cloudSyncLinkedShopIdProvider.overrideWith((ref) async => null),
      ],
    );
    // Prime actual consumers so invalidation, including the ambiguous case, is observable.
    container!.listen(productListProvider, (_, __) {});
    container!.listen(categoryListProvider, (_, __) {});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Consumer(
            builder:
                (context, ref, _) => Scaffold(
                  body: FilledButton(
                    key: const Key('open-quick-add'),
                    onPressed: () async {
                      if (productForm) {
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder:
                                (_) => ProductFormScreen(productId: productId),
                          ),
                        );
                      } else {
                        await showQuickAddDialog(context, ref);
                      }
                      closed = true;
                    },
                    child: const Text('Open quick add'),
                  ),
                ),
          ),
        ),
      ),
    );
    await until(
      tester,
      () =>
          container!.read(productListProvider).hasValue &&
          container!.read(categoryListProvider).hasValue,
    );
    await tester.tap(find.byKey(const Key('open-quick-add')));
    await tester.pump(const Duration(milliseconds: 300));
    if (productForm) {
      await until(
        tester,
        () => container!.read(productCodeModeProvider).hasValue,
      );
      await tester.pump();
      await until(
        tester,
        () =>
            find
                .widgetWithText(TextFormField, 'Product Name')
                .evaluate()
                .isNotEmpty,
      );
    } else {
      expect(find.byType(AlertDialog), findsOneWidget);
    }
    await tester.pumpAndSettle();
  }

  Future<VoidCallback> review(
    WidgetTester tester,
    String language, {
    String? text,
  }) async {
    final paste = find.byType(TextField);
    await tester.enterText(
      paste,
      text ?? 'Release QA Coffee USD4.50\nRelease QA Tea USD3.00',
    );
    await tester.tap(
      find.widgetWithText(
        FilledButton,
        language == 'en' ? 'Find products' : 'ابحث عن المنتجات',
      ),
    );
    await until(
      tester,
      () => find.byType(Checkbox).evaluate().length == (text == null ? 2 : 3),
    );
    await tester.pumpAndSettle();
    final button = find.widgetWithText(
      FilledButton,
      language == 'en'
          ? (text == null ? 'Add 2' : 'Add 3')
          : (text == null ? 'أضف 2' : 'أضف 3'),
    );
    return tester.widget<FilledButton>(button).onPressed!;
  }

  Future<void> clickSave(WidgetTester tester, VoidCallback save) async {
    await tester.runAsync(() async {
      save();
    });
    await tester.pump();
  }

  Future<List<Map<String, Object?>>> rows(WidgetTester tester) => observe(
    tester,
    () => AppDatabase.instance.db.query('products', orderBy: 'id'),
  );
  Future<void> close(WidgetTester tester, String language) async {
    final close = find.widgetWithText(
      FilledButton,
      language == 'en' ? 'Close' : 'إغلاق',
    );
    expect(tester.widget<FilledButton>(close).onPressed, isNotNull);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language offline Quick Add persists both native coffee/tea rows once and finishes with a usable Close',
      (tester) async {
        await mount(tester, language);
        final save = await review(tester, language);
        await clickSave(tester, save);
        await until(
          tester,
          () =>
              find
                  .text(
                    language == 'en' ? '2 products added.' : 'أُضيف 2 منتج.',
                  )
                  .evaluate()
                  .isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        final saved = await rows(tester);
        expect(saved, hasLength(2));
        expect(saved.map((r) => r['name']), [
          'Release QA Coffee',
          'Release QA Tea',
        ]);
        expect(saved.map((r) => r['sell_price']), [4.5, 3.0]);
        expect(saved.map((r) => r['stock_qty']), everyElement(0));
        expect(saved.map((r) => r['sku']).toSet(), hasLength(2));
        expect(saved.every((r) => (r['sku'] as String).isNotEmpty), isTrue);
        expect(saved.map((r) => r['barcode']), everyElement(''));
        expect(
          await observe(tester, () => AppDatabase.instance.db.query('orders')),
          isEmpty,
        );
        expect(container!.read(productListProvider).requireValue, hasLength(2));
        await clickSave(tester, save);
        expect(await rows(tester), saved);
        expect(service.attempted, hasLength(2));
        expect(find.byType(LinearProgressIndicator), findsNothing);
        await close(tester, language);
      },
    );
  }
  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language real SQLite second-row failure stops honestly without rollback/replay and refreshes confirmed products/categories',
      (tester) async {
        await tester.runAsync(
          () => AppDatabase.instance.db.execute(
            "CREATE TRIGGER fail_second_quick_add BEFORE INSERT ON products WHEN NEW.name='Release QA Tea' BEGIN SELECT RAISE(ABORT,'fictional row two failure'); END",
          ),
        );
        await mount(tester, language);
        final save = await review(
          tester,
          language,
          text:
              'Hot drinks\nRelease QA Coffee USD4.50\nCold drinks\nRelease QA Tea USD3.00\nLater\nRelease QA Water USD1.00',
        );
        await clickSave(tester, save);
        await until(
          tester,
          () =>
              find
                  .textContaining(
                    language == 'en'
                        ? 'Nothing is retried automatically'
                        : 'لا تُعاد محاولة',
                  )
                  .evaluate()
                  .isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining(
            language == 'en'
                ? 'Products confirmed added: 1'
                : 'تأكدت إضافة 1 منتج',
          ),
          findsOneWidget,
        );
        final saved = await rows(tester);
        expect(saved.single['name'], 'Release QA Coffee');
        expect(service.attempted, hasLength(2));
        expect(container!.read(productListProvider).requireValue, hasLength(1));
        expect(
          container!.read(categoryListProvider).requireValue.map((r) => r.name),
          containsAll(['Hot drinks', 'Cold drinks']),
        );
        expect(
          container!.read(categoryListProvider).requireValue.map((r) => r.name),
          isNot(contains('Later')),
        );
        await clickSave(tester, save);
        expect(await rows(tester), saved);
        expect(service.attempted, hasLength(2));
        await close(tester, language);
      },
    );
  }
  testWidgets(
    'committed row with lost response stays visible while only confirmed progress is reported and no batch retry is offered',
    (tester) async {
      service.throwAfterSecondCommit = true;
      await mount(tester, 'en');
      final save = await review(
        tester,
        'en',
        text:
            'Release QA Coffee USD4.50\nRelease QA Tea USD3.00\nRelease QA Water USD1.00',
      );
      await clickSave(tester, save);
      await until(
        tester,
        () =>
            find
                .textContaining('Nothing is retried automatically')
                .evaluate()
                .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('Products confirmed added: 1'),
        findsOneWidget,
      );
      expect(await rows(tester), hasLength(2));
      expect(service.attempted, hasLength(2));
      expect(container!.read(productListProvider).requireValue, hasLength(2));
      expect(
        find.textContaining('may already have been saved'),
        findsOneWidget,
      );
      final before = await rows(tester);
      await clickSave(tester, save);
      expect(await rows(tester), before);
      expect(service.attempted, hasLength(2));
      await close(tester, 'en');
    },
  );
  testWidgets(
    'category-read failure before any row releases busy and allows Close without claiming a successful batch',
    (tester) async {
      await mount(tester, 'en');
      final save = await review(tester, 'en');
      service.categoriesUnavailable = true;
      await clickSave(tester, save);
      await until(
        tester,
        () =>
            find
                .textContaining('Nothing is retried automatically')
                .evaluate()
                .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('Products confirmed added: 0'),
        findsOneWidget,
      );
      expect(service.attempted, isEmpty);
      expect(await rows(tester), isEmpty);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await close(tester, 'en');
    },
  );
  testWidgets(
    'an existing historical empty SKU is retained while new Quick Add rows get separate generated import SKUs',
    (tester) async {
      await tester.runAsync(
        () => service.create(
          const ProductEntity(
            id: 0,
            name: 'Historical blank identifier',
            sku: '',
            barcode: '',
            costPrice: 0,
            sellPrice: 2,
            stockQty: 4,
            lowStockThreshold: 5,
            currencyCode: 'USD',
          ),
        ),
      );
      final original =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('products'),
          ))!.single;
      await mount(tester, 'en');
      final save = await review(tester, 'en');
      await clickSave(tester, save);
      await until(
        tester,
        () => find.text('2 products added.').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      final all = await rows(tester);
      expect(all, hasLength(3));
      expect(all.first, original);
      expect(
        all.skip(1).every((r) => (r['sku'] as String).startsWith('IMP-')),
        isTrue,
      );
      await close(tester, 'en');
    },
  );
  testWidgets(
    'captured batch cannot be edited or dispatched twice while first real insert is pending',
    (tester) async {
      service.holdFirst = Completer<void>();
      await mount(tester, 'en');
      final save = await review(tester, 'en');
      await clickSave(tester, save);
      await until(tester, () => service.attempted.isNotEmpty);
      for (final checkbox in tester.widgetList<Checkbox>(
        find.byType(Checkbox),
      )) {
        expect(checkbox.onChanged, isNull);
      }
      for (final field in tester.widgetList<TextFormField>(
        find.byType(TextFormField),
      )) {
        expect(field.enabled, isFalse);
      }
      await clickSave(tester, save);
      expect(service.attempted, hasLength(1));
      service.holdFirst!.complete();
      await until(
        tester,
        () => find.text('2 products added.').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(await rows(tester), hasLength(2));
      expect(service.attempted, hasLength(2));
      await close(tester, 'en');
    },
  );
  Future<VoidCallback> formSave(
    WidgetTester tester,
    String name, {
    String? sku,
  }) async {
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Product Name'),
      name,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Sell Price'),
      '4.50',
    );
    if (sku != null) {
      await tester.enterText(find.widgetWithText(TextFormField, 'SKU'), sku);
    }
    final button = find.widgetWithText(FilledButton, 'Save');
    await tester.ensureVisible(button);
    return tester.widget<FilledButton>(button).onPressed!;
  }

  for (final mode in ['optional', 'hidden']) {
    testWidgets(
      '$mode ProductForm without SKU saves two products with distinct generated identifiers through actual SQLite',
      (tester) async {
        await tester.runAsync(
          () => PreferencesService().setString('product_code_mode', mode),
        );
        await mount(tester, 'en', productForm: true);
        for (final name in ['Form QA Coffee', 'Form QA Tea']) {
          final save = await formSave(tester, name);
          await clickSave(tester, save);
          await until(
            tester,
            () => find.byType(ProductFormScreen).evaluate().isEmpty,
          );
          expect(tester.takeException(), isNull);
          if (name == 'Form QA Coffee') {
            await tester.tap(find.byKey(const Key('open-quick-add')));
            await tester.pump();
            await until(
              tester,
              () =>
                  find
                      .widgetWithText(TextFormField, 'Product Name')
                      .evaluate()
                      .isNotEmpty,
            );
          }
        }
        final saved = await rows(tester);
        expect(saved, hasLength(2));
        expect(saved.map((r) => r['sku']).toSet(), hasLength(2));
        expect(
          saved.every((r) => (r['sku'] as String).startsWith('IMP-')),
          isTrue,
        );
      },
    );
  }
  testWidgets(
    'default required ProductForm still rejects missing SKU and preserves an explicit manual identifier',
    (tester) async {
      await mount(tester, 'en', productForm: true);
      var save = await formSave(tester, 'Manual QA Coffee');
      await clickSave(tester, save);
      await tester.pump();
      expect(await rows(tester), isEmpty);
      expect(find.byType(ProductFormScreen), findsOneWidget);
      save = await formSave(tester, 'Manual QA Coffee', sku: 'MANUAL-QA-1');
      await clickSave(tester, save);
      await until(
        tester,
        () => find.byType(ProductFormScreen).evaluate().isEmpty,
      );
      expect(tester.takeException(), isNull);
      expect((await rows(tester)).single['sku'], 'MANUAL-QA-1');
    },
  );
  testWidgets(
    'Quick Add known product limit preserves the confirmed row and does not label an unknown save',
    (tester) async {
      service.stopAtLimit = true;
      await mount(tester, 'en');
      final save = await review(tester, 'en');
      await clickSave(tester, save);
      await until(
        tester,
        () => find.textContaining('product limit').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('1 products added.'), findsOneWidget);
      expect(find.textContaining('could not be fully confirmed'), findsNothing);
      expect(await rows(tester), hasLength(1));
      expect(service.attempted, hasLength(2));
      await close(tester, 'en');
    },
  );
  testWidgets(
    'hidden ProductForm editing a historical blank SKU preserves the existing identifier and row',
    (tester) async {
      await tester.runAsync(
        () => PreferencesService().setString('product_code_mode', 'hidden'),
      );
      await tester.runAsync(
        () => service.create(
          const ProductEntity(
            id: 0,
            name: 'Historical product',
            sku: '',
            barcode: '',
            costPrice: 0,
            sellPrice: 4.5,
            stockQty: 0,
            lowStockThreshold: 5,
            currencyCode: 'USD',
          ),
        ),
      );
      final original =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('products'),
          ))!.single;
      await mount(
        tester,
        'en',
        productForm: true,
        productId: original['id'] as int,
      );
      final save = await formSave(tester, 'Reviewed historical product');
      await clickSave(tester, save);
      await until(
        tester,
        () => find.byType(ProductFormScreen).evaluate().isEmpty,
      );
      expect(tester.takeException(), isNull);
      final saved = await rows(tester);
      expect(saved, hasLength(1));
      expect(saved.single['id'], original['id']);
      expect(saved.single['sku'], '');
      expect(saved.single['name'], 'Reviewed historical product');
    },
  );
  testWidgets(
    'ProductForm lost post-commit response holds the exact generated SKU and offers only Close/review without duplicate creation',
    (tester) async {
      await tester.runAsync(
        () => PreferencesService().setString('product_code_mode', 'optional'),
      );
      await tester.runAsync(
        () => service.create(
          const ProductEntity(
            id: 0,
            name: 'Existing item',
            sku: 'EXISTING-QA',
            barcode: '',
            costPrice: 0,
            sellPrice: 1,
            stockQty: 0,
            lowStockThreshold: 5,
            currencyCode: 'USD',
          ),
        ),
      );
      service.throwAfterSecondCommit = true;
      await mount(tester, 'en', productForm: true);
      final save = await formSave(tester, 'Unconfirmed form product');
      await clickSave(tester, save);
      await until(
        tester,
        () =>
            find
                .byKey(const Key('product-save-unconfirmed'))
                .evaluate()
                .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
      expect(
        find.textContaining('may already have been saved'),
        findsOneWidget,
      );
      final saved = await rows(tester);
      expect(saved, hasLength(2));
      expect(saved.last['sku'], service.attempted.last.sku);
      await clickSave(tester, save);
      expect(await rows(tester), saved);
      expect(service.attempted, hasLength(2));
      await tester.tap(find.byKey(const Key('product-save-review-close')));
      await tester.pumpAndSettle();
      expect(find.byType(ProductFormScreen), findsNothing);
      await until(tester, () => container!.read(productListProvider).hasValue);
      expect(container!.read(productListProvider).requireValue, hasLength(2));
    },
  );
  testWidgets(
    'explicit duplicate manual SKU keeps the old product intact and shows localized review instead of raw SQLite details',
    (tester) async {
      await tester.runAsync(
        () => service.create(
          const ProductEntity(
            id: 0,
            name: 'Manual original',
            sku: 'MANUAL-DUP',
            barcode: '',
            costPrice: 0,
            sellPrice: 1,
            stockQty: 0,
            lowStockThreshold: 5,
            currencyCode: 'USD',
          ),
        ),
      );
      final original =
          (await tester.runAsync(
            () => AppDatabase.instance.db.query('products'),
          ))!.single;
      await mount(tester, 'en', productForm: true);
      final save = await formSave(
        tester,
        'Manual attempted duplicate',
        sku: 'MANUAL-DUP',
      );
      await clickSave(tester, save);
      await until(
        tester,
        () =>
            find
                .byKey(const Key('product-save-unconfirmed'))
                .evaluate()
                .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(await rows(tester), [original]);
      expect(service.attempted.last.sku, 'MANUAL-DUP');
      expect(find.textContaining('UNIQUE constraint'), findsNothing);
      await tester.tap(find.byKey(const Key('product-save-review-close')));
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'known pre-commit catalog validation remains editable and explicitly resaves the same generated identifier',
    (tester) async {
      await tester.runAsync(
        () => PreferencesService().setString('product_code_mode', 'optional'),
      );
      service.currencyChanged = true;
      await mount(tester, 'en', productForm: true);
      final save = await formSave(tester, 'Currency reviewed item');
      await clickSave(tester, save);
      await until(
        tester,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(await rows(tester), isEmpty);
      expect(find.byKey(const Key('product-save-unconfirmed')), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNotNull,
      );
      final originalSku = service.validated.single.sku;
      expect(service.attempted, isEmpty);
      service.currencyChanged = false;
      await clickSave(tester, save);
      await until(
        tester,
        () => find.byType(ProductFormScreen).evaluate().isEmpty,
      );
      expect((await rows(tester)).single['sku'], originalSku);
      expect(service.attempted, hasLength(1));
    },
  );
  testWidgets(
    'a catalog-looking error after actual local commit is terminal and cannot trigger another create',
    (tester) async {
      await tester.runAsync(
        () => PreferencesService().setString('product_code_mode', 'optional'),
      );
      await tester.runAsync(
        () => service.create(
          const ProductEntity(
            id: 0,
            name: 'Seed item',
            sku: 'SEED',
            barcode: '',
            costPrice: 0,
            sellPrice: 1,
            stockQty: 0,
            lowStockThreshold: 5,
            currencyCode: 'USD',
          ),
        ),
      );
      service.throwAfterSecondCommit = true;
      service.postCommitMessage = 'CATALOG_CURRENCY_CHANGED';
      await mount(tester, 'en', productForm: true);
      final save = await formSave(tester, 'Committed catalog-looking failure');
      await clickSave(tester, save);
      await until(
        tester,
        () =>
            find
                .byKey(const Key('product-save-unconfirmed'))
                .evaluate()
                .isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      final before = await rows(tester);
      expect(before, hasLength(2));
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
      await clickSave(tester, save);
      expect(await rows(tester), before);
      expect(service.attempted, hasLength(2));
      await tester.tap(find.byKey(const Key('product-save-review-close')));
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'held Form save freezes validated fields before metadata IO and blocks back/Escape and duplicate dispatch',
    (tester) async {
      await mount(tester, 'en', productForm: true);
      final save = await formSave(
        tester,
        'Validated draft',
        sku: 'VALIDATED-QA',
      );
      final name =
          tester
              .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Product Name'),
              )
              .controller!;
      final price =
          tester
              .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Sell Price'),
              )
              .controller!;
      shop.hold = Completer<void>();
      await clickSave(tester, save);
      await until(tester, () => shop.waiting);
      expect(tester.widget<Form>(find.byType(Form)).canPop, isFalse);
      for (final field in tester.widgetList<TextFormField>(
        find.byType(TextFormField),
      )) {
        expect(field.enabled, isFalse);
      }
      // Simulate already queued controller updates, even though new input is disabled.
      name.text = '';
      price.text = 'not a price';
      await clickSave(tester, save);
      await tester.binding.handlePopRoute();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(ProductFormScreen), findsOneWidget);
      expect(service.attempted, isEmpty);
      shop.hold!.complete();
      await until(
        tester,
        () => find.byType(ProductFormScreen).evaluate().isEmpty,
      );
      expect(tester.takeException(), isNull);
      final saved = await rows(tester);
      expect(saved.single['name'], 'Validated draft');
      expect(saved.single['sell_price'], 4.5);
      expect(saved.single['sku'], 'VALIDATED-QA');
      expect(service.attempted, hasLength(1));
    },
  );
  testWidgets(
    'Quick Add blocks back/Escape during the captured batch and releases dismissal after completion',
    (tester) async {
      service.holdFirst = Completer<void>();
      await mount(tester, 'en');
      final save = await review(tester, 'en');
      await clickSave(tester, save);
      await until(tester, () => service.attempted.isNotEmpty);
      expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isFalse);
      await tester.binding.handlePopRoute();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(service.attempted, hasLength(1));
      service.holdFirst!.complete();
      await until(
        tester,
        () => find.text('2 products added.').evaluate().isNotEmpty,
      );
      expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isTrue);
      await close(tester, 'en');
      expect(await rows(tester), hasLength(2));
      expect(service.attempted, hasLength(2));
    },
  );
  testWidgets(
    'same-ID local actor replacement during read-only Form preflight causes zero write dispatch',
    (tester) async {
      await mount(tester, 'en', productForm: true);
      final save = await formSave(tester, 'Stale actor draft', sku: 'STALE-QA');
      service.holdPreflight = Completer<void>();
      await clickSave(tester, save);
      await until(tester, () => service.validated.isNotEmpty);
      container!.read(currentUserProvider.notifier).state = const UserSession(
        id: 1,
        username: 'owner',
        displayName: 'Replacement Owner',
        role: 'owner',
      );
      service.holdPreflight!.complete();
      await until(
        tester,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(service.attempted, isEmpty);
      expect(await rows(tester), isEmpty);
      expect(find.byType(ProductFormScreen), findsOneWidget);
    },
  );
  testWidgets(
    'required SKU consisting only of spaces shows field validation before any save',
    (tester) async {
      await mount(tester, 'en', productForm: true);
      final save = await formSave(tester, 'Required whitespace', sku: '   ');
      await clickSave(tester, save);
      await tester.pump();
      expect(
        tester
            .state<FormFieldState<String>>(
              find.widgetWithText(TextFormField, 'SKU'),
            )
            .hasError,
        isTrue,
      );
      expect(service.attempted, isEmpty);
      expect(service.validated, isEmpty);
      expect(await rows(tester), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
