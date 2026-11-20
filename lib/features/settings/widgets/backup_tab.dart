import 'dart:io';
import 'package:cave_restaurants/app/router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/backup_product_identity.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'settings_shared.dart';
import 'backup_history_viewer.dart';
import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class BackupTab extends ConsumerStatefulWidget {
  const BackupTab({super.key});

  @override
  ConsumerState<BackupTab> createState() => _BackupTabState();
}

class _BackupTabState extends ConsumerState<BackupTab> {
  List<FileSystemEntity> _backups = [];
  bool _loading = true;
  bool _working = false;
  BackupProgress? _progress;
  BackupCancellation? _cancellation;
  String? _lastVerified;
  String? _lastVerifiedPath;
  void _onProgress(BackupProgress value) {
    if (mounted) setState(() => _progress = value);
  }

  String? _lastAutoBackupDate;
  BackupSettings _backupSettings = const BackupSettings();

  String _todayKey() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    _loadBackups();
  }

  TimeOfDay _timeFromStoredValue(String value) {
    final parts = value.split(':');
    if (parts.length != 2) return const TimeOfDay(hour: 2, minute: 0);
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) {
      return const TimeOfDay(hour: 2, minute: 0);
    }
    return TimeOfDay(
      hour: hour.clamp(0, 23).toInt(),
      minute: minute.clamp(0, 59).toInt(),
    );
  }

  String _timeToStoredValue(TimeOfDay time) {
    return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _saveBackupSettings(BackupSettings settings) async {
    await ref
        .read(backupServiceProvider)
        .saveSettings(ref.read(preferencesServiceProvider), settings);
    if (mounted) {
      setState(() => _backupSettings = settings);
    }
    await _loadBackups();
  }

  Future<void> _pickBackupDestination() async {
    final selectedPath = await FilePicker.platform.getDirectoryPath();
    if (selectedPath == null) return;
    await _saveBackupSettings(
      BackupSettings(
        autoBackupEnabled: _backupSettings.autoBackupEnabled,
        autoBackupTime: _backupSettings.autoBackupTime,
        backupDestinationPath: selectedPath,
        autoBackupRetentionDays: _backupSettings.autoBackupRetentionDays,
      ),
    );
  }

  Future<void> _clearBackupDestination() async {
    await _saveBackupSettings(
      BackupSettings(
        autoBackupEnabled: _backupSettings.autoBackupEnabled,
        autoBackupTime: _backupSettings.autoBackupTime,
        backupDestinationPath: null,
        autoBackupRetentionDays: _backupSettings.autoBackupRetentionDays,
      ),
    );
  }

  Future<void> _loadBackups() async {
    try {
      final backupService = ref.read(backupServiceProvider);
      final prefs = ref.read(preferencesServiceProvider);
      await backupService.ensureScheduledAutoBackup(prefs);

      final settings = await backupService.loadSettings(prefs);

      final lastAuto = await prefs.getString(
        BackupService.lastAutoBackupDateKey,
      );
      final lastVerifiedPath = await prefs.getString(
        BackupService.lastVerifiedBackupPathKey,
      );
      final lastVerified = await prefs.getString(
        BackupService.lastVerifiedBackupAtKey,
      );
      final backups = await backupService.listBackups(
        destinationPath: settings.backupDestinationPath,
      );
      if (mounted) {
        // Refresh the app-shell monitor when the backup view is refreshed.
        ref.invalidate(localStorageHealthProvider);
        setState(() {
          _lastVerified = lastVerified;
          _lastVerifiedPath = lastVerifiedPath;
          _lastAutoBackupDate = lastAuto;
          _backupSettings = settings;
          _backups = backups;
          _loading = false;
        });
      }
    } catch (e, st) {
      debugPrint('[Settings][Backup] Failed to load backups: $e');
      debugPrint(st.toString());
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _previewBackupDb() async {
    final t = AppLocalizations.of(context);
    String? path;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['db', 'zip'],
      );
      if (result == null || result.files.first.path == null) return;
      path = result.files.first.path!;
    } catch (e, st) {
      debugPrint('[Settings][Backup] DB picker failed: $e');
      debugPrint(st.toString());
      if (mounted) {
        CaveToast.show(context, t.tr('backupDbPickFailed'));
      }
      path = await _promptDbPath(t);
      if (path == null || path.isEmpty) return;
    }
    if (!mounted) return;
    setState(() => _working = true);
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => BackupHistoryViewer(source: path!),
      );
    } catch (e, st) {
      debugPrint('[Settings][Backup] DB preview failed for "$path": $e');
      debugPrint(st.toString());
      if (mounted) {
        CaveToast.show(
          context,
          '${t.tr('backupDbPreviewFailed')} (${e.toString()})',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<String?> _promptDbPath(AppLocalizations t) async {
    final ctrl = TextEditingController();
    final result = await showDialog<String?>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('backupDbPathTitle')),
            content: TextField(
              controller: ctrl,
              decoration: InputDecoration(
                labelText: t.tr('backupDbPathLabel'),
                hintText: t.tr('backupDbPathHint'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                child: Text(t.tr('previewDb')),
              ),
            ],
          ),
    );
    return result?.trim();
  }

  Future<void> _createBackup() async {
    setState(() {
      _working = true;
      _progress = const BackupProgress('preparing');
    });
    _cancellation = BackupCancellation();
    final t = AppLocalizations.of(context);
    try {
      final path = await ref
          .read(backupServiceProvider)
          .createBackup(
            destinationPath: _backupSettings.backupDestinationPath,
            onProgress: _onProgress,
            cancellation: _cancellation,
          );
      if (mounted) {
        CaveToast.show(context, '${t.tr('backupCreated')}: $path');
      }
    } catch (error) {
      if (mounted) {
        CaveToast.show(
          context,
          t.tr(error is BackupCancelled ? 'backupCancelled' : 'backupFailed'),
        );
      }
    } finally {
      _cancellation = null;
      if (mounted) {
        setState(() {
          _working = false;
          _progress = null;
        });
        await _loadBackups();
      }
    }
  }

  Future<void> _restoreBackup(String path) async {
    final t = AppLocalizations.of(context);
    final confirm = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.tr('restoreBackup')),
            content: Text(t.tr('restoreWarning')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t.tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t.tr('restore')),
              ),
            ],
          ),
    );
    if (confirm != true || !mounted) return;

    final navigator = Navigator.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _working = true);
    String message;
    try {
      await ref
          .read(backupServiceProvider)
          .restoreBackup(path, onProgress: _onProgress);
      if (navigator.mounted) {
        // A restored identity must sign in again; discard rows and permissions from the replaced database.
        container.invalidate(productServiceProvider);
        container.invalidate(customerServiceProvider);
        container.invalidate(productListProvider);
        container.invalidate(categoryListProvider);
        container.invalidate(brandListProvider);
        container.invalidate(localCustomerDataProvider);
        container.invalidate(currencyListProvider);
        container.invalidate(localOrderDataProvider);
        container.invalidate(shopProfileProvider);
        container.invalidate(posLicenseProvider);
        container.invalidate(licenseStatusProvider);
        container.invalidate(localCapacityProvider);
        container.invalidate(localSignInModeProvider);
        container.invalidate(authBypassEnabledProvider);
        container.invalidate(showPremiumFeaturesProvider);
        container.invalidate(ownerRecoveryKeyProvider);
        container.invalidate(cloudSyncServiceProvider);
        container.invalidate(cloudSyncLinkedEmailProvider);
        container.invalidate(cloudSyncLinkedShopIdProvider);
        container.invalidate(cloudSyncLinkedShopNameProvider);
        container.invalidate(cloudSyncEnabledProvider);
        container.invalidate(cloudCapacityProvider);
        container.invalidate(cloudSyncPosSyncEnabledProvider);
        container.invalidate(cloudSyncPendingCountProvider);
        container.invalidate(cloudSyncSyncStatusProvider);
        container.invalidate(shopPaymentsProvider);
        container.invalidate(whishSettingsProvider);
        container.invalidate(barcodeGenFormatProvider);
        container.invalidate(barcodeGenCounterProvider);
        container.invalidate(productImagesEnabledProvider);
        container.invalidate(posImageOnlyModeProvider);
        container.invalidate(stockValidationEnabledProvider);
        container.invalidate(shiftFeatureEnabledProvider);
        container.invalidate(activeShiftProvider);
        container.invalidate(localStorageHealthProvider);
        container.read(cartProvider.notifier).clear();
        container.read(activeTableProvider.notifier).state = null;
        container.read(includeArchivedOrdersProvider.notifier).state = false;
        container.invalidate(restaurantModeProvider);
        container.invalidate(restaurantPlanProvider);
        container.invalidate(dueOrdersProvider);
        container.invalidate(allOrderCountProvider);
        container.read(currentUserProvider.notifier).state = null;
        navigator.pushNamedAndRemoveUntil(Routes.login, (_) => false);
      }
      message = t.tr('backupRestored');
    } catch (e) {
      final error = e.toString();
      final detail =
          error.contains(BackupProductIdentity.unknown)
              ? t.tr('backupUnmarkedRecovery')
              : error.contains(BackupProductIdentity.mismatch)
              ? t.tr('backupWrongProduct')
              : error;
      message = t.tr('restoreFailed').replaceAll('{error}', detail);
    }
    if (!mounted) return;
    setState(() {
      _working = false;
      _progress = null;
    });
    CaveToast.show(context, message);
    await _loadBackups();
  }

  Future<void> _importBackup() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip', 'db'],
    );
    if (mounted && result != null && result.files.first.path != null) {
      await _restoreBackup(result.files.first.path!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storageHealth = ref.watch(localStorageHealthProvider).valueOrNull;
    final t = AppLocalizations.of(context);
    final todayDone = _lastAutoBackupDate == _todayKey();
    final cs = Theme.of(context).colorScheme;
    final backupTime = _timeFromStoredValue(_backupSettings.autoBackupTime);

    return SingleChildScrollView(
      padding: kSettingsPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_progress != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    LinearProgressIndicator(value: _progress!.fraction),
                    const SizedBox(height: 8),
                    Text(t.tr('backupStage_${_progress!.stage}')),
                    if (_progress!.totalSteps > 0)
                      Text(
                        t
                            .tr('backupStepsProgress')
                            .replaceAll(
                              '{done}',
                              '${_progress!.completedSteps}',
                            )
                            .replaceAll('{total}', '${_progress!.totalSteps}'),
                      ),
                    if (_cancellation != null)
                      TextButton(
                        onPressed: () => _cancellation?.cancel(),
                        child: Text(t.tr('cancel')),
                      ),
                  ],
                ),
              ),
            ),
          if (_lastVerified != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text('${t.tr('backupLastVerified')}: $_lastVerified'),
            ),
          if (_lastVerifiedPath != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: SelectableText(
                _lastVerifiedPath!,
                textDirection: TextDirection.ltr,
              ),
            ),
          if (storageHealth != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.tr('localStorageTitle'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      t
                          .tr('localRecordCounts')
                          .replaceAll('{products}', '${storageHealth.products}')
                          .replaceAll(
                            '{customers}',
                            '${storageHealth.customers}',
                          )
                          .replaceAll('{orders}', '${storageHealth.orders}'),
                    ),
                    Text(
                      t
                          .tr('localStorageSize')
                          .replaceAll(
                            '{size}',
                            ((storageHealth.databaseBytes +
                                        storageHealth.imageBytes) /
                                    1048576)
                                .toStringAsFixed(1),
                          ),
                    ),
                    if (storageHealth.freeBytes != null)
                      Text(
                        t
                            .tr('localDiskFree')
                            .replaceAll(
                              '{size}',
                              (storageHealth.freeBytes! / 1073741824)
                                  .toStringAsFixed(1),
                            ),
                      ),
                    if (storageHealth.lowSpace)
                      Text(
                        t.tr('localDiskLow'),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          SettingsSectionCard(
            title: t.tr('autoBackupEnabled'),
            subtitle: t.tr('autoBackupEnabledDesc'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.tr('autoBackupEnabled')),
                  subtitle: Text(t.tr('autoBackupEnabledDesc')),
                  value: _backupSettings.autoBackupEnabled,
                  onChanged:
                      _working
                          ? null
                          : (v) => _saveBackupSettings(
                            BackupSettings(
                              autoBackupEnabled: v,
                              autoBackupTime: _backupSettings.autoBackupTime,
                              backupDestinationPath:
                                  _backupSettings.backupDestinationPath,
                              autoBackupRetentionDays:
                                  _backupSettings.autoBackupRetentionDays,
                            ),
                          ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(t.tr('autoBackupTime')),
                        subtitle: Text(
                          MaterialLocalizations.of(
                            context,
                          ).formatTimeOfDay(backupTime),
                        ),
                      ),
                    ),
                    OutlinedButton(
                      onPressed:
                          !_backupSettings.autoBackupEnabled || _working
                              ? null
                              : () async {
                                final picked = await showTimePicker(
                                  context: context,
                                  initialTime: backupTime,
                                );
                                if (picked == null) return;
                                await _saveBackupSettings(
                                  BackupSettings(
                                    autoBackupEnabled:
                                        _backupSettings.autoBackupEnabled,
                                    autoBackupTime: _timeToStoredValue(picked),
                                    backupDestinationPath:
                                        _backupSettings.backupDestinationPath,
                                    autoBackupRetentionDays:
                                        _backupSettings.autoBackupRetentionDays,
                                  ),
                                );
                              },
                      child: Text(t.tr('change')),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  t.tr('backupDestination'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                Text(
                  _backupSettings.backupDestinationPath ??
                      t.tr('backupDestinationDefault'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _working ? null : _pickBackupDestination,
                      icon: const Icon(Icons.folder_open),
                      label: Text(t.tr('chooseFolder')),
                    ),
                    OutlinedButton(
                      onPressed:
                          _working ||
                                  _backupSettings.backupDestinationPath == null
                              ? null
                              : _clearBackupDestination,
                      child: Text(t.tr('useDefaultLocation')),
                    ),
                  ],
                ),
              ],
            ),
          ),
          kSettingsSectionGap,
          Card(
            color: cs.secondaryContainer.withValues(alpha: 0.45),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.shield_outlined, color: cs.primary),
                      const SizedBox(width: 8),
                      Text(
                        t.tr('backupHintTitle'),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(t.tr('backupHintBody')),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        todayDone ? Icons.check_circle : Icons.info_outline,
                        size: 18,
                        color: todayDone ? CaveStatus.success : cs.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          todayDone
                              ? t.tr('backupTodayDone')
                              : t.tr('backupTodayPending'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${t.tr('backupLastAutoDate')}: ${_lastAutoBackupDate ?? t.tr('backupNever')}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          kSettingsSectionGap,
          SettingsSectionCard(
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _working ? null : _createBackup,
                  icon: const Icon(Icons.backup),
                  label: Text(t.tr('createBackup')),
                ),
                OutlinedButton.icon(
                  onPressed: _working ? null : _importBackup,
                  icon: const Icon(Icons.upload_file),
                  label: Text(t.tr('importBackup')),
                ),
                OutlinedButton.icon(
                  onPressed: _working ? null : _previewBackupDb,
                  icon: const Icon(Icons.visibility_outlined),
                  label: Text(t.tr('previewDb')),
                ),
                if (_working)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          SettingsSectionCard(
            title: t.tr('availableBackups'),
            child:
                _loading
                    ? const CircularProgressIndicator()
                    : _backups.isEmpty
                    ? Text(t.tr('noBackups'))
                    : Column(
                      children:
                          _backups.map((b) {
                            final name = p.basename(b.path);
                            final isAuto = name.endsWith('.db');
                            return Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                leading: Icon(
                                  isAuto ? Icons.schedule : Icons.archive,
                                ),
                                title: Text(name),
                                subtitle: Text(
                                  t.tr(
                                    isAuto
                                        ? 'backupKindAuto'
                                        : 'backupKindManual',
                                  ),
                                ),
                                onTap:
                                    () => showDialog<void>(
                                      context: context,
                                      builder:
                                          (_) => BackupHistoryViewer(
                                            source: b.path,
                                          ),
                                    ),
                                trailing: TextButton(
                                  onPressed: () => _restoreBackup(b.path),
                                  child: Text(t.tr('restore')),
                                ),
                              ),
                            );
                          }).toList(),
                    ),
          ),
        ],
      ),
    );
  }
}
