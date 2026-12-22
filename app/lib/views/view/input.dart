part of '../view.dart';

class _ViewportInputCoordinator {
  _ViewportInputCoordinator(this._settleSlide, this._context) {
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  final void Function(TransformCubit transformCubit) _settleSlide;
  final BuildContext _context;
  final Map<int, PointerDeviceKind> _activePointers = {};
  DocumentSaveCubit? _inputSaveCubit;
  // A pointer remains unsettled until its queued up or cancel handler finishes.
  int _unsettledPointers = 0;
  final Map<int, PointerDeviceKind> _pointerKinds = {};
  final PointerShortcutManager _shortcutManager = .new();
  int? _heldShortcutKeyId;
  // Keep pointer and gesture callbacks in delivery order during tool changes.
  Lock _inputLock = .new();
  int _inputGeneration = 0;

  double _gestureScale = 1;
  double _gestureRotation = 0;
  double? _pendingTouchRotation = 0;
  bool _isTouchScaleGesture = false;
  int _gesturePointerCount = 0;
  Offset? _gestureFocalPoint;
  bool _needsGestureRebase = false;
  int _pinchUpdateCount = 0;
  CameraTransform? _lastPinchAfterTransform;
  Offset? _lastPinchFocal;
  int _signalLogCount = 0;
  final Map<int, Offset> _touchPositions = {};
  final Set<int> _touchMovedSincePinchEmit = {};
  ScaleUpdateDetails? _pendingPinchDetails;
  Timer? _pinchFlushTimer;
  Offset? _prevRawPinchFocal;
  Offset? _prevSmoothPinchFocal;
  bool? _handlerHandlesScaleGesture;
  Handler? _gestureHandler;
  RulerHandler? _ruler;
  int? _rulerPointer;
  ({int pointer, Offset center, Offset previous})? _rotationDrag;
  bool _cameraRotationGesture = false;

  bool _rotationShortcutPressed(HardwareKeyboard keyboard) {
    final activator = keybinder.getActivator(rotateDragShortcut.id);
    if (activator is! SingleActivator) return false;
    return keyboard.logicalKeysPressed.contains(activator.trigger) &&
        keyboard.isShiftPressed == activator.shift &&
        keyboard.isControlPressed == activator.control &&
        keyboard.isAltPressed == activator.alt &&
        keyboard.isMetaPressed == activator.meta;
  }

  bool get _isHandlerGesture => _handlerHandlesScaleGesture ?? true;

  void reset() {
    _inputGeneration++;
    _inputLock = .new();
    _shortcutManager.reset();
    _activePointers.clear();
    _unsettledPointers = 0;
    _inputSaveCubit?.setCanvasInputActive(false);
    _inputSaveCubit = null;
    _pointerKinds.clear();
    _rotationDrag = null;
    _cameraRotationGesture = false;
    _resetRulerInteraction();
    _handlerHandlesScaleGesture = null;
    _gestureHandler = null;
    _gestureFocalPoint = null;
    _needsGestureRebase = false;
    _lastPinchAfterTransform = null;
    _lastPinchFocal = null;
    _cancelPendingPinch();
    _touchPositions.clear();
    _touchMovedSincePinchEmit.clear();
    _prevRawPinchFocal = null;
    _prevSmoothPinchFocal = null;
    TransformCubit.tracePinchTransform = false;
    TransformCubit.activePinchSource = 'other';
    _heldShortcutKeyId = null;
  }

  void dispose() {
    reset();
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _shortcutManager.dispose();
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyUpEvent || event.logicalKey.keyId != _heldShortcutKeyId) {
      return false;
    }
    _releaseHoldShortcut();
    return false;
  }

  void _releaseHoldShortcut() {
    _heldShortcutKeyId = null;
    final cubit = _context.read<EditorController>();
    if (cubit.inputCubit.state.pointers.isNotEmpty) {
      cubit.toolCubit.setTemporaryState(TemporaryState.removeAfterRelease);
    } else {
      cubit.toolCubit.resetTemporaryHandler(
        _context.read<DocumentBloc>(),
        true,
        cubit.rendererCubit,
      );
    }
  }

  Future<void> beginTrackpadGesture() => _withInputLock(() {
    _handlerHandlesScaleGesture = false;
    logPinchEvent(
      'PZ_BEGIN activeTouch=${_activePointers.values.where((k) => k == .touch).length}',
      flush: true,
    );
  });

  EventContext createEventContext(BuildContext context, Size viewportSize) {
    final keyboard = HardwareKeyboard.instance;
    return EventContext(
      context,
      viewportSize,
      keyboard.isShiftPressed,
      keyboard.isAltPressed,
      keyboard.isControlPressed,
    );
  }

