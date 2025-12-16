/// Openlynk Deferred Deep Linking SDK for Flutter.
///
/// This SDK provides Flutter integration for deferred deep linking.
/// It handles storing and restoring pending links when users install your app
/// after clicking a deep link.
library openlynk_sdk;

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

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
class ParsedDeepLink {
  final Uri originalUri;
  final String destination;
  final String destinationPath;
  final Map<String, dynamic> metadata;
  final String linkId;
  final String slug;

  ParsedDeepLink({
    required this.originalUri,
    required this.destination,
    required this.destinationPath,
    required this.metadata,
    required this.linkId,
    required this.slug,
  });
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
  final Map<String, dynamic> metadata;
  final String linkId;

  RestoredLink({
    required this.pendingLinkId,
    required this.originalUrl,
    required this.destinationUrl,
    required this.metadata,
    required this.linkId,
  });

  factory RestoredLink.fromJson(Map<String, dynamic> json) {
    return RestoredLink(
      pendingLinkId: json['pending_link_id'] ?? '',
      originalUrl: json['original_url'] ?? '',
      destinationUrl: json['destination_url'] ?? '',
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
      linkId: json['link_id'] ?? '',
    );
  }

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
  final Map<String, dynamic> metadata;

  LinkDetails({
    required this.id,
    required this.slug,
    required this.destinationWebUrl,
    required this.metadata,
  });

  factory LinkDetails.fromJson(Map<String, dynamic> json) {
    return LinkDetails(
      id: json['id'] ?? '',
      slug: json['slug'] ?? '',
      destinationWebUrl: json['destination_web_url'] ?? '',
      metadata: Map<String, dynamic>.from(json['metadata'] ?? {}),
    );
  }

  @override
  String toString() => 'LinkDetails(id: $id, slug: $slug)';
}

/// Core SDK entry point.
class OpenlynkSDK {
  static const String _tag = 'OpenlynkSDK';
  static const Duration _requestTimeout = Duration(seconds: 15);
  static const String _sdkVersion = '0.0.3';

  final String baseURL;
  final String appId;
  final String apiKey;
  final OpenlynkSDKConfig config;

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
      } else {
        throw Exception('HTTP error: ${response.statusCode}');
      }
    } catch (e) {
      print('$_tag: Error getting link by slug: $e');
      rethrow;
    }
  }
}
