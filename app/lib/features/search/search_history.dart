import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/preference_writes.dart';
import '../../app/preferences.dart';
import '../../data/sources/tmdb/tmdb_models.dart';
import '../../data/work_key.dart';

/// Only the mini snapshot needed to reopen a recently selected search result.
final class SearchHistoryEntry {
  const SearchHistoryEntry({
    required this.key,
    required this.title,
    this.year,
    this.posterPath,
  });
  factory SearchHistoryEntry.fromTitle(TitleSummary title) =>
      SearchHistoryEntry(
        key: title.key,
        title: title.title,
        year: title.year,
        posterPath: title.posterPath,
      );
  final WorkKey key;
  final String title;
  final int? year;
  final String? posterPath;

  Map<String, Object?> toJson() => {
    'key': key.toString(),
    'title': title,
    'year': year,
    'poster_path': posterPath,
  };
}

class SearchHistoryEnabledNotifier extends Notifier<bool> {
  static const storageKey = 'search_history_enabled';
  late PreferenceWrites<bool> _writes;

  @override
  bool build() {
    final enabled =
        ref.watch(sharedPreferencesProvider).getBool(storageKey) ?? true;
    _writes = PreferenceWrites(enabled);
    return enabled;
  }

  Future<void> set(bool enabled) {
    final prefs = ref.read(sharedPreferencesProvider);
    final writes = _writes;
    state = enabled;
    return writes.save(enabled, () => prefs.setBool(storageKey, enabled), (
      saved,
    ) {
      if (ref.mounted && identical(writes, _writes)) state = saved;
    });
  }
}

final searchHistoryEnabledProvider =
    NotifierProvider<SearchHistoryEnabledNotifier, bool>(
      SearchHistoryEnabledNotifier.new,
    );

/// Device-local recent titles, excluded from rating exports and Drive sync.
class SearchHistoryNotifier extends Notifier<List<SearchHistoryEntry>> {
  static const limit = 20;
  static const storageKey = 'recent_search_titles_v1';
  late PreferenceWrites<List<SearchHistoryEntry>> _writes;

  @override
  List<SearchHistoryEntry> build() {
    final stored =
        ref.watch(sharedPreferencesProvider).getStringList(storageKey) ?? [];
    final entries = <SearchHistoryEntry>[];
    final seen = <WorkKey>{};
    for (final raw in stored) {
      try {
        final json = jsonDecode(raw);
        if (json is! Map<String, dynamic>) continue;
        final key = WorkKey.tryParse(
          json['key'] is String ? json['key'] as String : '',
        );
        final title = json['title'];
        if (key == null ||
            (key.kind != WorkKind.movie && key.kind != WorkKind.tv) ||
            title is! String ||
            title.trim().isEmpty ||
            !seen.add(key)) {
          continue;
        }
        entries.add(
          SearchHistoryEntry(
            key: key,
            title: title,
            year: json['year'] is int ? json['year'] as int : null,
            posterPath: json['poster_path'] is String
                ? json['poster_path'] as String
                : null,
          ),
        );
        if (entries.length == limit) break;
      } on FormatException {
        // A damaged preference must not prevent Discover from opening.
      }
    }
    final initial = List<SearchHistoryEntry>.unmodifiable(entries);
    _writes = PreferenceWrites(initial);
    return initial;
  }

  Future<void> remember(SearchHistoryEntry entry) async {
    if (!ref.read(searchHistoryEnabledProvider)) return;
    try {
      await _save(
        [
          entry,
          ...state.where((other) => other.key != entry.key),
        ].take(limit).toList(),
      );
    } on Object {
      // Recent-title metadata must not interrupt opening a title.
    }
  }

  Future<void> remove(WorkKey key) =>
      _save(state.where((entry) => entry.key != key).toList());
  Future<void> clear() => _save([]);

  Future<void> _save(List<SearchHistoryEntry> entries) {
    final next = List<SearchHistoryEntry>.unmodifiable(entries);
    final prefs = ref.read(sharedPreferencesProvider);
    final writes = _writes;
    state = next;
    return writes.save(
      next,
      () => prefs.setStringList(
        storageKey,
        next.map((entry) => jsonEncode(entry.toJson())).toList(),
      ),
      (saved) {
        if (ref.mounted && identical(writes, _writes)) state = saved;
      },
    );
  }
}

final searchHistoryProvider =
    NotifierProvider<SearchHistoryNotifier, List<SearchHistoryEntry>>(
      SearchHistoryNotifier.new,
    );