  bool _isTouchMoveGesture(EditorController controller) =>
      controller.inputCubit.moveEnabled &&
      controller.inputCubit.state.pointers.every(
        (pointer) => _pointerKinds[pointer] == .touch,
      );

  bool _isCurrentInput(int generation) =>
      _context.mounted && generation == _inputGeneration;

  Future<void> _withInputLock(FutureOr<void> Function() callback) {
    final generation = _inputGeneration;
    return _inputLock.synchronized(() async {
      if (!_isCurrentInput(generation)) return;
      await callback();
    });
  }

  Future<void> handleGesture(VoidCallback callback) => _withInputLock(() {
    if (_cameraRotationGesture) return;
    callback();
  });

  void cancelActiveTouches() {
    for (final entry in _activePointers.entries) {
      if (entry.value == .touch) {
        GestureBinding.instance.cancelPointer(entry.key);
      }
    }
  }

  bool handlePointer(PointerEvent event, _PointerInputContext input) {
    final pointer = event.pointer;
    final releasesPointer =
        event is PointerUpEvent || event is PointerCancelEvent;
    if (event is PointerDownEvent) {
      if (event.kind == .touch &&
          _activePointers.values.any(
            (kind) => kind == .stylus || kind == .invertedStylus,
          )) {
        return false;
      }
      _activePointers[pointer] = event.kind;
      if (_unsettledPointers++ == 0) {
        final saveCubit = _inputSaveCubit = input.cubit.saveCubit;
        saveCubit.setCanvasInputActive(true);
      }
    } else if (!_activePointers.containsKey(pointer)) {
      // Ignore the rest of a sequence if its down was filtered out.
      return false;
    } else if (releasesPointer) {
      _activePointers.remove(pointer);
    }

    final generation = _inputGeneration;
    final handled = _withInputLock(
      () => switch (event) {
        PointerDownEvent() => _handlePointerDown(event, input),
        PointerMoveEvent() => _handlePointerMove(event, input),
        PointerUpEvent() => _handlePointerUp(event, input),
        PointerCancelEvent() => _handlePointerCancel(event, input),
        _ => null,
      },
    );
    unawaited(
      releasesPointer
          ? handled.whenComplete(() {
              if (_isCurrentInput(generation) && --_unsettledPointers == 0) {
                _inputSaveCubit?.setCanvasInputActive(false);
                _inputSaveCubit = null;
              }
            })
          : handled,
    );
    return true;
  }

  Future<void> _handlePointerDown(
    PointerDownEvent event,
    _PointerInputContext input, {
    bool skipShortcuts = false,
  }) async {
    final generation = _inputGeneration;
    final cubit = input.cubit;
    final getHandler = input.getHandler;
    final getEventContext = input.getEventContext;
    if (!skipShortcuts && cubit.inputCubit.state.pointers.isEmpty) {
      _cameraRotationGesture = false;
      final keyboard = HardwareKeyboard.instance;
      if (event.kind != PointerDeviceKind.touch &&
          event.kind != PointerDeviceKind.trackpad &&
          _rotationShortcutPressed(keyboard) &&
          !cubit.isEditingText) {
        _settleSlide(cubit.transformCubit);
        _cameraRotationGesture = true;
        _handlerHandlesScaleGesture = false;
        _rotationDrag = (
          pointer: event.pointer,
          center: getEventContext().viewportSize.center(Offset.zero),
          previous: event.localPosition,
        );
        _pointerKinds[event.pointer] = event.kind;
        cubit.inputCubit.addPointer(event.pointer);
        cubit.inputCubit.setButtons(event.buttons);
        return;
      }
    }
    if (_cameraRotationGesture) return;
    if (!skipShortcuts && cubit.inputCubit.state.pointers.isEmpty) {
      _settleSlide(cubit.transformCubit);
      _handlerHandlesScaleGesture = event.kind == .trackpad ? false : null;
    }
    if (!skipShortcuts) {
      if (event.kind == .stylus || event.kind == .invertedStylus) {
        cubit.inputCubit.detectPen(true);
      }
      final result = _shortcutManager.pointerDown(
        event,
        input.context.read<SettingsCubit>().state.inputConfiguration,
        allowRepeatedTap: !getHandler().handlesRepeatedTap(
          event,
          getEventContext(),
        ),
      );
      if (result.releasedEvents.isNotEmpty) {
        await _replayPointerEvents(result.releasedEvents, input);
      }
      if (result.consumed) return;
    }

    _pointerKinds[event.pointer] = event.kind;
    if (event.kind == .touch) {
      _touchPositions[event.pointer] = event.localPosition;
      _touchMovedSincePinchEmit.clear();
    }
    cubit.inputCubit.addPointer(event.pointer);
    cubit.inputCubit.setButtons(event.buttons);
    final handler = getHandler();
    final eventContext = getEventContext();
    final ruler = RulerHandler.getInteractiveRuler(
      cubit.toolCubit.state,
      handler,
      event.localPosition,
      eventContext.viewportSize,
    );
    if (event.kind != .touch && ruler != null) {
      _ruler = ruler;
      _rulerPointer = event.pointer;
      ruler.beginTransform(event.localPosition);
      return;
    }
    if (handler.canChange(event, eventContext)) {
      await _changeTemporaryTool(event.kind, event.buttons, input);
    }
    if (!_isCurrentInput(generation)) return;
    if (_isHandlerGesture) {
      await getHandler().onPointerDown(event, eventContext);
    }
  }

