import 'package:path/path.dart' as p;

import '../grammar_model.dart';
import 'abnf_importer.dart';
import 'antlr_importer.dart';
import 'tree_sitter_importer.dart';
import 'yacc_importer.dart';

/// Supported external grammar formats.
enum GrammarFormat {
  /// ANTLR4 grammar (`.g4`), single or split lexer/parser.
  antlr,

  /// RFC 5234 / RFC 7405 ABNF grammar (`.abnf`).
  abnf,

  /// Yacc / Bison grammar (`.y`, `.yacc`).
  yacc,

  /// Tree-sitter JS DSL (`grammar.js`).
  treeSitter,

  /// Tree-sitter compiled JSON AST (`src/grammar.json`).
  treeSitterJson,
}

/// A grammar input source loaded from disk, memory, or stdin.
final class GrammarImportSource {
  /// Creates an import source containing [content].
  const GrammarImportSource({required this.content, this.name, this.path});

  /// Raw grammar source text.
  final String content;

  /// Optional logical name (used as fallback grammar name).
  final String? name;

  /// Optional file path (used for format detection, spans, and relative
  /// dependency resolution).
  final String? path;
}

/// Resolves an imported grammar or `tokenVocab` by [grammarName], optionally
/// relative to [fromPath].
typedef GrammarSourceResolver = GrammarImportSource? Function(
  String grammarName, {
  String? fromPath,
});

/// Strategy for handling lexer trivia (whitespace and comments).
enum TriviaStrategy {
  /// Synthesizes a `_trivia` rule from default-mode skipped/hidden tokens (or
  /// Tree-sitter `extras`) and trims tokens automatically.
  trim,

  /// Keeps trivia rules untouched without wrapping tokens.
  preserve,
}

/// Shared options passed to grammar importers.
final class GrammarImportOptions {
  /// Creates import options.
  const GrammarImportOptions({
    this.name,
    this.startRule,
    this.triviaStrategy = TriviaStrategy.trim,
    this.eliminateLeftRecursion = true,
    this.injectAbnfCoreRules = true,
  });

  /// Optional override for [GrammarModel.name].
  final String? name;

  /// Optional override for [GrammarModel.startRule].
  final String? startRule;

  /// How to handle whitespace/comment trivia rules.
  final TriviaStrategy triviaStrategy;

  /// Whether to run direct left-recursion elimination during import.
  final bool eliminateLeftRecursion;

  /// Whether ABNF import injects referenced RFC 5234 Appendix B.1 Core Rules.
  final bool injectAbnfCoreRules;
}

/// Detects the [GrammarFormat] from file names/extensions or content heuristics.
GrammarFormat? detectGrammarFormat(List<GrammarImportSource> sources) {
  for (final source in sources) {
    final candidate = source.path ?? source.name;
    if (candidate == null) continue;
    final lowerBase = p.basename(candidate).toLowerCase();
    final lowerExt = p.extension(lowerBase);
    if (lowerExt == '.g4') return GrammarFormat.antlr;
    if (lowerExt == '.abnf') return GrammarFormat.abnf;
    if (lowerExt == '.y' || lowerExt == '.yacc') return GrammarFormat.yacc;
    if (lowerBase == 'grammar.js' || lowerExt == '.js') {
      return GrammarFormat.treeSitter;
    }
    if (lowerBase == 'grammar.json' || lowerExt == '.json') {
      return GrammarFormat.treeSitterJson;
    }
  }

  // Fallback content heuristics (for stdin or untitled buffers).
  if (sources.isEmpty) return null;
  final text = sources.first.content;
  if (RegExp(r'\b(lexer|parser)?\s*grammar\s+[A-Za-z_][A-Za-z0-9_]*\s*;')
      .hasMatch(text)) {
    return GrammarFormat.antlr;
  }
  if (RegExp(r'(^|\n)\s*%%\s*(\n|$)').hasMatch(text) &&
      RegExp(r'%(token|start|left|right|nonassoc|union)').hasMatch(text)) {
    return GrammarFormat.yacc;
  }
  if (text.contains('module.exports') && text.contains('grammar(')) {
    return GrammarFormat.treeSitter;
  }
  final trimmed = text.trimLeft();
  if (trimmed.startsWith('{') && trimmed.contains('"rules"')) {
    return GrammarFormat.treeSitterJson;
  }
  if (RegExp(
    r'^[A-Za-z][A-Za-z0-9-]*\s*=/?\s*',
    multiLine: true,
  ).hasMatch(text)) {
    return GrammarFormat.abnf;
  }
  return null;
}

/// Imports [sources] into a [GrammarModel] using [format] (or auto-detection).
GrammarModel importGrammar(
  List<GrammarImportSource> sources, {
  GrammarFormat? format,
  GrammarSourceResolver? resolver,
  GrammarImportOptions options = const GrammarImportOptions(),
}) {
  if (sources.isEmpty) {
    throw ArgumentError('At least one grammar source is required.');
  }
  final resolvedFormat = format ?? detectGrammarFormat(sources);
  if (resolvedFormat == null) {
    throw const FormatException(
      'Unable to detect grammar format. Specify format explicitly.',
    );
  }
  return switch (resolvedFormat) {
    GrammarFormat.antlr => importAntlrGrammars(
      sources,
      resolver: resolver,
      options: options,
    ),
    GrammarFormat.abnf => importAbnfGrammars(sources, options: options),
    GrammarFormat.yacc => importYaccGrammars(sources, options: options),
    GrammarFormat.treeSitter => importTreeSitterGrammar(
      sources.first.content,
      name: sources.first.name,
      options: options,
    ),
    GrammarFormat.treeSitterJson => importTreeSitterJsonGrammar(
      sources.first.content,
      name: sources.first.name,
      options: options,
    ),
  };
}
