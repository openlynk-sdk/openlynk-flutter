/// Openlynk Deferred Deep Linking SDK for Flutter.
///
/// This SDK provides Flutter integration for deferred deep linking.
/// It handles storing and restoring pending links when users install your app
/// after clicking a deep link.
library openlynk_sdk;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import 'package:app_links/app_links.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:device_info_plus/device_info_plus.dart';

/// Configuration for automatic SDK behaviour on [OpenlynkSDK.init].
class OpenlynkSDKConfig {
  /// If true (default), pending links are restored once when [OpenlynkSDK.init] is called.
  final bool autoRestoreOnInit;

  /// Optional provider for the current user's email. If set, restore uses it for matching.
  /// If null, restore falls back to anonymous device fingerprint (added later).
  final Future<String?> Function()? userEmailProvider;

  /// Called when restore returns one or more pending links (e.g. after install).
  final void Function(List<RestoredLink>)? onRestoredLinks;

  /// Called when the app is opened via a deep link (Universal Link / App Link).
  final void Function(ParsedDeepLink)? onDeepLink;

  const OpenlynkSDKConfig({
    this.autoRestoreOnInit = true,
    this.userEmailProvider,
    this.onRestoredLinks,
    this.onDeepLink,
  });
}

/// Result of parsing an incoming deep link (Universal Link / App Link).
/// Use [destination] or [destinationPath] + [parameters] to navigate in your app.
class ParsedDeepLink {
  /// Original URI that opened the app.
  final Uri originalUri;

  /// Full destination with parameters (e.g. "/product/123?utm_source=share").
  final String destination;

  /// Path only (e.g. "/product/123").
  final String destinationPath;

  /// Extracted parameters (metadata minus internal fields).
  final Map<String, dynamic> parameters;

  /// Full metadata from the link.
  final Map<String, dynamic> metadata;

  /// Link ID from Openlynk.
  final String linkId;

  /// Slug from the URL.
  final String slug;

  ParsedDeepLink({
    required this.originalUri,
    required this.destination,
    required this.destinationPath,
    required this.parameters,
    required this.metadata,
    required this.linkId,
    required this.slug,
  });

  /// Build a [ParsedDeepLink] from API-resolved [LinkDetails].
  factory ParsedDeepLink.fromLinkDetails(Uri originalUri, LinkDetails details) {
    return ParsedDeepLink(
      originalUri: originalUri,
      destination: details.destination,
      destinationPath: details.destinationPath,
      parameters: details.parameters,
      metadata: details.metadata,
      linkId: details.id,
      slug: details.slug,
    );
  }

  /// Build a [ParsedDeepLink] from a push notification data payload.
  /// Use when handling FCM data via [OpenlynkSDK.handlePushPayload].
  factory ParsedDeepLink.fromPushPayload(Map<String, dynamic> data) {
    final path = data['destinationPath'] as String? ?? '/';
    final meta = data['metadata'] is Map
        ? Map<String, dynamic>.from(data['metadata'] as Map)
        : (data['metadata'] is String
            ? (() {
                try {
                  final decoded = jsonDecode(data['metadata'] as String);
                  return Map<String, dynamic>.from(decoded as Map);
                } catch (_) {
                  return <String, dynamic>{};
                }
              }())
            : <String, dynamic>{});
    final params = Map<String, dynamic>.from(meta);
    final query = params.entries
        .map((e) =>
            '${Uri.encodeComponent(e.key.toString())}=${Uri.encodeComponent(e.value.toString())}')
        .join('&');
    final destination = query.isEmpty ? path : '$path?$query';
    return ParsedDeepLink(
      originalUri: Uri.parse('openlynk://push'),
      destination: destination,
      destinationPath: path,
      parameters: params,
      metadata: meta,
      linkId: data['notificationId'] as String? ?? '',
      slug: 'push',
    );
  }
}

/// Data class for a created (generated) deep link.
class CreatedLink {
  final String id;
  final String slug;
  final String url;
  final String destination;
  final Map<String, dynamic> metadata;