  Future<void> _handlePointerMove(
    PointerMoveEvent event,
    _PointerInputContext input, {
    bool skipShortcuts = false,
  }) async {
    final generation = _inputGeneration;
    final cubit = input.cubit;
    if (_cameraRotationGesture) {
      final drag = _rotationDrag;
      if (drag == null || drag.pointer != event.pointer) return;
      final previous = drag.previous - drag.center;
      final current = event.localPosition - drag.center;
      // Angles are undefined at the pivot; rebase there instead of jumping.
      if (previous.distance > 4 && current.distance > 4) {
        final delta = atan2(
          previous.dx * current.dy - previous.dy * current.dx,
          previous.dx * current.dx + previous.dy * current.dy,
        );
        cubit.transformCubit.rotateConstrained(
          delta,
          cursor: drag.center,
          runtime: cubit,
        );
        _delayBakeUnlessSmooth(cubit.settingsCubit.state, input.delayBake);
      }
      _rotationDrag = (
        pointer: drag.pointer,
        center: drag.center,
        previous: event.localPosition,
      );
      cubit.inputCubit.updateLastPosition(event.localPosition);
      return;
    }
    if (!skipShortcuts) {
      final result = _shortcutManager.pointerMove(event);
      if (result.releasedEvents.isNotEmpty) {
        await _replayPointerEvents(result.releasedEvents, input);
      }
      if (result.consumed) return;
    }

    if (!_isCurrentInput(generation)) return;
    final renderObject = input.context.findRenderObject();
    if (kIsWeb &&
        (renderObject is! RenderBox ||
            !renderObject.paintBounds.contains(event.localPosition))) {
      return;
    }
    cubit.inputCubit.updateLastPosition(event.localPosition);
    if (event.kind == .touch) {
      final prevTouchPos = _touchPositions[event.pointer];
      if (prevTouchPos != event.localPosition) {
        _touchPositions[event.pointer] = event.localPosition;
        _touchMovedSincePinchEmit.add(event.pointer);
      }
    }
    final ruler = _ruler;
    if (ruler != null && event.kind != .touch) {
      ruler.transformWithPointerMove(input.getEventContext(), event);
      return;
    }
    if (_isTouchMoveGesture(cubit)) {
      return;
    }
    if (_isHandlerGesture) {
      await input.getHandler().onPointerMove(event, input.getEventContext());
    }
  }

  Future<void> _handlePointerUp(
    PointerUpEvent event,
    _PointerInputContext input, {
    bool skipShortcuts = false,
  }) async {
    final generation = _inputGeneration;
    final cubit = input.cubit;
    if (_cameraRotationGesture) {
      if (_rotationDrag?.pointer != event.pointer) return;
      _rotationDrag = null;
      cubit.inputCubit.removePointer(event.pointer);
      _pointerKinds.remove(event.pointer);
      cubit.inputCubit.removeButtons();
      input.delayBake();
      return;
    }
    if (!skipShortcuts) {
      if (_ruler != null) {
        _shortcutManager.pointerCancel(event);
      } else {
        final result = _shortcutManager.pointerUp(
          event,
          getConfiguration: () =>
              input.context.read<SettingsCubit>().state.inputConfiguration,
          onTriggered: (shortcutId, pointerEvent) => invokePointerShortcut(
            input.context,
            shortcutId,
            pointerEvent,
            cubit,
            input.getHandler,
            input.getEventContext,
          ),
          onFallback: (events) => unawaited(
            _withInputLock(() => _replayPointerEvents(events, input)),
          ),
        );
        if (result.releasedEvents.isNotEmpty) {
          await _replayPointerEvents(result.releasedEvents, input);
        }
        if (result.consumed) {
          return;
        }
      }
    }

    if (!_isCurrentInput(generation)) return;
    cubit.inputCubit.updateLastPosition(event.localPosition);
    final wasRulerInteraction = _ruler != null;
    _resetRulerInteraction();
    if (!wasRulerInteraction && _isHandlerGesture) {
      await input.getHandler().onPointerUp(event, input.getEventContext());
    }
    if (!_isCurrentInput(generation)) return;
    cubit.inputCubit.removePointer(event.pointer);
    _pointerKinds.remove(event.pointer);
    _touchPositions.remove(event.pointer);
    _touchMovedSincePinchEmit.remove(event.pointer);
    if (_touchPositions.length < 2) {
      _cancelPendingPinch();
    }
    if (wasRulerInteraction) cubit.inputCubit.removeButtons();
    if (cubit.inputCubit.state.pointers.isEmpty) {
      cubit.toolCubit.resetReleaseHandler(input.bloc, cubit.rendererCubit);
    }
  }

