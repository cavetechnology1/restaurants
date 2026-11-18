import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/app_info_service.dart';
import 'package:cave_restaurants/core/database/restore_recovery.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  int calls = 0;
  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    return root;
  }
}

class _EagerPaths extends PathProviderPlatform {
  _EagerPaths(this.root);
  final String root;
  int calls = 0;
  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    await Directory(root).create(recursive: true);
    return root;
  }
}

Map<String, String> get _identity => {
  'appId': IsolatedBetaRuntime.appId,
  'appName': IsolatedBetaRuntime.appName,
  'appVersion': '1.0.0',
  'appBuild': '1',
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (IsolatedBetaRuntime.enabled &&
      IsolatedBetaRuntime.incompatibleFlagsRequested) {
    test(
      'beta rejects source-compiled online or QA opt-ins before identity and storage IO',
      () async {
        var identities = 0, candidates = 0;
        final paths = _EagerPaths('/unreachable-beta-root');
        await expectLater(
          IsolatedBetaRuntime.prepare(
            identityProbe: () async {
              identities++;
              return _identity;
            },
            supportCandidateProbe: () async {
              candidates++;
              return paths.root;
            },
            isMacOS: true,
          ),
          throwsA(
            predicate(
              (e) =>
                  e is StateError &&
                  e.message == 'BETA_INCOMPATIBLE_BUILD_FLAGS',
            ),
          ),
        );
        expect(identities, 0);
        expect(candidates, 0);
        expect(paths.calls, 0);
      },
    );
    return;
  }
  late Directory base;
  late PathProviderPlatform originalPaths;
  late _Paths paths;
  setUp(() async {
    IsolatedBetaRuntime.resetForTesting();
    originalPaths = PathProviderPlatform.instance;
    final temp = await Directory.systemTemp.createTemp('owned-runtime-');
    base = Directory(await temp.resolveSymbolicLinks());
    paths = _Paths(
      '${base.path}/Library/Application Support/${IsolatedBetaRuntime.betaAppId}',
    );
    PathProviderPlatform.instance = paths;
  });
  tearDown(() async {
    IsolatedBetaRuntime.resetForTesting();
    PathProviderPlatform.instance = originalPaths;
    await base.delete(recursive: true);
  });
  Future<void> prepare([Map<String, String>? value]) =>
      IsolatedBetaRuntime.prepare(
        identityProbe: () async => value ?? _identity,
        supportCandidateProbe: () async => paths.root,
        isMacOS: true,
      );

  test(
    'wrong compiled channel and missing native identity fail before support access',
    () async {
      for (final id in [
        '',
        IsolatedBetaRuntime.enabled
            ? IsolatedBetaRuntime.canonicalAppId
            : IsolatedBetaRuntime.betaAppId,
      ]) {
        await expectLater(
          prepare({..._identity, 'appId': id}),
          throwsStateError,
        );
        expect(paths.calls, 0);
        expect(await Directory(paths.root).exists(), isFalse);
      }
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(IsolatedBetaRuntime.identityChannel);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            throw MissingPluginException('owned unavailable identity'),
      );
      try {
        await expectLater(
          IsolatedBetaRuntime.prepare(isMacOS: true),
          throwsA(isA<MissingPluginException>()),
        );
        expect(paths.calls, 0);
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
      }
    },
  );
  test(
    'private root survives bootstrap reset without adopting canonical sibling',
    () async {
      final sibling = File(
        '${base.path}/Library/Application Support/${IsolatedBetaRuntime.canonicalAppId}/sentinel',
      );
      await sibling.parent.create(recursive: true);
      await sibling.writeAsString('canonical untouched');
      await prepare();
      if (IsolatedBetaRuntime.enabled) {
        expect(await AppInfoService.versionLabel(), 'Isolated Beta | v1.0.0+1');
        final file = File('${paths.root}/restart.txt');
        await IsolatedBetaRuntime.guardOwnedPath(file.path);
        IsolatedBetaRuntime.guardOwnedPathSync(file.path);
        await file.writeAsString('persistent');
        final marker =
            await File(
              '${paths.root}/${IsolatedBetaRuntime.markerName}',
            ).readAsString();
        IsolatedBetaRuntime.resetForTesting();
        await prepare();
        expect(await file.readAsString(), 'persistent');
        expect(
          await File(
            '${paths.root}/${IsolatedBetaRuntime.markerName}',
          ).readAsString(),
          marker,
        );
        await expectLater(
          IsolatedBetaRuntime.guardOwnedPath(sibling.path),
          throwsA(isA<FileSystemException>()),
        );
      } else {
        expect(paths.calls, 0);
      }
      expect(await sibling.readAsString(), 'canonical untouched');
    },
  );
  test(
    'beta refuses nonempty unowned root and linked root before adoption',
    () async {
      await Directory(paths.root).create(recursive: true);
      final sentinel = File('${paths.root}/unowned');
      await sentinel.writeAsString('retain');
      if (IsolatedBetaRuntime.enabled) {
        await expectLater(prepare(), throwsA(isA<FileSystemException>()));
        expect(
          await File(
            '${paths.root}/${IsolatedBetaRuntime.markerName}',
          ).exists(),
          isFalse,
        );
        expect(await sentinel.readAsString(), 'retain');
        await Directory(paths.root).delete(recursive: true);
        final outside = Directory('${base.path}/outside');
        await outside.create();
        await Link(paths.root).create(outside.path);
        await expectLater(prepare(), throwsA(isA<FileSystemException>()));
        expect(await outside.list().toList(), isEmpty);
      } else {
        await prepare();
        expect(await sentinel.readAsString(), 'retain');
        expect(paths.calls, 0);
      }
    },
  );
  test(
    'beta guards database sidecars backup and recovery links before readiness',
    () async {
      await prepare();
      if (!IsolatedBetaRuntime.enabled) {
        expect(paths.calls, 0);
        return;
      }
      IsolatedBetaRuntime.resetForTesting();
      final outside = File('${base.path}/outside-sentinel');
      await outside.writeAsString('untouched');
      final db = IsolatedBetaRuntime.databaseFileName;
      for (final name in [
        db,
        '$db-wal',
        '$db-shm',
        '$db-journal',
        '.restore-state.json',
        '.restore-state.json.tmp',
        'backups',
        'receipts',
      ]) {
        final link = Link('${paths.root}/$name');
        await link.create(outside.path);
        await expectLater(
          prepare(),
          throwsA(isA<FileSystemException>()),
          reason: name,
        );
        expect(() => IsolatedBetaRuntime.rootPath, throwsStateError);
        await link.delete();
      }
      final work = Directory('${paths.root}/.restore_owned');
      await work.create();
      final previous = Directory('${work.path}/previous');
      await previous.create();
      final candidate = Directory('${work.path}/candidate');
      await candidate.create();
      await File('${paths.root}/$db').writeAsString('owned old file');
      await File('${candidate.path}/$db').writeAsString('owned new file');
      final journal = File('${paths.root}/.restore-state.json');
      await journal.writeAsString(
        jsonEncode({
          'version': 1,
          'work': '.restore_owned',
          'entries': [
            {'name': db, 'existed': true},
          ],
        }),
      );
      for (final relative in [
        'previous',
        'candidate',
        'previous/$db',
        'candidate/$db',
        'previous/$db-wal',
        'candidate/$db-shm',
        'candidate/$db-journal',
      ]) {
        final path = '${work.path}/$relative';
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await Directory(path).delete(recursive: true);
        }
        if (type == FileSystemEntityType.file) await File(path).delete();
        final link = Link(path);
        await link.parent.create(recursive: true);
        await link.create(outside.path);
        await expectLater(
          prepare(),
          throwsA(isA<FileSystemException>()),
          reason: relative,
        );
        await link.delete();
        if (relative == 'previous') await previous.create();
        if (relative == 'candidate') await candidate.create();
        if (!await File('${candidate.path}/$db').exists()) {
          await File('${candidate.path}/$db').writeAsString('owned new file');
        }
      }
      await journal.writeAsString(
        jsonEncode({
          'version': 1,
          'work': '.restore_owned',
          'entries': [
            {'name': 'pos_desktop.db', 'existed': true},
          ],
        }),
      );
      await expectLater(prepare(), throwsFormatException);
      expect(await outside.readAsString(), 'untouched');
    },
  );
  test(
    'native label fallback remains canonical only while beta metadata is fail closed',
    () async {
      const packageChannel = MethodChannel(
        'dev.fluttercommunity.plus/package_info',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        packageChannel,
        (_) async =>
            throw MissingPluginException('synthetic unavailable label'),
      );
      try {
        if (IsolatedBetaRuntime.enabled) {
          await AppInfoService.initialize();
          expect(() => AppInfoService.backupIdentity, throwsStateError);
          for (final field in ['appName', 'appVersion', 'appBuild']) {
            final missing = Map<String, String>.of(_identity)..remove(field);
            await expectLater(prepare(missing), throwsStateError);
            expect(paths.calls, 0);
            expect(() => AppInfoService.backupIdentity, throwsStateError);
          }
          await expectLater(
            prepare({..._identity, 'appVersion': 'unknown'}),
            throwsStateError,
          );
          await expectLater(
            prepare({..._identity, 'appBuild': ''}),
            throwsStateError,
          );
          expect(paths.calls, 0);
        } else {
          await prepare({'appId': IsolatedBetaRuntime.canonicalAppId});
          expect(paths.calls, 0);
          await AppInfoService.initialize();
          expect(
            AppInfoService.backupIdentity['appName'],
            IsolatedBetaRuntime.canonicalAppName,
          );
          expect(AppInfoService.backupIdentity['appVersion'], 'unknown');
          expect(AppInfoService.backupIdentity.containsKey('appId'), isFalse);
          IsolatedBetaRuntime.resetForTesting();
          var probed = false;
          await IsolatedBetaRuntime.prepare(
            isMacOS: false,
            identityProbe: () async {
              probed = true;
              throw StateError(
                'Other canonical platforms must not probe this channel',
              );
            },
          );
          expect(probed, isFalse);
        }
      } finally {
        messenger.setMockMethodCallHandler(packageChannel, null);
      }
    },
  );

  test(
    'beta rejects missing mismatched roots and altered ownership markers',
    () async {
      if (!IsolatedBetaRuntime.enabled) {
        await prepare();
        expect(paths.calls, 0);
        return;
      }
      await expectLater(
        IsolatedBetaRuntime.prepare(
          identityProbe: () async => _identity,
          supportCandidateProbe: () async => null,
          isMacOS: true,
        ),
        throwsStateError,
      );
      final wrong = _Paths(
        '${base.path}/Library/Application Support/${IsolatedBetaRuntime.canonicalAppId}',
      );
      await expectLater(
        IsolatedBetaRuntime.prepare(
          identityProbe: () async => _identity,
          supportCandidateProbe: () async => wrong.root,
          isMacOS: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await Directory(wrong.root).exists(), isFalse);
      await prepare();
      final marker = File('${paths.root}/${IsolatedBetaRuntime.markerName}');
      IsolatedBetaRuntime.resetForTesting();
      final original = await marker.readAsString();
      await marker.writeAsString('{}');
      await expectLater(prepare(), throwsFormatException);
      expect(await marker.readAsString(), '{}');
      await marker.writeAsString(original);
      await marker.delete();
      await expectLater(prepare(), throwsA(isA<FileSystemException>()));
      expect(await marker.exists(), isFalse);
    },
  );

  test(
    'beta recovery independently rejects unknown destructive roots and links',
    () async {
      await prepare();
      if (!IsolatedBetaRuntime.enabled) {
        expect(paths.calls, 0);
        return;
      }
      final outside = File('${base.path}/destructive-sentinel');
      await outside.writeAsString('preserve');
      await expectLater(
        RestoreRecovery.recover(base.path),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        RestoreRecovery.remove(outside.path),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        RestoreRecovery.move(outside.path, '${paths.root}/moved'),
        throwsA(isA<FileSystemException>()),
      );
      final owner = File('${paths.root}/${IsolatedBetaRuntime.markerName}');
      final ownerBytes = await owner.readAsBytes();
      await expectLater(
        RestoreRecovery.remove(paths.root),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        RestoreRecovery.remove(owner.path),
        throwsA(isA<FileSystemException>()),
      );
      final source = File('${paths.root}/unknown.txt');
      await source.writeAsString('retain');
      await expectLater(
        RestoreRecovery.move(source.path, owner.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await owner.readAsBytes(), ownerBytes);
      expect(await source.readAsString(), 'retain');
      final link = Link('${paths.root}/linked-destination');
      await link.create(outside.path);
      await expectLater(
        RestoreRecovery.remove(link.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await outside.readAsString(), 'preserve');
      expect(
        await FileSystemEntity.type(link.path, followLinks: false),
        FileSystemEntityType.link,
      );
    },
  );

  test(
    'read-only candidate precedes an eager provider and prevents escaped mkdir',
    () async {
      if (!IsolatedBetaRuntime.enabled) {
        await prepare();
        expect(paths.calls, 0);
        return;
      }
      final canary = _EagerPaths('${base.path}/eager-provider-positive-canary');
      expect(await canary.getApplicationSupportPath(), canary.root);
      expect(canary.calls, 1);
      expect(await Directory(canary.root).exists(), isTrue);
      await Directory(canary.root).delete();
      final library = Directory('${base.path}/Library');
      await library.create();
      final outside = Directory('${base.path}/outside');
      await outside.create();
      final ancestor = Link('${library.path}/Application Support');
      await ancestor.create(outside.path);
      final eager = _EagerPaths(paths.root);
      PathProviderPlatform.instance = eager;
      await expectLater(
        IsolatedBetaRuntime.prepare(
          identityProbe: () async => _identity,
          supportCandidateProbe: () async => paths.root,
          isMacOS: true,
        ),
        throwsA(
          predicate(
            (e) => e is FileSystemException && e.message == 'BETA_LINK_REFUSED',
          ),
        ),
      );
      expect(eager.calls, 0);
      expect(
        await Directory(
          '${outside.path}/${IsolatedBetaRuntime.betaAppId}',
        ).exists(),
        isFalse,
      );
      expect(await outside.list(followLinks: false).toList(), isEmpty);
      await ancestor.delete();
      final safe = _EagerPaths(paths.root);
      PathProviderPlatform.instance = safe;
      await IsolatedBetaRuntime.prepare(
        identityProbe: () async => _identity,
        supportCandidateProbe: () async => paths.root,
        isMacOS: true,
      );
      expect(safe.calls, 0);
      expect(
        await PathProviderPlatform.instance.getApplicationSupportPath(),
        paths.root,
      );
      expect(IsolatedBetaRuntime.rootPath, paths.root);
    },
  );

  test(
    'canonical web bypass does not invoke the macOS identity or path channels',
    () async {
      var identities = 0, candidates = 0;
      final operation = IsolatedBetaRuntime.prepare(
        identityProbe: () async {
          identities++;
          throw StateError('web must not request native identity');
        },
        supportCandidateProbe: () async {
          candidates++;
          return paths.root;
        },
        isWeb: true,
      );
      if (IsolatedBetaRuntime.enabled) {
        await expectLater(operation, throwsUnsupportedError);
      } else {
        await operation;
      }
      expect(identities, 0);
      expect(candidates, 0);
      expect(paths.calls, 0);
    },
  );

  testWidgets(
    'hung native identity bridge fails bounded before support access',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel(IsolatedBetaRuntime.identityChannel);
      final reply = Completer<Map<String, String>>();
      messenger.setMockMethodCallHandler(channel, (_) async => reply.future);
      try {
        final failure = expectLater(
          IsolatedBetaRuntime.prepare(isMacOS: true),
          throwsA(isA<TimeoutException>()),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await failure;
        expect(paths.calls, 0);
        expect(
          await tester.runAsync(() => Directory(paths.root).exists()),
          isFalse,
        );
        reply.complete(_identity);
        await tester.pump();
      } finally {
        if (!reply.isCompleted) reply.complete(_identity);
        messenger.setMockMethodCallHandler(channel, null);
      }
    },
  );
}
