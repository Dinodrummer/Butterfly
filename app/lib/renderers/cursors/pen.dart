import 'dart:math';

import 'package:butterfly/cubits/transform.dart';
import 'package:butterfly_api/butterfly_api.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/cursor.dart';
import '../renderer.dart';

/// Subtle, mostly-transparent white circular outline matching the pen size.
class PenCursor extends Renderer<ToolCursorData<double>> {
  PenCursor(super.element);

  @override
  void build(
    Canvas canvas,
    Size size,
    NoteData document,
    DocumentPage page,
    DocumentInfo info,
    CameraTransform transform, [
    ColorScheme? colorScheme,
    bool foreground = false,
  ]) {
    final radius = max(1.0 / transform.size, element.tool / 2);
    final position = transform.localToGlobal(element.position);
    // Faint outer hairline keeps the mostly-transparent white ring discernible
    // on white pages without looking heavy or distracting.
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.black.withValues(alpha: 0.12)
      ..strokeWidth = 0.75 / transform.size;
    final whitePaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.white.withValues(alpha: 0.45)
      ..strokeWidth = 1.5 / transform.size;
    canvas.drawCircle(position, radius, outerPaint);
    canvas.drawCircle(position, radius, whitePaint);
  }
}
