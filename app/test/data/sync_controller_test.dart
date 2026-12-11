import 'dart:async';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        QueryExecutor,
        QueryInterceptor,
        TransactionExecutor,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:framebook/app/preferences.dart';
import 'package:framebook/data/db/database.dart';
import 'package:framebook/data/db/database_provider.dart';
import 'package:framebook/data/library/library.dart';
import 'package:framebook/data/library/pair_calibration.dart';
import 'package:framebook/data/library/pair_calibration_store.dart';
import 'package:framebook/data/library/favorite_people.dart';
import 'package:framebook/data/sources/tmdb/tmdb_models.dart';
import 'package:framebook/data/library/work_snapshot.dart';
import 'package:framebook/data/sync/google_account.dart';
import 'package:framebook/data/sync/sync_controller.dart';
import 'package:framebook/data/sync/sync_engine.dart';
import 'package:framebook/data/sync/sync_file.dart';
import 'package:framebook/data/sync/sync_store.dart';
import 'package:framebook/data/work_key.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_google.dart';
import '../support/memory_remote.dart';

/// A Google account whose first Drive token turns out to be expired.
final class _ExpiringGoogle extends FakeGoogleAccount {
  _ExpiringGoogle(super.remote);

  var expired = 0;

  @override
  Future<DriveAccess> drive() async {
    final access = await super.drive();
    if (expired > 0) return access;
    return (
      remote: _Unauthorized() as SyncRemote,
      expire: () async => expired++,
      close: access.close,
    );
  }
}

final class _Unauthorized extends MemoryRemote {
  @override
  SyncFailure? get failing => SyncFailure.unauthorized;
}

final class _BlockingAccountPreferences implements SharedPreferences {
  _BlockingAccountPreferences(this.delegate);
  final SharedPreferences delegate;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  String? getString(String key) => delegate.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      delegate.setString(key, value);
  @override
  Future<bool> remove(String key) async {
    if (key == syncAccountPreferenceKey && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return delegate.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingSignInGoogle extends FakeGoogleAccount {
  _CountingSignInGoogle(super.remote);
  int signIns = 0;

  @override
  Future<String> signIn() {
    signIns++;
    return super.signIn();
  }
}

final class _FailingSyncMetadata extends QueryInterceptor {
  bool unavailable = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (unavailable && statement.contains('sync_state')) {
      return Future.error(const FormatException('Local metadata unavailable'));
    }
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (unavailable && statement.contains('sync_state')) {
      return Future.error(const FormatException('Local metadata unavailable'));
    }
    return super.runInsert(executor, statement, args);
  }
}

final class _AfterSyncSnapshot extends QueryInterceptor {
  Future<void> Function()? edit;
  bool _acknowledged = false;

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (edit != null && args.contains(SyncStore.lastSyncKey)) {
      _acknowledged = true;
    }
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    await super.commitTransaction(inner);
    final action = edit;
    if (_acknowledged && action != null) {
      edit = null;
      await action();
    }
  }
}

final class _UnavailableRestoreGoogle extends FakeGoogleAccount {
  _UnavailableRestoreGoogle(super.remote);

  var driveCalls = 0;

  @override
  Future<String?> restore() async => null;

  @override
  Future<DriveAccess> drive() async {
    driveCalls++;
    return super.drive();
  }
}

final class _DeniedDriveGoogle extends FakeGoogleAccount {
  _DeniedDriveGoogle(super.remote);
  int interactiveCalls = 0;

  @override
  Future<String?> restore() async => email;

  @override
  Future<DriveAccess> drive() async =>
      throw const SyncException(SyncFailure.unauthorized);

  @override
  Future<String> signIn() async {
    interactiveCalls++;
    return super.signIn();
  }
}

final class _ResumingGoogle extends FakeGoogleAccount {
  _ResumingGoogle(super.remote);

  int restores = 0;

  @override
  Future<String?> restore() async {
    restores++;
    final binding = WidgetsBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    return email;
  }
}

final class _BlockingRemote extends MemoryRemote {
  Completer<void>? entered;
  Completer<void>? release;

  @override
  Future<RemoteFile> update(String id, List<int> bytes) async {
    if (entered case final signal?) {
      entered = null;
      signal.complete();
      await release!.future;
    }
    return super.update(id, bytes);
  }
}

final class _FailingRepairRemote extends MemoryRemote {
  bool Function(String)? rejectCreate;

