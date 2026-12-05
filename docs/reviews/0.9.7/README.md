# 0.9.7 startup and network recovery

The reported scenario was a cold launch while TMDB was unreachable, followed
by a VPN connection. A failed catalog provider could retain its error, and a
failed image could retain its placeholder until the view was reopened. Discover
also inserted personalized sections above existing catalog rows as data loaded.
The [startup and client lifecycle](../../client-architecture.md#startup-and-client-ownership)
and [Discover layout](../../features.md#discover-and-search) describe the
resulting behavior.

## Validation

The fixture scenarios cover a blocked cold launch, the same search after the
route changes, a saved card returning to its full view, a late poster failure
and a failed upper shelf retaining the next shelf's position during Retry.
A duplicate route signal leaves successful catalog data in place.

- Six focused widget tests passed, including recommendation navigation and
  actions after the shelf order changed.
- Full `make verify` passed with 824 tests, 22 skipped, clean formatting
  and analysis, and passing version-script checks.
- The version check passed for 0.9.6+26 to 0.9.7+27.
- The Android debug APK built successfully. Its manifest reports version
  0.9.7, build 27 and access to network state.

The physical-device check uses the procedure in
[testing](../../testing.md#catalog-recovery-on-android). A physical
Android phone was unavailable during the repair.
