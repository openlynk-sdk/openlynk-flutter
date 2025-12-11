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
  /// Original URI that opened the app.
  final Uri originalUri;

  /// Full destination (e.g. "/product/123").
  final String destination;

  /// Path only (e.g. "/product/123").
  final String destinationPath;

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

  final String baseURL;
  final String appId;
  final String apiKey;
  final OpenlynkSDKConfig config;

  OpenlynkSDK({
    required this.appId,
    required this.apiKey,
    this.baseURL = 'https://openlynk.io',
    this.config = const OpenlynkSDKConfig(),
  });

  String get tag => _tag;
}
