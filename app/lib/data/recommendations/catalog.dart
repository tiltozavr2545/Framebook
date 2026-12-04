import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sources/providers.dart';
import '../sources/tmdb/tmdb_models.dart';
import '../work_key.dart';

final trendingShelfProvider = FutureProvider.autoDispose<List<TitleSummary>>(
  (ref) => loadCatalog(ref, (api) => api.trending()),
);
final nowPlayingShelfProvider = FutureProvider.autoDispose<List<TitleSummary>>(
  (ref) => loadCatalog(ref, (api) => api.nowPlaying()),
);
final bestShelfProvider = FutureProvider.autoDispose<List<TitleSummary>>(
  (ref) => loadCatalog(
    ref,
    (api) async => interleaveTitles(
      await Future.wait([api.best(WorkKind.movie), api.best(WorkKind.tv)]),
    ),
  ),
);

List<TitleSummary> interleaveTitles(List<List<TitleSummary>> lists) {
  final seen = <WorkKey>{};
  final out = <TitleSummary>[];
  final length = lists.fold(0, (n, l) => l.length > n ? l.length : n);
  for (var i = 0; i < length; i++) {
    for (final list in lists) {
      if (i < list.length && seen.add(list[i].key)) out.add(list[i]);
    }
  }
  return out;
}