  CreatedLink({
    required this.id,
    required this.slug,
    required this.url,
    required this.destination,
    required this.metadata,
  });

  factory CreatedLink.fromJson(Map<String, dynamic> json) {
    return CreatedLink(
      id: json['id'] ?? '',
      slug: json['slug'] ?? '',
      url: json['url'] ?? '',
      destination: json['destination'] ?? '',
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'slug': slug,
      'url': url,
      'destination': destination,
      'metadata': metadata,
    };
  }

  @override
  String toString() => 'CreatedLink(id: $id, url: $url, destination: $destination)';
}

/// Data class for a restored (deferred) deep link returned after install.
class RestoredLink {
  final String pendingLinkId;
  final String originalUrl;
  final String destinationUrl;
  final String? destinationPath;
  final String? destination;
  final Map<String, dynamic>? parameters;
  final Map<String, dynamic> metadata;
  final String linkId;

  RestoredLink({
    required this.pendingLinkId,
    required this.originalUrl,
    required this.destinationUrl,
    this.destinationPath,
    this.destination,
    this.parameters,
    required this.metadata,
    required this.linkId,
  });

  factory RestoredLink.fromJson(Map<String, dynamic> json) {
    return RestoredLink(
      pendingLinkId: json['pending_link_id'] ?? '',
      originalUrl: json['original_url'] ?? '',
      destinationUrl: json['destination_url'] ?? '',
      destinationPath: json['destination_path'] as String?,
      destination: json['destination'] as String?,
      parameters: json['parameters'] != null
          ? Map<String, dynamic>.from(json['parameters'] as Map)
          : null,
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
      linkId: json['link_id'] ?? '',
    );
  }

  /// UTM source from metadata (e.g. "google", "facebook").
  String? get utmSource => metadata['utm_source']?.toString();

  /// UTM campaign from metadata (e.g. "summer-sale").
  String? get utmCampaign => metadata['utm_campaign']?.toString();

  /// UTM medium from metadata (e.g. "cpc", "social").
  String? get utmMedium => metadata['utm_medium']?.toString();

  /// UTM term from metadata (paid search keywords).
  String? get utmTerm => metadata['utm_term']?.toString();

  /// UTM content from metadata (ad content / link text).
  String? get utmContent => metadata['utm_content']?.toString();

  Map<String, dynamic> toJson() {
    return {
      'pending_link_id': pendingLinkId,
      'original_url': originalUrl,
      'destination_url': destinationUrl,
      'metadata': metadata,
      'link_id': linkId,
    };
  }

  @override
  String toString() =>
      'RestoredLink(pendingLinkId: $pendingLinkId, originalUrl: $originalUrl, destinationUrl: $destinationUrl, linkId: $linkId)';
}

/// Data class for link details fetched by slug.
class LinkDetails {
  final String id;
  final String slug;
  final String destinationWebUrl;
  final String destinationPath;
  final String destination;
  final Map<String, dynamic> parameters;
  final Map<String, dynamic> metadata;

  LinkDetails({
    required this.id,
    required this.slug,
    required this.destinationWebUrl,
    required this.destinationPath,
    required this.destination,
    required this.parameters,
    required this.metadata,
  });

  factory LinkDetails.fromJson(Map<String, dynamic> json) {
    return LinkDetails(
      id: json['id'] ?? '',
      slug: json['slug'] ?? '',
      destinationWebUrl: json['destination_web_url'] ?? '',
      destinationPath: json['destination_path'] ?? '',
      destination: json['destination'] ?? '',
      parameters: json['parameters'] != null
          ? Map<String, dynamic>.from(json['parameters'] as Map)
          : {},
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
    );
  }

  @override
  String toString() => 'LinkDetails(id: $id, destination: $destination)';
}

