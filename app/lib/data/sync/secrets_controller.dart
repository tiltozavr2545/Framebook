import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import '../../app/preferences.dart';
import '../../app/ratings_preferences.dart';
import '../api_keys.dart';
import '../api_source.dart';
import '../library/library.dart';
import 'google_account.dart';
import 'secrets_vault.dart';
import 'sync_controller.dart';

final secretsStorageProvider = Provider<KeyStorage>(
  (ref) => SecureKeyStorage(),
);

final class SecretsMissing implements Exception {
  const SecretsMissing();
}

final class SecretsStatus {
  const SecretsStatus({
    this.enabled = false,
    this.locked = false,
    this.busy = false,
    this.error,
  });
  final bool enabled;
  final bool locked;
  final bool busy;
  final Object? error;
  SecretsStatus copyWith({
    bool? enabled,
    bool? locked,
    bool? busy,
    Object? Function()? error,
  }) => SecretsStatus(
    enabled: enabled ?? this.enabled,
    locked: locked ?? this.locked,
    busy: busy ?? this.busy,
    error: error == null ? this.error : error(),
  );
}

class SecretsController extends Notifier<SecretsStatus> {
  Map<ApiSource, StoredKey>? _remoteKeys;
  RatingSource? _remoteSource;
  bool _dirty = false;
  bool _suspended = false;
  Future<void>? _running;
  String? _account;
  int _epoch = 0;
  int _revision = 0;
  final Set<Future<void>> _operations = {};
  Future<void> _track(Future<void> Function() action) {
    if (_suspended) return Future.value();
    final operation = action();
    _operations.add(operation);
    return operation.whenComplete(() {
      _operations.remove(operation);
    });
  }

  bool _valid(String? account, int epoch) =>
      ref.mounted && !_suspended && _account == account && _epoch == epoch;
  String _enabledKey(String account) => 'secrets_enabled.$account';

