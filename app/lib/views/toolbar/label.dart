import 'dart:math';

import 'package:butterfly/dialogs/packs/color_pick.dart';
import 'package:butterfly/helpers/number.dart';
import 'package:butterfly/visualizer/element.dart';
import 'package:butterfly/visualizer/text.dart';
import 'package:butterfly_api/butterfly_api.dart';
import 'package:butterfly_api/butterfly_text.dart' as text;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:butterfly/src/generated/i18n/app_localizations.dart';
import 'package:material_leap/material_leap.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import '../../bloc/document_bloc.dart';
import '../../dialogs/packs/select.dart';
import '../../models/defaults.dart';
import '../../models/label.dart';
import '../../widgets/font_style_field.dart';
import 'view.dart';

class LabelToolbarView extends StatefulWidget implements PreferredSizeWidget {
  final LabelContext value;
  final ValueChanged<LabelContext> onChanged;

  const LabelToolbarView({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  State<LabelToolbarView> createState() => _LabelToolbarViewState();

  @override
  Size get preferredSize => kToolbarLarge;
}

class _LabelToolbarViewState extends State<LabelToolbarView> {
  static final _bulletLineRe = RegExp(r'^([ \t]*)([•\-*][ \t]+)');
  static final _numberLineRe = RegExp(r'^([ \t]*)(\d+\.[ \t]+)');

  final ScrollController _scrollController = .new();

  final TextEditingController _sizeController = .new(),
      _scaleController = TextEditingController();
  String? _lastScaleText, _lastSizeText;

  final GlobalKey _paragraphKey = .new(), _spanKey = GlobalKey();

  static int _lineStart(String s, int offset) {
    final clamped = offset.clamp(0, s.length);
    if (clamped == 0) return 0;
    final prev = s.lastIndexOf('\n', clamped - 1);
    return prev == -1 ? 0 : prev + 1;
  }

  static List<int> _selectedLineStarts(String s, TextSelection selection) {
    final start = _lineStart(s, selection.start);
    final rawEnd = selection.end.clamp(0, s.length);
    final end = rawEnd > start && rawEnd <= s.length && s[rawEnd - 1] == '\n'
        ? rawEnd - 1
        : rawEnd;
    final starts = <int>[start];
    var cursor = s.indexOf('\n', start);
    while (cursor != -1 && cursor < end) {
      starts.add(cursor + 1);
      cursor = s.indexOf('\n', cursor + 1);
    }
    return starts;
  }

  static String _lineFrom(String s, int start) {
    final nl = s.indexOf('\n', start);
    return s.substring(start, nl == -1 ? s.length : nl);
  }

  static bool _isSelectionWrapped(
    String s,
    TextSelection selection,
    String open,
    String close,
  ) {
    final start = selection.start.clamp(0, s.length);
    final end = selection.end.clamp(0, s.length);
    final inner = s.substring(start, end);
    if (inner.length >= open.length + close.length &&
        inner.startsWith(open) &&
        inner.endsWith(close)) {
      return true;
    }
    return start >= open.length &&
        end + close.length <= s.length &&
        s.substring(start - open.length, start) == open &&
        s.substring(end, end + close.length) == close;
  }

  void _toggleMarkdownWrap(MarkdownContext value, String open, String close) {
    final s = value.text;
    final element = value.element;
    if (s == null || element == null) return;
    final selection = value.selection;
    final start = selection.start.clamp(0, s.length);
    final end = selection.end.clamp(0, s.length);
    final inner = s.substring(start, end);

    String newText;
    TextSelection newSelection;
    if (inner.length >= open.length + close.length &&
        inner.startsWith(open) &&
        inner.endsWith(close)) {
      final unwrapped = inner.substring(
        open.length,
        inner.length - close.length,
      );
      newText = s.replaceRange(start, end, unwrapped);
      newSelection = TextSelection(
        baseOffset: start,
        extentOffset: start + unwrapped.length,
      );
    } else if (start >= open.length &&
        end + close.length <= s.length &&
        s.substring(start - open.length, start) == open &&
        s.substring(end, end + close.length) == close) {
      newText =
          s.substring(0, start - open.length) +
          inner +
          s.substring(end + close.length);
      newSelection = TextSelection(
        baseOffset: start - open.length,
        extentOffset: end - open.length,
      );
    } else {
      newText =
          s.substring(0, start) + open + inner + close + s.substring(end);
      newSelection = selection.isCollapsed
          ? TextSelection.collapsed(offset: start + open.length)
          : TextSelection(
              baseOffset: start,
              extentOffset: end + open.length + close.length,
              affinity: selection.affinity,
              isDirectional: selection.isDirectional,
            );
    }
    widget.onChanged(
      value.copyWith(
        element: element.copyWith(text: newText),
        selection: newSelection,
      ),
    );
  }

  void _toggleMarkdownList(MarkdownContext value, {required bool numbered}) {
    final s = value.text;
    final element = value.element;
    if (s == null || element == null) return;
    final starts = _selectedLineStarts(s, value.selection);
    final targetRe = numbered ? _numberLineRe : _bulletLineRe;
    final otherRe = numbered ? _bulletLineRe : _numberLineRe;
    final allEnabled = starts.every((ls) => targetRe.hasMatch(_lineFrom(s, ls)));

    var newText = s;
    var newStart = value.selection.start.clamp(0, s.length);
    var newEnd = value.selection.end.clamp(0, s.length);
    for (var i = starts.length - 1; i >= 0; i--) {
      final ls = starts[i];
      final line = _lineFrom(newText, ls);
      final existing = targetRe.firstMatch(line);
      final other = otherRe.firstMatch(line);
      if (allEnabled && existing != null) {
        final removeLen = existing.group(2)!.length;
        final removeAt = ls + existing.group(1)!.length;
        newText = newText.replaceRange(removeAt, removeAt + removeLen, '');
        if (removeAt < newStart) {
          newStart = max(removeAt, newStart - removeLen);
        }
        if (removeAt < newEnd) {
          newEnd = max(removeAt, newEnd - removeLen);
        }
      } else if (!allEnabled) {
        final prefix = numbered ? '${i + 1}. ' : '- ';
        if (existing != null) {
          final oldLen = existing.group(2)!.length;
          final at = ls + existing.group(1)!.length;
          newText = newText.replaceRange(at, at + oldLen, prefix);
          final delta = prefix.length - oldLen;
          if (at < newStart) newStart = max(at, newStart + delta);
          if (at < newEnd) newEnd = max(at, newEnd + delta);
        } else if (other != null) {
          final oldLen = other.group(2)!.length;
          final at = ls + other.group(1)!.length;
          newText = newText.replaceRange(at, at + oldLen, prefix);
          final delta = prefix.length - oldLen;
          if (at < newStart) newStart = max(at, newStart + delta);
          if (at < newEnd) newEnd = max(at, newEnd + delta);
        } else {
          newText = newText.replaceRange(ls, ls, prefix);
          if (ls <= newStart) newStart += prefix.length;
          if (ls <= newEnd) newEnd += prefix.length;
        }
      }
    }
    widget.onChanged(
      value.copyWith(
        element: element.copyWith(text: newText),
        selection: TextSelection(
          baseOffset: newStart.clamp(0, newText.length),
          extentOffset: newEnd.clamp(0, newText.length),
        ),
      ),
    );
  }

  void _toggleTextList(TextContext value, {required bool numbered}) {
    final s = value.text;
    final element = value.element;
    if (s == null || element == null) return;
    final starts = _selectedLineStarts(s, value.selection);
    final targetRe = numbered ? _numberLineRe : _bulletLineRe;
    final otherRe = numbered ? _bulletLineRe : _numberLineRe;
    final allEnabled = starts.every((ls) => targetRe.hasMatch(_lineFrom(s, ls)));

    var paragraph = element.area.paragraph;
    var currentText = s;
    var newStart = value.selection.start.clamp(0, s.length);
    var newEnd = value.selection.end.clamp(0, s.length);

    for (var i = starts.length - 1; i >= 0; i--) {
      final ls = starts[i];
      final line = _lineFrom(currentText, ls);
      final existing = targetRe.firstMatch(line);
      final other = otherRe.firstMatch(line);
      if (allEnabled && existing != null) {
        final removeLen = existing.group(2)!.length;
        final removeAt = ls + existing.group(1)!.length;
        paragraph = paragraph.remove(removeAt, removeLen);
        currentText = currentText.replaceRange(
          removeAt,
          removeAt + removeLen,
          '',
        );
        if (removeAt < newStart) {
          newStart = max(removeAt, newStart - removeLen);
        }
        if (removeAt < newEnd) {
          newEnd = max(removeAt, newEnd - removeLen);
        }
      } else if (!allEnabled) {
        final prefix = numbered ? '${i + 1}. ' : '• ';
        if (existing != null || other != null) {
          final m = existing ?? other!;
          final oldLen = m.group(2)!.length;
          final at = ls + m.group(1)!.length;
          final spanAt =
              paragraph.getSpan(at) ??
              (at > 0 ? paragraph.getSpan(at - 1) : null);
          paragraph = paragraph.replace(
            spanAt?.copyWith(text: prefix) ??
                text.InlineSpan.text(text: prefix),
            at,
            oldLen,
          );
          currentText = currentText.replaceRange(at, at + oldLen, prefix);
          final delta = prefix.length - oldLen;
          if (at < newStart) newStart = max(at, newStart + delta);
          if (at < newEnd) newEnd = max(at, newEnd + delta);
        } else {
          final spanAt =
              paragraph.getSpan(ls) ??
              (ls > 0 ? paragraph.getSpan(ls - 1) : null);
          paragraph = paragraph.replace(
            spanAt?.copyWith(text: prefix) ??
                text.InlineSpan.text(text: prefix),
            ls,
            0,
          );
          currentText = currentText.replaceRange(ls, ls, prefix);
          if (ls <= newStart) newStart += prefix.length;
          if (ls <= newEnd) newEnd += prefix.length;
        }
      }
    }
    widget.onChanged(
      value.copyWith(
        element: element.copyWith.area(paragraph: paragraph),
        selection: TextSelection(
          baseOffset: newStart.clamp(0, currentText.length),
          extentOffset: newEnd.clamp(0, currentText.length),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _sizeController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final markdownParagraphTools = <(PhosphorIconData, String, String)>[
      ...[
        PhosphorIconsLight.textHOne,
        PhosphorIconsLight.textHTwo,
        PhosphorIconsLight.textHThree,
        PhosphorIconsLight.textHFour,
        PhosphorIconsLight.textHFive,
        PhosphorIconsLight.textHSix,
      ].asMap().entries.map(
        (e) => (
          e.value,
          AppLocalizations.of(context).headline(e.key + 1),
          '#' * (e.key + 1),
        ),
      ),
      (PhosphorIconsLight.quotes, AppLocalizations.of(context).quote, '>'),
      (PhosphorIconsLight.codeBlock, AppLocalizations.of(context).code, '```'),
    ];
    final markdownSpanTools = <(PhosphorIconData, String, String, String)>[
      (PhosphorIconsLight.textB, AppLocalizations.of(context).bold, '**', '**'),
      (
        PhosphorIconsLight.textItalic,
        AppLocalizations.of(context).italic,
        '*',
        '*',
      ),
      (PhosphorIconsLight.textUnderline, 'Underline', '<u>', '</u>'),
      (
        PhosphorIconsLight.textStrikethrough,
        AppLocalizations.of(context).strikethrough,
        '~~',
        '~~',
      ),
      (PhosphorIconsLight.code, AppLocalizations.of(context).code, '`', '`'),
      (
        PhosphorIconsLight.mathOperations,
        AppLocalizations.of(context).math,
        '\$',
        '\$',
      ),
    ];
    final bloc = context.read<DocumentBloc>();
    final state = bloc.state;
    if (state is! DocumentLoadSuccess) return Container();
    final document = state.data;
    final value = widget.value;
    final paragraph =
        switch (value) {
          TextContext e => e.getDefinedProperty(document),
          _ => null,
        } ??
        const text.DefinedParagraphProperty();
    final property = switch (value) {
      TextContext e =>
        e.isParagraph()
            ? paragraph.span
            : e.getDefinedForcedSpanProperty(document),
      _ => null,
    };
    final named = value.getNamedStyleSheet(document);
    final styleSheet = named?.item;
    void updateStyleSheet(text.TextStyleSheet style) {
      final updated = NamedItem<text.TextStyleSheet>(
        name: named?.name ?? '',
        item: style,
      );
      final value = widget.value;
      final newValue = switch (value) {
        _ when value.element == null => value.copyWith(
          tool: value.tool.copyWith(styleSheet: updated),
        ),
        TextContext e => e.copyWith(
          element: e.element?.copyWith(styleSheet: updated),
        ),
        MarkdownContext e => e.copyWith(
          element: e.element?.copyWith(styleSheet: updated),
        ),
      };
      widget.onChanged(newValue);
    }

    final scaleText = (value.labelElement?.scale ?? value.tool.scale)
        .toString();
    final sizeText = property?.getSize(paragraph).toString() ?? '';
    if (_scaleController.text != scaleText && scaleText != _lastScaleText) {
      _scaleController.text = scaleText;
    }
    if (_sizeController.text != sizeText && sizeText != _lastSizeText) {
      _sizeController.text = sizeText;
    }
    _lastScaleText = scaleText;
    _lastSizeText = sizeText;
    var paragraphSelection = switch (value is TextContext
        ? value.getProperty()
        : null) {
      text.NamedParagraphProperty(:final name) => name,
      _ => null,
    };
    final paragraphSelections = [
      ...styleSheet?.paragraphProperties.keys ?? <String>[],
      '',
    ];
    final currentText = value.text ?? '';
    final activeLineStart = _lineStart(currentText, value.selection.baseOffset);
    final linePrefix = _lineFrom(currentText, activeLineStart);
    final selectedStarts = currentText.isEmpty
        ? const <int>[]
        : _selectedLineStarts(currentText, value.selection);
    final isBulleted =
        selectedStarts.isNotEmpty &&
        selectedStarts.every(
          (ls) => _bulletLineRe.hasMatch(_lineFrom(currentText, ls)),
        );
    final isNumbered =
        selectedStarts.isNotEmpty &&
        selectedStarts.every(
          (ls) => _numberLineRe.hasMatch(_lineFrom(currentText, ls)),
        );
    final mode = value.tool.mode;
    if (!paragraphSelections.contains(paragraphSelection)) {
      paragraphSelection = '';
    }

    var spanSelection = switch (value) {
      TextContext e => switch (e.getSpanProperty(document)) {
        text.NamedSpanProperty e => e.name,
        _ => '',
      },
      _ => null,
    };
    final spanSelections = [
      ...styleSheet?.spanProperties.keys ?? <String>[],
      '',
    ];
    if (!spanSelections.contains(spanSelection)) {
      spanSelection = '';
    }

    void updateSpan(
      text.DefinedSpanProperty Function(text.DefinedSpanProperty) update, {
      bool? paragraphMode,
    }) {
      final value = widget.value;
      if (value is! TextContext) return;
      final selection = value.selection;
      final element = value.element;
      if (paragraphMode ?? value.isParagraph()) {
        final currentParagraph = value.getDefinedProperty(document);
        final updated = currentParagraph.copyWith(
          span: update(currentParagraph.span),
        );
        widget.onChanged(
          value.copyWith(
            forcedProperty: element == null ? updated : value.forcedProperty,
            element: element?.copyWith.area.paragraph(property: updated),
            forcedSpanProperty: null,
          ),
        );
        return;
      }
      widget.onChanged(
        value.copyWith(
          element: selection.isCollapsed
              ? element
              : element?.copyWith.area(
                  paragraph: element.area.paragraph.mapSpans(
                    (span) => span.copyWith(
                      property: update(
                        styleSheet.resolveSpanProperty(span.property) ??
                            const text.DefinedSpanProperty(),
                      ),
                    ),
                    selection.start,
                    selection.end - selection.start,
                  ),
                ),
          forcedSpanProperty: update(
            value.getDefinedForcedSpanProperty(document),
          ),
        ),
      );
    }

    final fontParagraph =
        value is TextContext &&
        (value.forceParagraph ??
            (value.selection.isCollapsed && value.isParagraph()));
    final fontProperty = value is TextContext && !fontParagraph
        ? value.getDefinedForcedSpanProperty(document)
        : paragraph.span;
    final defaultFonts = styleSheet ?? const text.TextStyleSheet();
    final fontFamily = fontProperty.getFontFamily(
      paragraph,
      defaultFonts.fontFamily,
    );
    final fontFallback = fontProperty.getFontFamilyFallback(
      paragraph,
      defaultFonts.fontFamilyFallback,
    );

    void updateFont({String? family, List<String>? fallback}) {
      if (value.element == null) {
        updateStyleSheet(
          defaultFonts.copyWith(
            fontFamily: family ?? defaultFonts.fontFamily,
            fontFamilyFallback:
                fallback ??
                fontFallback.where((font) => font != family).toList(),
          ),
        );
        return;
      }
      updateSpan(
        (span) => span.copyWith(
          fontFamily: family ?? span.fontFamily,
          fontFamilyFallback:
              fallback ??
              span.fontFamilyFallback?.where((font) => font != family).toList(),
        ),
        paragraphMode: fontParagraph,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) => Scrollbar(
        controller: _scrollController,
        child: SingleChildScrollView(
          controller: _scrollController,
          scrollDirection: .horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: constraints.maxWidth,
              minHeight: constraints.maxHeight,
            ),
            child: Row(
              mainAxisAlignment: .spaceEvenly,
              crossAxisAlignment: .center,
              textDirection: .ltr,
              children: [
                // Primary formatting controls first for immediate discoverability.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0),
                  child: switch (value) {
                    TextContext value => Row(
                      children: [
                        Directionality(
                          textDirection: .ltr,
                          child: ToggleButtons(
                            isSelected: [
                              property!.getFontWeight(paragraph) !=
                                  text.kFontWeightNormal,
                              property.getItalic(paragraph),
                              property.getUnderline(paragraph),
                              property.getLineThrough(paragraph),
                            ],
                            children: [
                              Tooltip(
                                message: AppLocalizations.of(context).bold,
                                child: GestureDetector(
                                  child: const PhosphorIcon(
                                    PhosphorIconsLight.textB,
                                    textDirection: .ltr,
                                  ),
                                  onLongPressEnd: (details) {
                                    final RenderObject? overlay = Overlay.of(
                                      context,
                                    ).context.findRenderObject();
                                    final RenderBox referenceBox =
                                        context.findRenderObject() as RenderBox;
                                    var tapPosition = referenceBox
                                        .globalToLocal(details.globalPosition);
                                    showMenu(
                                      context: context,
                                      position: RelativeRect.fromRect(
                                        Rect.fromLTWH(
                                          tapPosition.dx,
                                          tapPosition.dy,
                                          30,
                                          30,
                                        ),
                                        Rect.fromLTWH(
                                          0,
                                          0,
                                          overlay!.paintBounds.size.width,
                                          overlay.paintBounds.size.height,
                                        ),
                                      ),
                                      initialValue:
                                          FontWeight.values[property
                                              .getFontWeight(paragraph)],
                                      items: List.generate(
                                        FontWeight.values.length,
                                        (index) {
                                          var text = ((index + 1) * 100)
                                              .toString();
                                          if (index == 3) {
                                            text = AppLocalizations.of(context)
                                                .normal;
                                          } else if (index == 6) {
                                            text = AppLocalizations.of(context)
                                                .bold;
                                          }
                                          return PopupMenuItem(
                                            value: FontWeight.values[index],
                                            child: Text(text),
                                            onTap: () {
                                              updateSpan(
                                                (value) => value.copyWith(
                                                  fontWeight: index,
                                                ),
                                              );
                                              Navigator.pop(context);
                                            },
                                          );
                                        },
                                      ),
                                    );
                                  },
                                ),
                              ),
                              Tooltip(
                                message: AppLocalizations.of(context).italic,
                                child: const PhosphorIcon(
                                  PhosphorIconsLight.textItalic,
                                  textDirection: .ltr,
                                ),
                              ),
                              const Tooltip(
                                message: 'Underline',
                                child: PhosphorIcon(
                                  PhosphorIconsLight.textUnderline,
                                  textDirection: .ltr,
                                ),
                              ),
                              Tooltip(
                                message: AppLocalizations.of(context)
                                    .strikethrough,
                                child: const PhosphorIcon(
                                  PhosphorIconsLight.textStrikethrough,
                                  textDirection: .ltr,
                                ),
                              ),
                            ],
                            onPressed: (current) => switch (current) {
                              0 => updateSpan(
                                (value) => value.copyWith(
                                  fontWeight:
                                      property.getFontWeight(paragraph) ==
                                          text.kFontWeightNormal
                                      ? text.kFontWeightBold
                                      : text.kFontWeightNormal,
                                ),
                              ),
                              1 => updateSpan(
                                (value) => value.copyWith(
                                  italic: !property.getItalic(paragraph),
                                ),
                              ),
                              2 => updateSpan(
                                (value) => value.copyWith(
                                  underline: !property.getUnderline(paragraph),
                                ),
                              ),
                              3 => updateSpan(
                                (value) => value.copyWith(
                                  lineThrough: !property.getLineThrough(
                                    paragraph,
                                  ),
                                ),
                              ),
                              _ => null,
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Directionality(
                          textDirection: .ltr,
                          child: ToggleButtons(
                            isSelected: [isBulleted, isNumbered],
                            onPressed: value.element == null
                                ? null
                                : (index) => _toggleTextList(
                                    value,
                                    numbered: index == 1,
                                  ),
                            children: const [
                              Tooltip(
                                message: 'Bullet list',
                                child: PhosphorIcon(
                                  PhosphorIconsLight.listBullets,
                                  textDirection: .ltr,
                                ),
                              ),
                              Tooltip(
                                message: 'Numbered list',
                                child: PhosphorIcon(
                                  PhosphorIconsLight.listNumbers,
                                  textDirection: .ltr,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        InkWell(
                          borderRadius: const BorderRadius.all(
                            Radius.circular(32),
                          ),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: property
                                  .getColor(
                                    paragraph,
                                    value.labelElement?.foreground ??
                                        value.tool.foreground,
                                  )
                                  .toColor(),
                              border: Border.all(
                                color: Theme.of(context).primaryColor,
                                width: 2,
                              ),
                              borderRadius: const BorderRadius.all(
                                Radius.circular(32),
                              ),
                            ),
                          ),
                          onTap: () async {
                            final result = await showDialog<SRGBColor>(
                              context: context,
                              builder: (_) => ColorPalettePickerDialog(
                                value: property.getColor(
                                  paragraph,
                                  value.labelElement?.foreground ??
                                      value.tool.foreground,
                                ),
                                bloc: context.read<DocumentBloc>(),
                              ),
                            );
                            if (result == null) return;
                            updateSpan(
                              (value) => value.copyWith(
                                color: result.withValues(
                                  a: widget.value.tool.foreground.a,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 72,
                          child: TextFormField(
                            decoration: InputDecoration(
                              labelText: AppLocalizations.of(context).size,
                              filled: true,
                              floatingLabelAlignment:
                                  FloatingLabelAlignment.center,
                              alignLabelWithHint: true,
                            ),
                            textAlign: .center,
                            keyboardType: TextInputType.number,
                            controller: _sizeController,
                            onFieldSubmitted: (current) {
                              updateSpan(
                                (value) => value.copyWith(
                                  size:
                                      parseDoubleInput(current) ??
                                      property.size,
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                    MarkdownContext value => Row(
                      children: [
                        ToggleButtons(
                          isSelected: markdownSpanTools
                              .map(
                                (e) =>
                                    value.element != null &&
                                    _isSelectionWrapped(
                                      currentText,
                                      value.selection,
                                      e.$3,
                                      e.$4,
                                    ),
                              )
                              .toList(),
                          onPressed: value.element == null
                              ? null
                              : (index) {
                                  final tool = markdownSpanTools[index];
                                  _toggleMarkdownWrap(value, tool.$3, tool.$4);
                                },
                          children: markdownSpanTools
                              .map(
                                (e) =>
                                    Tooltip(message: e.$2, child: Icon(e.$1)),
                              )
                              .toList(),
                        ),
                        const SizedBox(width: 8),
                        ToggleButtons(
                          isSelected: [isBulleted, isNumbered],
                          onPressed: value.element == null
                              ? null
                              : (index) => _toggleMarkdownList(
                                  value,
                                  numbered: index == 1,
                                ),
                          children: const [
                            Tooltip(
                              message: 'Bullet list',
                              child: PhosphorIcon(
                                PhosphorIconsLight.listBullets,
                                textDirection: .ltr,
                              ),
                            ),
                            Tooltip(
                              message: 'Numbered list',
                              child: PhosphorIcon(
                                PhosphorIconsLight.listNumbers,
                                textDirection: .ltr,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(width: 8),
                        ToggleButtons(
                          isSelected: markdownParagraphTools
                              .map((e) => linePrefix.startsWith('${e.$3} '))
                              .toList(),
                          onPressed: value.element == null
                              ? null
                              : (index) {
                                  final current = markdownParagraphTools[index];
                                  final prefix = current.$3;
                                  final text = value.text;
                                  if (text == null) return;
                                  final enabled = linePrefix.startsWith(
                                    '$prefix ',
                                  );
                                  final newText = enabled
                                      ? text.replaceRange(
                                          activeLineStart,
                                          activeLineStart + prefix.length + 1,
                                          '',
                                        )
                                      : text.replaceRange(
                                          activeLineStart,
                                          activeLineStart,
                                          '$prefix ',
                                        );
                                  final delta =
                                      (prefix.length + 1) * (enabled ? -1 : 1);
                                  final newSelection =
                                      (value.selection.start + delta).clamp(
                                        0,
                                        newText.length,
                                      );
                                  widget.onChanged(
                                    value.copyWith(
                                      element: value.element?.copyWith(
                                        text: newText,
                                      ),
                                      selection: .collapsed(
                                        offset: newSelection,
                                      ),
                                    ),
                                  );
                                },
                          children: markdownParagraphTools
                              .map(
                                (e) =>
                                    Tooltip(message: e.$2, child: Icon(e.$1)),
                              )
                              .toList(),
                        ),
                      ],
                    ),
                  },
                ),
                const SizedBox(height: 36, child: VerticalDivider()),
                if (value is TextContext) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.0),
                    child: Row(
                      children: [
                        Directionality(
                          textDirection: .ltr,
                          child: ToggleButtons(
                            isSelected: text.HorizontalAlignment.values
                                .map((e) => e == paragraph.alignment)
                                .toList(),
                            children: const [
                              PhosphorIconsLight.textAlignLeft,
                              PhosphorIconsLight.textAlignCenter,
                              PhosphorIconsLight.textAlignRight,
                              PhosphorIconsLight.textAlignJustify,
                            ].map((e) => PhosphorIcon(e)).toList(),
                            onPressed: (current) {
                              final newParagraph = paragraph.copyWith(
                                alignment:
                                    text.HorizontalAlignment.values[current],
                              );
                              widget.onChanged(
                                value.copyWith(
                                  forcedProperty: newParagraph,
                                  element: value.element?.copyWith.area
                                      .paragraph(property: newParagraph),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        FontStyleField(
                          fontFamily: fontFamily,
                          fontFamilyFallback: fontFallback
                              .where((font) => font != fontFamily)
                              .toList(),
                          onFontFamilyChanged: (font) =>
                              updateFont(family: font),
                          onFontFamilyFallbackChanged: (fallback) =>
                              updateFont(fallback: fallback),
                          compact: true,
                        ),
                      ],
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const PhosphorIcon(PhosphorIconsLight.package),
                        tooltip: AppLocalizations.of(context).selectAsset,
                        onPressed: () async {
                          final bloc = context.read<DocumentBloc>();
                          final result =
                              await showDialog<PackItem<text.TextStyleSheet>>(
                                context: context,
                                builder: (context) => BlocProvider.value(
                                  value: bloc,
                                  child: SelectPackAssetDialog(
                                    selectedItem: named,
                                    getItems: (pack) => pack.getNamedStyles(),
                                  ),
                                ),
                              );
                          if (result == null) return;
                          if (value.element == null) {
                            widget.onChanged(
                              value.copyWith(
                                tool: value.tool.copyWith(
                                  styleSheet: result.toNamed(),
                                ),
                              ),
                            );
                            return;
                          }
                          final resultNamed = result.toNamed();
                          var newValue = value.copyWith(
                            tool: value.tool.copyWith(styleSheet: resultNamed),
                          );
                          newValue = switch (value) {
                            TextContext e => e.copyWith(
                              element: e.element?.copyWith(
                                styleSheet: resultNamed,
                              ),
                            ),
                            MarkdownContext e => e.copyWith(
                              element: e.element?.copyWith(
                                styleSheet: resultNamed,
                              ),
                            ),
                          };
                          widget.onChanged(newValue);
                        },
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        icon: const PhosphorIcon(
                          PhosphorIconsLight.magnifyingGlass,
                        ),
                        selectedIcon: const PhosphorIcon(
                          PhosphorIconsFill.magnifyingGlass,
                        ),
                        isSelected: value.tool.zoomDependent,
                        tooltip: AppLocalizations.of(context).zoomDependent,
                        onPressed: () => widget.onChanged(
                          value.copyWith(
                            tool: value.tool.copyWith(
                              zoomDependent: !widget.value.tool.zoomDependent,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      MenuAnchor(
                        menuChildren: LabelMode.values
                            .map(
                              (e) => MenuItemButton(
                                leadingIcon: Icon(e.icon()),
                                child: Text(e.getLocalizedName(context)),
                                onPressed: () =>
                                    widget.onChanged(value.toMode(e)),
                              ),
                            )
                            .toList(),
                        builder: defaultMenuButton(
                          icon: PhosphorIcon(mode.icon()),
                          tooltip: AppLocalizations.of(context).chooseLabelMode,
                        ),
                      ),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 100,
                        child: TextFormField(
                          decoration: InputDecoration(
                            labelText: AppLocalizations.of(context).scale,
                            filled: true,
                            floatingLabelAlignment:
                                FloatingLabelAlignment.center,
                            alignLabelWithHint: true,
                          ),
                          textAlign: .center,
                          keyboardType: TextInputType.number,
                          controller: _scaleController,
                          onFieldSubmitted: (current) {
                            final newScale = parseDoubleInput(current);
                            if (newScale == null) return;
                            final element = value.element;
                            if (element == null) {
                              widget.onChanged(
                                value.copyWith(
                                  tool: value.tool.copyWith(scale: newScale),
                                ),
                              );
                              return;
                            }
                            widget.onChanged(switch (value) {
                              TextContext e => e.copyWith(
                                element: e.element!.copyWith(scale: newScale),
                              ),
                              MarkdownContext e => e.copyWith(
                                element: e.element!.copyWith(scale: newScale),
                              ),
                            });
                          },
                        ),
                      ),
                      if (value is TextContext) ...[
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const PhosphorIcon(
                            PhosphorIconsLight.article,
                            textDirection: .ltr,
                          ),
                          selectedIcon: const PhosphorIcon(
                            PhosphorIconsFill.article,
                            textDirection: .ltr,
                          ),
                          tooltip: AppLocalizations.of(context).paragraph,
                          isSelected: value.isParagraph(),
                          onPressed: value.area == null
                              ? null
                              : () => widget.onChanged(
                                  value.copyWith(
                                    forceParagraph: !value.isParagraph(),
                                  ),
                                ),
                        ),
                        const SizedBox(width: 8),
                        value.isParagraph()
                            ? DropdownMenu<String>(
                                key: _paragraphKey,
                                dropdownMenuEntries: paragraphSelections.map((
                                  e,
                                ) {
                                  final isSpecial =
                                      DocumentDefaults.getParagraphTranslations(
                                        context,
                                      ).containsKey(e);
                                  return DropdownMenuEntry<String>(
                                    value: e,
                                    label: DocumentDefaults.translateParagraph(
                                      e,
                                      context,
                                    ),
                                    style: isSpecial
                                        ? ButtonStyle(
                                            foregroundColor:
                                                WidgetStateProperty.all(
                                                  Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                ),
                                          )
                                        : null,
                                  );
                                }).toList(),
                                initialSelection: paragraphSelection,
                                onSelected: (name) {
                                  if (name == null) return;
                                  widget.onChanged(
                                    value.copyWith(
                                      forcedProperty:
                                          text.ParagraphProperty.named(name),
                                      element: value.element?.copyWith(
                                        area: value.element!.area.copyWith(
                                          paragraph: value
                                              .element!
                                              .area
                                              .paragraph
                                              .copyWith(
                                                property:
                                                    text.ParagraphProperty.named(
                                                      name,
                                                    ),
                                              ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                                label: Text(AppLocalizations.of(context).style),
                                trailingIcon: value.modified(document)
                                    ? const PhosphorIcon(
                                        PhosphorIconsLight.star,
                                      )
                                    : null,
                              )
                            : DropdownMenu<String>(
                                key: _spanKey,
                                dropdownMenuEntries: spanSelections.map((e) {
                                  final isSpecial =
                                      DocumentDefaults.getSpanTranslations(
                                        context,
                                      ).containsKey(e);
                                  return DropdownMenuEntry<String>(
                                    value: e,
                                    label: DocumentDefaults.translateBlock(
                                      e,
                                      context,
                                    ),
                                    style: isSpecial
                                        ? ButtonStyle(
                                            foregroundColor:
                                                WidgetStateProperty.all(
                                                  Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                ),
                                          )
                                        : null,
                                  );
                                }).toList(),
                                initialSelection: spanSelection,
                                onSelected: (name) {
                                  if (name == null) return;
                                  widget.onChanged(
                                    value.copyWith(
                                      forcedSpanProperty:
                                          text.SpanProperty.named(name),
                                      element: value.element?.copyWith.area(
                                        paragraph: value.element!.area.paragraph
                                            .applyStyle(
                                              text.SpanProperty.named(name),
                                              value.selection.start,
                                              value.selection.end -
                                                  value.selection.start,
                                            ),
                                      ),
                                    ),
                                  );
                                },
                                label: Text(AppLocalizations.of(context).style),
                                trailingIcon: value.modified(document)
                                    ? const PhosphorIcon(
                                        PhosphorIconsLight.star,
                                      )
                                    : null,
                              ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const PhosphorIcon(PhosphorIconsLight.eraser),
                          selectedIcon: const PhosphorIcon(
                            PhosphorIconsFill.eraser,
                          ),
                          tooltip: AppLocalizations.of(context).clearStyle,
                          isSelected: value.isParagraph()
                              ? switch (value.getProperty()) {
                                  text.UndefinedParagraphProperty _ => true,
                                  _ => false,
                                }
                              : switch (value.paragraph
                                    ?.getSpan(value.selection.start)
                                    ?.property) {
                                  text.UndefinedSpanProperty _ => true,
                                  _ => false,
                                },
                          onPressed: () async {
                            if (value.isParagraph()) {
                              widget.onChanged(
                                value.copyWith(
                                  forcedProperty: null,
                                  element: value.element?.copyWith.area.paragraph(
                                    property:
                                        const text.ParagraphProperty.undefined(),
                                  ),
                                ),
                              );
                            } else {
                              widget.onChanged(
                                value.copyWith(
                                  forcedSpanProperty: null,
                                  element: value.element?.copyWith.area(
                                    paragraph: value.element!.area.paragraph
                                        .applyStyle(
                                          const text.SpanProperty.undefined(),
                                          value.selection.start,
                                          value.selection.end -
                                              value.selection.start,
                                        ),
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                        _buildMathWidget(context, value),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMathWidget(BuildContext context, TextContext value) {
    final isMath = value.isMathSelection();
    return IconButton(
      icon: const PhosphorIcon(PhosphorIconsLight.mathOperations),
      selectedIcon: const PhosphorIcon(PhosphorIconsFill.mathOperations),
      tooltip: AppLocalizations.of(context).math,
      isSelected: isMath,
      onPressed: () async {
        final selection = value.selection;
        final element = value.element;
        if (element == null) return;
        // Get selection text
        var content = element.text.substring(selection.start, selection.end);
        var newSelection = selection;
        if (content.isEmpty && !isMath) {
          content = ' ';
          newSelection = TextSelection(
            baseOffset: selection.start,
            extentOffset: selection.start + 1,
          );
        }
        // Create new span
        final newSpan = isMath
            ? text.TextSpan(text: content)
            : text.MathTextSpan(text: content);
        // Replace spans in paragraph
        var paragraph = element.area.paragraph.replace(
          newSpan,
          selection.start,
          selection.end - selection.start,
        );
        widget.onChanged(
          value.copyWith(
            element: element.copyWith.area(paragraph: paragraph),
            selection: newSelection,
          ),
        );
      },
    );
  }
}
