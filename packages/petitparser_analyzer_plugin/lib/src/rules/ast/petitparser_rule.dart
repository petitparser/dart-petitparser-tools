import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

/// Base class for single-code PetitParser [AnalysisRule]s with fast early-exit
/// gating on libraries that do not reference `package:petitparser`.
abstract class PetitParserAnalysisRule extends AnalysisRule {
  PetitParserAnalysisRule({required super.name, required super.description});

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    if (!PetitParserTypeChecker.usesPetitParser(context.libraryElement)) return;
    registerPetitParserNodeProcessors(registry, context);
  }

  /// Registers AST node visitors after confirming the library uses
  /// `package:petitparser`.
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  );
}
