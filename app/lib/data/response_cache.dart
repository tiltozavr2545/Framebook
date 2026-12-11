import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../app/preferences.dart';

const _searchKeyPrefix = 'tmdb:/search/';

bool isSearchResponseKey(String key) => key.startsWith(_searchKeyPrefix);

/// A stored response body and when it was received (UTC ms).
final class CachedResponse {
  const CachedResponse(this.body, this.storedAt);

  final String body;
  final int storedAt;
}

/// On-disk cache of TMDB responses (docs/client-architecture.md, "HTTP").
///
/// Our own rather than `dio_cache_interceptor`: that one extends `maxStale`
/// on every hit, so a card opened often would never refresh. Here the reader
/// decides the lifetime from [CachedResponse.storedAt], and a stale entry
/// stays around for when there is no network.
abstract interface class ResponseCache {
  Future<CachedResponse?> read(String key);
  Future<void> write(String key, CachedResponse response);
  Future<void> clearSearch();
}

/// Share one write queue across clients so clearing waits for active writes.
/// Changes of consent also invalidate outstanding requests across clients.
final class SearchResponseCache {
  SearchResponseCache(this._cache, {bool enabled = true}) : _enabled = enabled;

  final ResponseCache _cache;
  bool _enabled;
  int _generation = 0;
  Future<void> _writes = Future.value();

  int get generation => _generation;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    _generation++;
  }

  bool _accepts(int generation) => _enabled && _generation == generation;

  Future<CachedResponse?> read(String key, int generation) async {
    if (!_accepts(generation)) return null;
    await _writes;
    if (!_accepts(generation)) return null;
    final response = await _cache.read(key);
    return _accepts(generation) ? response : null;
  }

  Future<void> write(String key, CachedResponse response, int generation) =>
      _enqueue(() async {
        if (_accepts(generation)) await _cache.write(key, response);
      });

  Future<void> clear() {
    _generation++;
    return _enqueue(_cache.clearSearch);
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _writes.then((_) => action());
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }
}

/// One file per key in the app's cache directory. The OS may wipe it, and
/// that is fine: everything is fetched again.
final class FileResponseCache implements ResponseCache {
  FileResponseCache(this.directory);

  final Directory directory;

  // The file name is a hash; the key itself is stored inside and checked on
  // read. Keys carry search queries, which can be long and contain anything.
  File _file(String key) =>
      File(p.join(directory.path, '${sha1.convert(utf8.encode(key))}.json'));

  @override
  Future<CachedResponse?> read(String key) async {
    try {
      final raw = await _file(key).readAsString();
      final input = (key, raw);
      return raw.length < 64 * 1024
          ? _decodeEnvelope(input)
          : await compute(
              _decodeEnvelope,
              input,
              debugLabel: 'cache JSON read',
            );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(String key, CachedResponse response) async {
    final file = _file(key);
    Directory? staging;
    try {
      await directory.create(recursive: true);
      // Each writer owns its staging file, including across client instances
      // and isolates. Sharing a .tmp file can publish another writer mid-write.
      staging = await directory.createTemp('response-');
      final temp = File(p.join(staging.path, 'response.json'));
      final input = (key, response);
      final encoded = response.body.length < 64 * 1024
          ? _encodeEnvelope(input)
          : await compute(
              _encodeEnvelope,
              input,
              debugLabel: 'cache JSON write',
            );
      await temp.writeAsString(encoded, flush: true);
      // Rename is atomic: a crash mid-write never leaves half a file.
      await temp.rename(file.path);
    } on FileSystemException {
      // A cache is not data: if it wasn't written, the next read goes to the
      // network.
    } finally {
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // The OS may have already evicted the staging directory.
      }
    }
  }

  @override
  Future<void> clearSearch() async {
    // Both old and new envelopes open with their key. Inspect a fixed-size
    // header so clearing does not parse or load any cached response bodies.
    const header = '{"key":"$_searchKeyPrefix';
    try {
      await for (final entry in directory.list(followLinks: false)) {
        // An interrupted process can also leave a complete staging file.
        final response =
            entry is Directory && p.basename(entry.path).startsWith('response-')
            ? File(p.join(entry.path, 'response.json'))
            : entry;
        if (response is! File || !response.path.endsWith('.json')) continue;
        try {
          final file = await response.open();
          final List<int> prefix;
          try {
            prefix = await file.read(header.length);
          } finally {
            await file.close();
          }
          if (ascii.decode(prefix, allowInvalid: true) == header) {
            await entry.delete(recursive: entry is Directory);
          }
        } on FileSystemException {
          // The cache entry may have been evicted during the scan.
          // ignore: avoid_slow_async_io
          if (await response.exists()) rethrow;
        }
      }
    } on FileSystemException {
      // The OS can evict the cache directory while clearing it.
      // ignore: avoid_slow_async_io
      if (await directory.exists()) rethrow;
    }
  }

  /// Deletes entries older than [maxAge]: past the longest TTL nobody needs
  /// them, not even offline.
  Future<void> prune(Duration maxAge, {DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).subtract(maxAge);
    try {
      await for (final entry in directory.list()) {
        // Yield between metadata reads: pruning shares the UI isolate.
        // ignore: avoid_slow_async_io
        if (entry is File && (await entry.lastModified()).isBefore(cutoff)) {
          await entry.delete();
        }
      }
    } on FileSystemException {
      // No directory yet, or the OS is clearing it: nothing to prune.
    }
  }
}

CachedResponse? _decodeEnvelope((String, String) input) {
  final envelope = jsonDecode(input.$2);
  if (envelope is! Map<String, Object?> || envelope['key'] != input.$1) {
    return null;
  }
  final body = envelope['body'];
  final storedAt = envelope['stored_at'];
  return body is String && storedAt is int
      ? CachedResponse(body, storedAt)
      : null;
}

String _encodeEnvelope((String, CachedResponse) input) => jsonEncode({
  'key': input.$1,
  'stored_at': input.$2.storedAt,
  'body': input.$2.body,
});

/// Overridden in `main()`: the cache directory is only known after an await.
final responseCacheProvider = Provider<ResponseCache>(
  (ref) => throw UnimplementedError('Overridden in main()'),
);

final searchResponseCacheProvider = Provider<SearchResponseCache>((ref) {
  final cache = SearchResponseCache(
    ref.watch(responseCacheProvider),
    enabled: ref.read(searchHistoryEnabledProvider),
  );
  ref.listen(
    searchHistoryEnabledProvider,
    (_, enabled) => cache.enabled = enabled,
  );
  return cache;
});
