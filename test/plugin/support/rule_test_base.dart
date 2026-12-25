import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:test/test.dart';

import 'petitparser_mock.dart';

export 'package:analyzer_testing/analysis_rule/analysis_rule.dart'
    show contextMessage;

/// Callback registering an individual analyzer rule test inside [ruleGroup].
typedef RuleTestCallback = void Function(
  String description,
  Future<void> Function(PetitParserRuleTestHarness t) body,
);

/// Concrete [AnalysisRuleTest] harness for running analyzer rule tests with
/// standard `package:test` `group()` / `test()` calls instead of
/// `test_reflective_loader`.
final class PetitParserRuleTestHarness extends AnalysisRuleTest {
  PetitParserRuleTestHarness(this._rule);

  final AbstractAnalysisRule _rule;

  @override
  void setUp() {
    addPetitParserPackage(newPackage);
    rule = _rule;
    super.setUp();
  }
}

/// Registers a `package:test` group whose tests each receive a fresh,
/// initialized [PetitParserRuleTestHarness] that is torn down automatically.
void ruleGroup(
  String name,
  AbstractAnalysisRule Function() createRule,
  void Function(RuleTestCallback ruleTest) defineTests,
) {
  group(name, () {
    defineTests((description, body) {
      test(description, () async {
        final harness = PetitParserRuleTestHarness(createRule())..setUp();
        try {
          await body(harness);
        } finally {
          await harness.tearDown();
        }
      });
    });
  });
}
