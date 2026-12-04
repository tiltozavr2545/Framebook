import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:framebook/app/network_recovery.dart';
import 'package:framebook/shared/catalog_image.dart';

import '../support/api_fixtures.dart';

class _ControlledImage extends ImageProvider<_ControlledImage> {
  final requests = <Completer<ImageInfo>>[];

  @override
  Future<_ControlledImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _ControlledImage key,
    ImageDecoderCallback decode,
  ) {
    final request = Completer<ImageInfo>();
    requests.add(request);
    return OneFrameImageStreamCompleter(request.future);
  }
}

void main() {
  testWidgets('a late image failure retries once on the new network', (
    tester,
  ) async {
    final changes = StreamController<void>.broadcast();
    final image = _ControlledImage();
    const placeholder = Text('Placeholder');
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [networkChangesProvider.overrideWithValue(changes.stream)],
          child: Consumer(
            builder: (context, ref, child) {
              ref.listen(networkRecoveryObserverProvider, (_, _) {});
              return child!;
            },
            child: MaterialApp(
              home: CatalogImage(
                image: image,
                fit: BoxFit.cover,
                placeholder: placeholder,
              ),
            ),
          ),
        ),
      );
      expect(image.requests, hasLength(1));
      changes.add(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(image.requests, hasLength(1));
      image.requests.single.completeError(StateError('old route failed'));
      await tester.pumpAndSettle();
      expect(image.requests, hasLength(2));
      expect(find.byWidget(placeholder), findsOneWidget);

      final decoded = await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(transparentPng);
        final frame = await codec.getNextFrame();
        codec.dispose();
        return frame.image;
      });
      image.requests.last.complete(ImageInfo(image: decoded!));
      await tester.pumpAndSettle();
      expect(find.byWidget(placeholder), findsNothing);
      changes.add(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(image.requests, hasLength(2));
    } finally {
      await tester.pumpWidget(const SizedBox());
      await changes.close();
      await image.evict();
    }
  });
}
