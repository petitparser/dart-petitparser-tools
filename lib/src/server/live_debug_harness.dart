import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'live_eligibility.dart';

/// Prepared native Dart debug harness metadata returned to VS Code so it can
/// invoke `vscode.debug.startDebugging` with a `dart` launch configuration.
final class PreparedDebugHarness {
  const PreparedDebugHarness({
    required this.eligible,
    required this.targetLabel,
    required this.hasUnsavedChanges,
    required this.unsavedFiles,
    required this.eligibility,
    this.scriptPath,
    this.workingDirectory,
    this.packageConfigPath,
    this.libraryPath,
  });

  /// Whether a native Dart debug harness could be generated.
  final bool eligible;

  /// Human-readable target label (e.g. `CalcGrammar.expr` or `standaloneWord`).
  final String targetLabel;

  /// Whether any watched Dart file has unsaved in-memory overlay edits.
  final bool hasUnsavedChanges;

  /// Normalized paths of watched Dart files with unsaved overlay edits.
  final List<String> unsavedFiles;

  /// Full static eligibility payload (carrying `reasonKind`, `factoryKey`,
  /// `suggestedFactories`, etc. when ineligible).
  final LiveEligibilityResult eligibility;

  /// Absolute path to the generated `.dart_tool/petitparser_ide/debug_<hash>.dart`.
  final String? scriptPath;

  /// Package root containing `.dart_tool/package_config.json` (used as `cwd`).
  final String? workingDirectory;

  /// Absolute path to `.dart_tool/package_config.json`.
  final String? packageConfigPath;

  /// Canonical source library file path.
  final String? libraryPath;

  Map<String, Object?> toJson() => {
    'eligible': eligible,
    if (scriptPath != null) 'scriptPath': scriptPath,
    if (workingDirectory != null) 'workingDirectory': workingDirectory,
    if (packageConfigPath != null) 'packageConfigPath': packageConfigPath,
    'targetLabel': targetLabel,
    if (libraryPath != null) 'libraryPath': libraryPath,
    'hasUnsavedChanges': hasUnsavedChanges,
    'unsavedFiles': unsavedFiles,
    'eligibility': eligibility.toJson(),
  };
}

/// Manages ephemeral Level 2 native Dart debug harness scripts under
/// `<packageConfigRoot>/.dart_tool/petitparser_ide/debug_<hash>.dart`,
/// auto-pruning stale debug scripts on launch and disposal.
final class LiveDebugHarnessManager {
  LiveDebugHarnessManager({this.staleScriptMaxAge = const Duration(hours: 2)});

  /// Age threshold after which untracked `debug_*.dart` scripts left behind by
  /// crashed or prior sessions are automatically pruned on launch.
  final Duration staleScriptMaxAge;

  final Set<String> _trackedScripts = {};
  final Set<String> _knownHarnessDirs = {};
  int _seq = 0;

