import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme.dart';

/// Repaints the brand colours of an illustration with those of the active colour
/// theme: the ink, the green and the paper. Amber, coral, blue and purple stay.
///
/// The SVG files are drawn in the documented light and dark tokens
/// (docs/BRAND_AND_GRAPHIC_GUIDELINES.md §3.3), so an exact match is enough.
class ThemedArtwork extends ColorMapper {
  const ThemedArtwork(this.scheme);

  final ColorScheme scheme;

  @override
  Color substitute(
    String? id,
    String elementName,
    String attributeName,
    Color color,
  ) {
    final drawn = scheme.brightness == Brightness.dark
        ? AppPalette.dark
        : AppPalette.light;
    final opaque = color.withValues(alpha: 1);
    final replacement = opaque == drawn.ink
        ? scheme.onSurface
        : opaque == drawn.inkMuted
        ? scheme.onSurfaceVariant
        : opaque == drawn.green
        ? scheme.primary
        : opaque == drawn.greenSoft
        ? scheme.primaryContainer
        : opaque == const Color(0xFF16241B) || opaque == Colors.white
        ? scheme.surfaceContainerLow
        : null;
    return replacement?.withValues(alpha: color.a) ?? color;
  }

  @override
  bool operator ==(Object other) =>
      other is ThemedArtwork && other.scheme == scheme;

  @override
  int get hashCode => scheme.hashCode;
}