  Future<void> _replayPointerEvents(
    List<PointerEvent> events,
    _PointerInputContext input,
  ) async {
    final generation = _inputGeneration;
    for (final event in events) {
      if (!_isCurrentInput(generation)) return;
      // The caller holds the lock; replay directly to avoid acquiring it twice.
      switch (event) {
        case PointerDownEvent():
          await _handlePointerDown(event, input, skipShortcuts: true);
        case PointerMoveEvent():
          await _handlePointerMove(event, input, skipShortcuts: true);
        case PointerUpEvent():
          await _handlePointerUp(event, input, skipShortcuts: true);
        default:
          break;
      }
    }
  }

  void _handlePointerCancel(
    PointerCancelEvent event,
    _PointerInputContext input,
  ) {
    final cubit = input.cubit;
    if (_cameraRotationGesture) {
      if (_rotationDrag?.pointer == event.pointer) _rotationDrag = null;
      cubit.inputCubit.removePointer(event.pointer);
      _pointerKinds.remove(event.pointer);
      cubit.inputCubit.removeButtons();
      return;
    }
    if (_shortcutManager.pointerCancel(event)) {
      return;
    }
    _resetRulerInteraction();
    input.getHandler().onPointerCancel(event, input.getEventContext());
    cubit.inputCubit.removePointer(event.pointer);
    _pointerKinds.remove(event.pointer);
    _touchPositions.remove(event.pointer);
    _touchMovedSincePinchEmit.remove(event.pointer);
    if (_touchPositions.length < 2) {
      _cancelPendingPinch();
    }
    cubit.inputCubit.removeButtons();
    if (cubit.inputCubit.state.pointers.isEmpty) {
      _handlerHandlesScaleGesture = null;
      cubit.toolCubit.resetReleaseHandler(
        _context.read<DocumentBloc>(),
        cubit.rendererCubit,
      );
    }
  }

  void _resetRulerInteraction() {
    _ruler?.endTransform();
    _ruler = null;
    _rulerPointer = null;
  }

  void _cancelPendingPinch() {
    _pinchFlushTimer?.cancel();
    _pinchFlushTimer = null;
    _pendingPinchDetails = null;
  }

  void _rebaseScaleGesture(ScaleUpdateDetails details) {
    _cancelPendingPinch();
    _touchMovedSincePinchEmit.clear();
    _gesturePointerCount = details.pointerCount;
    _gestureScale = details.scale;
    _gestureRotation = details.rotation;
    _gestureFocalPoint = details.localFocalPoint;
    _prevRawPinchFocal = details.localFocalPoint;
    _prevSmoothPinchFocal = details.localFocalPoint;
    _pendingTouchRotation = 0;
    _needsGestureRebase = false;
  }

  void _delayBakeUnlessSmooth(
    ButterflySettings settings,
    VoidCallback delayBake,
  ) {
    if (!settings.hasFlag('smoothNavigation')) delayBake();
  }

  Future<void> handleScaleStart(
    ScaleStartDetails details,
    _PointerInputContext input,
  ) => _withInputLock(() async {
    final generation = _inputGeneration;

    if (_cameraRotationGesture) return;

    final bufferedEvents = _shortcutManager.cancelPendingClickShortcut();

    if (bufferedEvents.isNotEmpty) {
      await _replayPointerEvents(bufferedEvents, input);
    }

    if (!_isCurrentInput(generation)) return;

    _startScaleGesture(details, input);
  });

