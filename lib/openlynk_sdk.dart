/// Openlynk Deferred Deep Linking SDK for Flutter.
///
/// This SDK provides Flutter integration for deferred deep linking.
/// It handles storing and restoring pending links when users install your app
/// after clicking a deep link.
library openlynk_sdk;

/// Configuration for automatic SDK behaviour on [OpenlynkSDK.init].
class OpenlynkSDKConfig {
  /// If true (default), pending links are restored once when [OpenlynkSDK.init] is called.
  final bool autoRestoreOnInit;

  /// Optional provider for the current user's email. If set, restore uses it for matching.
  /// If null, restore falls back to anonymous device fingerprint (added later).
  final Future<String?> Function()? userEmailProvider;

  const OpenlynkSDKConfig({
    this.autoRestoreOnInit = true,
    this.userEmailProvider,
  });
}

/// Core SDK entry point.
///
/// Holds credentials and configuration. Network and deep link behaviour will be
/// added incrementally.
class OpenlynkSDK {
  static const String _tag = 'OpenlynkSDK';

  final String baseURL;
  final String appId;
  final String apiKey;
  final OpenlynkSDKConfig config;

  /// Initialize the Openlynk SDK.
  ///
  /// [appId]   - Your app ID from the Openlynk dashboard.
  /// [apiKey]  - Your SDK key from the Openlynk dashboard.
  /// [baseURL] - Base URL (default: https://openlynk.io).
  /// [config]  - Optional config for auto restore and deep link callbacks.
  OpenlynkSDK({
    required this.appId,
    required this.apiKey,
    this.baseURL = 'https://openlynk.io',
    this.config = const OpenlynkSDKConfig(),
  });

  /// Internal log tag (unused publicly, kept for upcoming logging).
  String get tag => _tag;
}
