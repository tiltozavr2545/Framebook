import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/network_recovery.dart';
import '../../app/preferences.dart';
import '../api_keys.dart';
import '../api_source.dart';
import '../http.dart';
import '../source_failure.dart';
import '../response_cache.dart';
import 'omdb/omdb_client.dart';
import 'poiskkino/poiskkino_client.dart';
import 'tmdb/tmdb_client.dart';

// Clients are rebuilt when a key or the language changes, and everything
// that depends on them (cards, ratings) is fetched again by itself.

/// Widget tests use the same parser synchronously under their fake clock;
/// production and parser tests retain real isolate execution for large bodies.
final catalogJsonParserProvider = Provider<Future<Json?> Function(String)>(
  (ref) => tryJsonAsync,
);

final tmdbProvider = Provider<TmdbApi>((ref) {
  // Without a TMDB key the router keeps the user on onboarding, so cards are
  // never reached.
  final key = ref.watch(apiKeysProvider.select((k) => k[ApiSource.tmdb]));
  return TmdbClient(
    ref.watch(dioProvider),
    ref.watch(responseCacheProvider),
    key: key?.value ?? '',
    language: ref.watch(contentLanguageProvider),
    parseJson: ref.watch(catalogJsonParserProvider),
    searchCache: ref.watch(searchResponseCacheProvider),
  );
});

/// Retry a catalog load after the route to the service may have changed.
/// A successful load keeps its data and the usual cache lifetime.
Future<T> loadCatalog<T>(Ref ref, Future<T> Function(TmdbApi) load) async {
  final api = ref.watch(tmdbProvider);
  var attempt = ref.read(networkRecoveryProvider);
  var waitingForNetwork = false;
  ref.listen(networkRecoveryProvider, (_, _) {
    if (waitingForNetwork) ref.invalidateSelf();
  });
  while (true) {
    try {
      return await load(api);
    } on SourceException catch (error) {
      if (!ref.mounted || !error.failure.canRecoverOnNetworkChange) rethrow;
      final current = ref.read(networkRecoveryProvider);
      if (attempt == current) {
        waitingForNetwork = true;
        rethrow;
      }
      // The old request can report its failure after Android changed routes.
      attempt = current;
    }
  }
}

/// `null` without a key: there is no Kinopoisk rating then.
final poiskkinoProvider = Provider<PoiskKinoApi?>((ref) {
  final key = ref.watch(apiKeysProvider.select((k) => k[ApiSource.poiskkino]));
  return key == null
      ? null
      : PoiskKinoClient(ref.watch(dioProvider), key.value);
});

/// `null` without a key: IMDb comes from PoiskKino, no RT or Metacritic.
final omdbProvider = Provider<OmdbApi?>((ref) {
  final key = ref.watch(apiKeysProvider.select((k) => k[ApiSource.omdb]));
  return key == null ? null : OmdbClient(ref.watch(dioProvider), key.value);
});
