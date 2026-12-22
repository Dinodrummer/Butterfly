part of 'handler.dart';

// This class represents the handler for the PenTool.
class PenHandler extends Handler<PenTool> with ColoredHandler {
  bool _hideCursorWhileDrawing = false;
  // Map to store the PenElements.
  final Map<int, PenElement> elements = {};
  final Map<int, List<PathPoint>> _elementPoints = {};
  final List<PenElement> _submittedElements = [];
  // Map to store the last positions of each element.
  final Map<int, Offset> lastPosition = {};
  // List for shapeDetection
  final points = <Offset>[];
  // For control if the pointer has not moved
  bool isDrawing = false;
  // Timer to initiate shape detection after a period of inactivity
  Timer? _positionCheckTimer;
  // Variable to store the current position of the pointer
  Offset? lastPosit;
  Offset? localPos;
  Offset? _cursorPos;
  Offset? _holdAnchorPos;
  // OneNote-style hold-to-shape state (live-resizable while held).
  int? _snappedShapePointer;
  Offset? _snappedShapeAnchorDoc;
  String? _snappedShapeKind;
  double? _snappedOvalAspect;
  PadElement? _snappedShape;

  PenHandler(super.data);

  // Create foregrounds for rendering the PenRendere
  @override
  List<Renderer> createForegrounds(
    EditorController editorController,
    NoteData document,
    DocumentPage page,
    DocumentInfo info, [
    Area? currentArea,
  ]) => [
    ...([...elements.values, ..._submittedElements]
        .map(
          (e) => e.points.length > 1
              ? PenRenderer(e.copyWith(id: createUniqueId()))
              : null,
        )
        .whereType<Renderer>()),
    if (_snappedShape case final shape?)
      shape is ShapeElement
          ? ShapeRenderer(shape)
          : PolygonRenderer(shape as PolygonElement),
    if (_cursorPos != null && !(_hideCursorWhileDrawing && elements.isNotEmpty))
      PenCursor(ToolCursorData(data.property.strokeWidth, _cursorPos!)),
  ];

  // Reset the input for the handler.
  @override
  void resetInput(DocumentBloc bloc) {
    submitElements(bloc, elements.keys.toList());
    _positionCheckTimer?.cancel();
    _positionCheckTimer = null;
    _snappedShapePointer = null;
    _snappedShapeAnchorDoc = null;
    _snappedShapeKind = null;
    _snappedOvalAspect = null;
    _snappedShape = null;
    _holdAnchorPos = null;
    elements.clear();
    _elementPoints.clear();
    lastPosition.clear();
    points.clear();
    lastPosit = null;
  }

  @override
  void onPointerCancel(PointerCancelEvent event, EventContext context) {
    if (_snappedShapePointer == event.pointer) {
      _snappedShapePointer = null;
      _snappedShapeAnchorDoc = null;
      _snappedShapeKind = null;
      _snappedOvalAspect = null;
      _snappedShape = null;
      _holdAnchorPos = null;
      isDrawing = false;
      _positionCheckTimer?.cancel();
      _positionCheckTimer = null;
      points.clear();
      lastPosit = null;
      context.refreshForegrounds();
      return;
    }
    if (elements.remove(event.pointer) == null) return;
    _elementPoints.remove(event.pointer);
    lastPosition.remove(event.pointer);
    if (elements.isEmpty) {
      isDrawing = false;
      _positionCheckTimer?.cancel();
      _positionCheckTimer = null;
      points.clear();
      lastPosit = null;
    }
    context.refreshForegrounds();
  }

  // Handle the pointer release event.
  @override
  void onPointerUp(PointerUpEvent event, EventContext context) {
    isDrawing = false;
    // Cancel the timer when the pointer is lifted, preventing shape detection
    _positionCheckTimer?.cancel();
    _positionCheckTimer = null;
    if (_snappedShapePointer == event.pointer && _snappedShape != null) {
      final shape = _snappedShape!;
      _snappedShapePointer = null;
      _snappedShapeAnchorDoc = null;
      _snappedShapeKind = null;
      _snappedOvalAspect = null;
      _snappedShape = null;
      _holdAnchorPos = null;
      lastPosition.remove(event.pointer);
      elements.remove(event.pointer);
      _elementPoints.remove(event.pointer);
      points.clear();
      lastPosit = null;
      final bloc = context.getDocumentBloc();
      bloc.add(
        ElementsCreated(
          [shape],
          pageName: bloc.state.pageName,
          layer: bloc.state.currentLayer,
        ),
      );
      bloc.refresh(allowBake: false);
      unawaited(bloc.delayedBake());
      return;
    }
    addPoint(
      context.buildContext,
      event.pointer,
      event.localPosition,
      context.viewportSize,
      getPressureOfEvent(event),
      event.kind,
      refresh: false,
    );
    lastPosition.remove(event.pointer);
    submitElements(context.getDocumentBloc(), [event.pointer]);
    points.clear();
    lastPosit = null;
  }

  DocumentBloc? _bloc;

  // Submit elements for processing and rendering.
  Future<void> submitElements(DocumentBloc bloc, List<int> indexes) async {
    _bloc = bloc;
    final elements = indexes
        .map((e) {
          final element = this.elements.remove(e);
          final points = _elementPoints.remove(e);
          if (element == null) return null;
          return points == null
              ? element
              : element.copyWith(points: List<PathPoint>.of(points));
        })
        .nonNulls
        .toList();
    if (elements.isEmpty) return;
    _submittedElements.addAll(elements);
    lastPosition.removeWhere((key, value) => indexes.contains(key));
    bloc.add(
      ElementsCreated(
        elements,
        pageName: bloc.state.pageName,
        layer: bloc.state.currentLayer,
      ),
    );
    bloc.refresh(allowBake: false);
  }

