/// The shop's notifications (the bell): written by Cloud Functions into
/// shops/{shopId}/notifications, shown by the web console, the phone app and
/// this till. The same rules as the web (notifications.js) and the phone app
/// (notifications.dart).
library;

class ShopNotification {
  const ShopNotification({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.readAt,
  });

  final String id;
  final String type;
  final Map<String, String> title;
  final Map<String, String> body;
  final DateTime? createdAt;
  final DateTime? readAt;

  bool get isUnread => readAt == null;

  /// A notification from a decoded Firestore document.
  factory ShopNotification.fromFields(String id, Map<String, dynamic> f) {
    Map<String, String> texts(Object? v) => {
      if (v is Map)
        for (final e in v.entries)
          if (e.value is String && (e.value as String).isNotEmpty)
            '${e.key}': e.value as String,
    };
    return ShopNotification(
      id: id,
      type: f['type'] as String? ?? 'info',
      title: texts(f['title']),
      body: texts(f['body']),
      createdAt: f['createdAt'] as DateTime?,
      readAt: f['readAt'] as DateTime?,
    );
  }
}

/// The text in the reader's language, else the other one, else ''.
String notificationText(Map<String, String> field, {required bool arabic}) =>
    field[arabic ? 'ar' : 'en'] ?? field['en'] ?? field['ar'] ?? '';

/// Which group a notification belongs to (its icon).
String notificationKind(String? type) => switch (type) {
  'new_order' => 'orders',
  'low_stock' => 'stock',
  'subscription_reminder' || 'referral_reward' || 'winback_offer' => 'billing',
  'new_review' => 'reviews',
  'daily_summary' => 'summary',
  _ => 'info',
};

/// "now", "5m ago", "3h ago", "2d ago".
String timeAgoLabel(DateTime? when, {required bool arabic, DateTime? now}) {
  if (when == null) return '';
  final diff = (now ?? DateTime.now()).difference(when);
  if (diff.inMinutes < 1) return arabic ? 'الآن' : 'now';
  if (diff.inHours < 1) {
    return arabic ? 'قبل ${diff.inMinutes} د' : '${diff.inMinutes}m ago';
  }
  if (diff.inDays < 1) {
    return arabic ? 'قبل ${diff.inHours} س' : '${diff.inHours}h ago';
  }
  return arabic ? 'قبل ${diff.inDays} يوم' : '${diff.inDays}d ago';
}

/// The kinds a shop's owner can turn on or off, in the order shown.
const shopNotificationTypes = [
  'new_order',
  'low_stock',
  'new_review',
  'daily_summary',
  'subscription_reminder',
  'referral_reward',
  'winback_offer',
];
