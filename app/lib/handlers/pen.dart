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
  // OneNote-style hold-to-shape state (line/rect/circle/triangle, resizable while held)
  int? _snappedShapePointer;
  Offset? _snappedShapeAnchorDoc;
  ShapeElement? _snappedShape;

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
    if (_snappedShape != null) ShapeRenderer(_snappedShape!),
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
    _snappedShape = null;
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
      _snappedShape = null;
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
      _snappedShape = null;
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
    // Cancel any existing timer
    _positionCheckTimer?.cancel();
    // Hold ~650ms at the end of a stroke to snap into a live resizable shape
    // (line, rectangle, circle, triangle — OneNote-style).
    final holdMs = data.shapeDetectionEnabled
        ? (data.shapeDetectionTime * 1000).round().clamp(350, 1200)
        : 650;
    _positionCheckTimer = Timer(
      Duration(milliseconds: holdMs),
      () {
        if (!isDrawing) return;
        _tryEnterSnappedShapeMode(event.pointer, context);
      },
    );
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

  bool _tryEnterSnappedShapeMode(int pointer, EventContext context) {
    final element = elements[pointer];
    if (element == null || points.length < 2 || points.length > 800) {
      return false;
    }
    final state = context.getState();
    if (state == null) return false;
    final transform = context.getCameraTransform();
    final start = points.first;
    final end = points.last;
    final seg = end - start;
    final len = seg.distance;

    // 1. Check for a straight-ish line first (fast, generous tolerance).
    if (len >= 15.0) {
      double maxDev = 0;
      for (final pt in points) {
        final cross = ((pt.dx - start.dx) * seg.dy - (pt.dy - start.dy) * seg.dx)
            .abs();
        final dev = cross / len;
        if (dev > maxDev) maxDev = dev;
      }
      if (maxDev <= max(20.0, len * 0.25)) {
        final startDoc = transform.localToGlobal(start);
        final endDoc = _snapLineAngle(startDoc, transform.localToGlobal(end));
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: startDoc,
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

    // 2. Otherwise use Butterfly's built-in unistroke recognizer for shapes
    //    (rectangle, circle, triangle, line) — works even if shape detection
    //    is turned off in tool settings, and stays live-resizable while held.
    final recognized = recognizeUnistroke(points);
    if (recognized == null) return false;
    final cursorDoc = transform.localToGlobal(end);
    switch (recognized.name) {
      case .line:
        final startDoc = transform.localToGlobal(start);
        final endDoc = _snapLineAngle(startDoc, cursorDoc);
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: startDoc,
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
      case .rectangle:
      case .triangle:
        final minX = points.map((p) => p.dx).reduce(min);
        final maxX = points.map((p) => p.dx).reduce(max);
        final minY = points.map((p) => p.dy).reduce(min);
        final maxY = points.map((p) => p.dy).reduce(max);
        if (maxX - minX < 10 && maxY - minY < 10) return false;
        final tl = transform.localToGlobal(Offset(minX, minY));
        final tr = transform.localToGlobal(Offset(maxX, minY));
        final bl = transform.localToGlobal(Offset(minX, maxY));
        final br = transform.localToGlobal(Offset(maxX, maxY));
        // Anchor the corner farthest from the pen tip so continuing to hold
        // and drag smoothly resizes from where the user finished drawing.
        final corners = [tl, tr, bl, br];
        corners.sort(
          (a, b) => (b - cursorDoc).distance.compareTo((a - cursorDoc).distance),
        );
        final anchorDoc = corners.first;
        final shapeKind = recognized.name == .rectangle
            ? const RectangleShape()
            : const TriangleShape();
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: anchorDoc,
          shape: ShapeElement(
            id: createUniqueId(),
            firstPosition: anchorDoc.toPoint(),
            secondPosition: cursorDoc.toPoint(),
            property: ShapeProperty(
              shape: shapeKind,
              paint: data.property.paint,
              strokeWidth: data.property.strokeWidth,
            ),
            collection: state.currentCollection,
          ),
          context: context,
        );
        return true;
      case .circle:
        final cx =
            points.map((p) => p.dx).reduce((a, b) => a + b) / points.length;
        final cy =
            points.map((p) => p.dy).reduce((a, b) => a + b) / points.length;
        final center = Offset(cx, cy);
        final radius =
            points.map((p) => (p - center).distance).reduce((a, b) => a + b) /
            points.length;
        if (radius < 6) return false;
        final centerDoc = transform.localToGlobal(center);
        final radiusDoc = radius / transform.size;
        _activateSnappedShape(
          pointer: pointer,
          anchorDoc: centerDoc,
          shape: ShapeElement(
            id: createUniqueId(),
            firstPosition: Offset(
              centerDoc.dx - radiusDoc,
              centerDoc.dy - radiusDoc,
            ).toPoint(),
            secondPosition: Offset(
              centerDoc.dx + radiusDoc,
              centerDoc.dy + radiusDoc,
            ).toPoint(),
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
      default:
        return false;
    }
  }

  void _activateSnappedShape({
    required int pointer,
    required Offset anchorDoc,
    required ShapeElement shape,
    required EventContext context,
  }) {
    _snappedShapePointer = pointer;
    _snappedShapeAnchorDoc = anchorDoc;
    _snappedShape = shape;
    elements.remove(pointer);
    _elementPoints.remove(pointer);
    points.clear();
    context.refreshForegrounds();
  }

  void _updateSnappedShape(Offset localPos, EventContext context) {
    final anchorDoc = _snappedShapeAnchorDoc;
    final shape = _snappedShape;
    if (anchorDoc == null || shape == null) return;
    final transform = context.getCameraTransform();
    final cursorDoc = transform.localToGlobal(localPos);
    final kind = shape.property.shape;
    if (kind is LineShape) {
      final endDoc = _snapLineAngle(anchorDoc, cursorDoc);
      _snappedShape = shape.copyWith(secondPosition: endDoc.toPoint());
    } else if (kind is CircleShape) {
      final radiusDoc = max(2.0 / transform.size, (cursorDoc - anchorDoc).distance);
      _snappedShape = shape.copyWith(
        firstPosition: Offset(
          anchorDoc.dx - radiusDoc,
          anchorDoc.dy - radiusDoc,
        ).toPoint(),
        secondPosition: Offset(
          anchorDoc.dx + radiusDoc,
          anchorDoc.dy + radiusDoc,
        ).toPoint(),
      );
    } else {
      // Rectangle / Triangle: resize between anchor corner and current cursor.
      _snappedShape = shape.copyWith(secondPosition: cursorDoc.toPoint());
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