  void _startScaleGesture(
    ScaleStartDetails details,
    _PointerInputContext input,
  ) {
    final cubit = input.cubit;
    _settleSlide(cubit.transformCubit);
    final handler = input.getHandler();
    _gestureHandler = handler;
    final eventContext = input.getEventContext();

    _handlerHandlesScaleGesture ??= !_isTouchMoveGesture(cubit);

    if (_rulerPointer == null) {
      _ruler = RulerHandler.getInteractiveRuler(
        cubit.toolCubit.state,
        handler,
        details.localFocalPoint,
        eventContext.viewportSize,
      );
      _ruler?.beginTransform(details.localFocalPoint);
    }

    if (_ruler != null) {
      _handlerHandlesScaleGesture = false;
    } else if (_handlerHandlesScaleGesture != false) {
      _handlerHandlesScaleGesture = handler.onScaleStart(details, eventContext);
    } else {
      handler.onScaleStartAbort(details, eventContext);
    }

    _gestureScale = 1;
    _gestureRotation = 0;
    _pendingTouchRotation = 0;
    _isTouchScaleGesture = details.kind == .touch;
    _gesturePointerCount = details.pointerCount;
    _gestureFocalPoint = details.localFocalPoint;
    _prevRawPinchFocal = details.localFocalPoint;
    _prevSmoothPinchFocal = details.localFocalPoint;
    _cancelPendingPinch();
    _touchMovedSincePinchEmit.clear();
    _pinchUpdateCount = 0;
    _lastPinchAfterTransform = null;
    _lastPinchFocal = null;
    // When starting directly with a 2+ finger touch pinch, rebase on the first
    // update so unsettled initial focal/scale/rotation deltas cannot jump.
    _needsGestureRebase = _isTouchScaleGesture && details.pointerCount >= 2;
    TransformCubit.tracePinchTransform =
        _isTouchScaleGesture && details.pointerCount >= 2;
    logPinchEvent(
      'START kind=${details.kind?.name} ptr=${details.pointerCount} '
      'focal=${details.localFocalPoint.dx.toStringAsFixed(1)},'
      '${details.localFocalPoint.dy.toStringAsFixed(1)} '
      'rebase=$_needsGestureRebase',
      flush: true,
    );
  }

  double _applyTouchRotationDeadzone(double delta, double degrees) {
    // Flutter's angle can wrap when the line between the fingers crosses pi.
    delta = (delta + pi) % (2 * pi) - pi;
    final pending = _pendingTouchRotation;
    if (pending == null || degrees == 0) return delta;
    final threshold = degrees.clamp(0, kMaxTouchRotationDeadzone) * pi / 180;
    final total = pending + delta;
    if (total.abs() <= threshold) {
      _pendingTouchRotation = total;
      return 0;
    }
    _pendingTouchRotation = null;
    return total - total.sign * threshold;
  }

  Future<void> handleScaleUpdate(
    ScaleUpdateDetails details,
    _PointerInputContext input,
  ) => handleGesture(() {
    final handler = _gestureHandler ?? input.getHandler();

    final ruler = _ruler;
    if (ruler != null) {
      if (_rulerPointer == null) {
        ruler.transformWithScaleUpdate(input.getEventContext(), details);
      }
      return;
    }
    if (_isHandlerGesture) {
      handler.onScaleUpdate(details, input.getEventContext());
      return;
    }

    final cubit = input.cubit;
    final settings = input.context.read<SettingsCubit>().state;
    // Explicit navigation tools must work even when touch navigation while
    // drawing is disabled, including a hand tool assigned to a pointer.
    if (handler is! GeneralHandHandler &&
        handler is! SelectHandler &&
        !settings.inputGestures) {
      return;
    }

    if (_needsGestureRebase || details.pointerCount != _gesturePointerCount) {
      logPinchEvent(
        'REBASE prevPtr=$_gesturePointerCount ptr=${details.pointerCount} '
        'needs=$_needsGestureRebase '
        'rawDelta=${details.focalPointDelta.dx.toStringAsFixed(1)},'
        '${details.focalPointDelta.dy.toStringAsFixed(1)} '
        'scale=${details.scale.toStringAsFixed(3)}',
        flush: true,
      );
      _rebaseScaleGesture(details);
      TransformCubit.tracePinchTransform =
          _isTouchScaleGesture && details.pointerCount >= 2;
      _lastPinchAfterTransform = cubit.transformCubit.state;
      _lastPinchFocal = details.localFocalPoint;
      return;
    }

    final isTouchPinch = _isTouchScaleGesture && details.pointerCount >= 2;
    if (isTouchPinch && _touchMovedSincePinchEmit.length < details.pointerCount) {
      // Wait for all active fingers to report before applying, avoiding the
      // alternating half-updated focal sawtooth caused by unpaired Windows
      // WM_POINTERUPDATE events.
      _pendingPinchDetails = details;
      _pinchFlushTimer ??= Timer(const Duration(milliseconds: 24), () {
        _pinchFlushTimer = null;
        final pending = _pendingPinchDetails;
        _pendingPinchDetails = null;
        if (pending == null || !_context.mounted) return;
        unawaited(
          handleGesture(() {
            _applyScaleUpdate(pending, input, fromTimer: true);
          }),
        );
      });
      return;
    }
    _cancelPendingPinch();
    _applyScaleUpdate(details, input, fromTimer: false);
  });

