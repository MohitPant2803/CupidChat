import 'dart:io';

import 'package:flutter/material.dart';

/// Renders an encrypted sticker (transparent PNG/WebP) inline inside chat.
class StickerBubble extends StatefulWidget {
  const StickerBubble({
    super.key,
    required this.fileLoader,
    this.isUploading = false,
  });

  final Future<File> Function() fileLoader;
  final bool isUploading;

  @override
  State<StickerBubble> createState() => _StickerBubbleState();
}

class _StickerBubbleState extends State<StickerBubble> {
  Future<File>? _fileFuture;

  @override
  void initState() {
    super.initState();
    if (!widget.isUploading) {
      _fileFuture = widget.fileLoader();
    }
  }

  @override
  void didUpdateWidget(covariant StickerBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isUploading && !widget.isUploading) {
      _fileFuture = widget.fileLoader();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isUploading) {
      return const SizedBox(
        width: 120,
        height: 120,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    return SizedBox(
      width: 150,
      height: 150,
      child: FutureBuilder<File>(
        future: _fileFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          }
          if (snapshot.hasError || !snapshot.hasData) {
            return const Center(child: Icon(Icons.broken_image_outlined, size: 32));
          }
          return Image.file(
            snapshot.data!,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 32),
          );
        },
      ),
    );
  }
}