  /// Generates `.dart_tool/petitparser_ide/debug_<hash>.dart` for [eligibility]
  /// pre-loaded with [input], [ruleName], and [optimized], after pruning stale
  /// debug scripts in the same `.dart_tool/petitparser_ide/` directory.
  PreparedDebugHarness prepare({
    required LiveEligibilityResult eligibility,
    required String input,
    String? grammarName,
    String? ruleName,
    bool optimized = false,
  }) {
    if (!eligibility.eligible) {
      return PreparedDebugHarness(
        eligible: false,
        targetLabel: eligibility.targetLabel,
        hasUnsavedChanges: eligibility.hasUnsavedChanges,
        unsavedFiles: eligibility.unsavedFiles,
        eligibility: eligibility,
      );
    }

    final packageConfigRoot = eligibility.packageConfigRoot;
    final packageConfigPath = eligibility.packageConfigPath;
    final instantiationExpr = eligibility.instantiationExpression;
    final libraryPath = eligibility.libraryPath;
    if (packageConfigRoot == null ||
        packageConfigPath == null ||
        instantiationExpr == null ||
        libraryPath == null) {
      throw StateError('Incomplete Live debug harness build plan.');
    }

    final harnessDir = p.join(
      packageConfigRoot,
      '.dart_tool',
      'petitparser_ide',
    );
    Directory(harnessDir).createSync(recursive: true);
    _knownHarnessDirs.add(harnessDir);

    final gitignore = File(p.join(harnessDir, '.gitignore'));
    if (!gitignore.existsSync()) {
      gitignore.writeAsStringSync('*\n');
    }

    // Prune stale debug scripts from prior sessions before writing the new one.
    _pruneStaleInDir(harnessDir);

    final hasClassDispatch =
        eligibility.isGrammarTarget || eligibility.isImplicitClassTarget;
    final effectiveRule = hasClassDispatch
        ? (ruleName != null && ruleName.isNotEmpty
              ? ruleName
              : eligibility.resolvedRuleName)
        : null;
    final grammarClassName =
        hasClassDispatch && grammarName != null && !grammarName.startsWith('_')
        ? grammarName
        : (hasClassDispatch && eligibility.targetLabel.isNotEmpty
              ? eligibility.targetLabel.split('.').first
              : null);

    final hashInput =
        '$packageConfigRoot|$libraryPath|${eligibility.factoryKey}|'
        '$instantiationExpr|${eligibility.isImplicitClassTarget}|'
        '${eligibility.extraImports.join(';')}|${effectiveRule ?? ''}|'
        '$optimized|${++_seq}|$input';
    final fileHash = _fnv1a64Hex(hashInput);
    final scriptPath = p.normalize(
      p.absolute(p.join(harnessDir, 'debug_$fileHash.dart')),
    );

    final source = generateDebugHarnessSource(
      importUri: eligibility.libraryImportUri,
      instantiationExpression: instantiationExpr,
      isGrammarTarget: eligibility.isGrammarTarget,
      isImplicitClassTarget: eligibility.isImplicitClassTarget,
      grammarClassName: grammarClassName,
      hasCustomFactory: eligibility.factoryExpression != null,
      ruleName: effectiveRule,
      publicRuleNames: eligibility.publicRuleNames,
      publicFieldRuleNames: eligibility.publicFieldRuleNames,
      extraImports: eligibility.extraImports,
      targetLabel: eligibility.targetLabel,
      input: input,
      optimized: optimized,
    );
    File(scriptPath).writeAsStringSync(source);
    _trackedScripts.add(scriptPath);

    return PreparedDebugHarness(
      eligible: true,
      scriptPath: scriptPath,
      workingDirectory: packageConfigRoot,
      packageConfigPath: packageConfigPath,
      targetLabel: eligibility.targetLabel,
      libraryPath: libraryPath,
      hasUnsavedChanges: eligibility.hasUnsavedChanges,
      unsavedFiles: eligibility.unsavedFiles,
      eligibility: eligibility,
    );
  }

  /// Deletes a specific generated debug script (e.g. when its VS Code debug
  /// session terminates), or deletes all tracked debug scripts when
  /// [scriptPath] is omitted.
  int cleanup({String? scriptPath}) {
    var removed = 0;
    if (scriptPath != null && scriptPath.isNotEmpty) {
      final normalized = p.normalize(p.absolute(scriptPath));
      if (_isSafeDebugScriptPath(normalized)) {
        _trackedScripts.remove(normalized);
        if (_tryDeleteFile(normalized)) {
          removed++;
        }
      }
      return removed;
    }

    for (final tracked in _trackedScripts.toList(growable: false)) {
      _trackedScripts.remove(tracked);
      if (_tryDeleteFile(tracked)) {
        removed++;
      }
    }
    return removed;
  }

  /// Deletes all tracked debug scripts and prunes stale scripts from all
  /// directories touched by this manager.
  void dispose() {
    cleanup();
    for (final dir in _knownHarnessDirs.toList(growable: false)) {
      _pruneStaleInDir(dir);
    }
    _knownHarnessDirs.clear();
  }

