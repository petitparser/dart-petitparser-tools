import 'package:meta/meta.dart';

/// Classification of a `petitparser_tools` diagnostic rule.
enum AnalyzerRuleKind {
  /// Enabled automatically whenever the plugin is active.
  warning,

  /// Opt-in rule enabled under `diagnostics:`.
  lint,
}

/// Metadata for an individual `petitparser_tools` diagnostic rule.
final class AnalyzerRuleDescriptor {
  /// Creates an [AnalyzerRuleDescriptor].
  const AnalyzerRuleDescriptor({
    required this.code,
    required this.kind,
    required this.summary,
    this.recommended = false,
    this.expensive = false,
  });

  /// Unprefixed diagnostic code name (e.g., `left_recursion`).
  final String code;

  /// Whether this rule is a default-on warning or an opt-in lint.
  final AnalyzerRuleKind kind;

  /// Concise one-line human description of what the rule checks.
  final String summary;

  /// Whether this lint is included in the curated `recommended` preset.
  final bool recommended;

  /// Whether this lint is relatively expensive and computed lazily.
  final bool expensive;
}

/// Shared constants for `petitparser_tools`.
abstract final class ToolConstants {
  /// Pub package name of the PetitParser analyzer plugin.
  static const String pluginPackageName = 'petitparser_tools';

  /// Default pub version constraint written into `analysis_options.yaml`.
  static const String defaultPluginVersion = '^0.2.0';

  /// VS Code Marketplace / Open VSX extension identifier.
  static const String vscodeExtensionId = 'lukas-renggli.petitparser-tools';

  /// Default `pub.dev` package API base URI.
  @internal
  static final Uri pubDevApiBaseUri = Uri.parse('https://pub.dev/api/packages');

  /// Minimum Dart SDK version supported by `petitparser_tools`.
  static const (int, int, int) minDartSdk = (3, 14, 0);

  /// Built-in warning rules enabled by default when the plugin is active.
  static const List<AnalyzerRuleDescriptor> warningRules = [
    AnalyzerRuleDescriptor(
      code: 'direct_call_in_grammar',
      kind: AnalyzerRuleKind.warning,
      summary: 'Direct parser call instead of ref0..ref9',
    ),
    AnalyzerRuleDescriptor(
      code: 'expression_builder_misuse',
      kind: AnalyzerRuleKind.warning,
      summary: 'Incomplete or unbuilt ExpressionBuilder',
    ),
    AnalyzerRuleDescriptor(
      code: 'invalid_pattern',
      kind: AnalyzerRuleKind.warning,
      summary: 'Invalid or reversed character pattern() range',
    ),
    AnalyzerRuleDescriptor(
      code: 'invalid_pick_or_permute_index',
      kind: AnalyzerRuleKind.warning,
      summary: 'Out-of-bounds pick()/permute() index',
    ),
    AnalyzerRuleDescriptor(
      code: 'invalid_repeat_bounds',
      kind: AnalyzerRuleKind.warning,
      summary: 'Invalid repeat()/times() min/max bounds',
    ),
    AnalyzerRuleDescriptor(
      code: 'left_recursion',
      kind: AnalyzerRuleKind.warning,
      summary: 'Direct or indirect left-recursion cycle',
    ),
    AnalyzerRuleDescriptor(
      code: 'nullable_limit',
      kind: AnalyzerRuleKind.warning,
      summary: 'lazy()/greedy() limit parser can match empty input',
    ),
    AnalyzerRuleDescriptor(
      code: 'nullable_lookahead',
      kind: AnalyzerRuleKind.warning,
      summary: 'and()/not() over a nullable parser',
    ),
    AnalyzerRuleDescriptor(
      code: 'nullable_repeater',
      kind: AnalyzerRuleKind.warning,
      summary: 'Repeater/trim over nullable parser (infinite loop)',
    ),
    AnalyzerRuleDescriptor(
      code: 'repeated_choice',
      kind: AnalyzerRuleKind.warning,
      summary: 'Duplicate identical branches in a choice',
    ),
    AnalyzerRuleDescriptor(
      code: 'shadowed_choice',
      kind: AnalyzerRuleKind.warning,
      summary: 'Earlier choice branch subsumes a later branch',
    ),
    AnalyzerRuleDescriptor(
      code: 'unnecessary_resolvable',
      kind: AnalyzerRuleKind.warning,
      summary: 'Unresolved ResolvableParser outside build()',
    ),
    AnalyzerRuleDescriptor(
      code: 'unreachable_choice',
      kind: AnalyzerRuleKind.warning,
      summary: 'Dead branch following a nullable choice alternative',
    ),
    AnalyzerRuleDescriptor(
      code: 'unreachable_optional',
      kind: AnalyzerRuleKind.warning,
      summary: 'optional() wrapping an already-nullable parser',
    ),
    AnalyzerRuleDescriptor(
      code: 'unresolved_settable',
      kind: AnalyzerRuleKind.warning,
      summary: 'undefined() parser whose set() is never called',
    ),
    AnalyzerRuleDescriptor(
      code: 'unused_parser',
      kind: AnalyzerRuleKind.warning,
      summary: 'Parser unreachable from start()',
    ),
  ];

