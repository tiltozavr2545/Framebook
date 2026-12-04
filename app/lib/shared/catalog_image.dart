import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/network_recovery.dart';

/// Keep the same space for cached, loading and unavailable catalog images.
class CatalogImage extends ConsumerStatefulWidget {
  const CatalogImage({
    super.key,
    required this.image,
    required this.fit,
    required this.placeholder,
  });

  final ImageProvider image;
  final BoxFit fit;
  final Widget placeholder;

  @override
  ConsumerState<CatalogImage> createState() => _CatalogImageState();
}

class _CatalogImageState extends ConsumerState<CatalogImage> {
  late int _attempt = ref.read(networkRecoveryProvider);
  bool _failed = false;

  @override
  void didUpdateWidget(CatalogImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.image != oldWidget.image) {
      _failed = false;
      _attempt = ref.read(networkRecoveryProvider);
    }
  }

  Future<void> _retry(int generation) async {
    if (!_failed || generation == _attempt) return;
    final image = widget.image;
    final previous = _attempt;
    _failed = false;
    // The full-screen provider wraps the network provider in ResizeImage,
    // which has its own cache key for the failed stream.
    await image.evict(configuration: createLocalImageConfiguration(context));
    if (!mounted || widget.image != image || _attempt != previous) return;
    setState(() {
      _failed = false;
      _attempt = ref.read(networkRecoveryProvider);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(networkRecoveryProvider, (_, next) => unawaited(_retry(next)));
    final attempt = _attempt;
    final image = widget.image;
    return Image(
      key: ValueKey(attempt),
      image: image,
      fit: widget.fit,
      errorBuilder: (_, _, _) {
        _failed = true;
        if (ref.read(networkRecoveryProvider) != attempt) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.image == image && _attempt == attempt) {
              unawaited(_retry(ref.read(networkRecoveryProvider)));
            }
          });
        }
        return widget.placeholder;
      },
      frameBuilder: (_, child, frame, synchronous) =>
          frame == null && !synchronous ? widget.placeholder : child,
    );
  }
}