  void _applyScaleUpdate(
    ScaleUpdateDetails details,
    _PointerInputContext input, {
    required bool fromTimer,
  }) {
    final cubit = input.cubit;
    final settings = input.context.read<SettingsCubit>().state;
    final isTouchPinch = _isTouchScaleGesture && details.pointerCount >= 2;
    if (isTouchPinch) {
      _touchMovedSincePinchEmit.clear();
    }

    final panSensitivity = settings.panGestureSensitivity;
    final rotationDelta = details.rotation - _gestureRotation;
    _gestureRotation = details.rotation;

    final rawFocal = details.localFocalPoint;
    final Offset focal;
    if (isTouchPinch) {
      // 2-sample moving average cancels residual odd/even digitizer Y bounce
      // with only ~half a frame of latency while preserving exact camera math.
      final prevRaw = _prevRawPinchFocal;
      _prevRawPinchFocal = rawFocal;
      focal = prevRaw == null
          ? rawFocal
          : Offset((prevRaw.dx + rawFocal.dx) / 2, (prevRaw.dy + rawFocal.dy) / 2);
    } else {
      focal = rawFocal;
    }

    final prevFocal = isTouchPinch
        ? (_prevSmoothPinchFocal ?? _gestureFocalPoint)
        : _gestureFocalPoint;
    _prevSmoothPinchFocal = focal;
    _gestureFocalPoint = focal;
    final computedDelta = (_isTouchScaleGesture && prevFocal != null)
        ? focal - prevFocal
        : details.focalPointDelta;
    final maxTouchDelta = isTouchPinch ? 64.0 : 0.0;
    final rawDistance = computedDelta.distance;
    final isFocalJump =
        !computedDelta.isFinite ||
        (isTouchPinch && rawDistance > maxTouchDelta);
    final before = cubit.transformCubit.state;
    if (isTouchPinch) {
      final prevAfter = _lastPinchAfterTransform;
      if (prevAfter != null &&
          (prevAfter.position != before.position ||
              prevAfter.size != before.size ||
              prevAfter.rotation != before.rotation)) {
        logPinchEvent(
          'EXT_CHANGE #${_pinchUpdateCount + 1} '
          'expected=${prevAfter.position.dx.toStringAsFixed(1)},${prevAfter.position.dy.toStringAsFixed(1)} '
          'sz=${prevAfter.size.toStringAsFixed(3)} '
          'actual=${before.position.dx.toStringAsFixed(1)},${before.position.dy.toStringAsFixed(1)} '
          'sz=${before.size.toStringAsFixed(3)}',
          flush: true,
        );
      }
      if (prevAfter != null &&
          _lastPinchFocal != null &&
          before.rotation == 0 &&
          prevAfter.rotation == 0) {
        final prevDoc = prevAfter.localToGlobal(_lastPinchFocal!);
        final curDoc = before.localToGlobal(focal);
        final errY = (curDoc.dy - prevDoc.dy) * before.size;
        final errX = (curDoc.dx - prevDoc.dx) * before.size;
        if (errY.abs() > 16 || errX.abs() > 16) {
          logPinchEvent(
            'DOC_ERR #${_pinchUpdateCount + 1} '
            'errPx=${errX.toStringAsFixed(1)},${errY.toStringAsFixed(1)} '
            'prevF=${_lastPinchFocal!.dx.toStringAsFixed(1)},${_lastPinchFocal!.dy.toStringAsFixed(1)} '
            'curF=${focal.dx.toStringAsFixed(1)},${focal.dy.toStringAsFixed(1)} '
            'd=${computedDelta.dx.toStringAsFixed(1)},${computedDelta.dy.toStringAsFixed(1)}',
            flush: true,
          );
        }
      }
    }
    if (!isFocalJump) {
      TransformCubit.activePinchSource = 'scale_move';
      try {
        cubit.transformCubit.moveConstrained(
          cubit.transformCubit.state.localToGlobalDelta(-computedDelta) *
              panSensitivity,
          runtime: cubit,
          bloc: input.bloc,
          currentArea: input.state.currentArea,
        );
      } finally {
        TransformCubit.activePinchSource = 'other';
      }
    }
    if (settings.rotateOnGesture) {
      final delta = _isTouchScaleGesture
          ? _applyTouchRotationDeadzone(
              rotationDelta,
              settings.touchRotationDeadzone,
            )
          : rotationDelta;
      TransformCubit.activePinchSource = 'scale_rot';
      try {
        cubit.transformCubit.rotateConstrained(
          delta * settings.rotationGestureSensitivity,
          cursor: focal,
          runtime: cubit,
        );
      } finally {
        TransformCubit.activePinchSource = 'other';
      }
    }

    if (details.scale > 0 && _gestureScale > 0) {
      var scaleDelta = details.scale / _gestureScale;
      if (isTouchPinch) {
        scaleDelta = scaleDelta.clamp(0.75, 1.33);
      }
      TransformCubit.activePinchSource = 'scale_zoom';
      try {
        cubit.transformCubit.zoomConstrained(
          (scaleDelta - 1) * settings.zoomGestureSensitivity + 1,
          cursor: focal,
          runtime: cubit,
          currentArea: input.state.currentArea,
        );
      } finally {
        TransformCubit.activePinchSource = 'other';
      }
      _gestureScale = details.scale;
    }
    final after = cubit.transformCubit.state;
    if (isTouchPinch) {
      _lastPinchAfterTransform = after;
      _lastPinchFocal = focal;
      final screenShiftY = (after.position.dy - before.position.dy).abs() * after.size;
      final screenShiftX = (after.position.dx - before.position.dx).abs() * after.size;
      final scaleRatio = before.size > 0 ? after.size / before.size : 1.0;
      _pinchUpdateCount++;
      if (_pinchUpdateCount <= 8 ||
          isFocalJump ||
          screenShiftY > 12 ||
          screenShiftX > 12 ||
          (scaleRatio - 1).abs() > 0.08) {
        logPinchEvent(
          'CAM #$_pinchUpdateCount '
          'pos=${before.position.dx.toStringAsFixed(1)},${before.position.dy.toStringAsFixed(1)}'
          '->${after.position.dx.toStringAsFixed(1)},${after.position.dy.toStringAsFixed(1)} '
          'sz=${before.size.toStringAsFixed(3)}->${after.size.toStringAsFixed(3)} '
          'rot=${before.rotation.toStringAsFixed(3)}->${after.rotation.toStringAsFixed(3)} '
          'focal=${focal.dx.toStringAsFixed(1)},${focal.dy.toStringAsFixed(1)} '
          'd=${computedDelta.dx.toStringAsFixed(1)},${computedDelta.dy.toStringAsFixed(1)} '
          'raw=${rawFocal.dx.toStringAsFixed(1)},${rawFocal.dy.toStringAsFixed(1)} '
          'sc=${details.scale.toStringAsFixed(3)} '
          'tmr=$fromTimer '
          'jump=$isFocalJump',
        );
      }
    }
    _delayBakeUnlessSmooth(settings, input.delayBake);
  }