/// Core SDK entry point.
class OpenlynkSDK {
  static const String _tag = 'OpenlynkSDK';
  static const String _prefsKey = 'openlynk_device_fingerprint';
  static const String _lastHeartbeatKey = 'openlynk_last_install_heartbeat_at';
  static const Duration _heartbeatThrottle = Duration(hours: 24);
  static const Duration _requestTimeout = Duration(seconds: 15);
  static const String _sdkVersion = '0.0.5';

  final String baseURL;
  final String appId;
  final String apiKey;
  final OpenlynkSDKConfig config;

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  Uri? _lastHandledUri;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'x-openlynk-sdk-key': apiKey,
        'User-Agent': 'openlynk-flutter-sdk/$_sdkVersion',
      };

  Map<String, String> get _headersNoBody => {
        'x-openlynk-sdk-key': apiKey,
        'User-Agent': 'openlynk-flutter-sdk/$_sdkVersion',
      };

  OpenlynkSDK({
    required this.appId,
    required this.apiKey,
    this.baseURL = 'https://openlynk.io',
    this.config = const OpenlynkSDKConfig(),
  });

  /// Initialize the SDK.
  ///
  /// Call once after creating the SDK (e.g. in `State.initState`).
  /// - If [OpenlynkSDKConfig.autoRestoreOnInit] is true, restores pending links.
  /// - Starts listening for deep links and triggers [OpenlynkSDKConfig.onDeepLink].
  /// - Processes the initial link if the app was opened from a cold start via a link.
  /// - Reports install (first launch) or heartbeat (throttled ~once per 24h).
  Future<void> init() async {
    _reportInstallHeartbeatIfNeeded();

    _startDeepLinkListener();

    bool handledInitialLink = false;
    try {
      final initialUri = await _appLinks.getInitialLink();
      if (initialUri != null) {
        await _handleIncomingLink(initialUri);
        handledInitialLink = true;
      }
    } catch (e) {
      print('$_tag: Failed to get initial link: $e');
    }

    if (config.autoRestoreOnInit && !handledInitialLink) {
      try {
        final userEmail = config.userEmailProvider != null
            ? await config.userEmailProvider!()
            : null;
        final restored = await restorePendingLinks(userEmail: userEmail);
        if (restored.isNotEmpty && config.onRestoredLinks != null) {
          config.onRestoredLinks!(restored);
        }
      } catch (e) {
        print('$_tag: Auto restore failed: $e');
      }
    }
  }

  void _startDeepLinkListener() {
    _linkSubscription?.cancel();
    _linkSubscription = _appLinks.uriLinkStream.listen(_handleIncomingLink);
  }

  /// Stop listening for deep links. Call from `State.dispose` if needed.
  void dispose() {
    _linkSubscription?.cancel();
    _linkSubscription = null;
  }

  Future<void> _handleIncomingLink(Uri uri) async {
    if (_lastHandledUri?.toString() == uri.toString()) return;
    _lastHandledUri = uri;
    final parsed = await parseDeepLink(uri);
    if (parsed != null && config.onDeepLink != null) {
      config.onDeepLink!(parsed);
    }
  }

  /// Parse a deep link URI by extracting its slug and resolving it via the API.
  /// Returns null if the URI has no slug or the lookup fails.
  Future<ParsedDeepLink?> parseDeepLink(Uri uri) async {
    final slug = _slugFromUri(uri);
    if (slug == null || slug.isEmpty) return null;
    final hostname = uri.host.isNotEmpty ? uri.host : null;
    try {
      final details = await getLinkBySlug(slug: slug, hostname: hostname);
      return ParsedDeepLink.fromLinkDetails(uri, details);
    } catch (e) {
      print('$_tag: Failed to parse deep link $uri: $e');
      return null;
    }
  }

  static String? _slugFromUri(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    return segments.last;
  }

  /// Restore pending links for a user after app installation.
  ///
  /// Call on app launch to retrieve any deep links that were clicked before the
  /// app was installed.
  ///
  /// [userEmail] - User email for identification (optional). When omitted, the
  /// device fingerprint is used.
  Future<List<RestoredLink>> restorePendingLinks({
    String? userEmail,
  }) async {
    try {
      final Map<String, dynamic> requestBody = {
        'appId': appId,
      };
      if (userEmail != null) {
        requestBody['userEmail'] = userEmail;
      } else {
        requestBody['deviceFingerprint'] = await _getDeviceFingerprint();
      }

      final response = await http
          .post(
            Uri.parse('$baseURL/api/deferred-deep-linking/restore'),
            headers: _headers,
            body: jsonEncode(requestBody),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        if (responseData['success'] == true) {
          final List<dynamic> linksData = responseData['restoredLinks'];
          return linksData
              .map((linkData) => RestoredLink.fromJson(linkData))
              .toList();
        }
        throw Exception(
            'API returned error: ${responseData['error'] ?? 'Unknown error'}');
      } else if (response.statusCode == 429) {
        throw OpenlynkRateLimitException();
      } else {
        throw Exception(_safeErrorMessage(response));
      }
    } catch (e) {
      print('$_tag: Error restoring pending links: $e');
      rethrow;
    }
  }

  /// Restore pending links for anonymous users using only the device fingerprint.
  Future<List<RestoredLink>> restorePendingLinksForAnonymous() async {
    return restorePendingLinks();
  }

  /// Create a dynamic deep link for the current page.
  ///
  /// Generates a shareable link that, when clicked, navigates the user to the
  /// specified [destination] in your app.
  ///
  /// [destination] - The current page path/route (e.g. "/product/123").
  /// [metadata]    - Optional metadata (UTM parameters, custom data, ...).
  Future<CreatedLink> createLink({
    required String destination,
    Map<String, dynamic>? metadata,
  }) async {
    try {
      final Map<String, dynamic> requestBody = {
        'appId': appId,
        'destination': destination,
      };
      if (metadata != null && metadata.isNotEmpty) {
        requestBody['metadata'] = metadata;
      }

      final response = await http
          .post(
            Uri.parse('$baseURL/api/links/create-sdk'),
            headers: _headers,
            body: jsonEncode(requestBody),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        if (responseData['success'] == true) {
          return CreatedLink.fromJson(responseData['link']);
        }
        throw Exception(
            'API returned error: ${responseData['error'] ?? 'Unknown error'}');
      } else if (response.statusCode == 429) {
        throw OpenlynkRateLimitException();
      } else if (response.statusCode == 403) {
        try {
          final errorData = jsonDecode(response.body) as Map<String, dynamic>;
          if (errorData['reason'] == 'GENERATED_LINKS_LIMIT_REACHED') {
            throw OpenlynkLinkLimitException(
              message: errorData['error'] as String? ?? 'Link limit reached',
              currentCount: errorData['currentCount'] as int? ?? 0,
              limit: errorData['limit'] as int? ?? 0,
              plan: errorData['plan'] as String? ?? 'unknown',
              upgradeRequired: errorData['upgradeRequired'] as String?,
            );
          }
        } on OpenlynkLinkLimitException {
          rethrow;
        } catch (_) {}
        throw Exception(_safeErrorMessage(response, fallback: 'HTTP error: 403'));
      } else {
        throw Exception(_safeErrorMessage(response));
      }
    } catch (e) {
      print('$_tag: Error creating link: $e');
      rethrow;
    }
  }

  /// Register the device for push notifications.
  ///
  /// Call after obtaining the FCM token (e.g. from Firebase Messaging).
  /// [token]     - FCM device token.
  /// [userEmail] - Optional user email for identification.
  Future<void> registerPushToken(String token, {String? userEmail}) async {
    try {
      final platform = Platform.isIOS ? 'ios' : 'android';
      final response = await http
          .post(
            Uri.parse('$baseURL/api/push/register'),
            headers: _headers,
            body: jsonEncode({
              'appId': appId,
              'deviceToken': token,
              'platform': platform,
              if (userEmail != null) 'userEmail': userEmail,
            }),
          )
          .timeout(_requestTimeout);
      if (response.statusCode != 200) {
        print('$_tag: registerPushToken failed: ${response.statusCode}');
      }
    } catch (e) {
      print('$_tag: registerPushToken error: $e');
    }
  }

  /// Handle push notification payload (FCM data).
  ///
  /// Call when the user taps a push that contains Openlynk deep link data.
  /// Triggers [OpenlynkSDKConfig.onDeepLink] with the same navigation semantics
  /// as Universal/App Links, then reports `opened` to the API.
  Future<void> handlePushPayload(Map<String, dynamic> data) async {
    try {
      final parsed = ParsedDeepLink.fromPushPayload(data);
      if (config.onDeepLink != null) {
        config.onDeepLink!(parsed);
      }
      final notificationId = data['notificationId'] as String?;
      if (notificationId != null && notificationId.isNotEmpty) {
        await http
            .post(
              Uri.parse('$baseURL/api/push/opened'),
              headers: _headers,
              body: jsonEncode({
                'notificationId': notificationId,
                if (data['deviceToken'] != null)
                  'deviceToken': data['deviceToken'],
              }),
            )
            .timeout(_requestTimeout);
      }
    } catch (e) {
      print('$_tag: handlePushPayload error: $e');
    }
  }

  /// Get link details by slug.
  ///
  /// Used when the app receives a deep link URL: extract the slug, then call
  /// this method to resolve it into [LinkDetails].
  Future<LinkDetails> getLinkBySlug({
    required String slug,
    String? hostname,
  }) async {
    try {
      final queryParams = <String, String>{
        'slug': slug,
        'appId': appId,
      };
      if (hostname != null) {
        queryParams['hostname'] = hostname;
      }

      final uri = Uri.parse('$baseURL/api/links/get-by-slug')
          .replace(queryParameters: queryParams);

      final response =
          await http.get(uri, headers: _headersNoBody).timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        if (responseData['success'] == true) {
          return LinkDetails.fromJson(responseData['link']);
        }
        throw Exception(
            'API returned error: ${responseData['error'] ?? 'Unknown error'}');
      } else if (response.statusCode == 429) {
        throw OpenlynkRateLimitException();
      } else {
        throw Exception(_safeErrorMessage(response));
      }
    } catch (e) {
      print('$_tag: Error getting link by slug: $e');
      rethrow;
    }
  }

  /// Safely extract a human-readable error message from a non-2xx response.
  /// Falls back to the HTTP status when the body is not JSON or has no `error`.
  static String _safeErrorMessage(http.Response response, {String? fallback}) {
    final fb = fallback ?? 'HTTP error: ${response.statusCode}';
    try {
      final errorData = jsonDecode(response.body) as Map<String, dynamic>;
      return errorData['error'] as String? ?? fb;
    } catch (_) {
      return fb;
    }
  }

  /// Report install (first launch) or heartbeat. Throttled to once per 24h.
  /// Fire-and-forget; failures are logged and swallowed.
  void _reportInstallHeartbeatIfNeeded() {
    Future<void> run() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final lastAtMs = prefs.getInt(_lastHeartbeatKey);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (lastAtMs != null &&
            (now - lastAtMs) < _heartbeatThrottle.inMilliseconds) {
          return;
        }
        final fingerprint = await _getDeviceFingerprint();
        final success = await _makeInstallHeartbeatRequest(fingerprint);
        if (success) {
          await prefs.setInt(_lastHeartbeatKey, now);
        }
      } catch (e) {
        print('$_tag: Install heartbeat failed: $e');
      }
    }

    run();
  }

  Future<bool> _makeInstallHeartbeatRequest(String deviceFingerprint) async {
    try {
      final uri = Uri.parse('$baseURL/api/deferred-deep-linking/install-heartbeat');
      final response = await http
          .post(
            uri,
            headers: _headers,
            body: jsonEncode(
                {'appId': appId, 'deviceFingerprint': deviceFingerprint}),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode == 200;
    } catch (e) {
      print('$_tag: Install heartbeat request failed: $e');
      return false;
    }
  }

  /// Get a stable device fingerprint for anonymous identification.
  ///
  /// Persisted in shared preferences so subsequent launches return the same value.
  Future<String> _getDeviceFingerprint() async {
    final prefs = await SharedPreferences.getInstance();
    String? fingerprint = prefs.getString(_prefsKey);
    if (fingerprint == null) {
      fingerprint = await _generateDeviceFingerprint();
      await prefs.setString(_prefsKey, fingerprint);
    }
    return fingerprint;
  }

  /// Generate a unique device fingerprint by hashing platform identifiers.
  Future<String> _generateDeviceFingerprint() async {
    try {
      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      String deviceInfoString = '';

      if (Platform.isAndroid) {
        final AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;
        deviceInfoString =
            '${androidInfo.id}_${androidInfo.model}_${androidInfo.manufacturer}';
      } else if (Platform.isIOS) {
        final IosDeviceInfo iosInfo = await deviceInfo.iosInfo;
        deviceInfoString =
            '${iosInfo.identifierForVendor}_${iosInfo.model}_${iosInfo.systemName}';
      } else {
        return const Uuid().v4();
      }

      return sha256.convert(utf8.encode(deviceInfoString)).toString();
    } catch (e) {
      print('$_tag: Error generating device fingerprint: $e');
      return const Uuid().v4();
    }
  }
}