  @override
  bool onRenderersCreated(DocumentPage page, List<Renderer> renderers) {
    if (_submittedElements.isEmpty) return false;
    final createdIds = renderers
        .map((renderer) => renderer.element)
        .whereType<PenElement>()
        .map((element) => element.id)
        .nonNulls
        .toSet();
    if (createdIds.isEmpty) return false;
    final previousLength = _submittedElements.length;
    _submittedElements.removeWhere((e) => createdIds.contains(e.id));
    final changed = previousLength != _submittedElements.length;
    if (changed && _submittedElements.isEmpty && elements.isEmpty) {
      unawaited(_bloc?.delayedBake());
    }
    return changed;
  }

  @override
  Future<void> onViewportUpdated(
    CameraViewport currentViewport,
    CameraViewport newViewport,
  ) async {
    if (_submittedElements.isEmpty) return;
    final submittedIds = _submittedElements.map((e) => e.id).nonNulls.toSet();
    final viewportIds = [
      ...newViewport.bakedElements,
      ...newViewport.unbakedElements,
    ].map((renderer) => renderer.element.id).nonNulls.toSet();
    // Renderer creation is the authoritative handoff from the foreground
    // preview to the document. A rapid sequence can produce an intermediate
    // viewport containing only some submitted strokes; clearing all previews
    // then makes the remaining strokes disappear until their events finish.
    if (submittedIds.intersection(viewportIds).isNotEmpty) return;
    _submittedElements.clear();
    await _bloc?.refresh(allowBake: false);
    // If already started a new element, we don't bake yet
    if (elements.isEmpty) {
      await _bloc?.delayedBake();
    }
  }

  // Add a point to the element.
  void addPoint(
    BuildContext context,
    int pointer,
    Offset localPos,
    Size viewportSize,
    double pressure,
    PointerDeviceKind kind, {
    bool refresh = true,
    bool shouldCreate = false,
  }) {
    final bloc = context.read<DocumentBloc>();
    final editorController = context.read<EditorController>();
    final transform = context.read<TransformCubit>().state;
    localPos = PointerManipulationHandler.calculatePointerPosition(
      editorController.toolCubit.state,
      localPos,
      viewportSize,
      transform,
    );
    final globalPos = transform.localToGlobal(localPos);
    if (!bloc.isInBounds(globalPos)) return;
    final state = bloc.state as DocumentLoadSuccess;
    final settings = context.read<SettingsCubit>().state;
    final penOnlyInput = editorController.inputCubit.effectivePenOnlyInput;
    if (lastPosition[pointer] == localPos) return;
    lastPosition[pointer] = localPos;
    if (penOnlyInput && (kind != .stylus && kind != .invertedStylus)) {
      return;
    }
    if (settings.ignorePressure == .always) {
      pressure = 1;
    }
    double zoom = data.zoomDependent ? transform.size : 1;
    final createNew = !elements.containsKey(pointer);
    if (createNew && !shouldCreate) return;
    final element = elements[pointer];
    final point = PathPoint.fromPoint(globalPos.toPoint(), pressure);
    if (element != null) {
      final points = _elementPoints[pointer] ?? element.points.toList();
      points.add(point);
      if (points.length == 2 && settings.ignorePressure == .first) {
        points[0] = points[0].copyWith(pressure: pressure);
      }
      _elementPoints[pointer] = points;
      elements[pointer] = element.copyWith(points: points);
    } else {
      final points = [point];
      _elementPoints[pointer] = points;
      elements[pointer] = PenElement(
        id: createUniqueId(),
        zoom: transform.size,
        combineId: data.combinePaths ? data.id : null,
        collection: state.currentCollection,
        property: data.property.copyWith(
          strokeWidth: data.property.strokeWidth / zoom,
        ),
        points: points,
      );
    }
    if (refresh) unawaited(bloc.delayedRefreshForegrounds());
  }

  @override
  void onPointerHover(PointerHoverEvent event, EventContext context) {
    _cursorPos = event.localPosition;
    context.refreshForegrounds();
  }

  @override
  void onPointerExit(PointerExitEvent event, EventContext context) {
    if (_cursorPos == null) return;
    _cursorPos = null;
    context.refreshForegrounds();
  }

  // This function is called when the pointer is pressed down.
  @override
  void onPointerDown(PointerDownEvent event, EventContext context) {
    final cubit = context.getEditorController();
    cubit.rendererCubit.cancelDelayedBake();
    isDrawing = true;
    _cursorPos = event.localPosition;
    changeStartedDrawing(context);
    _hideCursorWhileDrawing = context.getSettings().hideCursorWhileDrawing;
    if (cubit.inputCubit.moveEnabled && event.kind != .stylus) {
      elements.clear();
      context.refreshForegrounds();
      return;
    }
    elements.remove(event.pointer);
    _elementPoints.remove(event.pointer);
    addPoint(
      context.buildContext,
      event.pointer,
      event.localPosition,
      context.viewportSize,
      getPressureOfEvent(event),
      event.kind,
      shouldCreate: true,
    );
  }

  @override
  void onPointerMove(PointerMoveEvent event, EventContext context) {
    _cursorPos = event.localPosition;
    if (!isDrawing) return;
    if (_snappedShapePointer == event.pointer && _snappedShape != null) {
      _updateSnappedShape(event.localPosition, context);
      return;
    }
    // Check if the pointer has not moved
    if (lastPosit == event.localPosition) return;
    // Update the current position with the new position of the pointer
    lastPosit = event.localPosition;
    // Only reset the hold timer when the pointer moves more than a tiny
    // tremor deadzone (6px), so natural hand wobble while holding at the end
    // of a stroke still triggers shape snapping promptly.
    final shouldRestartTimer =
        _holdAnchorPos == null ||
        _positionCheckTimer == null ||
        !_positionCheckTimer!.isActive ||
        (event.localPosition - _holdAnchorPos!).distance > 6.0;
    if (shouldRestartTimer) {
      _holdAnchorPos = event.localPosition;
      _positionCheckTimer?.cancel();
      final holdMs = data.shapeDetectionEnabled
          ? (data.shapeDetectionTime * 1000).round().clamp(250, 900)
          : 400;
      _positionCheckTimer = Timer(
        Duration(milliseconds: holdMs),
        () {
          if (!isDrawing) return;
          _tryEnterSnappedShapeMode(event.pointer, context);
        },
      );
    }
    // Call the addPoint function to add a point to the current brush stroke.
    addPoint(
      context.buildContext,
      event.pointer,
      event.localPosition,
      context.viewportSize,
      getPressureOfEvent(event),
      event.kind,
    );
    points.add(event.localPosition);
  }

