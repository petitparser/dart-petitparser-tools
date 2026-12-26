import 'dart:math' as math;

import 'package:petitparser/petitparser.dart';

import 'opaque_parser.dart';
import 'parser_origin_map.dart';
import 'rule_analysis.dart';
import 'symbolic_evaluator.dart';

/// Rendered Railroad SVG together with its intrinsic dimensions and clickable
/// `data-origin-id` -> [AstSpan] lookup table.
final class RailroadSvgResult {
  /// Creates a [RailroadSvgResult].
  const RailroadSvgResult({
    required this.svg,
    required this.width,
    required this.height,
    required this.originSpans,
  });

  /// Self-contained theme-aware SVG markup.
  final String svg;

  /// Intrinsic diagram width in pixels.
  final double width;

  /// Intrinsic diagram height in pixels.
  final double height;

  /// Map from SVG `data-origin-id` attributes to Dart [AstSpan]s.
  final Map<String, AstSpan> originSpans;
}

/// Direct-from-[Parser] theme-aware Railroad Diagram SVG renderer.
///
/// Walks the symbolically evaluated (or optimized) [Parser] graph directly
/// without any intermediate PEG IR, stopping at evaluator-owned parser
/// boundary wrappers (`origins.ruleWrappers`) checked by exact object identity.
///
/// Every visual color is declared via CSS custom properties (`--pp-*`) with
/// light-mode fallbacks inside `<style>` — zero inline hex color attributes are
/// emitted anywhere in the SVG markup.
abstract final class RailroadSvgRenderer {
  static const double _arc = 10.0;
  static const double _hGap = 14.0;
  static const double _vGap = 12.0;
  static const double _boxHeight = 28.0;
  static const double _charWidth = 7.4;
  static const double _boxPadX = 12.0;
  static const double _padding = 14.0;
  static const double _startEndRadius = 4.0;
  static const double _startEndGap = 12.0;

  /// Shared CSS stylesheet for Railroad SVGs (theme-aware via `--pp-*` custom
  /// properties with light-mode fallbacks; VS Code Webviews map `--vscode-*`
  /// onto `--pp-*`).
  static const String sharedStyles = '''
.pp-rr-svg {
  font-family: var(--pp-font-mono, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace);
  font-size: 12px;
  user-select: none;
}
.pp-rr-track {
  fill: none;
  stroke: var(--pp-track, #475569);
  stroke-width: 1.75;
  stroke-linecap: round;
  stroke-linejoin: round;
}
.pp-rr-endpoint {
  fill: var(--pp-endpoint, #003962);
  stroke: var(--pp-endpoint, #003962);
  stroke-width: 1.5;
}
.pp-rr-term-box {
  fill: var(--pp-term-bg, #e6f2fa);
  stroke: var(--pp-term-border, #0284c7);
  stroke-width: 1.5;
  cursor: pointer;
}
.pp-rr-term-text {
  fill: var(--pp-term-fg, #0c4a6e);
  font-weight: 600;
  text-anchor: middle;
  dominant-baseline: central;
  pointer-events: none;
}
.pp-rr-nonterm-box {
  fill: var(--pp-nonterm-bg, #f1f5f9);
  stroke: var(--pp-nonterm-border, #334155);
  stroke-width: 1.5;
  cursor: pointer;
}
.pp-rr-nonterm-text {
  fill: var(--pp-nonterm-fg, #0f172a);
  font-weight: 500;
  text-anchor: middle;
  dominant-baseline: central;
  pointer-events: none;
}
.pp-rr-opaque-box {
  fill: var(--pp-opaque-bg, #fef3c7);
  stroke: var(--pp-opaque-border, #d97706);
  stroke-width: 1.5;
  stroke-dasharray: 4 3;
  cursor: pointer;
}
.pp-rr-opaque-text {
  fill: var(--pp-opaque-fg, #92400e);
  font-style: italic;
  text-anchor: middle;
  dominant-baseline: central;
  pointer-events: none;
}
.pp-rr-skip-box {
  fill: var(--pp-skip-bg, #f8fafc);
  stroke: var(--pp-skip-border, #94a3b8);
  stroke-width: 1.25;
  stroke-dasharray: 3 2;
}
.pp-rr-lookahead-frame {
  fill: var(--pp-lookahead-bg, rgba(148, 163, 184, 0.08));
  stroke: var(--pp-lookahead-border, #64748b);
  stroke-width: 1.25;
  stroke-dasharray: 4 3;
}
.pp-rr-badge-text {
  fill: var(--pp-muted-fg, #64748b);
  font-size: 10px;
  font-weight: 600;
  text-anchor: middle;
  dominant-baseline: central;
  pointer-events: none;
}
.pp-rr-rule-title {
  fill: var(--pp-heading-fg, #0f172a);
  font-size: 13px;
  font-weight: 700;
  cursor: pointer;
}
.pp-rr-empty-text {
  fill: var(--pp-muted-fg, #64748b);
  font-style: italic;
}
''';

