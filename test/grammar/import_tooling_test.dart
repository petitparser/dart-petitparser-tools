import 'dart:convert';
import 'dart:io';

import 'package:checks/checks.dart';
import 'package:dart_mcp/client.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_tools/petitparser_tools.dart';
import 'package:petitparser_tools/src/server/grammar_file_loader.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

void main() {
  group('Format detection & file loader', () {
    test(
      'detects all 5 formats by content heuristics and rejects unknown/empty',
      () {
        check(
          detectGrammarFormat(const [
            GrammarImportSource(content: 'grammar Foo;\nr : "a";'),
          ]),
        ).equals(GrammarFormat.antlr);
        check(
          detectGrammarFormat(const [
            GrammarImportSource(content: '%token A\n%%\nr : A ;\n'),
          ]),
        ).equals(GrammarFormat.yacc);
        check(
          detectGrammarFormat(const [
            GrammarImportSource(
              content: 'module.exports = grammar({ name: "x", rules: {} });',
            ),
          ]),
        ).equals(GrammarFormat.treeSitter);
        check(
          detectGrammarFormat(const [
            GrammarImportSource(content: '{"name":"x","rules":{}}'),
          ]),
        ).equals(GrammarFormat.treeSitterJson);
        check(
          detectGrammarFormat(const [
            GrammarImportSource(content: 'foo = "a" / "b"\n'),
          ]),
        ).equals(GrammarFormat.abnf);
        check(detectGrammarFormat(const [GrammarImportSource(content: '???')]))
            .isNull;
        check(() => importGrammar(const [])).throws<ArgumentError>();
        check(() => importGrammar(const [GrammarImportSource(content: '???')]))
            .throws<FormatException>();
      },
    );

    test('loadGrammarSourcesFromPaths reports missing files and resolver searches searchDirs case-insensitively', () {
      final dir = Directory.systemTemp.createTempSync('pp_loader_');
      try {
        final missing = loadGrammarSourcesFromPaths([
          p.join(dir.path, 'missing.g4'),
        ]);
        check(missing.sources).isEmpty;
        check(missing.errors).isNotEmpty;

        File(p.join(dir.path, 'mylexer.g4'))
            .writeAsStringSync('lexer grammar mylexer;\nID : [a-z]+ ;\n');
        final resolver = createFileSystemGrammarSourceResolver(
          searchDirs: [dir.path],
        );
        final found = resolver('MyLexer');
        check(found).isNotNull();
        check(found!.name).equals('MyLexer');
        check(resolver('NoSuch')).isNull;
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('CLI import command', () {
    test('imports split ANTLR4 grammar files to Dart and JSON IR', () async {
      final dir = Directory.systemTemp.createTempSync('pp_cli_import_');
      try {
        final lexFile = File(p.join(dir.path, 'TinyLexer.g4'))
          ..writeAsStringSync(
            'lexer grammar TinyLexer;\n'
            'NUM : [0-9]+ ;\n'
            'WS : [ \\t\\r\\n]+ -> skip ;\n',
          );
        final parseFile = File(p.join(dir.path, 'TinyParser.g4'))
          ..writeAsStringSync(
            'parser grammar TinyParser;\n'
            'options { tokenVocab = TinyLexer; }\n'
            'startRule : NUM EOF ;\n',
          );
        final outFile = File(p.join(dir.path, 'tiny_grammar.dart'));
        final out = StringBuffer();
        final err = StringBuffer();
        final code = await runPetitParserTools([
          'import',
          parseFile.path,
          '-o',
          outFile.path,
          '--analyze',
        ], output: CliOutput(out: out, err: err));
        check(code).equals(0);
        check(outFile.existsSync()).isTrue;
        check(outFile.readAsStringSync())
            .contains('class TinyParserGrammarDefinition');
        check(err.toString()).contains('Static analysis:');
        check(lexFile.existsSync()).isTrue;

        final jsonOut = StringBuffer();
        final jsonCode = await runPetitParserTools([
          'import',
          parseFile.path,
          '--json',
        ], output: CliOutput(out: jsonOut, err: StringBuffer()));
        check(jsonCode).equals(0);
        final decoded = decodeGrammarJson(jsonOut.toString());
        check(decoded.name).equals('TinyParser');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('IDE service & MCP importGrammar', () {
    test('dispatches all grammar formats via importGrammar', () {
      check(
        importGrammar(const [
          GrammarImportSource(content: "grammar A;\nr : 'a';\n", path: 'A.g4'),
        ]).name,
      ).equals('A');
      check(
        importGrammar(const [
          GrammarImportSource(content: 'r = "a"\n', path: 'b.abnf'),
        ]).rules,
      ).isNotEmpty;
      check(
        importGrammar(const [
          GrammarImportSource(content: "%%\nr : 'a' ;\n", path: 'c.y'),
        ]).rules,
      ).isNotEmpty;
      check(
        importGrammar(const [
          GrammarImportSource(
            content: "module.exports = grammar({ name: 'd', rules: { r: \$ => 'a' } });",
            path: 'grammar.js',
          ),
        ]).name,
      ).equals('d');
      check(
        importGrammar(const [
          GrammarImportSource(
            content: '{"name":"e","rules":{"r":{"type":"STRING","value":"a"}}}',
            path: 'grammar.json',
          ),
        ]).name,
      ).equals('e');
    });

    test('imports inline ANTLR4 source via worker isolate and returns structured errors', () async {
      final service = PetitParserIdeService();
      try {
        final res = await service.importGrammar(
          sources: const [
            {
              'content': 'grammar Demo;\nroot : ID EOF ;\nID : [a-z]+ ;\n',
              'name': 'Demo',
            },
          ],
          includeModelJson: true,
          runStaticAnalysis: true,
        );
        check(res['ok']).equals(true);
        check(res['format']).equals('antlr');
        check(res['grammarName']).equals('Demo');
        check(res['dartCode'] as String)
            .contains('class DemoGrammarDefinition');
        check(res['modelJson']).isNotNull();
        check(res['staticAnalysis']).isNotNull();

        final missingFile = await service.importGrammar(
          filePaths: const ['does_not_exist_12345.g4'],
        );
        check(missingFile['ok']).equals(false);

        final unknownFmt = await service.importGrammar(
          sources: const [
            {'content': '???'},
          ],
        );
        check(unknownFmt['ok']).equals(false);
      } finally {
        await service.dispose();
      }
    });

    test('exposes petitparser_import_grammar MCP tool', () async {
      final c2s = StreamChannelController<String>();
      final s2c = StreamChannelController<String>();
      final server = PetitParserMcpServer.fromStreamChannel(
        StreamChannel<String>(c2s.foreign.stream, s2c.local.sink),
      );
      final client = MCPClient(Implementation(name: 'test', version: '0.1.0'));
      final conn = client.connectServer(
        StreamChannel<String>(s2c.foreign.stream, c2s.local.sink),
      );

      try {
        await conn.initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: ClientCapabilities(),
            clientInfo: client.implementation,
          ),
        );
        final tools = await conn.listTools();
        check(tools.tools.map((t) => t.name))
            .contains('petitparser_import_grammar');

        final call = await conn.callTool(
          CallToolRequest(
            name: 'petitparser_import_grammar',
            arguments: {
              'sources': [
                {
                  'content': "grammar McpDemo;\nroot : 'hi' EOF ;\n",
                  'name': 'McpDemo',
                },
              ],
            },
          ),
        );
        check(call.isError ?? false).isFalse;
        final text = (call.content.first as TextContent).text;
        final payload = jsonDecode(text) as Map<String, Object?>;
        check(payload['ok']).equals(true);
        check(payload['grammarName']).equals('McpDemo');
      } finally {
        await conn.shutdown();
        await server.shutdown();
      }
    });
  });
}