  Offset _snapLineAngle(Offset start, Offset end) {
    final delta = end - start;
    if (delta.distance < 1) return end;
    // Gently snap near-horizontal / near-vertical lines within ±2.5°.
    final angle = atan2(delta.dy, delta.dx);
    const snapTol = 2.5 * pi / 180;
    if (angle.abs() <= snapTol || (angle.abs() - pi).abs() <= snapTol) {
      return Offset(end.dx, start.dy);
    }
    if ((angle.abs() - pi / 2).abs() <= snapTol) {
      return Offset(start.dx, end.dy);
    }
    return end;
  }

  PolygonProperty get _polygonProperty => PolygonProperty(
    strokeWidth: data.property.strokeWidth,
    paint: data.property.paint,
  );

  List<PolygonPoint> _buildArrowPoints(
    Offset tail,
    Offset tip,
    double cameraSize,
  ) {
    final seg = tip - tail;
    final len = seg.distance;
    if (len < 1) {
      return [PolygonPoint(tail.dx, tail.dy), PolygonPoint(tip.dx, tip.dy)];
    }
    final ux = seg.dx / len;
    final uy = seg.dy / len;
    final headLen = (len * 0.22).clamp(12.0 / cameraSize, 42.0 / cameraSize);
    const cosA = 0.8660254; // cos(30°)
    const sinA = 0.5; // sin(30°)
    final left = Offset(
      tip.dx - headLen * (ux * cosA - uy * sinA),
      tip.dy - headLen * (uy * cosA + ux * sinA),
    );
    final right = Offset(
      tip.dx - headLen * (ux * cosA + uy * sinA),
      tip.dy - headLen * (uy * cosA - ux * sinA),
    );
    return [
      PolygonPoint(tail.dx, tail.dy),
      PolygonPoint(tip.dx, tip.dy),
      PolygonPoint(left.dx, left.dy),
      PolygonPoint(tip.dx, tip.dy),
      PolygonPoint(right.dx, right.dy),
    ];
  }

  List<PolygonPoint> _buildDiamondPoints(
    Offset center,
    double halfW,
    double halfH,
  ) {
    final top = PolygonPoint(center.dx, center.dy - halfH);
    return [
      top,
      PolygonPoint(center.dx + halfW, center.dy),
      PolygonPoint(center.dx, center.dy + halfH),
      PolygonPoint(center.dx - halfW, center.dy),
      top,
    ];
  }

  List<PolygonPoint> _buildRegularPolygonPoints(
    Offset center,
    double radius,
    int sides,
  ) {
    final pts = <PolygonPoint>[];
    const startAngle = -pi / 2;
    for (var i = 0; i < sides; i++) {
      final a = startAngle + 2 * pi * i / sides;
      pts.add(
        PolygonPoint(center.dx + radius * cos(a), center.dy + radius * sin(a)),
      );
    }
    pts.add(pts.first);
    return pts;
  }

  List<PolygonPoint> _buildStarPoints(Offset center, double outerRadius) {
    final innerRadius = outerRadius * 0.42;
    final pts = <PolygonPoint>[];
    const startAngle = -pi / 2;
    for (var i = 0; i < 10; i++) {
      final r = i.isEven ? outerRadius : innerRadius;
      final a = startAngle + pi * i / 5;
      pts.add(PolygonPoint(center.dx + r * cos(a), center.dy + r * sin(a)));
    }
    pts.add(pts.first);
    return pts;
  }

  double _polylineLength(List<Offset> pts) {
    double total = 0;
    for (var i = 1; i < pts.length; i++) {
      total += (pts[i] - pts[i - 1]).distance;
    }
    return total;
  }

  List<Offset> _resampleClosed(List<Offset> raw, int count) {
    final closed = List<Offset>.from(raw);
    if ((closed.last - closed.first).distance > 2.0) {
      closed.add(closed.first);
    }
    final total = _polylineLength(closed);
    if (total <= 0) return raw;
    final step = total / count;
    final out = <Offset>[closed.first];
    double acc = 0;
    int i = 1;
    var prev = closed.first;
    while (i < closed.length && out.length < count) {
      final cur = closed[i];
      final d = (cur - prev).distance;
      if (acc + d >= step && d > 0) {
        final t = (step - acc) / d;
        final np = Offset(
          prev.dx + t * (cur.dx - prev.dx),
          prev.dy + t * (cur.dy - prev.dy),
        );
        out.add(np);
        prev = np;
        acc = 0;
      } else {
        acc += d;
        prev = cur;
        i++;
      }
    }
    while (out.length < count) {
      out.add(closed.last);
    }
    return out;
  }