  /// Renders a single parser rule [ruleKey] from [grammar] as a standalone
  /// Railroad SVG.
  static RailroadSvgResult renderRule(
    EvaluatedGrammar grammar,
    RuleKey ruleKey, {
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) {
    final wrapper = grammar.rules[ruleKey];
    if (wrapper == null) {
      return _emptySvg(
        "Parser '${ruleKey.name}' not found",
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
    }
    return renderParser(
      _unwrapBody(wrapper),
      origins: grammar.origins,
      rootRuleKey: ruleKey,
      includeStyles: includeStyles,
      idPrefix: idPrefix,
    );
  }

  /// Renders any standalone or rule-body [Parser] directly as a Railroad SVG.
  static RailroadSvgResult renderParser(
    Parser<Object?> parser, {
    ParserOriginMap? origins,
    RuleKey? rootRuleKey,
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) {
    final ctx = _RenderContext(
      origins: origins ?? ParserOriginMap(),
      idPrefix: idPrefix,
      rootRuleKey: rootRuleKey,
    );
    final body = ctx.layout(parser, Set<Parser<dynamic>>.identity());

    final contentWidth = (_startEndRadius * 2 + _startEndGap) * 2 + body.width;
    final totalWidth = math.max(120.0, contentWidth + _padding * 2);
    final totalHeight = math.max(48.0, body.height + _padding * 2);

    final originX = _padding + _startEndRadius * 2 + _startEndGap;
    final originY = _padding;
    final trackY = originY + body.entryY;

    final buf = StringBuffer()
      ..writeln(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'class="pp-rr-svg" '
        'data-vb-w="${_fmt(totalWidth)}" '
        'data-vb-h="${_fmt(totalHeight)}" '
        'viewBox="0 0 ${_fmt(totalWidth)} ${_fmt(totalHeight)}" '
        'width="${_fmt(totalWidth)}" '
        'height="${_fmt(totalHeight)}">',
      );
    if (includeStyles) {
      buf
        ..writeln('<style>')
        ..write(sharedStyles)
        ..writeln('</style>');
    }

    // Start circle + entry rail.
    final startCx = _padding + _startEndRadius;
    final endCx = originX + body.width + _startEndGap + _startEndRadius;
    buf
      ..writeln(
        '<circle class="pp-rr-endpoint" cx="${_fmt(startCx)}" '
        'cy="${_fmt(trackY)}" r="${_fmt(_startEndRadius)}"/>',
      )
      ..writeln(
        '<path class="pp-rr-track" '
        'd="M${_fmt(startCx + _startEndRadius)} ${_fmt(trackY)} '
        'H${_fmt(originX)}"/>',
      );

    body.draw(buf, originX, originY);

    // Exit rail + end double-circle.
    buf
      ..writeln(
        '<path class="pp-rr-track" '
        'd="M${_fmt(originX + body.width)} ${_fmt(trackY)} '
        'H${_fmt(endCx - _startEndRadius)}"/>',
      )
      ..writeln(
        '<circle class="pp-rr-endpoint" cx="${_fmt(endCx)}" '
        'cy="${_fmt(trackY)}" r="${_fmt(_startEndRadius)}"/>',
      )
      ..writeln('</svg>');

    return RailroadSvgResult(
      svg: buf.toString(),
      width: totalWidth,
      height: totalHeight,
      originSpans: Map.unmodifiable(ctx.originSpans),
    );
  }

  /// Returns standalone parsers in [evaluation] excluding entries already
  /// promoted into an implicit grammar, deduplicated by `(filePath, offset)`.
  static List<EvaluatedStandaloneParser> visibleStandaloneParsers(
    SymbolicEvaluationResult evaluation,
  ) {
    final seenKeys = <(String, int)>{};
    for (final grammar in evaluation.grammars) {
      if (!grammar.isImplicit) continue;
      for (final key in grammar.rules.keys) {
        final span = grammar.origins.ruleDefinitions[key];
        if (span != null) {
          seenKeys.add((span.filePath, span.offset));
        }
      }
    }

    final visible = <EvaluatedStandaloneParser>[];
    for (final standalone in evaluation.standaloneParsers) {
      if (!seenKeys.add((standalone.filePath, standalone.origin.offset))) {
        continue;
      }
      visible.add(standalone);
    }
    return visible;
  }

  /// Renders all parsers in [grammar] stacked vertically inside a single
  /// SVG with one deduplicated `<style>` block.
  static RailroadSvgResult renderGrammar(
    EvaluatedGrammar grammar, {
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) {
    final orderedKeys = _orderedRuleKeys(grammar);
    final sections = [
      for (final key in orderedKeys)
        _RailroadSection(
          title: key.name,
          parser: _unwrapBody(grammar.rules[key]!),
          titleSpan: grammar.origins.ruleDefinitions[key],
          ruleName: key.name,
        ),
    ];
    return _renderSections(
      sections,
      origins: grammar.origins,
      includeStyles: includeStyles,
      idPrefix: idPrefix,
      emptyMessage: "No parsers in '${grammar.name}'",
    );
  }

  /// Renders all parsers across all grammars and visible standalone parsers in
  /// [evaluation] stacked vertically inside a single SVG with one deduplicated
  /// `<style>` block.
  ///
  /// When [evaluation] contains a single non-empty grammar and no visible
  /// standalone parsers, titles stay unqualified (matching [renderGrammar]).
  /// Otherwise, grammar rule titles are qualified (`Grammar.rule`) and carry
  /// `data-grammar` alongside `data-rule`, while standalone titles carry
  /// `data-origin-id` pointing directly to their declaration span.
  static RailroadSvgResult renderEvaluation(
    SymbolicEvaluationResult evaluation, {
    bool includeStyles = true,
    String idPrefix = 'pp-rr',
  }) {
    final standalones = visibleStandaloneParsers(evaluation);
    final nonEmptyGrammars = [
      for (final grammar in evaluation.grammars)
        if (grammar.rules.isNotEmpty) grammar,
    ];
    final qualifyGrammars =
        nonEmptyGrammars.length > 1 ||
        (nonEmptyGrammars.isNotEmpty && standalones.isNotEmpty);

    final sections = <_RailroadSection>[];
    for (final grammar in nonEmptyGrammars) {
      for (final key in _orderedRuleKeys(grammar)) {
        sections.add(
          _RailroadSection(
            title: qualifyGrammars ? '${grammar.name}.${key.name}' : key.name,
            parser: _unwrapBody(grammar.rules[key]!),
            titleSpan: grammar.origins.ruleDefinitions[key],
            grammarName: qualifyGrammars ? grammar.name : null,
            ruleName: key.name,
          ),
        );
      }
    }
    for (final standalone in standalones) {
      final title = standalone.enclosingName != null
          ? '${standalone.enclosingName}.${standalone.name}'
          : standalone.name;
      sections.add(
        _RailroadSection(
          title: title,
          parser: standalone.parser,
          titleSpan: standalone.origin,
          standaloneName: title,
        ),
      );
    }

    return _renderSections(
      sections,
      origins: evaluation.origins,
      includeStyles: includeStyles,
      idPrefix: idPrefix,
      emptyMessage: 'No parsers in file',
    );
  }

  static List<RuleKey> _orderedRuleKeys(EvaluatedGrammar grammar) => [
    if (grammar.startRuleKey != null &&
        grammar.rules.containsKey(grammar.startRuleKey))
      grammar.startRuleKey!,
    for (final key in grammar.rules.keys)
      if (key != grammar.startRuleKey) key,
  ];

  static RailroadSvgResult _renderSections(
    List<_RailroadSection> sections, {
    required ParserOriginMap origins,
    required bool includeStyles,
    required String idPrefix,
    required String emptyMessage,
  }) {
    if (sections.isEmpty) {
      return _emptySvg(
        emptyMessage,
        includeStyles: includeStyles,
        idPrefix: idPrefix,
      );
    }

    final ctx = _RenderContext(origins: origins, idPrefix: idPrefix);
    final laidOut = <(_RailroadSection, _Box)>[];
    var maxWidth = 160.0;
    var cursorY = _padding;
    const titleHeight = 20.0;
    const ruleGap = 20.0;

    for (final section in sections) {
      final box = ctx.layout(section.parser, Set<Parser<dynamic>>.identity());
      laidOut.add((section, box));
      final diagramRowW =
          _padding * 2 + (_startEndRadius * 2 + _startEndGap) * 2 + box.width;
      final titleRowW = _padding * 2 + section.title.length * _charWidth;
      final rowW = math.max(diagramRowW, titleRowW);
      if (rowW > maxWidth) maxWidth = rowW;
      cursorY += titleHeight + box.height + ruleGap;
    }

    final totalHeight = math.max(64.0, cursorY - ruleGap + _padding);
    final buf = StringBuffer()
      ..writeln(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'class="pp-rr-svg" '
        'data-vb-w="${_fmt(maxWidth)}" '
        'data-vb-h="${_fmt(totalHeight)}" '
        'viewBox="0 0 ${_fmt(maxWidth)} ${_fmt(totalHeight)}" '
        'width="${_fmt(maxWidth)}" '
        'height="${_fmt(totalHeight)}">',
      );
    if (includeStyles) {
      buf
        ..writeln('<style>')
        ..write(sharedStyles)
        ..writeln('</style>');
    }

    var y = _padding;
    final originX = _padding + _startEndRadius * 2 + _startEndGap;
    final startCx = _padding + _startEndRadius;

    for (final (section, box) in laidOut) {
      final titleOriginAttr = ctx.originAttr(section.titleSpan);
      final grammarAttr = section.grammarName != null
          ? ' data-grammar="${_esc(section.grammarName!)}"'
          : '';
      final ruleAttr = section.ruleName != null
          ? ' data-rule="${_esc(section.ruleName!)}"'
          : '';
      final standaloneAttr = section.standaloneName != null
          ? ' data-standalone="${_esc(section.standaloneName!)}"'
          : '';
      buf.writeln(
        '<g class="pp-rr-rule-section"$grammarAttr$ruleAttr$standaloneAttr>',
      );
      buf.writeln(
        '<text class="pp-rr-rule-title"$grammarAttr$ruleAttr$titleOriginAttr '
        'x="${_fmt(_padding)}" y="${_fmt(y + 13)}">${_esc(section.title)}</text>',
      );
      final bodyY = y + titleHeight;
      final trackY = bodyY + box.entryY;
      final endCx = originX + box.width + _startEndGap + _startEndRadius;
      buf
        ..writeln(
          '<circle class="pp-rr-endpoint" cx="${_fmt(startCx)}" '
          'cy="${_fmt(trackY)}" r="${_fmt(_startEndRadius)}"/>',
        )
        ..writeln(
          '<path class="pp-rr-track" '
          'd="M${_fmt(startCx + _startEndRadius)} ${_fmt(trackY)} '
          'H${_fmt(originX)}"/>',
        );
      box.draw(buf, originX, bodyY);
      buf
        ..writeln(
          '<path class="pp-rr-track" '
          'd="M${_fmt(originX + box.width)} ${_fmt(trackY)} '
          'H${_fmt(endCx - _startEndRadius)}"/>',
        )
        ..writeln(
          '<circle class="pp-rr-endpoint" cx="${_fmt(endCx)}" '
          'cy="${_fmt(trackY)}" r="${_fmt(_startEndRadius)}"/>',
        )
        ..writeln('</g>');
      y = bodyY + box.height + ruleGap;
    }

    buf.writeln('</svg>');
    return RailroadSvgResult(
      svg: buf.toString(),
      width: maxWidth,
      height: totalHeight,
      originSpans: Map.unmodifiable(ctx.originSpans),
    );
  }

  static RailroadSvgResult _emptySvg(
    String message, {
    required bool includeStyles,
    required String idPrefix,
  }) {
    const width = 260.0;
    const height = 48.0;
    final buf = StringBuffer()
      ..writeln(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'class="pp-rr-svg" '
        'data-vb-w="${_fmt(width)}" '
        'data-vb-h="${_fmt(height)}" '
        'viewBox="0 0 ${_fmt(width)} ${_fmt(height)}" '
        'width="${_fmt(width)}" '
        'height="${_fmt(height)}">',
      );
    if (includeStyles) {
      buf
        ..writeln('<style>')
        ..write(sharedStyles)
        ..writeln('</style>');
    }
    buf
      ..writeln(
        '<text class="pp-rr-empty-text" x="14" y="28">${_esc(message)}</text>',
      )
      ..writeln('</svg>');
    return RailroadSvgResult(
      svg: buf.toString(),
      width: width,
      height: height,
      originSpans: const {},
    );
  }

  static Parser<dynamic> _unwrapBody(LabeledParser<dynamic> wrapper) =>
      wrapper is LabelParser ? wrapper.delegate : wrapper.children.first;

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static String _esc(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

final class _RailroadSection {
  const _RailroadSection({
    required this.title,
    required this.parser,
    required this.titleSpan,
    this.grammarName,
    this.ruleName,
    this.standaloneName,
  });

  final String title;
  final Parser<dynamic> parser;
  final AstSpan? titleSpan;
  final String? grammarName;
  final String? ruleName;
  final String? standaloneName;
}

final class _Box {
  const _Box({
    required this.width,
    required this.height,
    required this.entryY,
    required this.draw,
  });

  final double width;
  final double height;
  final double entryY;
  final void Function(StringBuffer buf, double x, double y) draw;
}

final class _RenderContext {
  _RenderContext({
    required this.origins,
    required this.idPrefix,
    this.rootRuleKey,
  });

  final ParserOriginMap origins;
  final String idPrefix;
  final RuleKey? rootRuleKey;

  final Map<String, AstSpan> originSpans = {};
  int _nextOriginId = 0;

  String originAttr(AstSpan? span) {
    if (span == null) return '';
    final id = '$idPrefix-o${_nextOriginId++}';
    originSpans[id] = span;
    return ' data-origin-id="${RailroadSvgRenderer._esc(id)}"';
  }

  _Box layout(
    Parser<dynamic> parser,
    Set<Parser<dynamic>> active, {
    AstSpan? edgeSpan,
  }) {
    final span = edgeSpan ?? origins.spanFor(parser);

    // 1. Parser boundary wrapper (checked by exact wrapper identity!).
    if (parser is LabeledParser && origins.isRuleWrapper(parser)) {
      final key = origins.ruleKeyOf(parser);
      final name = key?.name ?? parser.label;
      return _nonTerminalBox(name, span: span ?? origins.ruleDefinitions[key]);
    }

    // Cycle guard for anonymous recursive SettableParsers outside rules.
    if (!active.add(parser)) {
      return _nonTerminalBox('↺', span: span);
    }

    try {
      // 2. Opaque placeholder.
      if (parser is OpaqueParser) {
        return _opaqueBox(parser.description, span: span);
      }

      // 3. Epsilon / empty.
      if (parser is EpsilonParser) {
        return _epsilonBox();
      }

      // 4. Terminals & character repeaters.
      if (parser is StringParser ||
          parser is CharacterParser ||
          parser is RepeatingCharacterParser ||
          parser is NewlineParser ||
          parser is EndOfInputParser ||
          parser is PredicateParser ||
          parser is FailureParser) {
        return _terminalBox(RuleAnalysis.describeTerminal(parser), span: span);
      }

      // 5. SkipParser (`before`, `delegate`, `after`) — must precede
      // `SequentialParser` because `SkipParser implements SequentialParser`.
      if (parser is SkipParser) {
        final parts = <_Box>[];
        if (parser.before is! EpsilonParser) {
          parts.add(
            _skipAnnotation(
              layout(
                parser.before,
                active,
                edgeSpan: origins.childOrigins[parser]?[0],
              ),
              label: 'skip',
            ),
          );
        }
        parts.add(
          layout(
            parser.delegate,
            active,
            edgeSpan: origins.childOrigins[parser]?[1],
          ),
        );
        if (parser.after is! EpsilonParser) {
          parts.add(
            _skipAnnotation(
              layout(
                parser.after,
                active,
                edgeSpan: origins.childOrigins[parser]?[2],
              ),
              label: 'skip',
            ),
          );
        }
        return _sequence(parts);
      }

      // 6. Sequence.
      if (parser is SequentialParser) {
        final boxes = <_Box>[];
        for (var i = 0; i < parser.children.length; i++) {
          final child = parser.children[i];
          if (child is EpsilonParser) continue;
          boxes.add(
            layout(child, active, edgeSpan: origins.childOrigins[parser]?[i]),
          );
        }
        return _sequence(boxes);
      }

      // 6. Ordered choice.
      if (parser is ChoiceParser) {
        final boxes = <_Box>[
          for (var i = 0; i < parser.children.length; i++)
            layout(
              parser.children[i],
              active,
              edgeSpan: origins.childOrigins[parser]?[i],
            ),
        ];
        return _choice(boxes);
      }

      // 7. Optional.
      if (parser is OptionalParser) {
        final inner = layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0],
        );
        return _optional(inner);
      }

      // 8. Repeaters (star, plus, times, repeat, separated, limited).
      if (parser is RepeatingParser) {
        final inner = layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0],
        );
        final sep = parser is SeparatedRepeatingParser
            ? layout(
                parser.separator,
                active,
                edgeSpan: origins.childOrigins[parser]?[1],
              )
            : null;
        final badge = _repeatBadge(parser);
        if (parser.min == 0 && parser.max == 1) {
          return _optional(inner);
        }
        final looped = _loop(inner, separator: sep, badge: badge);
        return parser.min == 0 ? _optional(looped) : looped;
      }

      // 9. Lookahead (& / !).
      if (parser is AndParser) {
        final inner = layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0],
        );
        return _lookahead(inner, prefix: '&', span: span);
      }
      if (parser is NotParser) {
        final inner = layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0],
        );
        return _lookahead(inner, prefix: '!', span: span);
      }

