import 'package:petitparser/petitparser.dart';

import '../grammar/grammar_compiler.dart';
import '../grammar/grammar_model.dart';
import 'parser_origin_map.dart';
import 'symbolic_evaluator.dart';

/// Converts a pure-Dart [CompiledGrammar] into a [SymbolicEvaluationResult]
/// so existing `petitparser_tools` static engines (`GraphCorrectnessLinter`,
/// `RuleAnalysis`, `DependencyGraphModel`, `RailroadSvgRenderer`, and
/// `StaticRunEngine`) can inspect imported grammars directly.
SymbolicEvaluationResult compileGrammarToEvaluatedGrammar(
  CompiledGrammar compiled,
) {
  final origins = ParserOriginMap();
  final model = compiled.model;
  final filePath = '${model.name}.grammar';
  final rulesByName = <String, GrammarRule>{
    for (final rule in model.rules) rule.name: rule,
  };

  final evaluatedRules = <RuleKey, LabeledParser<dynamic>>{};
  final declaredKeys = <RuleKey>{};
  RuleKey? startRuleKey;

  for (final entry in compiled.rules.entries) {
    final ruleName = entry.key;
    final wrapper = entry.value;
    final sourceRule = rulesByName[ruleName];
    final span = _toAstSpan(
      sourceRule?.span,
      fallbackFilePath: filePath,
      label: ruleName,
    );
    final key = RuleKey(
      name: ruleName,
      enclosingName: model.name,
      filePath: span.filePath,
    );
    evaluatedRules[key] = wrapper;
    declaredKeys.add(key);
    origins.labeledRules[key] = wrapper;
    origins.ruleWrappers.add(wrapper);
    origins.ruleKeyForWrapper[wrapper] = key;
    origins.ruleDefinitions[key] = span;
    origins.nodeOrigins[wrapper] = span;
    if (ruleName == compiled.startRule) {
      startRuleKey = key;
    }
  }

  final grammar = EvaluatedGrammar(
    name: model.name,
    filePath: filePath,
    isMixin: false,
    declarationSpan: AstSpan(
      filePath: filePath,
      offset: 0,
      length: 0,
      label: model.name,
    ),
    rules: evaluatedRules,
    startRuleKey: startRuleKey,
    declaredRuleKeys: declaredKeys,
    unresolvedUserSettables: const [],
    skippedActionKinds: const {},
    origins: origins,
  );

  return SymbolicEvaluationResult(
    grammars: [grammar],
    standaloneParsers: const [],
    origins: origins,
  );
}

AstSpan _toAstSpan(
  GrammarSourceSpan? span, {
  required String fallbackFilePath,
  required String label,
}) {
  if (span == null) {
    return AstSpan(
      filePath: fallbackFilePath,
      offset: 0,
      length: 0,
      label: label,
    );
  }
  return AstSpan(
    filePath: span.filePath,
    offset: span.offset,
    length: span.length,
    label: label,
  );
}
