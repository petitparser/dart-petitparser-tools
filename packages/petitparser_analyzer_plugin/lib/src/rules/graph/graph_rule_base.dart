import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';

import '../ast/petitparser_rule.dart';

/// Base class for Tier 2 graph-backed PetitParser warning and lint rules.
///
/// All Tier 2 rules share a single symbolic evaluation and single-`Analyzer`
/// pass per library edit via [UnitGraphCache.forUnit] keyed on
/// `context.definingUnit.unit`, and attach clickable secondary source locations
/// (`contextMessages`) from [GraphIssue.relatedLocations].
abstract class PetitParserGraphRule extends PetitParserAnalysisRule {
  PetitParserGraphRule({required super.name, required super.description});

  /// The [GraphIssueKind] reported by this rule.
  GraphIssueKind get issueKind;

  @override
  void registerPetitParserNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addCompilationUnit(this, _GraphRuleVisitor(this, context));
  }
}

final class _GraphRuleVisitor extends SimpleAstVisitor<void> {
  _GraphRuleVisitor(this.rule, this.context);

  final PetitParserGraphRule rule;
  final RuleContext context;

  @override
  void visitCompilationUnit(CompilationUnit node) {
    final currentFilePath =
        context.currentUnit?.file.path ??
        node.declaredFragment?.source.fullName;
    if (currentFilePath == null) return;

    final UnitGraphCache cache;
    try {
      cache = UnitGraphCache.forUnit(
        context.definingUnit.unit,
        allUnits: [for (final u in context.allUnits) u.unit],
      );
    } on InconsistentAnalysisException {
      // Gracefully skip under rapid editor churn; the analysis server will
      // re-run rules on the consistent snapshot.
      return;
    }

    for (final issue in cache.issuesFor(
      rule.issueKind,
      filePath: currentFilePath,
    )) {
      final span = issue.primarySpan;
      if (span == null) continue;
      final contextMessages = <DiagnosticMessage>[
        for (final related in issue.relatedLocations)
          _PetitParserDiagnosticMessage(
            filePath: related.span.filePath,
            offset: related.span.offset,
            length: related.span.length,
            message: related.message,
          ),
      ];
      rule.reportAtOffset(
        span.offset,
        span.length,
        arguments: [issue.message],
        contextMessages: contextMessages,
      );
    }
  }
}

// Local concrete [DiagnosticMessage] following `analysis_server_plugin`'s own
// pattern until a public factory lands (see dart-lang/sdk#61949).
final class _PetitParserDiagnosticMessage extends DiagnosticMessage {
  _PetitParserDiagnosticMessage({
    required this.filePath,
    required this.offset,
    required this.length,
    required this.message,
  });

  @override
  final String filePath;

  @override
  final int offset;

  @override
  final int length;

  final String message;

  @override
  String? get url => null;

  @override
  String messageText({required bool includeUrl}) => message;
}