  @override
  Future<RemoteFile> create(String name, List<int> bytes) {
    if (rejectCreate?.call(name) ?? false) {
      throw const SyncException(SyncFailure.failed);
    }
    return super.create(name, bytes);
  }
}

final class _FailingDeleteRemote extends MemoryRemote {
  final entered = Completer<void>();
  final release = Completer<void>();
  final uploaded = Completer<void>();

  @override
  Future<RemoteFile> update(String id, List<int> bytes) async {
    final result = await super.update(id, bytes);
    if (SyncFile.decode(bytes).liveRatings == 2 && !uploaded.isCompleted) {
      uploaded.complete();
    }
    return result;
  }

  @override
  Future<void> delete(String id) async {
    entered.complete();
    await release.future;
    throw const SyncException(SyncFailure.failed);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late List<AppDatabase> databases;

  setUp(() => databases = []);
  tearDown(() async {
    for (final db in databases) {
      await db.close();
    }
  });

  Future<(ProviderContainer, Library)> device(
    String id,
    GoogleAccount google, {
    Duration debounce = SyncController.debounce,
    String? storedAccount,
    int? lastSyncAt,
    QueryInterceptor? interceptor,
    Future<void> Function()? beforeListen,
    SharedPreferences Function(SharedPreferences)? wrapPreferences,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (storedAccount != null) 'sync_account': storedAccount,
    });
    final executor = NativeDatabase.memory();
    final db = AppDatabase(
      interceptor == null ? executor : executor.interceptWith(interceptor),
    );
    databases.add(db);
    if (lastSyncAt != null) {
      await SyncStore(db).setStateValue(SyncStore.lastSyncKey, '$lastSyncAt');
    }
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWithValue(id),
        sharedPreferencesProvider.overrideWithValue(
          wrapPreferences?.call(prefs) ?? prefs,
        ),
        googleAccountProvider.overrideWithValue(google),
        appVersionProvider.overrideWithValue('test'),
        syncDebounceProvider.overrideWithValue(debounce),
      ],
    );
    addTearDown(container.dispose);
    await beforeListen?.call();
    container.listen(syncControllerProvider, (_, _) {});
    // Let it read its last sync before the test can close the database.
    await pumpEventQueue();
    return (container, Library(db, deviceId: id));
  }

  final film = [
    const WorkSnapshot(key: WorkKey.movie(603), tmdbId: 603, title: 'Matrix'),
  ];
  final other = [
    const WorkSnapshot(key: WorkKey.movie(27205), tmdbId: 27205, title: 'Inc'),
  ];

  for (final startup in [false, true]) {
    test(
      'local sync metadata failure is recoverable, startup $startup',
      () async {
        final metadata = _FailingSyncMetadata();
        final remote = MemoryRemote();
        final google = FakeGoogleAccount(remote)..signedIn = true;
        final (container, library) = await device(
          'a',
          google,
          storedAccount: google.email,
          lastSyncAt: DateTime.now().toUtc().millisecondsSinceEpoch,
          interceptor: metadata,
          beforeListen: startup
              ? () async {
                  await Library(
                    databases.single,
                    deviceId: 'a',
                  ).rate(film, scoreHalf: 17, note: null);
                  metadata.unavailable = true;
                }
              : null,
        );
        final controller = container.read(syncControllerProvider.notifier);
        if (!startup) {
          await library.rate(film, scoreHalf: 17, note: null);
          metadata.unavailable = true;
          await controller.sync();
        }
        expect(
          container.read(syncControllerProvider).error,
          SyncFailure.failed,
        );
        expect(container.read(syncControllerProvider).busy, isFalse);
        expect(remote.names, isEmpty);
        metadata.unavailable = false;
        await controller.sync();
        expect(container.read(syncControllerProvider).error, isNull);
        expect(remote.names, [SyncFile.name]);
        expect((await SyncStore(databases.single).read()).liveRatings, 1);
      },
    );
  }

  test('account restoration cannot recursively restore on resume', () async {
    final google = _ResumingGoogle(MemoryRemote())..signedIn = true;
    await device('a', google, storedAccount: google.email);
    await pumpEventQueue();
    expect(google.restores, 1);
    final binding = WidgetsBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(google.restores, 1);
  });

  test(
    'future last-sync time does not suppress startup and resume sync',
    () async {
      final google = FakeGoogleAccount(MemoryRemote())..signedIn = true;
      final future = DateTime.now()
          .toUtc()
          .add(const Duration(days: 365))
          .millisecondsSinceEpoch;
      final (container, _) = await device(
        'a',
        google,
        storedAccount: google.email,
        lastSyncAt: future,
      );
      await pumpEventQueue();
      expect(google.closedAccesses, 1);
      expect(
        container.read(syncControllerProvider).lastSyncAt,
        lessThan(future),
      );
      // An ordinary quick resume still observes the five-minute throttle.
      final binding = WidgetsBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(google.closedAccesses, 1);
    },
  );

  test('confirmed backup repair replaces only a broken main file', () async {
    final remote = MemoryRemote();
    final google = FakeGoogleAccount(remote);
    final (container, library) = await device('a', google);
    final controller = container.read(syncControllerProvider.notifier);
    await library.rate(film, scoreHalf: 17, note: null);
    await controller.signIn();
    final bytes = await controller.export();
    final backup = remote.put(
      SyncEngine.backupName(DateTime(2026, 11, 1)),
      bytes,
    );
    remote.put('framebook-secrets.json', [42]);
    final main = (await remote.list()).firstWhere(
      (f) => f.name == SyncFile.name,
    );
    remote.put(SyncFile.name, [1, 2, 3], id: main.id);
    await controller.sync();
    expect(container.read(syncControllerProvider).error, SyncFailure.broken);
    await controller.restore(backup, repairBroken: true);
    expect(container.read(syncControllerProvider).error, isNull);
    final repaired = remote.files.values.firstWhere(
      (f) => f.name == SyncFile.name,
    );
    expect(SyncFile.decode(repaired.bytes).liveRatings, 1);
    expect(remote.names, contains(backup.name));
    expect(remote.names, contains('framebook-secrets.json'));
    expect(
      remote.names.where((n) => n.startsWith('framebook-corrupt-')),
      hasLength(1),
    );
    expect(google.closedAccesses, greaterThan(0));
  });

  for (final failArchiving in [true, false]) {
    test(
      'backup repair reports the stage that failed: archive=$failArchiving',
      () async {
        final remote = _FailingRepairRemote();
        final google = FakeGoogleAccount(remote);
        final (container, library) = await device('a', google);
        final controller = container.read(syncControllerProvider.notifier);
        await library.rate(film, scoreHalf: 17, note: null);
        final backup = remote.put(
          SyncEngine.backupName(DateTime(2026, 11, 1)),
          await controller.export(),
        );
        await controller.signIn();
        final main = (await remote.list()).firstWhere(
          (f) => f.name == SyncFile.name,
        );
        remote.put(SyncFile.name, [1, 2, 3], id: main.id);
        await library.rate(other, scoreHalf: 12, note: 'Local note');
        await controller.sync();
        remote.rejectCreate = (name) => failArchiving
            ? name.startsWith('framebook-corrupt-')
            : name == SyncFile.name;

        final restoration = controller.restore(backup, repairBroken: true);
        if (failArchiving) {
          await expectLater(restoration, throwsA(isA<SyncException>()));
          expect(
            (await library.watchRating(other.single.key).first)?.note,
            'Local note',
          );
          expect(remote.files[main.id]?.bytes, [1, 2, 3]);
        } else {
          await restoration;
          expect(await library.watchRating(other.single.key).first, isNull);
          expect(remote.files[main.id], isNull);
          expect(
            remote.names.where((name) => name.startsWith('framebook-corrupt-')),
            hasLength(1),
          );
        }
        expect(
          container.read(syncControllerProvider).error,
          SyncFailure.failed,
        );
        expect(
          (await library.watchRating(film.single.key).first)?.scoreHalf,
          17,
        );
      },
    );
  }

  test('an export imports elsewhere by merging', () async {
    final (a, libraryA) = await device('a', FakeGoogleAccount(MemoryRemote()));
    final (b, libraryB) = await device('b', FakeGoogleAccount(MemoryRemote()));
    await libraryA.rate(film, scoreHalf: 17, note: 'Классика');
    await libraryB.rate(other, scoreHalf: 12, note: null);

    final bytes = await a.read(syncControllerProvider.notifier).export();
    final preview = await b
        .read(syncControllerProvider.notifier)
        .previewImport(bytes);
    expect((preview.device, preview.inFile, preview.merged), (1, 1, 2));

    await b
        .read(syncControllerProvider.notifier)
        .import(preview.file, replace: false);
    final state = await SyncStore(databases[1]).read();
    expect(state.liveRatings, 2);
    expect(
      state.ratings.firstWhere((r) => r.workKey == 'tmdb:movie:603').note,
      'Классика',
    );
  });

  test('importing with "replace everything" deletes the rest', () async {
    final (a, libraryA) = await device('a', FakeGoogleAccount(MemoryRemote()));
    final (b, libraryB) = await device('b', FakeGoogleAccount(MemoryRemote()));
    await libraryA.rate(film, scoreHalf: 17, note: null);
    await libraryB.rate(other, scoreHalf: 12, note: null);

    final bytes = await a.read(syncControllerProvider.notifier).export();
    final preview = await b
        .read(syncControllerProvider.notifier)
        .previewImport(bytes);
    await b
        .read(syncControllerProvider.notifier)
        .import(preview.file, replace: true);
    final state = await SyncStore(databases[1]).read();
    expect(
      [
        for (final r in state.ratings)
          if (r.deletedAt == null) r.workKey,
      ],
      ['tmdb:movie:603'],
    );
  });

  test('import asks again when a new conflicting row appears', () async {
    final (container, library) = await device(
      'b',
      FakeGoogleAccount(MemoryRemote()),
    );
    final controller = container.read(syncControllerProvider.notifier);
    await library.rate(film, scoreHalf: 17, note: null);
    final future = DateTime.now().millisecondsSinceEpoch + 60000;
    final file = SyncState(
      ratingDeletions: [
        DeletionRecord(
          workKey: 'tmdb:movie:603',
          updatedAt: future,
          updatedBy: 'a',
          tieBreak: '0' * 64,
        ),
        DeletionRecord(
          workKey: 'tmdb:movie:27205',
          updatedAt: future,
          updatedBy: 'a',
          tieBreak: '0' * 64,
        ),
      ],
    );
    final bytes = SyncFile.encode(
      file,
      writtenAt: future,
      writtenBy: 'a',
      appVersion: 'test',
    );
    final first = await controller.previewImport(bytes);
    expect(first.stale, 1);
    await library.rate(other, scoreHalf: 12, note: null);
    final next = await controller.import(
      first.file,
      replace: false,
      keepStale: false,
      reviewedFingerprint: first.fingerprint,
    );
    expect(next?.stale, 2);
    expect((await SyncStore(databases.single).read()).liveRatings, 2);
    final result = await controller.import(
      next!.file,
      replace: false,
      keepStale: false,
      reviewedFingerprint: next.fingerprint,
    );
    expect(result, isNull);
    expect((await SyncStore(databases.single).read()).liveRatings, 0);
  });

  test('a broken or newer import file is refused', () async {
    final (a, _) = await device('a', FakeGoogleAccount(MemoryRemote()));
    final controller = a.read(syncControllerProvider.notifier);
    await expectLater(
      controller.previewImport([1, 2, 3]),
      throwsA(isA<SyncFileBroken>()),
    );
  });

  test('a failure is kept for the screen; no connection is not', () async {
    final remote = MemoryRemote();
    final google = FakeGoogleAccount(remote);
    final (a, library) = await device('a', google);
    await library.rate(film, scoreHalf: 17, note: null);
    final controller = a.read(syncControllerProvider.notifier);
    await controller.signIn();
    expect(a.read(syncControllerProvider).error, isNull);
    expect(a.read(syncControllerProvider).lastSyncAt, isNotNull);
    expect(remote.names, [SyncFile.name]);

    remote.failing = SyncFailure.quotaExceeded;
    await controller.sync();
    expect(a.read(syncControllerProvider).error, SyncFailure.quotaExceeded);
    expect(
      await SyncStore(databases.single).stateValue('last_sync_error'),
      'quotaExceeded',
    );

    remote.failing = SyncFailure.offline;
    await controller.sync();
    // Offline is quietly put off: the screen keeps showing the last error.
    expect(a.read(syncControllerProvider).error, SyncFailure.quotaExceeded);

    remote.failing = null;
    await controller.sync();
    expect(a.read(syncControllerProvider).error, isNull);
    expect(a.read(syncControllerProvider).busy, isFalse);
  });

  test('unavailable session restore stays quiet on cold start', () async {
    final google = _UnavailableRestoreGoogle(MemoryRemote());
    final (container, _) = await device(
      'a',
      google,
      storedAccount: 'me@example.com',
    );
    await pumpEventQueue();

    expect(container.read(syncControllerProvider).account, 'me@example.com');
    expect(container.read(syncControllerProvider).error, isNull);
    expect(google.driveCalls, 0);
  });

  test(
    'missing Drive consent on startup reports status without interactive login',
    () async {
      final google = _DeniedDriveGoogle(MemoryRemote());
      final (container, _) = await device(
        'a',
        google,
        storedAccount: google.email,
      );
      await pumpEventQueue();
      expect(container.read(syncControllerProvider).account, google.email);
      expect(
        container.read(syncControllerProvider).error,
        SyncFailure.unauthorized,
      );
      expect(container.read(syncControllerProvider).busy, isFalse);
      expect(google.interactiveCalls, 0);
    },
  );

  test('an expired token is dropped and the sync retried', () async {
    final remote = MemoryRemote();
    final google = _ExpiringGoogle(remote);
    final (a, library) = await device('a', google);
    await library.rate(film, scoreHalf: 17, note: null);
    google.signedIn = true;
    await a.read(syncControllerProvider.notifier).signIn();
    expect(google.expired, 1);
    expect(google.closedAccesses, 3);
    expect(a.read(syncControllerProvider).error, isNull);
    expect(remote.names, [SyncFile.name]);
  });

  test(
    'account listeners are invalidated before clearing preferences can block',
    () async {
      final google = FakeGoogleAccount(MemoryRemote(), email: 'new@example.com')
        ..signedIn = true;
      late _BlockingAccountPreferences prefs;
      final (container, _) = await device(
        'a',
        google,
        storedAccount: 'old@example.com',
        lastSyncAt: DateTime.now().toUtc().millisecondsSinceEpoch,
        wrapPreferences: (delegate) =>
            prefs = _BlockingAccountPreferences(delegate),
      );
      final selection = container
          .read(syncControllerProvider.notifier)
          .signIn();
      try {
        await prefs.entered.future;
        expect(container.read(syncControllerProvider).account, isNull);
        expect(prefs.getString(syncAccountPreferenceKey), 'old@example.com');
      } finally {
        prefs.release.complete();
        await selection;
      }
      expect(container.read(syncControllerProvider).account, google.email);
    },
  );

  test('account selection waits for the previous upload', () async {
    final remote = _BlockingRemote();
    final google = _CountingSignInGoogle(remote);
    final (container, library) = await device('a', google);
    final controller = container.read(syncControllerProvider.notifier);
    await library.rate(film, scoreHalf: 17, note: null);
    await controller.signIn();
    await library.rate(film, scoreHalf: 16, note: null);
    final entered = Completer<void>();
    remote.entered = entered;
    remote.release = Completer<void>();
    final upload = controller.sync();
    await entered.future;
    final selection = controller.signIn();
    await pumpEventQueue();
    expect(google.signIns, 1);
    remote.release!.complete();
    await upload;
    expect(await selection, isNotNull);
    expect(google.signIns, 2);
    await controller.confirmFirstSync();
  });

  test(
    'failed account preview cannot resume sync under the old selection',
    () async {
      final remote = MemoryRemote();
      final google = FakeGoogleAccount(remote, email: 'new@example.com')
        ..signedIn = true;
      final (container, library) = await device(
        'a',
        google,
        storedAccount: 'old@example.com',
        lastSyncAt: DateTime.now().toUtc().millisecondsSinceEpoch,
        debounce: Duration.zero,
      );
      final controller = container.read(syncControllerProvider.notifier);
      remote.failing = SyncFailure.offline;
      await expectLater(controller.signIn(), throwsA(isA<SyncException>()));
      expect(container.read(syncControllerProvider).account, isNull);
      expect(
        container.read(sharedPreferencesProvider).getString('sync_account'),
        isNull,
      );
      remote.failing = null;
      await library.rate(film, scoreHalf: 17, note: null);
      await pumpEventQueue();
      await controller.sync();
      expect(remote.names, isEmpty);
      expect((await SyncStore(databases.single).read()).liveRatings, 1);

      await controller.signIn();
      expect(container.read(syncControllerProvider).account, google.email);
      expect(remote.names, [SyncFile.name]);
    },
  );

  test('signing out keeps the data in both places', () async {
    final remote = MemoryRemote();
    final (a, library) = await device('a', FakeGoogleAccount(remote));
    await library.rate(film, scoreHalf: 17, note: null);
    final controller = a.read(syncControllerProvider.notifier);
    await controller.signIn();
    await controller.signOut();
    expect(a.read(syncControllerProvider).account, isNull);
    expect(remote.names, [SyncFile.name]);
    expect((await SyncStore(databases.single).read()).liveRatings, 1);
  });

  test('first sync waits for confirmation even after a local edit', () async {
    final remote = MemoryRemote();
    final (source, sourceLibrary) = await device(
      'source',
      FakeGoogleAccount(remote),
    );
    await sourceLibrary.rate(other, scoreHalf: 12, note: null);
    await source.read(syncControllerProvider.notifier).signIn();
    final (target, targetLibrary) = await device(
      'target',
      FakeGoogleAccount(remote),
      debounce: Duration.zero,
    );
    await targetLibrary.rate(film, scoreHalf: 17, note: null);
    final controller = target.read(syncControllerProvider.notifier);
    expect(await controller.signIn(), isNotNull);
    expect(
      target.read(sharedPreferencesProvider).getString('sync_account'),
      isNull,
    );
    await targetLibrary.rate(film, scoreHalf: 16, note: null);
    await controller.sync();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect((await SyncStore(databases.last).read()).liveRatings, 1);
    await controller.confirmFirstSync();
    expect(
      target.read(sharedPreferencesProvider).getString('sync_account'),
      'me@example.com',
    );
    expect((await SyncStore(databases.last).read()).liveRatings, 2);
  });

  test('a local watchlist also requires first sync confirmation', () async {
    final remote = MemoryRemote();
    final (source, sourceLibrary) = await device(
      'source',
      FakeGoogleAccount(remote),
    );
    await sourceLibrary.rate(other, scoreHalf: 12, note: null);
    await source.read(syncControllerProvider.notifier).signIn();
    final (target, targetLibrary) = await device(
      'target',
      FakeGoogleAccount(remote),
    );
    await targetLibrary.addToWatchlist(film);
    final controller = target.read(syncControllerProvider.notifier);
    expect(await controller.signIn(), isNotNull);
    expect((await SyncStore(databases.last).read()).liveRatings, 0);
    await controller.confirmFirstSync();
    expect((await SyncStore(databases.last).read()).liveRatings, 1);
  });

  test('an edit during upload triggers another sync', () async {
    final remote = _BlockingRemote();
    final (container, library) = await device(
      'a',
      FakeGoogleAccount(remote),
      debounce: Duration.zero,
    );
    await library.rate(film, scoreHalf: 17, note: null);
    final controller = container.read(syncControllerProvider.notifier);
    await controller.signIn();
    remote.entered = Completer<void>();
    remote.release = Completer<void>();
    final entered = remote.entered!.future;
    await library.rate(film, scoreHalf: 16, note: null);
    final pass = controller.sync();
    await entered;
    await library.rate(other, scoreHalf: 12, note: null);
    remote.release!.complete();
    await pass;
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final main = remote.files.values.firstWhere(
        (f) => f.name == SyncFile.name,
      );
      if (SyncFile.decode(main.bytes).liveRatings == 2) return;
    }
    fail('The edit made during upload was not synced');
  });

  test('an edit after the final snapshot triggers another sync', () async {
    final remote = _BlockingRemote();
    final google = FakeGoogleAccount(remote)..signedIn = true;
    final interceptor = _AfterSyncSnapshot();
    final (container, library) = await device(
      'a',
      google,
      debounce: Duration.zero,
      storedAccount: google.email,
      lastSyncAt: DateTime.now().millisecondsSinceEpoch,
      interceptor: interceptor,
      beforeListen: () => Library(
        databases.last,
        deviceId: 'a',
      ).rate(film, scoreHalf: 17, note: null),
    );
    final caller = Zone.current;
    interceptor.edit = () => caller.run(() async {
      await library.rate(other, scoreHalf: 12, note: null);
      await pumpEventQueue();
    });
    final secondUpload = Completer<void>();
    remote.entered = secondUpload;
    remote.release = Completer<void>()..complete();
    final controller = container.read(syncControllerProvider.notifier);
    await controller.sync();
    await secondUpload.future.timeout(const Duration(seconds: 5));
    await controller.sync();

    final main = remote.files.values.firstWhere((f) => f.name == SyncFile.name);
    expect(SyncFile.decode(main.bytes).liveRatings, 2);
  });

  test(
    'an answer without a score edit triggers automatic history sync',
    () async {
      final remote = MemoryRemote();
      final (container, library) = await device(
        'a',
        FakeGoogleAccount(remote),
        debounce: Duration.zero,
      );
      await library.rate(film, scoreHalf: 16, note: null);
      await library.rate(other, scoreHalf: 16, note: null);
      final controller = container.read(syncControllerProvider.notifier);
      await controller.signIn();
      final rows = await library.watchRatings().first;
      await PairCalibrationStore(
        container.read(databaseProvider),
        library,
      ).answer(CalibrationPair(rows[0], rows[1]), PairPreference.equal);
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final files = remote.files.values.where((f) => f.name == SyncFile.name);
        if (files.isNotEmpty &&
            SyncFile.decode(files.single.bytes).pairComparisons.length == 1) {
          return;
        }
      }
      fail('Comparison-only change was not automatically uploaded');
    },
  );

  test(
    'favorites-only library syncs automatically after adding and removing',
    () async {
      final remote = MemoryRemote();
      final (container, _) = await device(
        'a',
        FakeGoogleAccount(remote),
        debounce: Duration.zero,
      );
      final controller = container.read(syncControllerProvider.notifier);
      await controller.signIn();
      final people = PeopleLibrary(container.read(databaseProvider));
      const person = PersonSummary(id: 138, name: 'Quentin Tarantino');
      Future<void> waitFor(bool deleted) async {
        for (var attempt = 0; attempt < 200; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          final files = remote.files.values.where(
            (f) => f.name == SyncFile.name,
          );
          if (files.isEmpty) continue;
          final rows = SyncFile.decode(files.single.bytes).favoritePeople;
          if (rows.length == 1 && (rows.single.deletedAt != null) == deleted) {
            return;
          }
        }
        fail('Favorite change was not automatically uploaded');
      }

      await people.setFavorite(person, true);
      await waitFor(false);
      await people.setFavorite(person, false);
      await waitFor(true);
      expect(
        SyncFile.decode(
          await controller.export(),
        ).favoritePeople.single.deletedAt,
        isNotNull,
      );
    },
  );

  test('deleting the data from Drive removes every file', () async {
    final remote = MemoryRemote();
    final (a, library) = await device('a', FakeGoogleAccount(remote));
    await library.rate(film, scoreHalf: 17, note: null);
    final controller = a.read(syncControllerProvider.notifier);
    await controller.signIn();
    remote.put(SyncEngine.backupName(DateTime(2026, 10, 1)), [1]);
    await controller.deleteDriveData();
    expect(remote.files, isEmpty);
    expect(a.read(syncControllerProvider).account, isNull);
  });

  test(
    'deletion waits for an in-flight upload before removing files',
    () async {
      final remote = _BlockingRemote();
      final (container, library) = await device('a', FakeGoogleAccount(remote));
      final controller = container.read(syncControllerProvider.notifier);
      await library.rate(film, scoreHalf: 17, note: null);
      await controller.signIn();
      remote.entered = Completer<void>();
      remote.release = Completer<void>();
      final entered = remote.entered!.future;
      await library.rate(film, scoreHalf: 16, note: null);
      final pass = controller.sync();
      await entered;
      final deletion = controller.deleteDriveData();
      remote.release!.complete();
      await pass;
      await deletion;
      expect(remote.files, isEmpty);
      expect(container.read(syncControllerProvider).account, isNull);
    },
  );

  test('an edit during failed deletion is still scheduled for sync', () async {
    final remote = _FailingDeleteRemote();
    final (container, library) = await device(
      'a',
      FakeGoogleAccount(remote),
      debounce: const Duration(milliseconds: 10),
    );
    final controller = container.read(syncControllerProvider.notifier);
    await library.rate(film, scoreHalf: 17, note: null);
    await controller.signIn();
    final deletion = controller.deleteDriveData();
    final failure = expectLater(deletion, throwsA(isA<SyncException>()));
    await remote.entered.future;
    await library.rate(other, scoreHalf: 12, note: null);
    await pumpEventQueue();
    remote.release.complete();
    await failure;
    await remote.uploaded.future.timeout(const Duration(seconds: 10));
  });
}
