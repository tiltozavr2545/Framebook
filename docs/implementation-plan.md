# Implementation plan

Current delivery status and remaining work. Versioned changes belong in the
[changelog](../CHANGELOG.md), current rules in the
[technical references](README.md#product-and-technical-reference), and
verification evidence in the [review reports](reviews/README.md).

## Current work

Implementation, automated checks and a debug APK build are complete for
0.9.7+27. The [changelog](../CHANGELOG.md#097--startup-and-network-recovery-build-27)
describes the changes, and the [0.9.7 report](reviews/0.9.7/README.md) records
the results. Earlier verification is indexed by version in the
[review reports](reviews/README.md).

## MVP stages

| Stage | Scope | Status |
| --- | --- | --- |
| 0 | Preparation, API checks and CI | Complete |
| 1 | Database, keys and settings | Complete |
| 2 | Search and title cards | Complete |
| 3 | Ratings, notes, watchlist and score comparison | Complete |
| 4 | External-score comparison and statistics | Complete |
| 5 | Drive sync and backups | Complete |
| 6 | Visual design and distribution | Complete |
| 6.5 | Required product follow-up | Complete; friends comparison postponed |
| 7 | Correctness review, measured optimization and independent re-review | Partially complete |

Post-MVP releases continue after these stages. Their history is maintained
only in the changelog; review findings and measurements are indexed separately.

## Remaining delivery work

- [ ] Complete the initial [Google Play closed testing setup](operations.md#google-play-closed-testing)
  and verify the first automated upload to `alpha`.
- [x] Complete the initial correctness review and documented repair passes.
- [x] Implement the selected 0.8.4 optimization work and subsequent
  responsiveness repairs; retain their host measurements in review reports.
- [ ] Run the [catalog recovery check](testing.md#catalog-recovery-on-android)
  on a physical Android phone with a VPN connecting after launch.
- [ ] Measure cold/warm startup, input latency, frame times, image memory and
  energy use on physical hardware. Host microbenchmarks do not establish
  device performance.
- [ ] Complete two-phone offline edits and synchronization in different
  orders, including conflict and recovery flows.
- [ ] Complete the remaining platform acceptance checks listed in
  [testing](testing.md#checks-that-still-need-a-device).
- [ ] Complete a fresh independent review of the resulting code without
  relying on earlier findings as its scope. This follow-up remains deferred.

Run the applicable automated checks before handing over each change. Passing
them does not mark pending physical-device or independent-review work complete.
Unscheduled features and unresolved product choices remain in
[future development](future-development.md).
