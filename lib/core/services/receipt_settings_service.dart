import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Receipt layout settings stored in the settings table.
class ReceiptSettings {
  final String logoPosition; // 'top' | 'left' | 'none'
  final double fontSize;
  final bool showTaxId;
  final bool showCustomerInfo;
  final String? socialMedia; // e.g. Instagram, TikTok handles
  final String? customField1Label;
  final String? customField1Value;
  final String? customField2Label;
  final String? customField2Value;
  final String? thankYouMessage;

  const ReceiptSettings({
    this.logoPosition = 'top',
    this.fontSize = 9.0,
    this.showTaxId = true,
    this.showCustomerInfo = true,
    this.socialMedia,
    this.customField1Label,
    this.customField1Value,
    this.customField2Label,
    this.customField2Value,
    this.thankYouMessage = 'Thank you!',
  });
}

/// Manages receipt layout customization settings.
class ReceiptSettingsService {
  final _db = AppDatabase.instance;

  static const _prefix = 'receipt_';

  Future<void> _ensureTable() async {
    await _db.db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<String?> _get(String key) async {
    await _ensureTable();
    final rows = await _db.db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['$_prefix$key'],
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> _set(String key, String value) async {
    await _ensureTable();
    await _db.db.insert('app_settings', {
      'key': '$_prefix$key',
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<ReceiptSettings> load() async {
    return ReceiptSettings(
      logoPosition: await _get('logo_position') ?? 'top',
      fontSize: double.tryParse(await _get('font_size') ?? '') ?? 9.0,
      showTaxId: (await _get('show_tax_id')) != 'false',
      showCustomerInfo: (await _get('show_customer_info')) != 'false',
      socialMedia: await _get('social_media'),
      customField1Label: await _get('custom_field_1_label'),
      customField1Value: await _get('custom_field_1_value'),
      customField2Label: await _get('custom_field_2_label'),
      customField2Value: await _get('custom_field_2_value'),
      thankYouMessage: await _get('thank_you') ?? 'Thank you!',
    );
  }

  Future<void> save(ReceiptSettings s) async {
    await _set('logo_position', s.logoPosition);
    await _set('font_size', s.fontSize.toString());
    await _set('show_tax_id', s.showTaxId.toString());
    await _set('show_customer_info', s.showCustomerInfo.toString());
    await _set('social_media', s.socialMedia ?? '');
    await _set('custom_field_1_label', s.customField1Label ?? '');
    await _set('custom_field_1_value', s.customField1Value ?? '');
    await _set('custom_field_2_label', s.customField2Label ?? '');
    await _set('custom_field_2_value', s.customField2Value ?? '');
    await _set('thank_you', s.thankYouMessage ?? 'Thank you!');
  }
}