  Future<void> handleScaleEnd(
    ScaleEndDetails details,
    _PointerInputContext input,
  ) => handleGesture(() {
    final cubit = input.cubit;
    if (_ruler != null) {
      _resetRulerInteraction();
      _handlerHandlesScaleGesture = null;
      _gestureHandler = null;
      cubit.inputCubit.removeButtons();
      return;
    }

    final isNavigation = !_isHandlerGesture;
    if (isNavigation && details.pointerCount > 0) return;

    _cancelPendingPinch();
    _touchMovedSincePinchEmit.clear();
    _prevRawPinchFocal = null;
    _prevSmoothPinchFocal = null;
    if (TransformCubit.tracePinchTransform) {
      logPinchEvent(
        'END updates=$_pinchUpdateCount ptr=${details.pointerCount}',
        flush: true,
      );
      TransformCubit.tracePinchTransform = false;
      _lastPinchAfterTransform = null;
      _lastPinchFocal = null;
    }

    (_gestureHandler ?? input.getHandler()).onScaleEnd(
      details,
      input.getEventContext(),
    );
    _gestureHandler = null;
    if (isNavigation) {
      final settings = input.context.read<SettingsCubit>().state;
      final sensitivity = settings.panGestureSensitivity;
      cubit.rendererCubit.cancelDelayedBake();
      cubit.transformCubit.slideConstrained(
        cubit.transformCubit.state.localToGlobalDelta(
              details.velocity.pixelsPerSecond,
            ) *
            sensitivity,
        details.scaleVelocity * settings.zoomGestureSensitivity,
        runtime: cubit,
        currentArea: input.state.currentArea,
      );
      _delayBakeUnlessSmooth(settings, input.delayBake);
    }
    _resetRulerInteraction();
    cubit.inputCubit.removeButtons();
  });

