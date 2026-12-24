import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:dart_mcp/client.dart';
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

const _nonToolIdentifiers = {
  'petitparser_tools',
  'petitparser_mcp_server',
  'petitparser_ide_server',
  'petitparser_ide',
};

final _toolIdPattern = RegExp(r'\bpetitparser_[a-z][a-z0-9_]*\b');
final _commandLinePattern = RegExp(r'^\s{2}([a-z][a-z0-9_-]*)\s+');
final _tableRuleRowPattern = RegExp(r'^\|\s*`([a-z0-9_]+)`\s*\|(.*)$');
final _settingKeyPattern = RegExp(r'`(petitparser\.[a-zA-Z0-9_.]+)`');
final _boldCommandPattern = RegExp(r'\*\*`(PetitParser: [^`]+)`\*\*');
final _machinePathPattern = RegExp(r'/Users/|C:\\|file:///');
final _semverPattern = RegExp(r'\b\d+\.\d+\.\d+\b');

Future<Set<String>> _listMcpToolNames() async {
  final pipe = StreamChannelController<String>();
  final mcpServer = PetitParserMcpServer.fromStreamChannel(pipe.foreign);
  final mcpClient = MCPClient(
    Implementation(name: 'docs-sync-test', version: '0.1.0'),
  );
  final conn = mcpClient.connectServer(pipe.local);
  try {
    await conn.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: ClientCapabilities(),
        clientInfo: mcpClient.implementation,
      ),
    );
    conn.notifyInitialized();
    final toolsResult = await conn.listTools();
    return {for (final tool in toolsResult.tools) tool.name};
  } finally {
    await mcpClient.shutdown();
    await mcpServer.shutdown();
  }
}

Future<Set<String>> _listCliSubcommands() async {
  final lines = <String>[];
  final out = StringBuffer();
  final err = StringBuffer();
  final exitCode = await runZoned(
    () => runPetitParserTools(const [
      '--help',
    ], output: CliOutput(out: out, err: err)),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => lines.add(line),
    ),
  );
  check(exitCode, because: 'petitparser_tools --help must succeed').equals(0);

  final text = out.isNotEmpty ? out.toString() : lines.join('\n');
  final commands = <String>{};
  var inCommands = false;
  for (final line in text.split('\n')) {
    if (line.trim() == 'Available commands:') {
      inCommands = true;
      continue;
    }
    if (!inCommands) continue;
    if (line.trim().isEmpty) {
      if (commands.isNotEmpty) break;
      continue;
    }
    final match = _commandLinePattern.firstMatch(line);
    if (match != null) {
      final name = match.group(1);
      if (name != null && name != 'help') {
        commands.add(name);
      }
    }
  }
  check(
    commands,
    because: 'expected to parse CLI subcommands from --help output',
  ).isNotEmpty;
  return commands;
}

({String extensionId, Set<String> commandTitles, Set<String> settingKeys})
_loadVscodeManifest() {
  final raw = File('vscode/package.json').readAsStringSync();
  final json = jsonDecode(raw) as Map<String, Object?>;
  final publisher = json['publisher'] as String;
  final name = json['name'] as String;
  final contributes = json['contributes'] as Map<String, Object?>;

  final commandTitles = <String>{};
  final rawCommands = contributes['commands'] as List<Object?>;
  for (final entry in rawCommands) {
    final map = entry as Map<String, Object?>;
    final title = map['title'] as String;
    final category = map['category'] as String?;
    commandTitles.add(category != null ? '$category: $title' : title);
  }

  final configuration = contributes['configuration'] as Map<String, Object?>;
  final properties = configuration['properties'] as Map<String, Object?>;
  final settingKeys = properties.keys.toSet();

  return (
    extensionId: '$publisher.$name',
    commandTitles: commandTitles,
    settingKeys: settingKeys,
  );
}

Set<String> _extractDocumentedToolNames(String markdown) {
  return {
    for (final match in _toolIdPattern.allMatches(markdown))
      if (!_nonToolIdentifiers.contains(match.group(0))) match.group(0)!,
  };
}

String _sectionBody(String markdown, String heading) {
  final start = markdown.indexOf(heading);
  if (start < 0) {
    fail('Missing section heading: $heading');
  }
  final afterHeading = start + heading.length;
  final nextHeading = markdown.indexOf('\n### ', afterHeading);
  if (nextHeading < 0) {
    return markdown.substring(afterHeading);
  }
  return markdown.substring(afterHeading, nextHeading);
}