  @override
  SecretsStatus build() {
    _account = ref.read(syncControllerProvider).account;
    ref.listen(syncControllerProvider, (previous, next) {
      if (previous?.account != next.account) {
        _epoch++;
        _account = next.account;
        unawaited(_load());
      }
    });
    ref.listen(apiKeysProvider, (_, keys) {
      final expected = _remoteKeys;
      if (expected != null &&
          ApiSource.values.every((source) {
            final a = keys[source], b = expected[source];
            return a?.value == b?.value && a?.verified == b?.verified;
          })) {
        return;
      }
      _changed();
    });
    ref.listen(ratingsViewProvider, (old, next) {
      if (old?.compareWith != next.compareWith &&
          next.compareWith != _remoteSource) {
        _changed();
      }
    });
    final lifecycle = AppLifecycleListener(
      onResume: () {
        if (state.enabled) unawaited(_load());
      },
    );
    ref.onDispose(lifecycle.dispose);
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(_load());
    });
    return const SecretsStatus();
  }

  Future<SecretsVault> _vault([String? selectedAccount]) async {
    final account = selectedAccount ?? _account;
    if (account == null) throw StateError('No Google account');
    final google = ref.read(googleAccountProvider);
    final storage = ref.read(secretsStorageProvider);
    final deviceId = ref.read(deviceIdProvider);
    final access = await google.drive();
    return SecretsVault(
      remote: access.remote,
      storage: storage,
      accountId: account,
      deviceId: deviceId,
      onClose: access.close,
    );
  }

  Future<void> _load() => _track(_loadImpl);

  Future<void> _loadImpl() async {
    final account = _account;
    final epoch = _epoch;
    final enabled =
        account != null &&
        (ref.read(sharedPreferencesProvider).getBool(_enabledKey(account)) ??
            false);
    if (!ref.mounted) return;
    state = SecretsStatus(enabled: enabled, locked: enabled);
    if (!enabled) return;
    SecretsVault? vault;
    try {
      vault = await _vault(account);
      if (!_valid(account, epoch) ||
          !await vault.isUnlocked ||
          !_valid(account, epoch)) {
        return;
      }
      final revision = _revision;
      final snapshot = await vault.sync();
      if (!_valid(account, epoch)) return;
      if (_revision != revision) {
        state = state.copyWith(locked: false);
        _changed();
        return;
      }
      await _apply(snapshot, revision);
      if (_valid(account, epoch)) {
        state = state.copyWith(locked: false, error: () => null);
      }
    } catch (e) {
      if (_valid(account, epoch)) {
        state = state.copyWith(
          locked: e is SecretsLocked || e is SecretsWrongPassword,
          error: () => e,
        );
      }
    } finally {
      vault?.close();
    }
  }

  Future<void> _rememberEnabled(bool enabled, [String? selectedAccount]) async {
    final account = selectedAccount ?? _account;
    if (account == null) throw StateError('No Google account');
    await ref
        .read(sharedPreferencesProvider)
        .setBool(_enabledKey(account), enabled);
  }

  Map<String, SecretsKey> _keys() {
    final keys = ref.read(apiKeysProvider);
    return {
      for (final source in ApiSource.values)
        if (keys[source] case final key?)
          source.name: SecretsKey(key.value, verified: key.verified),
    };
  }

  String? get _source => ref.read(ratingsViewProvider).compareWith.name;

  Future<void> enable(String password, {bool createIfMissing = true}) =>
      _track(() => _enable(password, createIfMissing: createIfMissing));

  Future<void> _enable(String password, {required bool createIfMissing}) async {
    _epoch++;
    final account = _account;
    final epoch = _epoch;
    if (account == null) throw StateError('No Google account');
    state = state.copyWith(busy: true, error: () => null);
    SecretsVault? vault;
    try {
      vault = await _vault(account);
      if (!_valid(account, epoch)) return;
      var revision = _revision;
      final snapshot = await vault.unlock(
        password,
        initialKeys: _keys(),
        initialSource: _source,
      );
      if (!_valid(account, epoch)) return;
      if (snapshot == null) {
        if (!createIfMissing) throw const SecretsMissing();
        // Edits can arrive while the first upload is in flight, before the
        // normal enabled-state listener starts staging them.
        var create = true;
        do {
          revision = _revision;
          await vault.save(_keys(), _source);
          if (!_valid(account, epoch)) return;
          await vault.sync(createIfMissing: create);
          if (!_valid(account, epoch)) return;
          create = false;
        } while (_revision != revision);
      } else {
        if (_revision != revision) return;
        final merged = await vault.sync();
        if (!_valid(account, epoch) || _revision != revision) return;
        await _apply(merged, revision);
      }
      if (!_valid(account, epoch)) return;
      await _rememberEnabled(true, account);
      if (_valid(account, epoch)) {
        state = state.copyWith(enabled: true, locked: false);
        if (_revision != revision) _changed();
      }
    } catch (e) {
      if (_valid(account, epoch)) state = state.copyWith(error: () => e);
      rethrow;
    } finally {
      vault?.close();
      if (_valid(account, epoch)) state = state.copyWith(busy: false);
    }
  }

  Future<void> overwrite(String password) => _track(() => _overwrite(password));

  Future<void> _overwrite(String password) async {
    _epoch++;
    final account = _account;
    final epoch = _epoch;
    if (account == null) throw StateError('No Google account');
    state = state.copyWith(busy: true, error: () => null);
    SecretsVault? vault;
    try {
      vault = await _vault(account);
      if (!_valid(account, epoch)) return;
      await vault.save(_keys(), _source);
      if (!_valid(account, epoch)) return;
      await vault.overwrite(password);
      if (!_valid(account, epoch)) return;
      await _rememberEnabled(true, account);
      if (_valid(account, epoch)) {
        state = state.copyWith(enabled: true, locked: false);
      }
    } catch (e) {
      if (_valid(account, epoch)) state = state.copyWith(error: () => e);
      rethrow;
    } finally {
      vault?.close();
      if (_valid(account, epoch)) state = state.copyWith(busy: false);
    }
  }

  Future<void> disable() async {
    if (_suspended) return;
    _epoch++;
    _dirty = false;
    final account = _account;
    final epoch = _epoch;
    if (account == null) return;
    state = const SecretsStatus();
    await _rememberEnabled(false, account);
    await _waitOperations();
    await SecretsVault.resetLocal(
      storage: ref.read(secretsStorageProvider),
      accountId: account,
    );
    if (_valid(account, epoch)) state = const SecretsStatus();
  }

  Future<String?> prepareForDeletion() async {
    _epoch++;
    _dirty = false;
    _suspended = true;
    state = state.copyWith(busy: true);
    final account = _account;
    await _waitOperations();
    return account;
  }

  /// Resume normal operation after a failed destructive action.
  void cancelDeletion() {
    _suspended = false;
    if (!ref.mounted) return;
    state = state.copyWith(busy: false);
    if (_dirty) _changed();
  }

  Future<void> _waitOperations() async {
    while (_operations.isNotEmpty) {
      await Future.wait(
        _operations.toList().map(
          (operation) => operation.catchError((Object _) {}),
        ),
      );
    }
  }

  Future<void> resetForDeletedDrive([String? selectedAccount]) async {
    _epoch++;
    final account = selectedAccount ?? _account;
    if (account == null) {
      cancelDeletion();
      return;
    }
    await _rememberEnabled(false, account);
    await SecretsVault.resetLocal(
      storage: ref.read(secretsStorageProvider),
      accountId: account,
    );
    _suspended = false;
    _dirty = false;
    if (ref.mounted) state = const SecretsStatus();
  }

  Future<void> _apply(SecretsSnapshot snapshot, int revision) async {
    final account = _account;
    final epoch = _epoch;
    final keys = <ApiSource, StoredKey>{
      for (final source in ApiSource.values)
        if (snapshot.keys[source.name] case final key?)
          source: StoredKey(key.value, verified: key.verified),
    };
    _remoteKeys = keys;
    try {
      await ref
          .read(apiKeysProvider.notifier)
          .replaceRemote(
            keys,
            stillValid: () => _valid(account, epoch) && _revision == revision,
          );
    } finally {
      _remoteKeys = null;
    }
    if (!_valid(account, epoch) || _revision != revision) return;
    final matches = RatingSource.values.where(
      (s) => s.name == snapshot.divergenceSource,
    );
    final source = matches.firstOrNull ?? RatingSource.kp;
    _remoteSource = source;
    try {
      await ref.read(ratingsViewProvider.notifier).compareWith(source);
    } finally {
      _remoteSource = null;
    }
  }

  void _changed() {
    _revision++;
    if (!state.enabled) return;
    _dirty = true;
    if (_suspended) return;
    _running ??= _track(_upload).whenComplete(() {
      _running = null;
      if (_dirty && ref.mounted && !_suspended) _changed();
    });
  }

  Future<void> _upload() async {
    while (_dirty && ref.mounted && state.enabled && !_suspended) {
      _dirty = false;
      final account = _account;
      final epoch = _epoch;
      if (account == null) return;
      final keys = _keys();
      final source = _source;
      final revision = _revision;
      SecretsVault? vault;
      try {
        await SecretsVault.saveLocal(
          storage: ref.read(secretsStorageProvider),
          accountId: account,
          deviceId: ref.read(deviceIdProvider),
          keys: keys,
          divergenceSource: source,
        );
        if (!_valid(account, epoch) || !state.enabled || state.locked) return;
        vault = await _vault(account);
        if (!_valid(account, epoch) || !state.enabled) return;
        final snapshot = await vault.sync();
        if (!_valid(account, epoch) || !state.enabled) return;
        if (!_dirty && _revision == revision) await _apply(snapshot, revision);
        if (_valid(account, epoch)) state = state.copyWith(error: () => null);
      } catch (e) {
        if (_valid(account, epoch)) {
          state = state.copyWith(
            locked: e is SecretsLocked || e is SecretsWrongPassword,
            error: () => e,
          );
        }
        return;
      } finally {
        vault?.close();
      }
    }
  }
}

final secretsControllerProvider =
    NotifierProvider<SecretsController, SecretsStatus>(SecretsController.new);
