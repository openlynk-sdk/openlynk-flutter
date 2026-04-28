# Changelog

## 0.1.3

### Bug fixes

- **iOS archive build failure on `device_info_plus 12.4.0+`:** capped the
  `device_info_plus` constraint to `">=9.0.0 <12.4.0"`. Versions 12.4.0
  and the entire 13.x series reference the iOS 26 SDK selector
  `[NSProcessInfo isiOSAppOnVision]` without an availability guard, which
  fails to compile on any Xcode older than 26.1 with:

      ARC Semantic Issue (Xcode): No visible @interface for 'NSProcessInfo'
      declares the selector 'isiOSAppOnVision'

  Apps on the current generation of CI runners (Xcode 16.x) hit this when
  archiving for the App Store. Capping below 12.4.0 forces pub to resolve
  to the last good release (12.3.0). Apps that have already migrated to
  Xcode 26.1+ can opt in to 13.x via `dependency_overrides`. The SDK only
  consumes basic, long-stable fields (`id`, `model`, `manufacturer`,
  `identifierForVendor`, `systemName`), so the cap costs no functionality.

## 0.1.2

### Compatibility

- **`device_info_plus`:** widened the version constraint from
  `">=9.0.0 <13.0.0"` to `">=9.0.0 <14.0.0"` so the SDK can co-exist with
  apps already pinned to the latest `device_info_plus` 13.x release.
  Previously, adding this SDK to any app that depended (directly or
  transitively) on `device_info_plus ^13.0.0` failed `flutter pub get`
  with a version-solving conflict. The SDK only uses the basic Android
  (`id`, `model`, `manufacturer`) and iOS (`identifierForVendor`,
  `model`, `systemName`) fields, all of which are stable across
  versions 9–13, so no code changes were required.
- Bumped User-Agent / `_sdkVersion` to `0.1.2`.

## 0.1.1

### Bug fixes

- **Deep link handler:** the same Universal/App Link can now be opened more
  than once in a session. Previously, `_handleIncomingLink` permanently
  remembered the last URI it had seen, so a user re-tapping the same link
  (or an app receiving the same link after a transient `parseDeepLink`
  failure) would be silently dropped. Deduplication is now scoped to a
  short window (2 s) that covers the cold-start race between
  `AppLinks.getInitialLink()` and `uriLinkStream` without affecting
  legitimate re-taps. The marker is also cleared when `parseDeepLink`
  fails so the user can retry immediately.
- **Deep link stream resilience:** added an `onError` handler to the
  `uriLinkStream` subscription that logs the error and re-subscribes, so
  a single transient stream error no longer leaves the SDK silently deaf
  to deep links until the app is restarted.

## 0.1.0

- Initial public release.
