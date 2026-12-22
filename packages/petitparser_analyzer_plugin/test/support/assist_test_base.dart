// ignore_for_file: implementation_imports

import 'package:analysis_server_plugin/src/correction/assist_generators.dart';
import 'package:analysis_server_plugin/src/correction/fix_generators.dart';
import 'package:analyzer_testing/correction/assist_processor.dart';
import 'package:analyzer_testing/package_config_file_builder.dart';

import 'petitparser_mock.dart';

/// Base class for testing `petitparser_analyzer_plugin` quick assists.
abstract class PetitParserAssistTest extends AssistProcessorTest {
  ProducerGenerator get assistGenerator;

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
