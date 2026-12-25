import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/src/cli/constants.dart';
import 'package:petitparser_tools/src/cli/vscode_helper.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pp_vscode_helper_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('VscodeHelper recommendations', () {
    test('addRecommendation handles dry-run, creation, idempotence, and invalid JSON', () {
      final extFile = File(p.join(tempDir.path, '.vscode', 'extensions.json'));

      final dry = VscodeHelper.addRecommendation(tempDir, dryRun: true);
      check(dry.changed).isTrue;
      check(dry.deleted).isFalse;
      check(extFile.existsSync()).isFalse;

      final added = VscodeHelper.addRecommendation(tempDir);
      check(added.changed).isTrue;
      check(added.deleted).isFalse;
      check(extFile.existsSync()).isTrue;
      check(VscodeHelper.hasRecommendation(tempDir)).isTrue;

      final again = VscodeHelper.addRecommendation(tempDir);
      check(again.changed).isFalse;
      check(again.deleted).isFalse;

      extFile.writeAsStringSync('["not-an-object"]');
      check(() => VscodeHelper.addRecommendation(tempDir))
          .throws<FormatException>();
    });

    test('removeRecommendation handles missing, non-object, preserved siblings, dry-run, and delete', () {
      check(VscodeHelper.removeRecommendation(tempDir).changed).isFalse;
      check(VscodeHelper.hasRecommendation(tempDir)).isFalse;

      final extFile = File(p.join(tempDir.path, '.vscode', 'extensions.json'));
      extFile.parent.createSync(recursive: true);

      extFile.writeAsStringSync('[]');
      check(VscodeHelper.removeRecommendation(tempDir).changed).isFalse;
      check(VscodeHelper.hasRecommendation(tempDir)).isFalse;

      extFile.writeAsStringSync('{invalid json');
      check(VscodeHelper.hasRecommendation(tempDir)).isFalse;

      extFile.writeAsStringSync(
        jsonEncode({
          'recommendations': ['other.ext', ToolConstants.vscodeExtensionId],
          'unwantedRecommendations': ['bad.ext'],
        }),
      );
      final dry = VscodeHelper.removeRecommendation(tempDir, dryRun: true);
      check(dry.changed).isTrue;
      check(dry.deleted).isFalse;
      check(VscodeHelper.hasRecommendation(tempDir)).isTrue;

      final removedOne = VscodeHelper.removeRecommendation(tempDir);
      check(removedOne.changed).isTrue;
      check(removedOne.deleted).isFalse;
      final afterOne = jsonDecode(extFile.readAsStringSync()) as Map;
      check(afterOne['recommendations'] as List<Object?>)
          .deepEquals(['other.ext']);
      check(afterOne['unwantedRecommendations'] as List<Object?>)
          .deepEquals(['bad.ext']);

      check(VscodeHelper.removeRecommendation(tempDir).changed).isFalse;

      extFile.writeAsStringSync(
        jsonEncode({
          'recommendations': [ToolConstants.vscodeExtensionId],
        }),
      );
      final deleted = VscodeHelper.removeRecommendation(tempDir);
      check(deleted.changed).isTrue;
      check(deleted.deleted).isTrue;
      check(extFile.existsSync()).isFalse;
    });
  });

  group('VscodeHelper CLI and URI', () {
    test('deepLinkUri targets the configured extension ID', () {
      check(VscodeHelper.deepLinkUri)
          .equals('vscode:extension/${ToolConstants.vscodeExtensionId}');
    });

    test('installExtension returns false for a nonexistent CLI binary', () {
      check(
        VscodeHelper.installExtension('definitely_nonexistent_editor_cli_xyz'),
      ).isFalse;
    });
  });
}