      // 10. TrimmingParser.
      if (parser is TrimmingParser) {
        final inner = layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0],
        );
        return _lookahead(inner, prefix: 'trim', span: span);
      }

      // 12. Transparent single-child delegates (`FlattenParser`, `MapParser`,
      // `TokenParser`, `CastParser`, `WhereParser`, `PickParser`,
      // `PermuteParser`, `ConstantParser`, `SettableParser`, user
      // `LabelParser`).
      if (parser is DelegateParser) {
        return layout(
          parser.delegate,
          active,
          edgeSpan: origins.childOrigins[parser]?[0] ?? span,
        );
      }

      return _terminalBox(RuleAnalysis.describeTerminal(parser), span: span);
    } finally {
      active.remove(parser);
    }
  }

  String? _repeatBadge(RepeatingParser<dynamic, dynamic> parser) {
    final min = parser.min;
    final max = parser.max;
    final base = switch ((min, max)) {
      (0, final m) when m == unbounded => '0+',
      (1, final m) when m == unbounded => '1+',
      (final a, final b) when a == b => '×$a',
      (final a, final m) when m == unbounded => '$a+',
      (final a, final b) => '$a..$b',
    };
    if (parser is LimitedRepeatingParser) {
      return '$base (limited)';
    }
    return base;
  }

  _Box _epsilonBox() => _Box(
    width: 24.0,
    height: RailroadSvgRenderer._boxHeight,
    entryY: RailroadSvgRenderer._boxHeight / 2,
    draw: (buf, x, y) {
      final cy = y + RailroadSvgRenderer._boxHeight / 2;
      buf.writeln(
        '<path class="pp-rr-track" '
        'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(cy)} '
        'h24"/>',
      );
    },
  );

  _Box _terminalBox(String label, {AstSpan? span}) {
    final display = _truncate(label, 36);
    final width = math.max(
      36.0,
      display.length * RailroadSvgRenderer._charWidth +
          RailroadSvgRenderer._boxPadX * 2,
    );
    const height = RailroadSvgRenderer._boxHeight;
    final attr = originAttr(span);
    return _Box(
      width: width,
      height: height,
      entryY: height / 2,
      draw: (buf, x, y) {
        buf
          ..writeln('<g$attr>')
          ..writeln(
            '<rect class="pp-rr-term-box" '
            'x="${RailroadSvgRenderer._fmt(x)}" '
            'y="${RailroadSvgRenderer._fmt(y)}" '
            'width="${RailroadSvgRenderer._fmt(width)}" '
            'height="${RailroadSvgRenderer._fmt(height)}" rx="12" ry="12"/>',
          )
          ..writeln(
            '<text class="pp-rr-term-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + height / 2)}">'
            '${RailroadSvgRenderer._esc(display)}</text>',
          )
          ..writeln('</g>');
      },
    );
  }

  _Box _nonTerminalBox(String name, {AstSpan? span}) {
    final display = _truncate(name, 36);
    final width = math.max(
      40.0,
      display.length * RailroadSvgRenderer._charWidth +
          RailroadSvgRenderer._boxPadX * 2,
    );
    const height = RailroadSvgRenderer._boxHeight;
    final attr = originAttr(span);
    final ruleAttr = ' data-rule="${RailroadSvgRenderer._esc(name)}"';
    return _Box(
      width: width,
      height: height,
      entryY: height / 2,
      draw: (buf, x, y) {
        buf
          ..writeln('<g$ruleAttr$attr>')
          ..writeln(
            '<rect class="pp-rr-nonterm-box" '
            'x="${RailroadSvgRenderer._fmt(x)}" '
            'y="${RailroadSvgRenderer._fmt(y)}" '
            'width="${RailroadSvgRenderer._fmt(width)}" '
            'height="${RailroadSvgRenderer._fmt(height)}" rx="3" ry="3"/>',
          )
          ..writeln(
            '<text class="pp-rr-nonterm-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + height / 2)}">'
            '${RailroadSvgRenderer._esc(display)}</text>',
          )
          ..writeln('</g>');
      },
    );
  }

  _Box _opaqueBox(String description, {AstSpan? span}) {
    final display = _truncate('<$description>', 32);
    final width = math.max(
      48.0,
      display.length * RailroadSvgRenderer._charWidth +
          RailroadSvgRenderer._boxPadX * 2,
    );
    const height = RailroadSvgRenderer._boxHeight;
    final attr = originAttr(span);
    return _Box(
      width: width,
      height: height,
      entryY: height / 2,
      draw: (buf, x, y) {
        buf
          ..writeln('<g$attr>')
          ..writeln(
            '<rect class="pp-rr-opaque-box" '
            'x="${RailroadSvgRenderer._fmt(x)}" '
            'y="${RailroadSvgRenderer._fmt(y)}" '
            'width="${RailroadSvgRenderer._fmt(width)}" '
            'height="${RailroadSvgRenderer._fmt(height)}" rx="4" ry="4"/>',
          )
          ..writeln(
            '<text class="pp-rr-opaque-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + height / 2)}">'
            '${RailroadSvgRenderer._esc(display)}</text>',
          )
          ..writeln('</g>');
      },
    );
  }

  _Box _sequence(List<_Box> boxes) {
    if (boxes.isEmpty) return _epsilonBox();
    if (boxes.length == 1) return boxes.single;

    var maxAbove = 0.0;
    var maxBelow = 0.0;
    var totalWidth = 0.0;
    for (var i = 0; i < boxes.length; i++) {
      final b = boxes[i];
      if (b.entryY > maxAbove) maxAbove = b.entryY;
      final below = b.height - b.entryY;
      if (below > maxBelow) maxBelow = below;
      totalWidth += b.width;
      if (i > 0) totalWidth += RailroadSvgRenderer._hGap;
    }

    final entryY = maxAbove;
    final height = maxAbove + maxBelow;
    return _Box(
      width: totalWidth,
      height: height,
      entryY: entryY,
      draw: (buf, x, y) {
        var cursorX = x;
        final trackY = y + entryY;
        for (var i = 0; i < boxes.length; i++) {
          final b = boxes[i];
          if (i > 0) {
            buf.writeln(
              '<path class="pp-rr-track" '
              'd="M${RailroadSvgRenderer._fmt(cursorX - RailroadSvgRenderer._hGap)} '
              '${RailroadSvgRenderer._fmt(trackY)} '
              'H${RailroadSvgRenderer._fmt(cursorX)}"/>',
            );
          }
          b.draw(buf, cursorX, trackY - b.entryY);
          cursorX += b.width + RailroadSvgRenderer._hGap;
        }
      },
    );
  }

  _Box _choice(List<_Box> boxes) {
    if (boxes.isEmpty) return _epsilonBox();
    if (boxes.length == 1) return boxes.single;

    const arc = RailroadSvgRenderer._arc;
    const vGap = RailroadSvgRenderer._vGap;
    var maxInnerWidth = 0.0;
    var totalHeight = 0.0;
    for (var i = 0; i < boxes.length; i++) {
      if (boxes[i].width > maxInnerWidth) maxInnerWidth = boxes[i].width;
      totalHeight += boxes[i].height;
      if (i > 0) totalHeight += vGap;
    }

    final width = maxInnerWidth + arc * 4;
    final entryY = boxes.first.entryY;

    return _Box(
      width: width,
      height: totalHeight,
      entryY: entryY,
      draw: (buf, x, y) {
        final leftX = x;
        final rightX = x + width;
        final mainY = y + entryY;
        var cursorY = y;

        for (var i = 0; i < boxes.length; i++) {
          final b = boxes[i];
          final branchY = cursorY + b.entryY;
          final innerX = leftX + arc * 2;
          final innerEnd = innerX + b.width;
          final innerRight = rightX - arc * 2;

          if (i == 0) {
            buf
              ..writeln(
                '<path class="pp-rr-track" '
                'd="M${RailroadSvgRenderer._fmt(leftX)} ${RailroadSvgRenderer._fmt(mainY)} '
                'H${RailroadSvgRenderer._fmt(innerX)}"/>',
              )
              ..writeln(
                '<path class="pp-rr-track" '
                'd="M${RailroadSvgRenderer._fmt(innerEnd)} ${RailroadSvgRenderer._fmt(mainY)} '
                'H${RailroadSvgRenderer._fmt(rightX)}"/>',
              );
          } else {
            // Left split down to branchY.
            buf
              ..writeln(
                '<path class="pp-rr-track" '
                'd="M${RailroadSvgRenderer._fmt(leftX)} ${RailroadSvgRenderer._fmt(mainY)} '
                'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} '
                'V${RailroadSvgRenderer._fmt(branchY - arc)} '
                'q0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)}"/>',
              )
              ..writeln(
                '<path class="pp-rr-track" '
                'd="M${RailroadSvgRenderer._fmt(innerEnd)} ${RailroadSvgRenderer._fmt(branchY)} '
                'H${RailroadSvgRenderer._fmt(innerRight)} '
                'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)} '
                'V${RailroadSvgRenderer._fmt(mainY + arc)} '
                'q0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)}"/>',
              );
          }
          b.draw(buf, innerX, cursorY);
          cursorY += b.height + vGap;
        }
      },
    );
  }

  _Box _optional(_Box inner) {
    const arc = RailroadSvgRenderer._arc;
    const bypassClearance = 14.0;
    final width = inner.width + arc * 4;
    final entryY = bypassClearance + inner.entryY;
    final height = bypassClearance + inner.height;

    return _Box(
      width: width,
      height: height,
      entryY: entryY,
      draw: (buf, x, y) {
        final mainY = y + entryY;
        final bypassY = y + 2.0;
        final innerX = x + arc * 2;
        final innerEnd = innerX + inner.width;
        final rightX = x + width;

        // Straight path through inner.
        buf
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(mainY)} '
            'H${RailroadSvgRenderer._fmt(innerX)}"/>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(innerEnd)} ${RailroadSvgRenderer._fmt(mainY)} '
            'H${RailroadSvgRenderer._fmt(rightX)}"/>',
          )
          // Top bypass rail.
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(mainY)} '
            'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)} '
            'V${RailroadSvgRenderer._fmt(bypassY + arc)} '
            'q0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)} '
            'H${RailroadSvgRenderer._fmt(rightX - arc * 2)} '
            'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} '
            'V${RailroadSvgRenderer._fmt(mainY - arc)} '
            'q0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)}"/>',
          );
        inner.draw(buf, innerX, y + bypassClearance);
      },
    );
  }

  _Box _loop(_Box inner, {_Box? separator, String? badge}) {
    const arc = RailroadSvgRenderer._arc;
    const vGap = RailroadSvgRenderer._vGap;
    final backHeight = separator != null ? separator.height : 14.0;
    final coreWidth = math.max(inner.width, separator?.width ?? 0.0);
    final width = coreWidth + arc * 4;
    final height =
        inner.height + vGap + backHeight + (badge != null ? 10.0 : 0.0);
    final entryY = inner.entryY;

    return _Box(
      width: width,
      height: height,
      entryY: entryY,
      draw: (buf, x, y) {
        final mainY = y + entryY;
        final innerX = x + (width - inner.width) / 2;
        final innerEnd = innerX + inner.width;
        final rightX = x + width;
        final loopY = separator != null
            ? y + inner.height + vGap + separator.entryY
            : y + inner.height + vGap + 4.0;

        // Straight forward rail through inner.
        buf
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(mainY)} '
            'H${RailroadSvgRenderer._fmt(innerX)}"/>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(innerEnd)} ${RailroadSvgRenderer._fmt(mainY)} '
            'H${RailroadSvgRenderer._fmt(rightX)}"/>',
          );
        inner.draw(buf, innerX, y);

        // Return loop below inner, symmetrically inset by `arc` from both outer
        // box edges (`x + arc` on the left, `rightX - arc` on the right).
        final loopLeft = x + arc;
        final loopRight = rightX - arc;
        final loopAttachRight = loopRight - arc;
        final loopAttachLeft = loopLeft + arc;
        if (separator != null) {
          final sepX = x + (width - separator.width) / 2;
          final sepY = y + inner.height + vGap;
          buf
            ..writeln(
              '<path class="pp-rr-track" '
              'd="M${RailroadSvgRenderer._fmt(loopAttachRight)} ${RailroadSvgRenderer._fmt(mainY)} '
              'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} '
              'V${RailroadSvgRenderer._fmt(loopY - arc)} '
              'q0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} '
              'H${RailroadSvgRenderer._fmt(sepX + separator.width)}"/>',
            )
            ..writeln(
              '<path class="pp-rr-track" '
              'd="M${RailroadSvgRenderer._fmt(sepX)} ${RailroadSvgRenderer._fmt(loopY)} '
              'H${RailroadSvgRenderer._fmt(loopAttachLeft)} '
              'q${RailroadSvgRenderer._fmt(-arc)} 0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(-arc)} '
              'V${RailroadSvgRenderer._fmt(mainY + arc)} '
              'q0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)}"/>',
            );
          separator.draw(buf, sepX, sepY);
        } else {
          buf.writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(loopAttachRight)} ${RailroadSvgRenderer._fmt(mainY)} '
            'q${RailroadSvgRenderer._fmt(arc)} 0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(arc)} '
            'V${RailroadSvgRenderer._fmt(loopY - arc)} '
            'q0 ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} '
            'H${RailroadSvgRenderer._fmt(loopAttachLeft)} '
            'q${RailroadSvgRenderer._fmt(-arc)} 0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(-arc)} '
            'V${RailroadSvgRenderer._fmt(mainY + arc)} '
            'q0 ${RailroadSvgRenderer._fmt(-arc)} ${RailroadSvgRenderer._fmt(arc)} ${RailroadSvgRenderer._fmt(-arc)}"/>',
          );
        }

        if (badge != null) {
          buf.writeln(
            '<text class="pp-rr-badge-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + height - 4)}">'
            '${RailroadSvgRenderer._esc(badge)}</text>',
          );
        }
      },
    );
  }

  _Box _lookahead(_Box inner, {required String prefix, AstSpan? span}) {
    const padX = 10.0;
    const padTop = 16.0;
    const padBottom = 8.0;
    final width = inner.width + padX * 2;
    final height = inner.height + padTop + padBottom;
    final entryY = padTop + inner.entryY;
    final attr = originAttr(span);

    return _Box(
      width: width,
      height: height,
      entryY: entryY,
      draw: (buf, x, y) {
        final trackY = y + entryY;
        buf
          ..writeln('<g$attr>')
          ..writeln(
            '<rect class="pp-rr-lookahead-frame" '
            'x="${RailroadSvgRenderer._fmt(x)}" '
            'y="${RailroadSvgRenderer._fmt(y)}" '
            'width="${RailroadSvgRenderer._fmt(width)}" '
            'height="${RailroadSvgRenderer._fmt(height)}" rx="6" ry="6"/>',
          )
          ..writeln(
            '<text class="pp-rr-badge-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + 8)}">'
            '${RailroadSvgRenderer._esc(prefix)}</text>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(trackY)} '
            'H${RailroadSvgRenderer._fmt(x + padX)}"/>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x + padX + inner.width)} ${RailroadSvgRenderer._fmt(trackY)} '
            'H${RailroadSvgRenderer._fmt(x + width)}"/>',
          );
        inner.draw(buf, x + padX, y + padTop);
        buf.writeln('</g>');
      },
    );
  }

  _Box _skipAnnotation(_Box inner, {required String label}) {
    const padX = 8.0;
    const padTop = 14.0;
    const padBottom = 6.0;
    final width = inner.width + padX * 2;
    final height = inner.height + padTop + padBottom;
    final entryY = padTop + inner.entryY;

    return _Box(
      width: width,
      height: height,
      entryY: entryY,
      draw: (buf, x, y) {
        final trackY = y + entryY;
        buf
          ..writeln('<g>')
          ..writeln(
            '<rect class="pp-rr-skip-box" '
            'x="${RailroadSvgRenderer._fmt(x)}" '
            'y="${RailroadSvgRenderer._fmt(y)}" '
            'width="${RailroadSvgRenderer._fmt(width)}" '
            'height="${RailroadSvgRenderer._fmt(height)}" rx="4" ry="4"/>',
          )
          ..writeln(
            '<text class="pp-rr-badge-text" '
            'x="${RailroadSvgRenderer._fmt(x + width / 2)}" '
            'y="${RailroadSvgRenderer._fmt(y + 7)}">'
            '${RailroadSvgRenderer._esc(label)}</text>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x)} ${RailroadSvgRenderer._fmt(trackY)} '
            'H${RailroadSvgRenderer._fmt(x + padX)}"/>',
          )
          ..writeln(
            '<path class="pp-rr-track" '
            'd="M${RailroadSvgRenderer._fmt(x + padX + inner.width)} ${RailroadSvgRenderer._fmt(trackY)} '
            'H${RailroadSvgRenderer._fmt(x + width)}"/>',
          );
        inner.draw(buf, x + padX, y + padTop);
        buf.writeln('</g>');
      },
    );
  }

  static String _truncate(String s, int maxLen) =>
      s.length <= maxLen ? s : '${s.substring(0, maxLen - 1)}…';
}
