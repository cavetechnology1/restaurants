import 'cloud_paid_management.dart';
import 'cloud_paid_management_journal.dart';
import 'cloud_paid_delivery.dart';
import 'cloud_paid_gateway.dart';
import 'cloud_paid_authority.dart';
import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'cloud_enrollment_attempt_store.dart';
import 'cloud_commercial_intent_store.dart';
import 'cloud_commercial_models.dart' show commercialCheckoutUrl;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'cloud_installation_intent_store.dart';
import 'cloud_native_accounts_broker.dart';
import 'cloud_workspace_access.dart';
import 'cloud_native_profile.dart';

/// Closed build-time route choice. Default off; beta and offline lanes always off.
abstract final class CloudNativeSetupPolicy {
  static const requested = bool.fromEnvironment(
    'CAVE_NATIVE_CLOUD_SETUP_ENABLED',
  );
  static CloudNativeProfile get profile => CloudNativeProfile.compiled;
  static bool get enabled => allowed(
    requested: requested,
    release: kReleaseMode,
    web: kIsWeb,
    desktop: {
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }.contains(defaultTargetPlatform),
    profile: profile,
    purpose: const String.fromEnvironment(
      'CAVE_RESTAURANTS_BUILD_PURPOSE',
      defaultValue: 'development',
    ),
    isolatedBeta: const bool.fromEnvironment('CAVE_ISOLATED_BETA'),
    cloudAcceptanceDigest: const String.fromEnvironment(
      'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256',
    ),
  );
  static bool allowed({
    required bool requested,
    required bool release,
    required bool web,
    required bool desktop,
    CloudNativeProfile profile = const CloudNativeProfile.development(),
    String purpose = 'development',
    bool isolatedBeta = false,
    String cloudAcceptanceDigest = '',
  }) {
    if (!requested ||
        web ||
        !desktop ||
        isolatedBeta ||
        {'isolated-beta', 'offline-customer'}.contains(purpose)) {
      return false;
    }
    if (profile.mode == CloudNativeMode.development) return !release;
    return profile.mode == CloudNativeMode.qualifiedRelease &&
        purpose == 'cloud-customer' &&
        CloudNativeProfile.validDigest(cloudAcceptanceDigest);
  }
}

/// Owns one settings-route session/client. Construction performs no directory,
/// browser, token or network operation. Local intent IO starts only after choice.
class CloudNativeRuntime {
  CloudNativeRuntime({
    required String product,
    CloudNativeProfile profile = const CloudNativeProfile.development(),
    http.Client? httpClient,
    Future<Directory> Function()? supportDirectory,
    Future<bool> Function(Uri)? openBrowser,
    CloudPaidAuthority? paidAuthority,
  }) {
    if (!{'pos', 'restaurants'}.contains(product)) {
      throw ArgumentError('Unsupported product');
    }
    if (profile.mode == CloudNativeMode.disabled) {
      throw StateError('Cloud composition is disabled');
    }
    final target = profile.target, targetBinding = profile.targetBinding;
    _client = httpClient ?? http.Client();
    final directory = supportDirectory ?? getApplicationSupportDirectory;
    final browser =
        openBrowser ??
        (Uri uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
    openCheckout = (Uri uri) async {
      if (_closed ||
          !access.currentWorkspace ||
          access.commercial?.connected != true ||
          uri != access.commercial?.lastCheckout?.checkoutUrl) {
        return false;
      }
      // Cloud already applies its reviewed exact-origin allowlist. Reuse the
      // canonical consumer validator; do not guess a second provider host list.
      try {
        final checked = commercialCheckoutUrl(uri.toString());
        if (checked == null || checked != uri) return false;
        return await browser(checked);
      } on FormatException {
        return false;
      }
    };
    Future<File> intentFile(String purpose) async => File(
      path.joinAll([
        (await directory()).path,
        'cave-cloud-native',
        product,
        if (targetBinding != null) targetBinding,
        '$purpose.json',
      ]),
    );
    access = CloudWorkspaceAccess(
      product: product,
      pausePaidAuthority:
          paidAuthority?.enabled == true ? paidAuthority!.pause : null,
      profile: profile,
      httpClient: _client,
      broker: NativeCloudAccountsBroker(
        product: product,
        trustedAccountsOrigin:
            target == null ? null : Uri.parse(target.accountsOrigin),
        trustedAudience: target?.publicOrigin,
        httpClient: _client,
        openSystemBrowser: browser,
      ),
      commercialIntents: (scope) async {
        // The authenticated actor scopes private recovery. Bearer/session grants
        // and the mutable UI role never enter a file or filename.
        final key =
            sha256
                .convert(
                  utf8.encode(
                    jsonEncode({
                      'actor': scope.actor,
                      if (targetBinding != null) 'targetBinding': targetBinding,
                      'organization': scope.organization,
                      'product': scope.product,
                      'instance': scope.instance,
                    }),
                  ),
                )
                .toString();
        return FileCloudCommercialIntentStore(
          await intentFile('commercial-$key'),
          targetBinding: targetBinding,
        );
      },
      prepareEnrollmentAttempt: (binding, plan, revision, load) async {
        final id =
            sha256
                .convert(utf8.encode(jsonEncode(binding.toQuery())))
                .toString();
        return FileCloudEnrollmentAttemptStore(
          await intentFile('enrollment-$id'),
          targetBinding: targetBinding,
        ).prepare(binding, plan, revision, load);
      },
      prepareIntent:
          (organization) async => FileCloudInstallationIntentStore(
            await intentFile('installation'),
            product: product,
            targetBinding: targetBinding,
          ).prepare(organization),
      rotateCanceledIntent:
          (binding) async => FileCloudInstallationIntentStore(
            await intentFile('installation'),
            product: product,
            targetBinding: targetBinding,
          ).rotateCanceledRequest(binding),
      prepareOrganizationIntent:
          (name) async => FileCloudOrganizationIntentStore(
            await intentFile('organization-create'),
            product: product,
            targetBinding: targetBinding,
          ).prepare(name),
    );
    if (paidAuthority?.enabled == true &&
        target != null &&
        targetBinding != null) {
      final authority = paidAuthority!;
      final paidGateway = HttpCloudPaidGateway(
        origin: Uri.parse(target.publicOrigin),
        accountsOrigin: target.accountsOrigin,
        clientId: 'cave-$product-native',
        targetBinding: targetBinding,
        sessions: access.sessions,
        client: _client,
      );
      paidDelivery = CloudPaidDelivery(
        trust: authority.trust!,
        store: authority.store!,
        authority: authority,
        gateway: paidGateway,
      );
      paidManagement = CloudPaidManagement(
        targetBinding: targetBinding,
        product: product,
        access: access,
        gateway: paidGateway,
        store: authority.store!,
        journal: (scope) async {
          final id =
              sha256
                  .convert(
                    utf8.encode(
                      jsonEncode({
                        'actor': scope.actor,
                        'targetBinding': targetBinding,
                        'product': product,
                      }),
                    ),
                  )
                  .toString();
          return FileCloudPaidManagementJournal(
            await intentFile('paid-management-$id'),
            actor: scope.actor,
            targetBinding: targetBinding,
            product: product,
          );
        },
      );
    }
  }
  CloudPaidDelivery? paidDelivery;
  CloudPaidManagement? paidManagement;
  late final http.Client _client;
  late final CloudWorkspaceAccess access;
  late final Future<bool> Function(Uri) openCheckout;
  bool _closed = false;
  void dispose() {
    if (_closed) return;
    _closed = true;
    access.dispose();
    _client.close();
  }
}
