import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'foreground.dart';

final networkChangesProvider = Provider<Stream<void>>(
  (ref) => Platform.isAndroid
      ? const EventChannel(
          'framebook/network_changes',
        ).receiveBroadcastStream().map<void>((_) {})
      : const Stream.empty(),
);

/// A new opportunity to retry failed foreground requests.
class NetworkRecovery extends Notifier<int> {
  @override
  int build() => 0;

  void _signal() => state++;
}

final networkRecoveryProvider = NotifierProvider<NetworkRecovery, int>(
  NetworkRecovery.new,
);

/// The application root owns the platform subscription and resume listener.
final networkRecoveryObserverProvider = Provider<void>((ref) {
  Timer? pending;
  void schedule() {
    if (!ref.read(foregroundProvider)) return;
    pending?.cancel();
    pending = Timer(const Duration(milliseconds: 500), () {
      if (ref.read(foregroundProvider)) {
        ref.read(networkRecoveryProvider.notifier)._signal();
      }
    });
  }

  // Resume remains available if the platform channel fails.
  final events = ref
      .watch(networkChangesProvider)
      .listen((_) => schedule(), onError: (Object _) {});
  ref.listen(foregroundProvider, (previous, foreground) {
    if (foreground && previous == false) schedule();
    if (!foreground) pending?.cancel();
  });
  ref.onDispose(() {
    pending?.cancel();
    unawaited(events.cancel());
  });
});
