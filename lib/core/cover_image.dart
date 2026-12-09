import 'dart:io';

import 'package:flutter/material.dart';

class CoverImage extends StatelessWidget {
  final String? url;
  final double width;
  final double height;

  const CoverImage({
    super.key,
    required this.url,
    this.width = 48,
    this.height = 64,
  });

  Widget _fadeFrame(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    if (wasSynchronouslyLoaded) return child;
    return AnimatedOpacity(
      opacity: frame == null ? 0 : 1,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(Icons.book, size: width * 0.8);
    final u = url;
    if (u == null || u.isEmpty) return icon;
    final image = u.startsWith('http')
        ? Image.network(
            u,
            fit: BoxFit.cover,
            frameBuilder: _fadeFrame,
            errorBuilder: (_, _, _) => icon,
          )
        : Image.file(
            File(u),
            fit: BoxFit.cover,
            frameBuilder: _fadeFrame,
            errorBuilder: (_, _, _) => icon,
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(width: width, height: height, child: image),
    );
  }
}
