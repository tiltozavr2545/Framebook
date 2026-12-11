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

## Follow-up fixes

Regression checks cover failures before and after applying a Drive backup,
API key edits during the first vault upload, and library changes after the
final sync snapshot. Search tests cover disabling disk writes, clearing
cached searches and rejecting writes from outstanding requests. OMDb tests
cover newly available identifiers and one-time cleanup of old misses.
The full `make verify` run passed with 834 tests, 22 skipped and clean
static analysis.

In a checkout without `key.properties`, Gradle resolved the
`assembleDebug --dry-run` task graph. Running `preReleaseBuild` stopped at the
release signing check.