/// Thrown when the API returns HTTP 429 (Too Many Requests).
class OpenlynkRateLimitException implements Exception {
  final String message;
  OpenlynkRateLimitException([this.message = 'Too many requests']);
  @override
  String toString() => 'OpenlynkRateLimitException: $message';
}

/// Thrown when link creation fails because the subscription plan limit was reached.
class OpenlynkLinkLimitException implements Exception {
  final String message;
  final int currentCount;
  final int limit;
  final String plan;
  final String? upgradeRequired;

  OpenlynkLinkLimitException({
    required this.message,
    required this.currentCount,
    required this.limit,
    required this.plan,
    this.upgradeRequired,
  });

  @override
  String toString() =>
      'OpenlynkLinkLimitException: $message (plan: $plan, $currentCount/$limit)';
}

/// Callback function type for restore operations.
typedef RestoreCallback = void Function(
    List<RestoredLink> restoredLinks, Exception? error);

/// Callback function type for create-link operations.
typedef CreateLinkCallback = void Function(CreatedLink link, Exception? error);

/// Extension providing callback-based wrappers for easier integration.
extension OpenlynkSDKExtension on OpenlynkSDK {
  /// Restore pending links and return the result through a callback.
  Future<void> restorePendingLinksWithCallback({
    String? userEmail,
    required RestoreCallback callback,
  }) async {
    try {
      final restoredLinks = await restorePendingLinks(userEmail: userEmail);
      callback(restoredLinks, null);
    } catch (e) {
      callback([], e is Exception ? e : Exception(e.toString()));
    }
  }

  /// Restore pending links for anonymous users via callback.
  Future<void> restorePendingLinksForAnonymousWithCallback({
    required RestoreCallback callback,
  }) async {
    try {
      final restoredLinks = await restorePendingLinksForAnonymous();
      callback(restoredLinks, null);
    } catch (e) {
      callback([], e is Exception ? e : Exception(e.toString()));
    }
  }

  /// Create a dynamic link and return the result through a callback.
  Future<void> createLinkWithCallback({
    required String destination,
    Map<String, dynamic>? metadata,
    required CreateLinkCallback callback,
  }) async {
    try {
      final createdLink = await createLink(
        destination: destination,
        metadata: metadata,
      );
      callback(createdLink, null);
    } catch (e) {
      callback(
        CreatedLink(
          id: '',
          slug: '',
          url: '',
          destination: destination,
          metadata: metadata ?? {},
        ),
        e is Exception ? e : Exception(e.toString()),
      );
    }
  }
}
