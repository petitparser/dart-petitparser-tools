// ignore_for_file: implementation_imports

import 'package:analysis_server_plugin/src/correction/assist_generators.dart';
import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analyzer_plugin/utilities/assist/assist.dart';
import 'package:analyzer_testing/correction/assist_processor.dart';
import 'package:analyzer_testing/package_config_file_builder.dart';
import 'package:test/test.dart';

import 'petitparser_mock.dart';

/// Callback registering an individual quick-assist test inside [assistGroup].
typedef AssistTestCallback = void Function(
  String description,
  Future<void> Function(PetitParserAssistTest t) body,
);

/// Concrete harness for testing `petitparser_tools` quick assists using
/// standard `package:test` `group()` / `test()`.
final class PetitParserAssistTest extends AssistProcessorTest {
  PetitParserAssistTest({required this.kind, required this.assistGenerator});

  @override
  final AssistKind kind;
  final ProducerGenerator assistGenerator;

  @override
  void setUp() {
    registeredAssistGenerators.registerGenerator(assistGenerator);
    super.setUp();
    final petitParserRoot = newFolder('$packagesRootPath/petitparser');
    newFile(
      '${petitParserRoot.path}/lib/petitparser.dart',
      petitParserStubSource,
    );
    writeTestPackageConfig2(
      config: PackageConfigFileBuilder()
        ..add(name: 'petitparser', rootFolder: petitParserRoot),
    );
  }

  @override
  Future<void> tearDown() async {
    registeredAssistGenerators.producerGenerators.clear();
    await super.tearDown();
  }
}

/// Registers a `package:test` group whose tests each receive a fresh,
/// initialized [PetitParserAssistTest] harness that is torn down automatically.
void assistGroup(
  String name, {
  required AssistKind kind,
  required ProducerGenerator assistGenerator,
  required void Function(AssistTestCallback assistTest) defineTests,
}) {
  group(name, () {
    defineTests((description, body) {
      test(description, () async {
        final harness = PetitParserAssistTest(
          kind: kind,
          assistGenerator: assistGenerator,
        )..setUp();
        try {
          await body(harness);
        } finally {
          await harness.tearDown();
        }
      });
    });
  });
}
