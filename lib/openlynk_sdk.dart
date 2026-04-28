/**
 * Openlynk Deferred Deep Linking SDK for Flutter
 *
 * This SDK provides Flutter integration for deferred deep linking.
 * It handles storing and restoring pending links when users install your app
 * after clicking a deep link.
 *
 * Features:
 * - Automatic deep link listener (Universal Links / App Links)
 * - Auto parsing of incoming links to destination + parameters
 * - Automatically restore pending links on SDK initialization
 */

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
  /// If null, restore uses anonymous device fingerprint.
  final Future<String?> Function()? userEmailProvider;

  /// Called when restore returns one or more pending links (e.g. after install).
  final void Function(List<RestoredLink>)? onRestoredLinks;

  /// Called when the app is opened via a deep link (Universal Link / App Link).
  /// The [ParsedDeepLink] contains destination path, parameters, and metadata.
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

  /// Create from [LinkDetails] and the original [Uri].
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

  /// Create from push notification data payload (destinationPath + metadata).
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
        .map((e) => '${Uri.encodeComponent(e.key.toString())}=${Uri.encodeComponent(e.value.toString())}')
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

class OpenlynkSDK {
  static const String _tag = 'OpenlynkSDK';
  static const String _prefsKey = 'openlynk_device_fingerprint';
  static const String _lastHeartbeatKey = 'openlynk_last_install_heartbeat_at';
  static const Duration _heartbeatThrottle = Duration(hours: 24);
  static const Duration _requestTimeout = Duration(seconds: 15);
  static const String _sdkVersion = '0.1.2';

  final String baseURL;
  final String appId;
  final String apiKey;
  final OpenlynkSDKConfig config;

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  // Window during which a repeat delivery of the same URI is treated as a duplicate.
  // Covers the cold-start race where AppLinks.getInitialLink() and uriLinkStream
  // can both emit the launch URI, while still allowing legitimate re-taps of the
  // same link after the user has navigated away.
  static const Duration _dedupWindow = Duration(seconds: 2);

