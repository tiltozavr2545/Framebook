# Framebook 0.9.8 verification

## Search history controls

The provider tests exercised storage failures, ordered writes, clearing while
recording is disabled and loading saved preferences in a new container. The
app test opened a search result with recording disabled and checked that a
confirmation was required to clear the existing history in Settings.

`make codegen` regenerated the English and Russian bindings. The full
`make verify` run passed with 826 tests, 22 skipped and clean static analysis
before the version-only change in `app/pubspec.yaml`. After the bump,
`make verify-version` and 13 focused history and Settings tests passed.
