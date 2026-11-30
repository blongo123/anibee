import 'dart:io';

import 'package:flutter/material.dart';

import '../services/image_cache.dart';

/// 0.2.62 — the one image widget the app draws artwork with.
///
/// It asks [ImageDiskCache] for the picture instead of hitting the
/// network directly: the second time a poster is on screen (next launch,
/// next visit, scrolling back) the bytes come off the phone's disk, so
/// the tile is filled in the same frame instead of after a download.
///
/// While an image is still arriving, [placeholder] is drawn — callers
/// pass their gradient / skeleton so a tile is never blank. When the
/// URL genuinely has nothing to give, [errorWidget] takes over.
class FastImage extends StatefulWidget {
  const FastImage(
    this.url, {
    super.key,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.width,
    this.height,
    this.placeholder,
    this.errorWidget,
    this.fade = true,
  });

  final String url;
  final BoxFit fit;

  /// Decode width — keeps a full-size cover from costing several
  /// megabytes of bitmap in a 120 pt tile.
  final int? cacheWidth;
  final double? width;
  final double? height;
  final Widget? placeholder;
  final Widget? errorWidget;

  /// A short fade when the picture lands (150 ms). Feels like a picture
  /// appearing, not a tile snapping.
  final bool fade;

  @override
  State<FastImage> createState() => _FastImageState();
}

class _FastImageState extends State<FastImage> {
  File? _file;
  bool _done = false;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant FastImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _file = null;
      _done = false;
      _shown = false;
      _load();
    }
  }

  Future<void> _load() async {
    final String url = widget.url;
    if (url.isEmpty) {
      if (mounted) setState(() => _done = true);
      return;
    }
    final File? file = await ImageDiskCache.instance.resolve(url);
    if (!mounted || url != widget.url) return;
    setState(() {
      _file = file;
      _done = true;
    });
    if (file != null && widget.fade) {
      // One frame so the fade has a start value.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _shown = true);
      });
    } else {
      _shown = true;
    }
  }

  Widget get _fallback => widget.placeholder ?? const SizedBox.shrink();

  @override
  Widget build(BuildContext context) {
    final File? file = _file;
    if (file == null) {
      // Still loading, or there is nothing to show.
      return _done ? (widget.errorWidget ?? _fallback) : _fallback;
    }
    final Widget image = Image.file(
      file,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (BuildContext context, Object _, StackTrace? _) =>
          widget.errorWidget ?? _fallback,
    );
    if (!widget.fade) return image;
    return AnimatedOpacity(
      opacity: _shown ? 1 : 0,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      child: image,
    );
  }
}