  void handlePointerSignal(
    PointerSignalEvent event,
    _PointerInputContext input,
  ) {
    final activeTouchCount = _activePointers.values
        .where((kind) => kind == .touch)
        .length;
    if (event is PointerScrollEvent && _signalLogCount++ < 150) {
      logPinchEvent(
        'SIG kind=${event.kind.name} delta=${event.scrollDelta.dx.toStringAsFixed(1)},'
        '${event.scrollDelta.dy.toStringAsFixed(1)} sz=${event.size.toStringAsFixed(2)} '
        'touch=$activeTouchCount pinch=${TransformCubit.tracePinchTransform} '
        'pos=${event.localPosition.dx.toStringAsFixed(1)},${event.localPosition.dy.toStringAsFixed(1)}',
        flush: true,
      );
    }
    if (activeTouchCount >= 2 && event is PointerScrollEvent) {
      logPinchEvent(
        'BLOCKED_SIG kind=${event.kind.name} delta=${event.scrollDelta.dx.toStringAsFixed(1)},'
        '${event.scrollDelta.dy.toStringAsFixed(1)}',
        flush: true,
      );
      return;
    }
    if (input.state is! DocumentLoadSuccess || event is! PointerScrollEvent) {
      return;
    }

    final settings = input.context.read<SettingsCubit>().state;
    final sensitivity = settings.scrollPanSensitivity;
    final cubit = input.cubit;
    final scrollDelta = event.scrollDelta * sensitivity;
    final keyboard = HardwareKeyboard.instance;

    TransformCubit.activePinchSource = 'signal';
    try {
      if (!keyboard.isShiftPressed && keyboard.isControlPressed) {
        cubit.transformCubit.zoomConstrained(
          -(event.scrollDelta.dx + event.scrollDelta.dy / 2) *
                  settings.zoomGestureSensitivity /
                  100 +
              1,
          cursor: event.localPosition,
          runtime: cubit,
          currentArea: input.state.currentArea,
        );
      } else {
        final panDelta = keyboard.isShiftPressed
            ? Offset(scrollDelta.dy, scrollDelta.dx)
            : scrollDelta;
        cubit.transformCubit.moveConstrained(
          cubit.transformCubit.state.localToGlobalDelta(panDelta),
          runtime: cubit,
          bloc: input.bloc,
          currentArea: input.state.currentArea,
        );
        cubit.transformCubit.zoomConstrained(
          event.size * settings.zoomGestureSensitivity / -100 + 1,
          cursor: event.localPosition,
          runtime: cubit,
          currentArea: input.state.currentArea,
        );
      }
    } finally {
      TransformCubit.activePinchSource = 'other';
    }
    _delayBakeUnlessSmooth(settings, input.delayBake);
  }

  Future<void> _changeTemporaryTool(
    PointerDeviceKind kind,
    int buttons,
    _PointerInputContext input,
  ) async {
    final generation = _inputGeneration;
    final context = input.context;
    final cubit = input.cubit;
    final config = context.read<SettingsCubit>().state.inputConfiguration;
    cubit.toolCubit.resetDownHandler(input.bloc, cubit.rendererCubit);
    var mapping = config.getPointerMapping(kind, buttons);

    final pressedKeys = HardwareKeyboard.instance.logicalKeysPressed;
    int? holdShortcutKeyId;
    for (final shortcut in config.holdShortcuts) {
      if (pressedKeys.contains(LogicalKeyboardKey(shortcut.keyId))) {
        mapping = shortcut.mapping;
        holdShortcutKeyId = shortcut.keyId;
        break;
      }
    }
    _heldShortcutKeyId = holdShortcutKeyId;

    switch (mapping) {
      case InputMapping(preset: final preset?):
        final tool = await context.read<ButterflyFileSystem>().getToolPreset(
          preset,
        );
        if (!_isCurrentInput(generation) || tool == null) return;
        await cubit.toolCubit.changeTemporaryHandler(
          context,
          cubit,
          tool,
          temporaryState: TemporaryState.removeAfterClick,
        );
      case InputMapping(value: InputMapping.handToolValue):
        cubit.toolCubit.changeTemporaryHandlerMove(cubit.rendererCubit);
        return;
      case InputMapping(value: final index) when index >= 0:
        await cubit.toolCubit.changeTemporaryHandlerIndex(
          context,
          cubit,
          index,
          temporaryState: TemporaryState.removeAfterClick,
        );
      default:
        return;
    }
    if (!_isCurrentInput(generation)) return;
    if (holdShortcutKeyId != null &&
        !HardwareKeyboard.instance.logicalKeysPressed.contains(
          LogicalKeyboardKey(holdShortcutKeyId),
        ) &&
        (_heldShortcutKeyId == null ||
            _heldShortcutKeyId == holdShortcutKeyId)) {
      _releaseHoldShortcut();
    }
  }
}