void main() {
  group('README.md sync', () {
    test('matches ToolConstants warning and lint rules', () {
      final readme = File('README.md').readAsStringSync();

      final warningHeading =
          '### Default-On Warning Rules (${ToolConstants.warningRules.length})';
      final lintHeading =
          '### Opt-In Lint Rules (${ToolConstants.lintRules.length})';
      check(readme.contains(warningHeading), because: warningHeading).isTrue;
      check(readme.contains(lintHeading), because: lintHeading).isTrue;

      final warningBody = _sectionBody(readme, warningHeading);
      final warningCodes = <String>{};
      for (final line in warningBody.split('\n')) {
        final match = _tableRuleRowPattern.firstMatch(line);
        if (match != null) {
          final code = match.group(1);
          if (code != null) warningCodes.add(code);
        }
      }
      check(
        warningCodes,
      ).deepEquals({for (final rule in ToolConstants.warningRules) rule.code});

      final lintBody = _sectionBody(readme, lintHeading);
      final lintCodes = <String>{};
      final recommendedInTable = <String>{};
      for (final line in lintBody.split('\n')) {
        final match = _tableRuleRowPattern.firstMatch(line);
        if (match == null) continue;
        final code = match.group(1);
        final rest = match.group(2);
        if (code == null || rest == null) continue;
        lintCodes.add(code);
        final columns = rest.split('|');
        if (columns.isNotEmpty && columns.first.trim() == '`recommended`') {
          recommendedInTable.add(code);
        }
      }
      check(lintCodes)
          .deepEquals({for (final rule in ToolConstants.lintRules) rule.code});
      check(recommendedInTable)
          .deepEquals(ToolConstants.recommendedLintRules.toSet());

      final rulesSection = _sectionBody(
        readme,
        '## Analyzer Rules & Quick Fixes',
      );
      for (final rule in ToolConstants.recommendedLintRules) {
        check(
          rulesSection.contains('$rule: true'),
          because: 'YAML example must enable recommended rule $rule',
        ).isTrue;
      }
    });

    test('matches CLI subcommands, VS Code manifest, and MCP tools', () async {
      final readme = File('README.md').readAsStringSync();
      final manifest = _loadVscodeManifest();
      final cliCommands = await _listCliSubcommands();
      final mcpTools = await _listMcpToolNames();

      check(ToolConstants.vscodeExtensionId).equals(manifest.extensionId);
      check(readme.contains(manifest.extensionId)).isTrue;

      for (final cmd in cliCommands) {
        check(
          readme.contains('`$cmd`') ||
              readme.contains('petitparser_tools $cmd'),
          because: 'README.md must mention CLI subcommand $cmd',
        ).isTrue;
      }

      final documentedTools = _extractDocumentedToolNames(readme);
      for (final tool in documentedTools) {
        check(
          mcpTools.contains(tool),
          because: 'README.md references unknown MCP tool $tool',
        ).isTrue;
      }
    });
  });

  final skillFile = File('../PetitParser/skills/petitparser-tools/SKILL.md');
  group(
    'sibling PetitParser skill sync',
    skip: !skillFile.existsSync()
        ? 'Sibling ../PetitParser repository not present'
        : null,
    () {
      test('matches live MCP tools', () async {
        final content = skillFile.readAsStringSync();
        final actualTools = await _listMcpToolNames();
        final documentedTools = _extractDocumentedToolNames(content);

        check(documentedTools).deepEquals(actualTools);
      });

      test('matches CLI subcommands and VS Code manifest', () async {
        final content = skillFile.readAsStringSync();
        final manifest = _loadVscodeManifest();
        final cliCommands = await _listCliSubcommands();

        check(content.contains(manifest.extensionId)).isTrue;

        for (final cmd in cliCommands) {
          check(
            content.contains('`$cmd`') ||
                content.contains('petitparser_tools $cmd'),
            because: 'SKILL.md must mention CLI subcommand $cmd',
          ).isTrue;
        }

        for (final match in _settingKeyPattern.allMatches(content)) {
          final key = match.group(1);
          if (key == null) continue;
          check(
            manifest.settingKeys.contains(key),
            because: 'SKILL.md references unknown VS Code setting $key',
          ).isTrue;
        }

        for (final match in _boldCommandPattern.allMatches(content)) {
          final title = match.group(1);
          if (title == null) continue;
          check(
            manifest.commandTitles.contains(title),
            because: 'SKILL.md references unknown VS Code command "$title"',
          ).isTrue;
        }

        check(
          _machinePathPattern.hasMatch(content),
          because: 'SKILL.md must not contain machine-specific absolute paths',
        ).isFalse;
        check(
          _semverPattern.hasMatch(content),
          because: 'SKILL.md must not hardcode version numbers',
        ).isFalse;
      });
    },
  );
}
