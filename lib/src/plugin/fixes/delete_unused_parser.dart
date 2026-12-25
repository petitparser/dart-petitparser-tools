import 'package:analysis_server_plugin/edit/dart/correction_producer.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/source_range.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/fixes/fixes.dart';
import 'package:analyzer_plugin/utilities/range_factory.dart';

import 'fix_kinds.dart';

/// Quick fix deleting an unused parser method in a `GrammarDefinition`.
class DeleteUnusedParser extends ResolvedCorrectionProducer {
  DeleteUnusedParser({required super.context});

  String _methodName = '';

  @override
  CorrectionApplicability get applicability =>
      CorrectionApplicability.acrossSingleFile;

  @override
  FixKind get fixKind => PetitParserFixKinds.deleteUnusedParser;

  @override
  FixKind get multiFixKind => PetitParserFixKinds.deleteUnusedParserMulti;

  @override
  List<String> get fixArguments => [_methodName];

  @override
  Future<void> compute(ChangeBuilder builder) async {
    final method = node.thisOrAncestorOfType<MethodDeclaration>();
    if (method == null) return;
    _methodName = method.name.lexeme;

    var deletionRange = utils.getLinesRange(range.node(method));
    // Also remove one leading blank line if present so deleting the last
    // member doesn't leave a dangling blank line before `}`.
    final content = unitResult.content;
    if (deletionRange.offset >= 2 &&
        content[deletionRange.offset - 1] == '\n') {
      final prevLineStart = content.lastIndexOf('\n', deletionRange.offset - 2);
      final between = content.substring(
        prevLineStart + 1,
        deletionRange.offset - 1,
      );
      if (between.trim().isEmpty) {
        final newOffset = prevLineStart + 1;
        deletionRange = SourceRange(newOffset, deletionRange.end - newOffset);
      }
    }

    await builder.addDartFileEdit(file, (builder) {
      builder.addDeletion(deletionRange);
    });
  }
}
