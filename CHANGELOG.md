# Changelog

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