  Uri? _lastHandledUri;
  DateTime? _lastHandledAt;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    'x-openlynk-sdk-key': apiKey,
    'User-Agent': 'openlynk-flutter-sdk/$_sdkVersion',
  };

  Map<String, String> get _headersNoBody => {
    'x-openlynk-sdk-key': apiKey,
    'User-Agent': 'openlynk-flutter-sdk/$_sdkVersion',
  };

  /// Initialize the Openlynk SDK
  ///
  /// [appId] - Your app ID from Openlynk dashboard
  /// [baseURL] - Base URL (default: https://openlynk.io)
  /// [config] - Optional config for auto restore and deep link callbacks
  OpenlynkSDK({
    required this.appId,
    required this.apiKey,
    this.baseURL = 'https://openlynk.io',
    this.config = const OpenlynkSDKConfig(),
  });

  /// Call this once after creating the SDK (e.g. in [State.initState]).
  /// - If [OpenlynkSDKConfig.autoRestoreOnInit] is true, restores pending links and
  ///   calls [OpenlynkSDKConfig.onRestoredLinks] if any are returned.
  /// - Starts listening for deep links and calls [OpenlynkSDKConfig.onDeepLink]
  ///   when the app is opened via a Universal Link / App Link.
  /// - Processes the initial link if the app was opened from a cold start via a link.
  /// - Reports install (first launch) or heartbeat (throttled ~once per 24h) for analytics.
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

  /// Stops listening for deep links. Call from [State.dispose] if needed.
  void dispose() {
    _linkSubscription?.cancel();
    _linkSubscription = null;
  }

  /// Parses a deep link URI: extracts slug, fetches link details from the API,
  /// and returns a [ParsedDeepLink] with destination and parameters.
  /// Returns null if the URI is not a valid Openlynk link or the API call fails.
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

  /// Extracts the link slug from a deep link URI (last path segment).
  static String? _slugFromUri(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    return segments.last;
  }

  void _startDeepLinkListener() {
    _linkSubscription?.cancel();
    _linkSubscription = _appLinks.uriLinkStream.listen(
      _handleIncomingLink,
      onError: (Object error, StackTrace stack) {
        print('$_tag: Deep link stream error: $error');
        // Re-subscribe so a transient stream error does not permanently
        // silence deep links until the app is restarted.
        _startDeepLinkListener();
      },
      cancelOnError: false,
    );
  }

  Future<void> _handleIncomingLink(Uri uri) async {
    final now = DateTime.now();
    final isDuplicate = _lastHandledUri?.toString() == uri.toString() &&
        _lastHandledAt != null &&
        now.difference(_lastHandledAt!) < _dedupWindow;
    if (isDuplicate) return;

    _lastHandledUri = uri;
    _lastHandledAt = now;

    final parsed = await parseDeepLink(uri);
    if (parsed == null) {
      // Parsing failed (e.g. transient network error). Clear the dedup
      // marker so the user can retry by re-tapping the same link without
      // waiting for the dedup window to elapse.
      if (_lastHandledUri == uri) {
        _lastHandledUri = null;
        _lastHandledAt = null;
      }
      return;
    }

    if (config.onDeepLink != null) {
      config.onDeepLink!(parsed);
    }
  }

  /// Restore pending links for a user after app installation
  /// 
  /// Call this method on app launch to retrieve any pending deep links
  /// that were clicked before the app was installed.
  /// 
  /// [userEmail] - User email for identification (optional)
  /// Returns a list of restored links
  Future<List<RestoredLink>> restorePendingLinks({
    String? userEmail,
  }) async {
    try {
      // Prepare request body
      final Map<String, dynamic> requestBody = {
        'appId': appId,
      };
      
      if (userEmail != null) {
        requestBody['userEmail'] = userEmail;
      } else {
        requestBody['deviceFingerprint'] = await _getDeviceFingerprint();
      }
      
      // Make API request
      final response = await http.post(
        Uri.parse('$baseURL/api/deferred-deep-linking/restore'),
        headers: _headers,
        body: jsonEncode(requestBody),
      ).timeout(_requestTimeout);
      
      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        
        if (responseData['success'] == true) {
          final List<dynamic> linksData = responseData['restoredLinks'];
          return linksData.map((linkData) => RestoredLink.fromJson(linkData)).toList();
        } else {
          throw Exception('API returned error: ${responseData['error'] ?? 'Unknown error'}');
        }
      } else if (response.statusCode == 429) {
        throw OpenlynkRateLimitException();
      } else {
        throw Exception('HTTP error: ${response.statusCode}');
      }
    } catch (e) {
      print('$_tag: Error restoring pending links: $e');
      rethrow;
    }
  }
  
  /// Restore pending links for anonymous users using device fingerprint
  /// 
  /// Returns a list of restored links
  Future<List<RestoredLink>> restorePendingLinksForAnonymous() async {
    return restorePendingLinks();
  }
  
  /// Create a dynamic link for the current page
  /// 
  /// Generates a shareable link that deep links to the page where the user is currently viewing.
  /// When any user clicks this link, they will be navigated to the specified destination.
  /// 
  /// Example usage:
  /// - User is on a product page: `/product/123`
  /// - User clicks share button
  /// - App calls: `sdk.createLink(destination: '/product/123')`
  /// - Generated link, when clicked, navigates to `/product/123`
  /// 
  /// [destination] - The current page path/route in your app (e.g., "/product/123")
  ///                 This should be the path where the user is when creating the link.
  /// [metadata] - Optional metadata (UTM parameters, custom data, etc.)
  /// Returns a CreatedLink with the generated link URL
  Future<CreatedLink> createLink({
    required String destination,
    Map<String, dynamic>? metadata,
  }) async {
    try {
      // Prepare request body
      final Map<String, dynamic> requestBody = {
        'appId': appId,
        'destination': destination,
      };
      
      if (metadata != null && metadata.isNotEmpty) {
        requestBody['metadata'] = metadata;
      }
      
      // Make API request
      final response = await http.post(
        Uri.parse('$baseURL/api/links/create-sdk'),
        headers: _headers,
        body: jsonEncode(requestBody),
      ).timeout(_requestTimeout);
      
      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        
        if (responseData['success'] == true) {
          return CreatedLink.fromJson(responseData['link']);
        } else {
          throw Exception('API returned error: ${responseData['error'] ?? 'Unknown error'}');
        }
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
        throw Exception('HTTP error: 403');
      } else {
        String errorMessage = 'HTTP error: ${response.statusCode}';
        try {
          final errorData = jsonDecode(response.body) as Map<String, dynamic>;
          errorMessage = errorData['error'] as String? ?? errorMessage;
        } catch (_) {}
        throw Exception(errorMessage);
      }
    } catch (e) {
      print('$_tag: Error creating link: $e');
      rethrow;
    }
  }
  
  /// Register device for push notifications.
  /// Call after obtaining the FCM token (e.g. from Firebase Messaging).
  /// [token] - FCM device token
  /// [userEmail] - Optional user email for identification
  Future<void> registerPushToken(String token, {String? userEmail}) async {
    try {
      final platform = Platform.isIOS ? 'ios' : 'android';
      final response = await http.post(
        Uri.parse('$baseURL/api/push/register'),
        headers: _headers,
        body: jsonEncode({
          'appId': appId,
          'deviceToken': token,
          'platform': platform,
          if (userEmail != null) 'userEmail': userEmail,
        }),
      ).timeout(_requestTimeout);
      if (response.statusCode != 200) {
        print('$_tag: registerPushToken failed: ${response.statusCode}');
      }
    } catch (e) {
      print('$_tag: registerPushToken error: $e');
    }
  }

  /// Handle push notification payload (FCM data).
  /// Call when the user taps a push that contains Openlynk deep link data.
  /// Extracts [destinationPath] and [metadata], triggers [OpenlynkSDKConfig.onDeepLink]
  /// with the same navigation semantics as Universal/App Links, then reports opened to the API.
  /// [data] - FCM data map containing destinationPath, metadata, notificationId (and optionally deviceToken)
  Future<void> handlePushPayload(Map<String, dynamic> data) async {
    try {
      final parsed = ParsedDeepLink.fromPushPayload(data);
      if (config.onDeepLink != null) {
        config.onDeepLink!(parsed);
      }
      final notificationId = data['notificationId'] as String?;
      if (notificationId != null && notificationId.isNotEmpty) {
        await http.post(
          Uri.parse('$baseURL/api/push/opened'),
          headers: _headers,
          body: jsonEncode({
            'notificationId': notificationId,
            if (data['deviceToken'] != null) 'deviceToken': data['deviceToken'],
          }),
        ).timeout(_requestTimeout);
      }
    } catch (e) {
      print('$_tag: handlePushPayload error: $e');
    }
  }

  /// Get link details by slug
  /// 
  /// When your app receives a deep link URL, extract the slug and call this method
  /// to get the link details including destination and parameters.
  /// 
  /// [slug] - The slug from the deep link URL (e.g., "1734567890-abc123")
  /// [hostname] - Optional hostname from the URL (for custom domain support)
  /// Returns a LinkDetails with destination and parameters
  Future<LinkDetails> getLinkBySlug({
    required String slug,
    String? hostname,
  }) async {
    try {
      // Build query parameters
      final queryParams = <String, String>{
        'slug': slug,
        'appId': appId,
      };
      if (hostname != null) {
        queryParams['hostname'] = hostname;
      }
      
      final uri = Uri.parse('$baseURL/api/links/get-by-slug')
          .replace(queryParameters: queryParams);
      
      // Make API request
      final response = await http.get(uri, headers: _headersNoBody).timeout(_requestTimeout);
      
      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        
        if (responseData['success'] == true) {
          return LinkDetails.fromJson(responseData['link']);
        } else {
          throw Exception('API returned error: ${responseData['error'] ?? 'Unknown error'}');
        }
      } else if (response.statusCode == 429) {
        throw OpenlynkRateLimitException();
      } else {
        String errorMessage = 'HTTP error: ${response.statusCode}';
        try {
          final errorData = jsonDecode(response.body) as Map<String, dynamic>;
          errorMessage = errorData['error'] as String? ?? errorMessage;
        } catch (_) {}
        throw Exception(errorMessage);
      }
    } catch (e) {
      print('$_tag: Error getting link by slug: $e');
      rethrow;
    }
  }
  
  /// Report install (first launch) or heartbeat. Throttled to once per 24h. Fire-and-forget.
  void _reportInstallHeartbeatIfNeeded() {
    Future<void> run() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final lastAtMs = prefs.getInt(_lastHeartbeatKey);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (lastAtMs != null && (now - lastAtMs) < _heartbeatThrottle.inMilliseconds) return;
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
      final response = await http.post(
        uri,
        headers: _headers,
        body: jsonEncode({'appId': appId, 'deviceFingerprint': deviceFingerprint}),
      ).timeout(const Duration(seconds: 10));
      return response.statusCode == 200;
    } catch (e) {
      print('$_tag: Install heartbeat request failed: $e');
      return false;
    }
  }

  /// Get device fingerprint for anonymous user identification
  Future<String> _getDeviceFingerprint() async {
    final prefs = await SharedPreferences.getInstance();
    String? fingerprint = prefs.getString(_prefsKey);
    
    if (fingerprint == null) {
      fingerprint = await _generateDeviceFingerprint();
      await prefs.setString(_prefsKey, fingerprint);
    }
    
    return fingerprint;
  }
  
  /// Generate a unique device fingerprint
  Future<String> _generateDeviceFingerprint() async {
    try {
      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      String deviceInfoString = '';
      
      if (Platform.isAndroid) {
        final AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;
        deviceInfoString = '${androidInfo.id}_${androidInfo.model}_${androidInfo.manufacturer}';
      } else if (Platform.isIOS) {
        final IosDeviceInfo iosInfo = await deviceInfo.iosInfo;
        deviceInfoString = '${iosInfo.identifierForVendor}_${iosInfo.model}_${iosInfo.systemName}';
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
  String toString() => 'OpenlynkLinkLimitException: $message (plan: $plan, $currentCount/$limit)';
}

/// Data class for created link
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
  
  /// Create CreatedLink from JSON
  factory CreatedLink.fromJson(Map<String, dynamic> json) {
    return CreatedLink(
      id: json['id'] ?? '',
      slug: json['slug'] ?? '',
      url: json['url'] ?? '',
      destination: json['destination'] ?? '',
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
    );
  }
  
  /// Convert to JSON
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
  String toString() {
    return 'CreatedLink(id: $id, url: $url, destination: $destination)';
  }
}

/// Data class for restored link
class RestoredLink {
  final String pendingLinkId;
  final String originalUrl;
  final String destinationUrl;
  final String? destinationPath; // Path without parameters (e.g., "/product/123")
  final String? destination; // Full destination with parameters (e.g., "/product/123?utm_source=share")
  final Map<String, dynamic>? parameters; // Extracted parameters for easy access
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
  
  /// Create RestoredLink from JSON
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
  
  /// Get UTM source from metadata
  String? get utmSource => metadata['utm_source']?.toString();
  
  /// Get UTM campaign from metadata
  String? get utmCampaign => metadata['utm_campaign']?.toString();
  
  /// Get UTM medium from metadata
  String? get utmMedium => metadata['utm_medium']?.toString();
  
  /// Get UTM term from metadata
  String? get utmTerm => metadata['utm_term']?.toString();
  
  /// Get UTM content from metadata
  String? get utmContent => metadata['utm_content']?.toString();
  
  /// Convert to JSON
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
  String toString() {
    return 'RestoredLink(pendingLinkId: $pendingLinkId, originalUrl: $originalUrl, destinationUrl: $destinationUrl, linkId: $linkId)';
  }
}

/// Data class for link details
class LinkDetails {
  final String id;
  final String slug;
  final String destinationWebUrl;
  final String destinationPath; // Path without parameters
  final String destination; // Full destination with parameters
  final Map<String, dynamic> parameters; // Extracted parameters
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
  
  /// Create LinkDetails from JSON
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
  String toString() {
    return 'LinkDetails(id: $id, destination: $destination)';
  }
}

/// Callback function type for restore operations
typedef RestoreCallback = void Function(List<RestoredLink> restoredLinks, Exception? error);

/// Extension to provide callback-based API for easier integration
extension OpenlynkSDKExtension on OpenlynkSDK {
  /// Restore pending links with callback
  /// 
  /// [userEmail] - User email for identification (optional)
  /// [callback] - Callback function to handle results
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
  
  /// Restore pending links for anonymous users with callback
  /// 
  /// [callback] - Callback function to handle results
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
  
  /// Create a dynamic link with callback
  /// 
  /// [destination] - The current page path/route where the user is when creating the link
  ///                 When the link is clicked, users will navigate to this destination.
  /// [metadata] - Optional metadata (UTM parameters, etc.)
  /// [callback] - Callback function to handle results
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
      callback(CreatedLink(
        id: '',
        slug: '',
        url: '',
        destination: destination,
        metadata: metadata ?? {},
      ), e is Exception ? e : Exception(e.toString()));
    }
  }
}

/// Callback function type for create link operations
typedef CreateLinkCallback = void Function(CreatedLink link, Exception? error);