  void _pruneStaleInDir(String harnessDir) {
    final dir = Directory(harnessDir);
    if (!dir.existsSync()) return;
    final cutoff = DateTime.now().subtract(staleScriptMaxAge);
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.startsWith('debug_') || !name.endsWith('.dart')) continue;
        final normalized = p.normalize(p.absolute(entity.path));
        if (_trackedScripts.contains(normalized)) continue;
        try {
          final modified = entity.lastModifiedSync();
          if (modified.isBefore(cutoff)) {
            entity.deleteSync();
          }
        } catch (_) {
          // Best-effort stale cleanup.
        }
      }
    } catch (_) {
      // Ignore directory listing races.
    }
  }

  static bool _isSafeDebugScriptPath(String normalizedPath) {
    final name = p.basename(normalizedPath);
    final parent = p.basename(p.dirname(normalizedPath));
    final grandParent = p.basename(p.dirname(p.dirname(normalizedPath)));
    return name.startsWith('debug_') &&
        name.endsWith('.dart') &&
        parent == 'petitparser_ide' &&
        grandParent == '.dart_tool';
  }

  static bool _tryDeleteFile(String path) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
        return true;
      }
    } catch (_) {
      // Best-effort cleanup.
    }
    return false;
  }

  static String _fnv1a64Hex(String input) {
    final bytes = utf8.encode(input);
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 ^= (b + 0x5a) & 0xff;
      h2 = (h2 * 0x01000193) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }
}

/// Generates a clean, minimal single-shot Dart debug script pre-loaded with
/// the target parser/rule and [input] so developers can set breakpoints
/// directly inside `.map()`, `.where()`, and custom `Parser.parseOn()` code.
String generateDebugHarnessSource({
  required String importUri,
  required String instantiationExpression,
  required bool isGrammarTarget,
  bool isImplicitClassTarget = false,
  required String? grammarClassName,
  required bool hasCustomFactory,
  required String? ruleName,
  required List<String> publicRuleNames,
  List<String> publicFieldRuleNames = const [],
  List<String> extraImports = const [],
  required String targetLabel,
  required String input,
  required bool optimized,
}) {
  final parsedFactory = LiveEligibilityChecker.splitFactoryImports(
    instantiationExpression,
  );
  final effectiveExpr = parsedFactory.expression;
  final allExtraImports = <String>[...extraImports, ...parsedFactory.imports];
  final extraImportsBlock = allExtraImports.isEmpty
      ? ''
      : '\n${allExtraImports.join('\n')}\n';
  final escapedUri = _dartStringLiteral(importUri);
  final escapedInput = _dartStringLiteral(input);
  final hasClassDispatch = isGrammarTarget || isImplicitClassTarget;
  final canDispatchSpecificRule =
      hasClassDispatch &&
      grammarClassName != null &&
      grammarClassName.isNotEmpty &&
      !grammarClassName.startsWith('_') &&
      ruleName != null &&
      ruleName.isNotEmpty &&
      (isImplicitClassTarget || ruleName != 'start') &&
      (publicRuleNames.contains(ruleName) ||
          publicFieldRuleNames.contains(ruleName));
  final isFieldRule =
      canDispatchSpecificRule &&
      !publicRuleNames.contains(ruleName) &&
      publicFieldRuleNames.contains(ruleName);

  final createTargetCode = 'Object? _ppCreateTarget() => ($effectiveExpr);';
  final buildBody = StringBuffer();
  if (isGrammarTarget && !hasCustomFactory) {
    buildBody.writeln('  final dynamic _ppDefinition = _ppCreateTarget();');
    if (canDispatchSpecificRule) {
      final expr = isFieldRule
          ? '_ppDefinition.$ruleName'
          : '_pp.ref0(_ppDefinition.$ruleName)';
      buildBody.writeln(
        '  final _pp.Parser<dynamic> _ppParser = '
        '_ppDefinition.buildFrom($expr);',
      );
    } else {
      buildBody.writeln(
        '  final _pp.Parser<dynamic> _ppParser = _ppDefinition.build();',
      );
    }
  } else {
    buildBody.writeln('  final Object? _ppTarget = _ppCreateTarget();');
    buildBody.writeln('  final _pp.Parser<dynamic> _ppParser;');
    buildBody.writeln('  if (_ppTarget is _pp.Parser<dynamic>) {');
    buildBody.writeln('    _pp.Parser<dynamic> _ppResolved;');
    buildBody.writeln('    try {');
    buildBody.writeln('      _ppResolved = _pp.resolve(_ppTarget);');
    buildBody.writeln('    } on StateError {');
    buildBody.writeln('      _ppResolved = _ppTarget;');
    buildBody.writeln('    }');
    buildBody.writeln('    _ppParser = _ppResolved;');
    if (canDispatchSpecificRule) {
      final expr = isFieldRule
          ? '_ppTarget.$ruleName'
          : '_pp.ref0(_ppTarget.$ruleName)';
      buildBody.writeln('  } else if (_ppTarget is $grammarClassName) {');
      if (isImplicitClassTarget) {
        buildBody.writeln('    _ppParser = _pp.resolve($expr);');
      } else {
        buildBody.writeln('    _ppParser = _ppTarget.buildFrom($expr);');
      }
    }
    buildBody.writeln(
      '  } else if (_ppTarget is _pp.GrammarDefinition<dynamic>) {',
    );
    buildBody.writeln('    _ppParser = _ppTarget.build();');
    buildBody.writeln('  } else {');
    buildBody.writeln(
      "    throw StateError('Debug target must evaluate to a GrammarDefinition or Parser, got \${_ppTarget.runtimeType}.');",
    );
    buildBody.writeln('  }');
  }

  if (optimized) {
    buildBody.writeln('  return _pp_ref.optimize(_ppParser);');
  } else {
    buildBody.writeln('  return _ppParser;');
  }

  final reflectionImport = optimized
      ? "import 'package:petitparser/reflection.dart' as _pp_ref;\n"
      : '';

  final safeCommentLabel = targetLabel
      .replaceAll('\n', ' ')
      .replaceAll('\r', ' ');
  final escapedLabel = _dartStringLiteral(targetLabel);

  return '''
// GENERATED EPHEMERAL PETITPARSER DEBUG HARNESS — DO NOT COMMIT
// Target: $safeCommentLabel
// Located under .dart_tool/petitparser_ide/ and auto-pruned by PetitParser Tools.
// ignore_for_file: unused_import, avoid_print, unnecessary_cast, undefined_hidden_name

import 'package:petitparser/petitparser.dart' as _pp;
$reflectionImport
import $escapedUri hide main;$extraImportsBlock
$createTargetCode

_pp.Parser<dynamic> _buildDebugParser() {
$buildBody}

void main() {
  const targetLabel = $escapedLabel;
  const input = $escapedInput;
  final parser = _buildDebugParser();
  // Set breakpoints in your grammar's .map(), .where(), or parseOn() methods.
  final result = parser.parse(input);
  if (result is _pp.Success) {
    final isFullMatch = result.position == input.length;
    print(
      'PetitParser Debug (\$targetLabel): '
      '\${isFullMatch ? 'FULL MATCH' : 'PARTIAL MATCH'} '
      '(\${result.position}/\${input.length})',
    );
    print('Value (\${result.value.runtimeType}): \${result.value}');
  } else if (result is _pp.Failure) {
    print(
      'PetitParser Debug (\$targetLabel): '
      'FAILURE at offset \${result.position}: \${result.message}',
    );
  }
}
''';
}