  /// Opt-in lint rules configurable under `diagnostics:`.
  static const List<AnalyzerRuleDescriptor> lintRules = [
    AnalyzerRuleDescriptor(
      code: 'avoid_dynamic_parser_type',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Avoid raw Parser / Parser<dynamic> parser return types',
    ),
    AnalyzerRuleDescriptor(
      code: 'avoid_single_char_string',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use char() instead of single-character string()',
    ),
    AnalyzerRuleDescriptor(
      code: 'character_repeater',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use starString()/plusString() instead of .star().flatten()',
    ),
    AnalyzerRuleDescriptor(
      code: 'duplicate_parser',
      kind: AnalyzerRuleKind.lint,
      expensive: true,
      summary: 'Structurally identical parser built multiple times (opt-in)',
    ),
    AnalyzerRuleDescriptor(
      code: 'merge_string_sequence',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Collapse flattened string/char sequence into string()',
    ),
    AnalyzerRuleDescriptor(
      code: 'nested_choice',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Flatten nested ChoiceParser with compatible failureJoiner',
    ),
    AnalyzerRuleDescriptor(
      code: 'overlapping_choice',
      kind: AnalyzerRuleKind.lint,
      expensive: true,
      summary:
          'Inline sequence choice branches sharing leading prefix (opt-in)',
    ),
    AnalyzerRuleDescriptor(
      code: 'prefer_to_choice_parser',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use [...].toChoiceParser() instead of chained | operators',
    ),
    AnalyzerRuleDescriptor(
      code: 'prefer_typed_map',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use .map2()..map9() instead of .map() on record parsers',
    ),
    AnalyzerRuleDescriptor(
      code: 'prefer_typed_ref',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use typed ref0..ref9 instead of untyped ref()',
    ),
    AnalyzerRuleDescriptor(
      code: 'prefer_typed_sequence',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Use seq2..seq9 instead of [...].toSequenceParser() or & chains',
    ),
    AnalyzerRuleDescriptor(
      code: 'redundant_skip_or_trim',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'No-op skip() or duplicate nested trim()',
    ),
    AnalyzerRuleDescriptor(
      code: 'unmerged_character_choice',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Merge adjacent char() alternatives into anyOf()/pattern()',
    ),
    AnalyzerRuleDescriptor(
      code: 'unnecessary_flatten',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Remove redundant .flatten() on String-producing parser',
    ),
    AnalyzerRuleDescriptor(
      code: 'unoptimized_flatten',
      kind: AnalyzerRuleKind.lint,
      summary: 'Pass message: to .flatten() for fast parsing mode',
    ),
    AnalyzerRuleDescriptor(
      code: 'unused_result',
      kind: AnalyzerRuleKind.lint,
      recommended: true,
      summary: 'Inner map/pick/token result discarded by outer parser',
    ),
  ];

  /// All known warning and lint rules.
  static const List<AnalyzerRuleDescriptor> allRules = [
    ...warningRules,
    ...lintRules,
  ];

  /// Curated opt-in performance and idiomatic lint rules enabled by
  /// `petitparser_tools init --recommended` and `configure --preset recommended`.
  static const List<String> recommendedLintRules = [
    'avoid_dynamic_parser_type',
    'avoid_single_char_string',
    'character_repeater',
    'merge_string_sequence',
    'nested_choice',
    'prefer_to_choice_parser',
    'prefer_typed_map',
    'prefer_typed_ref',
    'prefer_typed_sequence',
    'redundant_skip_or_trim',
    'unmerged_character_choice',
    'unnecessary_flatten',
    'unused_result',
  ];

  /// Critical crash/infinite-loop warnings promoted to `error` by
  /// `petitparser_tools configure --preset strict`.
  static const List<String> criticalWarningRules = [
    'direct_call_in_grammar',
    'invalid_pattern',
    'invalid_pick_or_permute_index',
    'invalid_repeat_bounds',
    'left_recursion',
    'nullable_repeater',
  ];

  /// Supported diagnostic severity strings in `analysis_options.yaml`.
  static const Set<String> validSeverityStrings = {
    'error',
    'warning',
    'info',
    'ignore',
  };

  /// Looks up a rule descriptor by its diagnostic code, or returns `null`.
  static AnalyzerRuleDescriptor? ruleByCode(String code) {
    for (final rule in allRules) {
      if (rule.code == code) return rule;
    }
    return null;
  }

  /// Supported VS Code-compatible editor CLIs in preference order.
  @internal
  static const List<String> editorClis = [
    'code',
    'code-insiders',
    'cursor',
    'windsurf',
    'codium',
  ];

  /// Directory names skipped during workspace/package scans.
  @internal
  static const Set<String> ignoredDirectories = {
    '.dart_tool',
    '.git',
    '.idea',
    '.vscode',
    'build',
    'node_modules',
    'ios',
    'android',
    'macos',
    'linux',
    'windows',
    'web',
  };
}