  double _pointToSegmentDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final lenSq = ab.dx * ab.dx + ab.dy * ab.dy;
    if (lenSq < 1e-6) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / lenSq).clamp(
      0.0,
      1.0,
    );
    final proj = Offset(a.dx + t * ab.dx, a.dy + t * ab.dy);
    return (p - proj).distance;
  }

  void _rdpOpen(
    List<Offset> pts,
    int start,
    int end,
    double epsilon,
    List<bool> keep,
  ) {
    if (end <= start + 1) return;
    double maxDist = -1;
    int maxIdx = start;
    final a = pts[start];
    final b = pts[end];
    for (var i = start + 1; i < end; i++) {
      final d = _pointToSegmentDist(pts[i], a, b);
      if (d > maxDist) {
        maxDist = d;
        maxIdx = i;
      }
    }
    if (maxDist > epsilon) {
      keep[maxIdx] = true;
      _rdpOpen(pts, start, maxIdx, epsilon, keep);
      _rdpOpen(pts, maxIdx, end, epsilon, keep);
    }
  }

  List<Offset> _simplifyClosedPolygon(List<Offset> resampled, double diag) {
    if (resampled.length < 6) return resampled;
    // Start at the point farthest from the centroid (likely a real corner).
    double cx = 0, cy = 0;
    for (final p in resampled) {
      cx += p.dx;
      cy += p.dy;
    }
    cx /= resampled.length;
    cy /= resampled.length;
    final center = Offset(cx, cy);
    int farIdx = 0;
    double farDist = -1;
    for (var i = 0; i < resampled.length; i++) {
      final d = (resampled[i] - center).distance;
      if (d > farDist) {
        farDist = d;
        farIdx = i;
      }
    }
    final rotated = <Offset>[
      for (var i = 0; i < resampled.length; i++)
        resampled[(farIdx + i) % resampled.length],
      resampled[farIdx],
    ];
    final keep = List<bool>.filled(rotated.length, false);
    keep[0] = true;
    keep[rotated.length - 1] = true;
    _rdpOpen(rotated, 0, rotated.length - 1, diag * 0.065, keep);
    final raw = <Offset>[
      for (var i = 0; i < rotated.length - 1; i++)
        if (keep[i]) rotated[i],
    ];
    // Merge vertices that are too close together.
    final minDist = diag * 0.12;
    final merged = <Offset>[];
    for (final p in raw) {
      if (merged.isEmpty || (p - merged.last).distance >= minDist) {
        merged.add(p);
      }
    }
    if (merged.length > 2 && (merged.first - merged.last).distance < minDist) {
      merged.removeLast();
    }
    // Iteratively drop nearly collinear vertices (turn angle < 30°).
    bool changed = true;
    while (changed && merged.length > 3) {
      changed = false;
      for (var i = 0; i < merged.length; i++) {
        final prev = merged[(i - 1 + merged.length) % merged.length];
        final cur = merged[i];
        final next = merged[(i + 1) % merged.length];
        final v1 = cur - prev;
        final v2 = next - cur;
        final denom = v1.distance * v2.distance;
        if (denom < 1e-6) {
          merged.removeAt(i);
          changed = true;
          break;
        }
        final cosTurn = ((v1.dx * v2.dx + v1.dy * v2.dy) / denom).clamp(
          -1.0,
          1.0,
        );
        if (cosTurn > 0.866) {
          // Turn angle < 30° — collinear edge wobble.
          merged.removeAt(i);
          changed = true;
          break;
        }
      }
    }
    return merged;
  }

  int _countSharpCorners(List<Offset> poly) {
    int sharp = 0;
    for (var i = 0; i < poly.length; i++) {
      final prev = poly[(i - 1 + poly.length) % poly.length];
      final cur = poly[i];
      final next = poly[(i + 1) % poly.length];
      final v1 = cur - prev;
      final v2 = next - cur;
      final denom = v1.distance * v2.distance;
      if (denom < 1e-6) continue;
      final cosTurn = ((v1.dx * v2.dx + v1.dy * v2.dy) / denom).clamp(
        -1.0,
        1.0,
      );
      // Turn angle > 48° counts as a sharp polygon corner.
      if (cosTurn < 0.67) sharp++;
    }
    return sharp;
  }

  bool _isDiamondCorners(List<Offset> corners, Rect bbox) {
    final midpoints = [
      Offset(bbox.center.dx, bbox.top),
      Offset(bbox.right, bbox.center.dy),
      Offset(bbox.center.dx, bbox.bottom),
      Offset(bbox.left, bbox.center.dy),
    ];
    final boxCorners = [
      bbox.topLeft,
      bbox.topRight,
      bbox.bottomRight,
      bbox.bottomLeft,
    ];
    double distToMids = 0;
    double distToBox = 0;
    for (final c in corners) {
      distToMids += midpoints.map((m) => (c - m).distance).reduce(min);
      distToBox += boxCorners.map((b) => (c - b).distance).reduce(min);
    }
    return distToMids < distToBox * 0.82;
  }

  int _angularCoverageBins(List<Offset> pts, Offset center) {
    final bins = List<bool>.filled(12, false);
    for (final p in pts) {
      final a = atan2(p.dy - center.dy, p.dx - center.dx);
      final idx = (((a + pi) / (2 * pi)) * 12).floor().clamp(0, 11);
      bins[idx] = true;
    }
    return bins.where((b) => b).length;
  }

  int? _detectArrowTurnIndex(List<Offset> pts, double pathLen) {
    final n = pts.length;
    if (pathLen < 30.0 || n < 6) return null;
    final start = pts.first;
    final end = pts.last;
    final minK = (n * 0.50).floor();
    int bestK = -1;
    double bestDot = -0.30; // require >= ~107° sharp reversal
    for (var k = minK; k <= n - 2; k++) {
      final tip = pts[k];
      final shaft = tip - start;
      final barb = end - tip;
      final shaftLen = shaft.distance;
      final barbLen = barb.distance;
      if (shaftLen < 22.0 || barbLen < 8.0 || barbLen > shaftLen * 0.55) {
        continue;
      }
      final cosAngle =
          (shaft.dx * barb.dx + shaft.dy * barb.dy) / (shaftLen * barbLen);
      if (cosAngle < bestDot) {
        // Ensure shaft itself is reasonably straight.
        double maxDev = 0;
        for (var i = 1; i < k; i++) {
          final d = _pointToSegmentDist(pts[i], start, tip);
          if (d > maxDev) maxDev = d;
        }
        if (maxDev <= max(16.0, shaftLen * 0.18)) {
          bestDot = cosAngle;
          bestK = k;
        }
      }
    }
    return bestK >= 0 ? bestK : null;
  }

  bool _tryEnterSnappedShapeMode(int pointer, EventContext context) {
    final element = elements[pointer];
    if (element == null || points.length < 2 || points.length > 1000) {
      return false;
    }
    final state = context.getState();
    if (state == null) return false;
    final transform = context.getCameraTransform();
    final start = points.first;
    final end = points.last;
    final seg = end - start;
    final len = seg.distance;
    final pathLen = _polylineLength(points);

    // 1. Straight line (fast, forgiving tolerance).
    if (len >= 14.0 && pathLen <= len * 1.32) {
      double maxDev = 0;
      for (final pt in points) {
        final dev = _pointToSegmentDist(pt, start, end);
        if (dev > maxDev) maxDev = dev;
      }
      if (maxDev <= max(20.0, len * 0.22)) {
        final startDoc = transform.localToGlobal(start);
        final endDoc = _snapLineAngle(startDoc, transform.localToGlobal(end));
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: startDoc,
          kind: 'line',
          shape: ShapeElement(
            id: createUniqueId(),
            firstPosition: startDoc.toPoint(),
            secondPosition: endDoc.toPoint(),
            property: ShapeProperty(
              shape: const LineShape(),
              paint: data.property.paint,
              strokeWidth: data.property.strokeWidth,
            ),
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      }
    }

    // 2. Single-stroke arrow (straight shaft + sharp barb hook at end).
    final arrowIdx = _detectArrowTurnIndex(points, pathLen);
    if (arrowIdx != null) {
      final tailDoc = transform.localToGlobal(start);
      final tipDoc = _snapLineAngle(
        tailDoc,
        transform.localToGlobal(points[arrowIdx]),
      );
      _activateSnappedShape(
        pointer: pointer,
        anchorDoc: tailDoc,
        kind: 'arrow',
        shape: PolygonElement(
          id: createUniqueId(),
          points: _buildArrowPoints(tailDoc, tipDoc, transform.size),
          property: _polygonProperty,
          collection: state.currentCollection,
        ),
        context: context,
      );
      return true;
    }

    // 3. Closed or nearly-closed shapes (forgiving open gap up to 45% diag).
    final minX = points.map((p) => p.dx).reduce(min);
    final maxX = points.map((p) => p.dx).reduce(max);
    final minY = points.map((p) => p.dy).reduce(min);
    final maxY = points.map((p) => p.dy).reduce(max);
    final w = maxX - minX;
    final h = maxY - minY;
    final diag = sqrt(w * w + h * h);
    final gap = len;
    if (diag < 24.0 || (w < 14 && h < 14)) return false;

    final isNearlyClosed =
        pathLen >= diag * 1.50 && gap <= max(48.0, diag * 0.45);
    final bbox = Rect.fromLTRB(minX, minY, maxX, maxY);
    final center = bbox.center;
    final cursorDoc = transform.localToGlobal(end);

    if (isNearlyClosed) {
      final closed = _resampleClosed(points, 64);
      final poly = _simplifyClosedPolygon(closed, diag);
      final sharpCorners = _countSharpCorners(poly);
      final a = max(w / 2, 1.0);
      final b = max(h / 2, 1.0);
      double sumSq = 0;
      for (final p in closed) {
        final nx = (p.dx - center.dx) / a;
        final ny = (p.dy - center.dy) / b;
        final err = sqrt(nx * nx + ny * ny) - 1.0;
        sumSq += err * err;
      }
      final ellipseRmse = sqrt(sumSq / closed.length);
      final coverage = _angularCoverageBins(points, center);
      final recognized = recognizeUnistroke(closed);

      // 3a. 5-point star (via $1 recognizer on long self-intersecting stroke).
      if (recognized?.name == .star && pathLen >= diag * 3.0) {
        final centerDoc = transform.localToGlobal(center);
        final radiusDoc = max(8.0 / transform.size, (w + h) / 4 / transform.size);
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: centerDoc,
          kind: 'star',
          shape: PolygonElement(
            id: createUniqueId(),
            points: _buildStarPoints(centerDoc, radiusDoc),
            property: _polygonProperty,
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      }

      // 3b. Triangle (3 simplified corners).
      if (poly.length == 3 && coverage >= 7) {
        _activateBoxShape(
          pointer: pointer,
          bbox: bbox,
          cursorDoc: cursorDoc,
          kind: 'triangle',
          shapeKind: const TriangleShape(),
          transform: transform,
          collection: state.currentCollection,
          context: context,
        );
        return true;
      }

      // 3c. Diamond or Rectangle / Square (4 simplified corners).
      if (poly.length == 4 && coverage >= 8) {
        if (_isDiamondCorners(poly, bbox)) {
          final centerDoc = transform.localToGlobal(center);
          final halfW = max(6.0 / transform.size, (w / 2) / transform.size);
          final halfH = max(6.0 / transform.size, (h / 2) / transform.size);
          _activateSnappedShape(
            pointer: pointer,
            anchorDoc: centerDoc,
            kind: 'diamond',
            shape: PolygonElement(
              id: createUniqueId(),
              points: _buildDiamondPoints(centerDoc, halfW, halfH),
              property: _polygonProperty,
              collection: state.currentCollection,
            ),
            context: context,
          );
          return true;
        }
        // Gently square near-squares (aspect 0.84..1.19).
        final aspect = h > 0 ? w / h : 1.0;
        final rectBbox = (aspect >= 0.84 && aspect <= 1.19)
            ? Rect.fromCenter(center: center, width: (w + h) / 2, height: (w + h) / 2)
            : bbox;
        _activateBoxShape(
          pointer: pointer,
          bbox: rectBbox,
          cursorDoc: cursorDoc,
          kind: 'rectangle',
          shapeKind: const RectangleShape(),
          transform: transform,
          collection: state.currentCollection,
          context: context,
        );
        return true;
      }

      // 3d. Circle / Oval (very forgiving for shaky/open hand-drawn circles!).
      if (ellipseRmse <= 0.24 && sharpCorners <= 2 && coverage >= 8) {
        final aspect = h > 0 ? w / h : 1.0;
        final centerDoc = transform.localToGlobal(center);
        final isCircle = aspect >= 0.76 && aspect <= 1.32;
        final rxDoc = isCircle
            ? ((w + h) / 4) / transform.size
            : (w / 2) / transform.size;
        final ryDoc = isCircle
            ? rxDoc
            : (h / 2) / transform.size;
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: centerDoc,
          kind: isCircle ? 'circle' : 'oval',
          ovalAspect: isCircle ? null : aspect,
          shape: ShapeElement(
            id: createUniqueId(),
            firstPosition: Offset(centerDoc.dx - rxDoc, centerDoc.dy - ryDoc).toPoint(),
            secondPosition: Offset(centerDoc.dx + rxDoc, centerDoc.dy + ryDoc).toPoint(),
            property: ShapeProperty(
              shape: const CircleShape(),
              paint: data.property.paint,
              strokeWidth: data.property.strokeWidth,
            ),
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      }

      // 3e. Pentagon (5 corners) & Hexagon (6 corners).
      if (poly.length == 5 && coverage >= 8) {
        final centerDoc = transform.localToGlobal(center);
        final radiusDoc = max(8.0 / transform.size, (w + h) / 4 / transform.size);
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: centerDoc,
          kind: 'pentagon',
          shape: PolygonElement(
            id: createUniqueId(),
            points: _buildRegularPolygonPoints(centerDoc, radiusDoc, 5),
            property: _polygonProperty,
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      }
      if (poly.length == 6 && coverage >= 9) {
        final centerDoc = transform.localToGlobal(center);
        final radiusDoc = max(8.0 / transform.size, (w + h) / 4 / transform.size);
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: centerDoc,
          kind: 'hexagon',
          shape: PolygonElement(
            id: createUniqueId(),
            points: _buildRegularPolygonPoints(centerDoc, radiusDoc, 6),
            property: _polygonProperty,
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      }

      // 3f. Fallback to Butterfly's built-in $1 recognizer on the virtually-closed stroke.
      if (recognized != null && coverage >= 8) {
        switch (recognized.name) {
          case .rectangle:
            _activateBoxShape(
              pointer: pointer,
              bbox: bbox,
              cursorDoc: cursorDoc,
              kind: 'rectangle',
              shapeKind: const RectangleShape(),
              transform: transform,
              collection: state.currentCollection,
              context: context,
            );
            return true;
          case .triangle:
            _activateBoxShape(
              pointer: pointer,
              bbox: bbox,
              cursorDoc: cursorDoc,
              kind: 'triangle',
              shapeKind: const TriangleShape(),
              transform: transform,
              collection: state.currentCollection,
              context: context,
            );
            return true;
          case .circle:
            final centerDoc = transform.localToGlobal(center);
            final radiusDoc = max(6.0 / transform.size, ((w + h) / 4) / transform.size);
            _activateSnappedShape(
              pointer: pointer,
              anchorDoc: centerDoc,
              kind: 'circle',
              shape: ShapeElement(
                id: createUniqueId(),
                firstPosition: Offset(centerDoc.dx - radiusDoc, centerDoc.dy - radiusDoc).toPoint(),
                secondPosition: Offset(centerDoc.dx + radiusDoc, centerDoc.dy + radiusDoc).toPoint(),
                property: ShapeProperty(
                  shape: const CircleShape(),
                  paint: data.property.paint,
                  strokeWidth: data.property.strokeWidth,
                ),
                collection: state.currentCollection,
              ),
              context: context,
            );
            return true;
          case .star:
            final centerDoc = transform.localToGlobal(center);
            final radiusDoc = max(8.0 / transform.size, (w + h) / 4 / transform.size);
            _activateSnappedShape(
              pointer: pointer,
              anchorDoc: centerDoc,
              kind: 'star',
              shape: PolygonElement(
                id: createUniqueId(),
                points: _buildStarPoints(centerDoc, radiusDoc),
                property: _polygonProperty,
                collection: state.currentCollection,
              ),
              context: context,
            );
            return true;
          default:
            break;
        }
      }
    }

    return false;
  }

  void _activateBoxShape({
    required int pointer,
    required Rect bbox,
    required Offset cursorDoc,
    required String kind,
    required PathShape shapeKind,
    required CameraTransform transform,
    required String collection,
    required EventContext context,
  }) {
    final corners = [
      transform.localToGlobal(bbox.topLeft),
      transform.localToGlobal(bbox.topRight),
      transform.localToGlobal(bbox.bottomLeft),
      transform.localToGlobal(bbox.bottomRight),
    ];
    corners.sort(
      (a, b) => (b - cursorDoc).distance.compareTo((a - cursorDoc).distance),
    );
    final anchorDoc = corners.first;
    _activateSnappedShape(
      pointer: pointer,
      anchorDoc: anchorDoc,
      kind: kind,
      shape: ShapeElement(
        id: createUniqueId(),
        firstPosition: anchorDoc.toPoint(),
        secondPosition: cursorDoc.toPoint(),
        property: ShapeProperty(
          shape: shapeKind,
          paint: data.property.paint,
          strokeWidth: data.property.strokeWidth,
        ),
        collection: collection,
      ),
      context: context,
    );
  }

  void _activateSnappedShape({
    required int pointer,
    required Offset anchorDoc,
    required String kind,
    double? ovalAspect,
    required PadElement shape,
    required EventContext context,
  }) {
    _snappedShapePointer = pointer;
    _snappedShapeAnchorDoc = anchorDoc;
    _snappedShapeKind = kind;
    _snappedOvalAspect = ovalAspect;
    _snappedShape = shape;
    _holdAnchorPos = null;
    elements.remove(pointer);
    _elementPoints.remove(pointer);
    points.clear();
    context.refreshForegrounds();
  }

  void _updateSnappedShape(Offset localPos, EventContext context) {
    final anchorDoc = _snappedShapeAnchorDoc;
    final shape = _snappedShape;
    final kind = _snappedShapeKind;
    if (anchorDoc == null || shape == null || kind == null) return;
    final transform = context.getCameraTransform();
    final cursorDoc = transform.localToGlobal(localPos);
    switch (kind) {
      case 'line':
        final endDoc = _snapLineAngle(anchorDoc, cursorDoc);
        _snappedShape = (shape as ShapeElement).copyWith(
          secondPosition: endDoc.toPoint(),
        );
      case 'arrow':
        final tipDoc = _snapLineAngle(anchorDoc, cursorDoc);
        _snappedShape = (shape as PolygonElement).copyWith(
          points: _buildArrowPoints(anchorDoc, tipDoc, transform.size),
        );
      case 'circle':
        final radiusDoc = max(
          2.0 / transform.size,
          (cursorDoc - anchorDoc).distance,
        );
        _snappedShape = (shape as ShapeElement).copyWith(
          firstPosition: Offset(
            anchorDoc.dx - radiusDoc,
            anchorDoc.dy - radiusDoc,
          ).toPoint(),
          secondPosition: Offset(
            anchorDoc.dx + radiusDoc,
            anchorDoc.dy + radiusDoc,
          ).toPoint(),
        );
      case 'oval':
        final aspect = _snappedOvalAspect ?? 1.0;
        final dx = (cursorDoc.dx - anchorDoc.dx).abs();
        final dy = (cursorDoc.dy - anchorDoc.dy).abs();
        final minR = 2.0 / transform.size;
        final rxDoc = max(minR, max(dx, dy * aspect));
        final ryDoc = max(minR, rxDoc / aspect);
        _snappedShape = (shape as ShapeElement).copyWith(
          firstPosition: Offset(
            anchorDoc.dx - rxDoc,
            anchorDoc.dy - ryDoc,
          ).toPoint(),
          secondPosition: Offset(
            anchorDoc.dx + rxDoc,
            anchorDoc.dy + ryDoc,
          ).toPoint(),
        );
      case 'diamond':
        final minR = 4.0 / transform.size;
        final halfW = max(minR, (cursorDoc.dx - anchorDoc.dx).abs());
        final halfH = max(minR, (cursorDoc.dy - anchorDoc.dy).abs());
        _snappedShape = (shape as PolygonElement).copyWith(
          points: _buildDiamondPoints(anchorDoc, halfW, halfH),
        );
      case 'pentagon':
        final radiusDoc = max(
          6.0 / transform.size,
          (cursorDoc - anchorDoc).distance,
        );
        _snappedShape = (shape as PolygonElement).copyWith(
          points: _buildRegularPolygonPoints(anchorDoc, radiusDoc, 5),
        );
      case 'hexagon':
        final radiusDoc = max(
          6.0 / transform.size,
          (cursorDoc - anchorDoc).distance,
        );
        _snappedShape = (shape as PolygonElement).copyWith(
          points: _buildRegularPolygonPoints(anchorDoc, radiusDoc, 6),
        );
      case 'star':
        final radiusDoc = max(
          6.0 / transform.size,
          (cursorDoc - anchorDoc).distance,
        );
        _snappedShape = (shape as PolygonElement).copyWith(
          points: _buildStarPoints(anchorDoc, radiusDoc),
        );
      default:
        // Rectangle / Triangle: resize between anchor corner and current cursor.
        _snappedShape = (shape as ShapeElement).copyWith(
          secondPosition: cursorDoc.toPoint(),
        );
    }
    context.refreshForegrounds();
  }

  void showMessage(EventContext context, String recognizedShape) {
    // show SnackBar with recognized shape
    ScaffoldMessenger.of(context.buildContext).showSnackBar(
      SnackBar(
        width: MediaQuery.sizeOf(context.buildContext).width * 0.1,
        behavior: SnackBarBehavior.floating,
        content: Text(textAlign: .center, recognizedShape),
        duration: const Duration(milliseconds: 300),
      ),
    );
  }

  // Detects shapes and draws them
  void _tickShapeDetection(
    int pointer,
    EventContext context,
    Offset localPosition,
  ) {
    if (!data.shapeDetectionEnabled) return;
    final element = elements[pointer];
    if (element == null || points.length > 600 || points.isEmpty) {
      return;
    }

    final transform = context.getCameraTransform();
    final creationTransform = CameraTransform(
      transform.pixelRatio,
      transform.position.rotate(Offset.zero, transform.rotation),
      transform.size,
    );
    // Create recognizeUnistroke
    final recognized = recognizeUnistroke(points);
    final state = context.getState();
    final currentCollection = state!.currentCollection;

    if (recognized == null) {
      return;
    }
    PadElement? shapeElement;
    switch (recognized.name) {
      case .line:
        double startX = points.first.dx;
        double startY = points.first.dy;
        double endX = points.last.dx;
        double endY = points.last.dy;

        Point<double> firstPosition = Point(startX, startY);
        Point<double> secondPosition = Point(endX, endY);

        // Convert coordinates from the document coordinate system to the view coordinate system
        Offset firstPositionInView = creationTransform.localToGlobal(
          firstPosition.toOffset(),
        );
        Offset secondPositionInView = creationTransform.localToGlobal(
          secondPosition.toOffset(),
        );

        // Create new shape element
        shapeElement = PadElement.shape(
          id: createUniqueId(),
          firstPosition: firstPositionInView.toPoint(),
          secondPosition: secondPositionInView.toPoint(),
          property: ShapeProperty(
            shape: const LineShape(),
            paint: data.property.paint,
            strokeWidth: data.property.strokeWidth,
          ),
          collection: currentCollection,
        );

        // Show dialog
        showMessage(context, AppLocalizations.of(context.buildContext).line);
      case .circle:
        // Calculate the center of the circle as the average of the points
        double centerX =
            points.map((p) => p.dx).reduce((a, b) => a + b) / points.length;
        double centerY =
            points.map((p) => p.dy).reduce((a, b) => a + b) / points.length;
        Offset center = .new(centerX, centerY);

        // Calculate the radius as the average of the distances of the points from the center
        double radius =
            points.map((p) => (p - center).distance).reduce((a, b) => a + b) /
            points.length;

        Point<double> firstPosition = Point<double>(
          center.dx - radius,
          center.dy - radius,
        );
        Point<double> secondPosition = Point<double>(
          center.dx + radius,
          center.dy + radius,
        );

        // Convert coordinates from the document coordinate system to the view coordinate system
        Offset firstPositionInView = creationTransform.localToGlobal(
          firstPosition.toOffset(),
        );
        Offset secondPositionInView = creationTransform.localToGlobal(
          secondPosition.toOffset(),
        );

        // Create new ShapeElement
        shapeElement = PadElement.shape(
          id: createUniqueId(),
          firstPosition: firstPositionInView.toPoint(),
          secondPosition: secondPositionInView.toPoint(),
          property: ShapeProperty(
            shape: const CircleShape(),
            paint: data.property.paint,
            strokeWidth: data.property.strokeWidth,
          ),
          collection: currentCollection,
        );

        // Show dialog
        showMessage(context, AppLocalizations.of(context.buildContext).circle);
      case .rectangle:
        double minX = points.map((p) => p.dx).reduce(min);
        double maxX = points.map((p) => p.dx).reduce(max);
        double minY = points.map((p) => p.dy).reduce(min);
        double maxY = points.map((p) => p.dy).reduce(max);

        Point<double> firstPosition = Point(minX, minY);
        Point<double> secondPosition = Point(maxX, maxY);

        // Convert coordinates from the document coordinate system to the view coordinate system
        Offset firstPositionInView = creationTransform.localToGlobal(
          firstPosition.toOffset(),
        );
        Offset secondPositionInView = creationTransform.localToGlobal(
          secondPosition.toOffset(),
        );

        // Create new ShapeElement
        shapeElement = PadElement.shape(
          id: createUniqueId(),
          firstPosition: firstPositionInView.toPoint(),
          secondPosition: secondPositionInView.toPoint(),
          property: ShapeProperty(
            shape: const RectangleShape(),
            paint: data.property.paint,
            strokeWidth: data.property.strokeWidth,
          ),
          collection: currentCollection,
        );
      case .triangle:
        double minX = points.map((p) => p.dx).reduce(min);
        double maxX = points.map((p) => p.dx).reduce(max);
        double minY = points.map((p) => p.dy).reduce(min);
        double maxY = points.map((p) => p.dy).reduce(max);

        Point<double> firstPosition = Point(minX, minY);
        Point<double> secondPosition = Point(maxX, maxY);

        // Convert coordinates from the document coordinate system to the view coordinate system
        Offset firstPositionInView = creationTransform.localToGlobal(
          firstPosition.toOffset(),
        );
        Offset secondPositionInView = creationTransform.localToGlobal(
          secondPosition.toOffset(),
        );

        // Create new ShapeElement
        shapeElement = PadElement.shape(
          id: createUniqueId(),
          firstPosition: firstPositionInView.toPoint(),
          secondPosition: secondPositionInView.toPoint(),
          property: ShapeProperty(
            shape: const TriangleShape(),
            paint: data.property.paint,
            strokeWidth: data.property.strokeWidth,
          ),
          collection: currentCollection,
        );
      default:
    }
    if (shapeElement != null) {
      // Add element on document
      context.getDocumentBloc().add(
        ElementsCreated(
          [orientCreatedElement(shapeElement, transform.rotation)],
          pageName: context.getState()?.pageName,
          layer: context.getState()?.currentLayer,
        ),
      );

      elements.clear();
      context.refresh();
    }
    // Reset the points list for the next shape detection
    points.clear();
  }

  @override
  void onScaleStartAbort(ScaleStartDetails details, EventContext context) {
    _positionCheckTimer?.cancel();
    _positionCheckTimer = null;
    elements.clear();
    points.clear();
    lastPosition.clear();
    lastPosit = null;
    context.refresh();
  }

  @override
  void dispose(DocumentBloc bloc) {
    _positionCheckTimer?.cancel();
    _positionCheckTimer = null;
    elements.clear();
    _submittedElements.clear();
    lastPosition.clear();
    points.clear();
    isDrawing = false;
    lastPosit = null;
    _bloc = null;
  }

  @override
  SRGBColor getColor() => data.property.paint.previewColor;

  @override
  PenTool setColor(SRGBColor color) => data.copyWith(
    property: data.property.copyWith(
      paint: ElementPaint.solid(
        color: color.withValues(a: getColor().a),
        blur: data.property.paint.blur,
      ),
    ),
  );

  @override
  double getStrokeWidth() => data.property.strokeWidth;

  @override
  PenTool setStrokeWidth(double width) =>
      data.copyWith(property: data.property.copyWith(strokeWidth: width));

  @override
  MouseCursor get cursor => SystemMouseCursors.none;

  @override
  Map<String, RendererState> get rendererStates => Map.fromEntries(
    _submittedElements.map((e) => MapEntry(e.id!, RendererState.hidden)),
  );
}