/// Encodes [value] as a lossless single-quoted Dart string literal.
String _dartStringLiteral(String value) {
  final buf = StringBuffer("'");
  for (var i = 0; i < value.length; i++) {
    final cu = value.codeUnitAt(i);
    switch (cu) {
      case 0x5C: // \
        buf.write(r'\\');
      case 0x27: // '
        buf.write(r"\'");
      case 0x24: // $
        buf.write(r'\$');
      case 0x0A: // \n
        buf.write(r'\n');
      case 0x0D: // \r
        buf.write(r'\r');
      case 0x09: // \t
        buf.write(r'\t');
      case 0x08: // \b
        buf.write(r'\b');
      case 0x0C: // \f
        buf.write(r'\f');
      default:
        if (cu < 0x20 || cu == 0x7F || (cu >= 0xD800 && cu <= 0xDFFF)) {
          // Escape control characters and unpaired surrogates cleanly; handle
          // valid surrogate pairs as literal UTF-16 characters.
          if (cu >= 0xD800 &&
              cu <= 0xDBFF &&
              i + 1 < value.length &&
              value.codeUnitAt(i + 1) >= 0xDC00 &&
              value.codeUnitAt(i + 1) <= 0xDFFF) {
            buf.writeCharCode(cu);
            buf.writeCharCode(value.codeUnitAt(++i));
          } else {
            buf.write(r'\u');
            buf.write(cu.toRadixString(16).padLeft(4, '0'));
          }
        } else {
          buf.writeCharCode(cu);
        }
    }
  }
  buf.write("'");
  return buf.toString();
}
