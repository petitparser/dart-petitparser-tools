import 'dart:io';

import 'package:analyzer/dart/element/element.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../static_analysis/static_analysis.dart';
import 'workspace_manager.dart';

/// Resolved static eligibility and build-plan metadata for running a target in
/// Live Mode without executing any user Dart code upfront.
final class LiveEligibilityResult {
  /// Creates a [LiveEligibilityResult].
  const LiveEligibilityResult({
    required this.eligible,
    required this.targetKind,
    required this.targetLabel,
    required this.libraryImportUri,
    required this.factoryKey,
    required this.suggestedFactories,
    required this.hasUnsavedChanges,
    required this.unsavedFiles,
    required this.hasFlutterImport,
    this.reasonKind,
    this.message,
    this.factoryExpression,
    this.packageConfigPath,
    this.packageConfigRoot,
    this.instantiationExpression,
    this.isGrammarTarget = false,
    this.isImplicitClassTarget = false,
    this.overridesBuild = false,
    this.publicRuleNames = const [],
    this.publicFieldRuleNames = const [],
    this.extraImports = const [],
    this.resolvedRuleName,
    this.libraryPath,
    this.watchedFiles = const [],
  });

  /// Whether Live Mode can compile and execute this target.
  final bool eligible;

  /// Machine-readable ineligibility reason when [eligible] is `false`.
  final String? reasonKind;

  /// Actionable human-readable explanation when [eligible] is `false` (or an
  /// informational hint when eligible).
  final String? message;

  /// Target classification: `'grammar'`, `'standalone'`, or `'factory'`.
  final String targetKind;

  /// Display label for the target (e.g. `CalcGrammar.expr` or `standaloneWord`).
  final String targetLabel;

  /// Import URI for the defining library (e.g. `package:my_pkg/calc.dart` or
  /// relative path from `.dart_tool/petitparser_ide/`).
  final String libraryImportUri;

  /// Canonical key for configuring a custom factory in
  /// `petitparser.live.factories` (e.g. `package:my_pkg/calc.dart#CalcGrammar`).
  final String factoryKey;

  /// Matched custom factory expression, if one was supplied via settings or RPC.
  final String? factoryExpression;

  /// Suggested Dart factory expressions (e.g. public named zero-arg constructors
  /// or parameter stubs) surfaced in VS Code Quick Picks.
  final List<String> suggestedFactories;

  /// Whether the defining library, its parts, or any resolved in-project
  /// dependency has unsaved in-memory overlay edits differing from disk.
  final bool hasUnsavedChanges;

  /// Normalized file paths of files with unsaved changes relative to disk.
  final List<String> unsavedFiles;

  /// Whether `dart:ui` or `package:flutter/...` appears in the transitive
  /// import/export graph of the defining library.
  final bool hasFlutterImport;

  /// Absolute path to `.dart_tool/package_config.json`, if discovered.
  final String? packageConfigPath;

  /// Directory containing `.dart_tool/package_config.json`.
  final String? packageConfigRoot;

  // --- Internal runner-generation fields (not serialized over JSON-RPC) ---

  /// Dart expression evaluated in the generated harness to instantiate the
  /// `GrammarDefinition` or `Parser`.
  @internal
  final String? instantiationExpression;

  /// Whether the target is a `GrammarDefinition` subclass (or custom factory
  /// targeting a grammar).
  @internal
  final bool isGrammarTarget;

  /// Whether the target is an implicit non-`GrammarDefinition` parser class
  /// whose public parser methods/fields can be dispatched via
  /// `_resolveWithLabels`.
  @internal
  final bool isImplicitClassTarget;

  /// Whether the target `GrammarDefinition` overrides `build()` or `buildFrom()`.
  @internal
  final bool overridesBuild;

  /// All public zero-arg parser method names on the target grammar (used to
  /// build a static parser-dispatch switch and label map in the warm runner).
  @internal
  final List<String> publicRuleNames;

  /// All public `Parser` field/getter names on the target grammar that were
  /// promoted to auxiliary parsers (dispatched via `def.buildFrom(def.name)`).
  @internal
  final List<String> publicFieldRuleNames;

  /// Additional Dart `import` directives injected into generated harnesses
  /// (such as the package barrel library when evaluating a custom factory).
  @internal
  final List<String> extraImports;

  /// Resolved rule name to run when targeting a grammar.
  @internal
  final String? resolvedRuleName;

  /// Canonical defining library file path on disk.
  @internal
  final String? libraryPath;

  /// Disk file paths whose content hash invalidates the warm resident runner.
  @internal
  final List<String> watchedFiles;

  /// Serializes the public JSON-RPC contract payload.
  Map<String, Object?> toJson() => {
    'eligible': eligible,
    if (reasonKind != null) 'reasonKind': reasonKind,
    if (message != null) 'message': message,
    'targetKind': targetKind,
    'targetLabel': targetLabel,
    'libraryImportUri': libraryImportUri,
    'factoryKey': factoryKey,
    if (factoryExpression != null) 'factoryExpression': factoryExpression,
    'suggestedFactories': suggestedFactories,
    'hasUnsavedChanges': hasUnsavedChanges,
    'unsavedFiles': unsavedFiles,
    'watchedFiles': watchedFiles,
    'hasFlutterImport': hasFlutterImport,
    if (packageConfigPath != null) 'packageConfigPath': packageConfigPath,
  };
}

/// Performs purely static `LibraryElement` / `ClassElement` eligibility checks
/// for Live Mode without ever executing user code.
abstract final class LiveEligibilityChecker {
  static final RegExp _leadingImportPattern = RegExp(
    r'''^\s*(import\s+(['"])[^'"]+\2(?:\s+(?:deferred\s+)?as\s+[A-Za-z_$]\w*)?(?:\s+(?:show|hide)\s+[A-Za-z_$]\w*(?:\s*,\s*[A-Za-z_$]\w*)*)*\s*;)''',
  );

  /// Splits zero or more leading Dart `import` directives from a custom
  /// Live/Debug factory expression.
  ///
  /// If removing leading imports would leave an empty expression, returns no
  /// extracted imports and preserves the trimmed original string so downstream
  /// error reporting stays clear.
  static ({List<String> imports, String expression}) splitFactoryImports(
    String raw,
  ) {
    final imports = <String>[];
    var rest = raw;
    while (true) {
      final match = _leadingImportPattern.firstMatch(rest);
      if (match == null) break;
      imports.add(match.group(1)!);
      rest = rest.substring(match.end);
    }
    final expr = rest.trim();
    if (expr.isEmpty) {
      return (imports: const [], expression: raw.trim());
    }
    return (imports: imports, expression: expr);
  }

  /// Inspects [bundle] and determines whether the selected grammar/rule or
  /// standalone parser can be compiled and executed by the warm Live
  /// runner.
  static LiveEligibilityResult check({
    required ResolvedGrammarBundle bundle,
    required WorkspaceAnalysisManager workspace,
    String? grammarName,
    String? ruleName,
    String? parserName,
    String? factoryExpression,
    Map<String, String>? factories,
  }) {
    final libraryPath = p.normalize(p.absolute(bundle.libraryPath));
    final pkgConfig = _findPackageConfig(libraryPath, bundle.contextRoot);
    final packageConfigPath = pkgConfig?.configPath;
    final packageConfigRoot = pkgConfig?.rootDir;

    final nearestPkgRoot = _findNearestPackageRoot(
      libraryPath,
      bundle.contextRoot,
    );
    final packageName = _readPackageName(nearestPkgRoot);
    final harnessDir = packageConfigRoot != null
        ? p.join(packageConfigRoot, '.dart_tool', 'petitparser_ide')
        : p.join(nearestPkgRoot, '.dart_tool', 'petitparser_ide');
    final importUri = _computeHarnessImportUri(
      libraryPath: libraryPath,
      packageRoot: nearestPkgRoot,
      packageName: packageName,
      harnessDir: harnessDir,
    );
    final relFromPkg = _posixRelative(libraryPath, nearestPkgRoot);
    final factoryKeyPrefix = importUri.startsWith('package:')
        ? importUri
        : relFromPkg;

    final watchedFiles = _collectWatchedFiles(bundle, packageConfigPath);
    final unsavedFiles = _collectUnsavedFiles(bundle, workspace, watchedFiles);
    final hasUnsavedChanges = unsavedFiles.isNotEmpty;
    final flutterUri = _findTransitiveFlutterImport(bundle.libraryElement);
    final hasFlutterImport = flutterUri != null;

    // Determine whether we are targeting a standalone parser or a grammar.
    final bool isStandaloneSelection =
        parserName != null ||
        (grammarName == null &&
            ruleName == null &&
            bundle.evaluation.grammars.isEmpty &&
            bundle.evaluation.standaloneParsers.isNotEmpty);

    if (isStandaloneSelection) {
      return _checkStandalone(
        bundle: bundle,
        libraryPath: libraryPath,
        importUri: importUri,
        factoryKeyPrefix: factoryKeyPrefix,
        relFromPkg: relFromPkg,
        parserName: parserName,
        explicitFactory: factoryExpression,
        factories: factories,
        hasFlutterImport: hasFlutterImport,
        flutterUri: flutterUri,
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    return _checkGrammar(
      bundle: bundle,
      libraryPath: libraryPath,
      importUri: importUri,
      factoryKeyPrefix: factoryKeyPrefix,
      relFromPkg: relFromPkg,
      grammarName: grammarName,
      ruleName: ruleName,
      explicitFactory: factoryExpression,
      factories: factories,
      hasFlutterImport: hasFlutterImport,
      flutterUri: flutterUri,
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      watchedFiles: watchedFiles,
    );
  }

  static LiveEligibilityResult _checkGrammar({
    required ResolvedGrammarBundle bundle,
    required String libraryPath,
    required String importUri,
    required String factoryKeyPrefix,
    required String relFromPkg,
    required String? grammarName,
    required String? ruleName,
    required String? explicitFactory,
    required Map<String, String>? factories,
    required bool hasFlutterImport,
    required String? flutterUri,
    required bool hasUnsavedChanges,
    required List<String> unsavedFiles,
    required String? packageConfigPath,
    required String? packageConfigRoot,
    required List<String> watchedFiles,
  }) {
    final grammars = bundle.evaluation.grammars;
    if (grammars.isEmpty) {
      final fallbackSymbol = grammarName ?? 'start';
      final fallbackFactoryKey = '$factoryKeyPrefix#$fallbackSymbol';
      final matchedFactory = _lookupFactory(
        explicitFactory: explicitFactory,
        factories: factories,
        importUri: importUri,
        relFromPkg: relFromPkg,
        basename: p.basename(libraryPath),
        symbolName: fallbackSymbol,
      );
      final envFailure = _checkEnvironment(
        libraryPath: libraryPath,
        importUri: importUri,
        targetKind: matchedFactory != null ? 'factory' : 'grammar',
        targetLabel: grammarName ?? p.basename(libraryPath),
        factoryKey: fallbackFactoryKey,
        factoryExpression: matchedFactory,
        hasFlutterImport: hasFlutterImport,
        flutterUri: flutterUri,
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
      if (envFailure != null) return envFailure;

      if (matchedFactory != null) {
        final barrelImport = _computePackageBarrelImport(
          libraryElement: bundle.libraryElement,
          libraryPath: libraryPath,
          importUri: importUri,
        );
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'factory',
          targetLabel: grammarName ?? p.basename(libraryPath),
          libraryImportUri: importUri,
          factoryKey: fallbackFactoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: matchedFactory,
          isGrammarTarget: false,
          extraImports: barrelImport == null ? const [] : [barrelImport],
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }

      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'target_not_found',
        message:
            "No GrammarDefinition or standalone Parser found in '$libraryPath'.",
        targetKind: 'grammar',
        targetLabel: grammarName ?? p.basename(libraryPath),
        libraryImportUri: importUri,
        factoryKey: fallbackFactoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: hasFlutterImport,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    EvaluatedGrammar? grammar;
    if (grammarName == null) {
      for (final g in grammars) {
        if (!g.isMixin && g.startRuleKey != null) {
          grammar = g;
          break;
        }
      }
      grammar ??= grammars.first;
    } else {
      for (final g in grammars) {
        if (g.name == grammarName) {
          grammar = g;
          break;
        }
      }
    }

    if (grammar == null) {
      final fallbackSymbol = grammarName ?? 'start';
      final fallbackFactoryKey = '$factoryKeyPrefix#$fallbackSymbol';
      final matchedFactory = _lookupFactory(
        explicitFactory: explicitFactory,
        factories: factories,
        importUri: importUri,
        relFromPkg: relFromPkg,
        basename: p.basename(libraryPath),
        symbolName: fallbackSymbol,
      );
      if (matchedFactory != null) {
        final envFailure = _checkEnvironment(
          libraryPath: libraryPath,
          importUri: importUri,
          targetKind: 'factory',
          targetLabel: fallbackSymbol,
          factoryKey: fallbackFactoryKey,
          factoryExpression: matchedFactory,
          hasFlutterImport: hasFlutterImport,
          flutterUri: flutterUri,
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          watchedFiles: watchedFiles,
        );
        if (envFailure != null) return envFailure;

        final barrelImport = _computePackageBarrelImport(
          libraryElement: bundle.libraryElement,
          libraryPath: libraryPath,
          importUri: importUri,
        );
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'factory',
          targetLabel: fallbackSymbol,
          libraryImportUri: importUri,
          factoryKey: fallbackFactoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: matchedFactory,
          isGrammarTarget: false,
          extraImports: barrelImport == null ? const [] : [barrelImport],
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }

      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'target_not_found',
        message:
            "Grammar '$grammarName' not found in '$libraryPath'. "
            'Available grammars: ${grammars.map((g) => g.name).join(', ')}.',
        targetKind: 'grammar',
        targetLabel: grammarName ?? p.basename(libraryPath),
        libraryImportUri: importUri,
        factoryKey: fallbackFactoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: hasFlutterImport,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    final factoryKey = '$factoryKeyPrefix#${grammar.name}';
    final resolvedRule =
        ruleName ??
        grammar.startRuleKey?.name ??
        grammar.rules.keys.firstOrNull?.name;
    final targetLabel = resolvedRule != null
        ? '${grammar.name}.$resolvedRule'
        : grammar.name;

    // Implicit grammars (connected top-level parser variables/getters/functions
    // like `uri.dart`, or non-grammar class parser members) are instantiated
    // directly as standalone expressions rather than `GrammarDefinition.build()`.
    if (grammar.isImplicit) {
      return _checkImplicitGrammar(
        bundle: bundle,
        grammar: grammar,
        libraryPath: libraryPath,
        importUri: importUri,
        factoryKeyPrefix: factoryKeyPrefix,
        relFromPkg: relFromPkg,
        resolvedRule: resolvedRule ?? grammar.name,
        explicitFactory: explicitFactory,
        factories: factories,
        hasFlutterImport: hasFlutterImport,
        flutterUri: flutterUri,
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    final matchedFactory = _lookupFactory(
      explicitFactory: explicitFactory,
      factories: factories,
      importUri: importUri,
      relFromPkg: relFromPkg,
      basename: p.basename(libraryPath),
      symbolName: grammar.name,
    );

    // Locate the resolved ClassElement if present in this library or its exports.
    final classElement = _findClassElement(bundle.libraryElement, grammar.name);
    final publicRuleNames = <String>[
      for (final key in grammar.rules.keys)
        if (!key.name.startsWith('_') &&
            (classElement == null ||
                _isZeroArgCallableMethod(
                  classElement,
                  key.name,
                  bundle.libraryElement,
                )))
          key.name,
    ];
    final publicFieldRuleNames = <String>[
      if (classElement != null)
        for (final key in grammar.rules.keys)
          if (!key.name.startsWith('_') &&
              !publicRuleNames.contains(key.name) &&
              _isPublicParserGetter(
                classElement,
                key.name,
                bundle.libraryElement,
              ))
            key.name,
    ];

    // 1. Validate rule selection upfront (parametrized / missing / private).
    if (ruleName != null) {
      final analysis = bundle.ruleAnalyses[grammar]!;
      final lookup = analysis.lookupByName(ruleName);
      if (lookup is RuleLookupParametrized) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'parametrized_parser',
          message: lookup.message,
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: hasFlutterImport,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }
      if (lookup is RuleLookupNotFound) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'target_not_found',
          message: lookup.message,
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: hasFlutterImport,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }
      if (ruleName.startsWith('_')) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'private_rule',
          message:
              "Private parser '$ruleName' on '${grammar.name}' cannot be "
              'invoked by the external Live runner. Select a public '
              'parser (such as start) or stay in Static Mode.',
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: hasFlutterImport,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }
      if (classElement != null &&
          !publicRuleNames.contains(ruleName) &&
          !publicFieldRuleNames.contains(ruleName)) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'auxiliary_rule',
          message:
              "Parser '$ruleName' is an external or non-member helper "
              "referenced by '${grammar.name}' and cannot be invoked directly "
              "on '${grammar.name}' in Live Mode. Select a public "
              "parser on '${grammar.name}' or stay in Static Mode.",
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: hasFlutterImport,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }
    }

    // 2. Environment prerequisites: Flutter transitive imports, disk file, package_config.json.
    final envFailure = _checkEnvironment(
      libraryPath: libraryPath,
      importUri: importUri,
      targetKind: matchedFactory != null ? 'factory' : 'grammar',
      targetLabel: targetLabel,
      factoryKey: factoryKey,
      factoryExpression: matchedFactory,
      hasFlutterImport: hasFlutterImport,
      flutterUri: flutterUri,
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      watchedFiles: watchedFiles,
    );
    if (envFailure != null) return envFailure;

    final overridesBuild =
        classElement != null && _classOverridesBuild(classElement);

    // 3. If a custom factory expression was configured, allow it directly!
    if (matchedFactory != null) {
      final barrelImport = _computePackageBarrelImport(
        libraryElement: bundle.libraryElement,
        libraryPath: libraryPath,
        importUri: importUri,
      );
      return LiveEligibilityResult(
        eligible: true,
        targetKind: 'factory',
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: matchedFactory,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        instantiationExpression: matchedFactory,
        isGrammarTarget: true,
        overridesBuild: overridesBuild,
        publicRuleNames: publicRuleNames,
        publicFieldRuleNames: publicFieldRuleNames,
        extraImports: barrelImport == null ? const [] : [barrelImport],
        resolvedRuleName: resolvedRule,
        libraryPath: libraryPath,
        watchedFiles: watchedFiles,
      );
    }

    // 4. Static ClassElement / Mixin eligibility checks.
    if (grammar.isMixin) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'mixin',
        message:
            "Mixin '${grammar.name}' cannot be instantiated directly in Live "
            'Dart Mode. Select a concrete GrammarDefinition subclass or '
            'configure petitparser.live.factories.',
        targetKind: 'grammar',
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    if (grammar.name.startsWith('_')) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'private_class',
        message:
            "Private class '${grammar.name}' cannot be imported by the Live "
            'Dart runner — make it public, expose a public top-level factory '
            'in petitparser.live.factories, or stay in Static Mode.',
        targetKind: 'grammar',
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    if (classElement != null) {
      final ctorCheck = _inspectClassInstantiation(classElement);
      if (!ctorCheck.canAutoInstantiate) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: ctorCheck.reasonKind,
          message: ctorCheck.message,
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: ctorCheck.suggestedFactories,
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }
    } else if (grammar.isAbstract) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'abstract_class',
        message:
            "Abstract class '${grammar.name}' cannot be instantiated "
            'automatically. Configure a factory in petitparser.live.factories '
            'or select a concrete subclass.',
        targetKind: 'grammar',
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    return LiveEligibilityResult(
      eligible: true,
      targetKind: 'grammar',
      targetLabel: targetLabel,
      libraryImportUri: importUri,
      factoryKey: factoryKey,
      suggestedFactories: const [],
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      hasFlutterImport: false,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      instantiationExpression: '${grammar.name}()',
      isGrammarTarget: true,
      overridesBuild: overridesBuild,
      publicRuleNames: publicRuleNames,
      publicFieldRuleNames: publicFieldRuleNames,
      resolvedRuleName: resolvedRule,
      libraryPath: libraryPath,
      watchedFiles: watchedFiles,
    );
  }

  static LiveEligibilityResult _checkImplicitGrammar({
    required ResolvedGrammarBundle bundle,
    required EvaluatedGrammar grammar,
    required String libraryPath,
    required String importUri,
    required String factoryKeyPrefix,
    required String relFromPkg,
    required String resolvedRule,
    required String? explicitFactory,
    required Map<String, String>? factories,
    required bool hasFlutterImport,
    required String? flutterUri,
    required bool hasUnsavedChanges,
    required List<String> unsavedFiles,
    required String? packageConfigPath,
    required String? packageConfigRoot,
    required List<String> watchedFiles,
  }) {
    final ownerClass = !grammar.name.startsWith('_')
        ? _findClassElement(bundle.libraryElement, grammar.name)
        : null;
    final factoryKey = ownerClass != null
        ? '$factoryKeyPrefix#${grammar.name}'
        : '$factoryKeyPrefix#$resolvedRule';
    final targetLabel = ownerClass != null
        ? '${grammar.name}.$resolvedRule'
        : resolvedRule;
    final publicRuleNames = <String>[
      if (ownerClass != null)
        for (final key in grammar.rules.keys)
          if (!key.name.startsWith('_') &&
              _isZeroArgCallableMethod(
                ownerClass,
                key.name,
                bundle.libraryElement,
              ))
            key.name,
    ];
    final publicFieldRuleNames = <String>[
      if (ownerClass != null)
        for (final key in grammar.rules.keys)
          if (!key.name.startsWith('_') &&
              !publicRuleNames.contains(key.name) &&
              _isPublicParserGetter(
                ownerClass,
                key.name,
                bundle.libraryElement,
              ))
            key.name,
    ];

    final matchedFactory =
        _lookupFactory(
          explicitFactory: explicitFactory,
          factories: factories,
          importUri: importUri,
          relFromPkg: relFromPkg,
          basename: p.basename(libraryPath),
          symbolName: grammar.name,
        ) ??
        _lookupFactory(
          explicitFactory: explicitFactory,
          factories: factories,
          importUri: importUri,
          relFromPkg: relFromPkg,
          basename: p.basename(libraryPath),
          symbolName: resolvedRule,
        );

    final envFailure = _checkEnvironment(
      libraryPath: libraryPath,
      importUri: importUri,
      targetKind: matchedFactory != null
          ? 'factory'
          : (ownerClass != null ? 'grammar' : 'standalone'),
      targetLabel: targetLabel,
      factoryKey: factoryKey,
      factoryExpression: matchedFactory,
      hasFlutterImport: hasFlutterImport,
      flutterUri: flutterUri,
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      watchedFiles: watchedFiles,
    );
    if (envFailure != null) return envFailure;

    if (matchedFactory != null) {
      final barrelImport = _computePackageBarrelImport(
        libraryElement: bundle.libraryElement,
        libraryPath: libraryPath,
        importUri: importUri,
      );
      return LiveEligibilityResult(
        eligible: true,
        targetKind: 'factory',
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: matchedFactory,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        instantiationExpression: matchedFactory,
        isGrammarTarget: false,
        isImplicitClassTarget: ownerClass != null,
        publicRuleNames: publicRuleNames,
        publicFieldRuleNames: publicFieldRuleNames,
        extraImports: barrelImport == null ? const [] : [barrelImport],
        resolvedRuleName: resolvedRule,
        libraryPath: libraryPath,
        watchedFiles: watchedFiles,
      );
    }

    if (resolvedRule.startsWith('_')) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'private_declaration',
        message:
            "Parser '$resolvedRule' is library-private and cannot be "
            'imported by the Live harness. Select a public parser '
            'or stay in Static Mode.',
        targetKind: 'standalone',
        targetLabel: resolvedRule,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    // Check top-level variable/getter/function first (harness imports the
    // library unprefixed via `import '$escapedUri' hide main;`).
    for (final v in bundle.libraryElement.topLevelVariables) {
      if (v.name == resolvedRule) {
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'standalone',
          targetLabel: resolvedRule,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: [resolvedRule],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: resolvedRule,
          isGrammarTarget: false,
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }
    }
    for (final g in bundle.libraryElement.getters) {
      if (g.name == resolvedRule) {
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'standalone',
          targetLabel: resolvedRule,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: [resolvedRule],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: resolvedRule,
          isGrammarTarget: false,
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }
    }
    for (final fn in bundle.libraryElement.topLevelFunctions) {
      if (fn.name == resolvedRule) {
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'standalone',
          targetLabel: resolvedRule,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: ['$resolvedRule()'],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: '$resolvedRule()',
          isGrammarTarget: false,
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }
    }

    if (grammar.name.startsWith('_')) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'private_class',
        message:
            "Private class '${grammar.name}' cannot be imported by the Live "
            'runner — make it public, expose a public top-level factory '
            'in petitparser.live.factories, or stay in Static Mode.',
        targetKind: 'grammar',
        targetLabel: '${grammar.name}.$resolvedRule',
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    // Check implicit member grammars declared on a non-grammar public class.
    if (ownerClass != null) {
      for (final field in ownerClass.fields) {
        if (field.isStatic && field.name == resolvedRule) {
          final expr = '${grammar.name}.$resolvedRule';
          return LiveEligibilityResult(
            eligible: true,
            targetKind: 'standalone',
            targetLabel: expr,
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: [expr],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
            instantiationExpression: expr,
            isGrammarTarget: false,
            libraryPath: libraryPath,
            watchedFiles: watchedFiles,
          );
        }
      }
      for (final getter in ownerClass.getters) {
        if (getter.isStatic && getter.name == resolvedRule) {
          final expr = '${grammar.name}.$resolvedRule';
          return LiveEligibilityResult(
            eligible: true,
            targetKind: 'standalone',
            targetLabel: expr,
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: [expr],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
            instantiationExpression: expr,
            isGrammarTarget: false,
            libraryPath: libraryPath,
            watchedFiles: watchedFiles,
          );
        }
      }
      for (final method in ownerClass.methods) {
        if (method.isStatic &&
            method.name == resolvedRule &&
            method.formalParameters.every((p) => p.isOptional)) {
          final expr = '${grammar.name}.$resolvedRule()';
          return LiveEligibilityResult(
            eligible: true,
            targetKind: 'standalone',
            targetLabel: '${grammar.name}.$resolvedRule',
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: [expr],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
            instantiationExpression: expr,
            isGrammarTarget: false,
            libraryPath: libraryPath,
            watchedFiles: watchedFiles,
          );
        }
      }
      final ctorCheck = _inspectClassInstantiation(ownerClass);
      if (!ctorCheck.canAutoInstantiate) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: ctorCheck.reasonKind,
          message: ctorCheck.message,
          targetKind: 'grammar',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: ctorCheck.suggestedFactories,
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          watchedFiles: watchedFiles,
        );
      }
      if (publicRuleNames.contains(resolvedRule) ||
          publicFieldRuleNames.contains(resolvedRule)) {
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'standalone',
          targetLabel: targetLabel,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: ['${grammar.name}()'],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: '${grammar.name}()',
          isGrammarTarget: false,
          isImplicitClassTarget: true,
          publicRuleNames: publicRuleNames,
          publicFieldRuleNames: publicFieldRuleNames,
          resolvedRuleName: resolvedRule,
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }
    }

    return LiveEligibilityResult(
      eligible: false,
      reasonKind: 'target_not_found',
      message:
          "Parser '$resolvedRule' could not be resolved as a public "
          'top-level declaration for Live Mode.',
      targetKind: 'standalone',
      targetLabel: resolvedRule,
      libraryImportUri: importUri,
      factoryKey: factoryKey,
      suggestedFactories: const [],
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      hasFlutterImport: false,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      watchedFiles: watchedFiles,
    );
  }

  static LiveEligibilityResult _checkStandalone({
    required ResolvedGrammarBundle bundle,
    required String libraryPath,
    required String importUri,
    required String factoryKeyPrefix,
    required String relFromPkg,
    required String? parserName,
    required String? explicitFactory,
    required Map<String, String>? factories,
    required bool hasFlutterImport,
    required String? flutterUri,
    required bool hasUnsavedChanges,
    required List<String> unsavedFiles,
    required String? packageConfigPath,
    required String? packageConfigRoot,
    required List<String> watchedFiles,
  }) {
    final standalones = bundle.evaluation.standaloneParsers;
    EvaluatedStandaloneParser? standalone;
    if (parserName == null && standalones.isNotEmpty) {
      standalone = standalones.first;
    } else if (parserName != null) {
      for (final s in standalones) {
        if (s.name == parserName ||
            (s.enclosingName != null &&
                '${s.enclosingName}.${s.name}' == parserName)) {
          standalone = s;
          break;
        }
      }
    }

    if (standalone == null) {
      final requested = parserName ?? p.basename(libraryPath);
      final fallbackFactoryKey = '$factoryKeyPrefix#$requested';
      final matchedFactory = _lookupFactory(
        explicitFactory: explicitFactory,
        factories: factories,
        importUri: importUri,
        relFromPkg: relFromPkg,
        basename: p.basename(libraryPath),
        symbolName: requested,
      );
      final envFailure = _checkEnvironment(
        libraryPath: libraryPath,
        importUri: importUri,
        targetKind: matchedFactory != null ? 'factory' : 'standalone',
        targetLabel: requested,
        factoryKey: fallbackFactoryKey,
        factoryExpression: matchedFactory,
        hasFlutterImport: hasFlutterImport,
        flutterUri: flutterUri,
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
      if (envFailure != null) return envFailure;

      if (matchedFactory != null) {
        final barrelImport = _computePackageBarrelImport(
          libraryElement: bundle.libraryElement,
          libraryPath: libraryPath,
          importUri: importUri,
        );
        return LiveEligibilityResult(
          eligible: true,
          targetKind: 'factory',
          targetLabel: requested,
          libraryImportUri: importUri,
          factoryKey: fallbackFactoryKey,
          factoryExpression: matchedFactory,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
          instantiationExpression: matchedFactory,
          isGrammarTarget: false,
          extraImports: barrelImport == null ? const [] : [barrelImport],
          libraryPath: libraryPath,
          watchedFiles: watchedFiles,
        );
      }

      // Check if parserName refers to a parametrized top-level function or
      // class method skipped by SymbolicParserEvaluator.
      if (parserName != null) {
        final dotIndex = parserName.indexOf('.');
        if (dotIndex > 0 && dotIndex < parserName.length - 1) {
          final clsName = parserName.substring(0, dotIndex);
          final methodName = parserName.substring(dotIndex + 1);
          final cls = _findClassElement(bundle.libraryElement, clsName);
          if (cls != null) {
            for (final method in cls.methods) {
              if (method.name == methodName &&
                  method.formalParameters.any((p) => p.isRequired)) {
                final receiver = method.isStatic ? clsName : '$clsName()';
                final stub = _formatCallStub(
                  '$receiver.$methodName',
                  method.formalParameters,
                );
                return LiveEligibilityResult(
                  eligible: false,
                  reasonKind: 'parametrized_function',
                  message:
                      "Method '$parserName' requires parameters. Configure a "
                      'factory in petitparser.live.factories (e.g. $stub).',
                  targetKind: 'standalone',
                  targetLabel: parserName,
                  libraryImportUri: importUri,
                  factoryKey: fallbackFactoryKey,
                  suggestedFactories: [stub],
                  hasUnsavedChanges: hasUnsavedChanges,
                  unsavedFiles: unsavedFiles,
                  hasFlutterImport: false,
                  packageConfigPath: packageConfigPath,
                  packageConfigRoot: packageConfigRoot,
                );
              }
            }
          }
        } else {
          for (final fn in bundle.libraryElement.topLevelFunctions) {
            if (fn.name == parserName &&
                fn.formalParameters.any((p) => p.isRequired)) {
              final stub = _formatCallStub(parserName, fn.formalParameters);
              return LiveEligibilityResult(
                eligible: false,
                reasonKind: 'parametrized_function',
                message:
                    "Function '$parserName' requires parameters and cannot be "
                    'invoked automatically. Configure a factory in '
                    'petitparser.live.factories (e.g. $stub).',
                targetKind: 'standalone',
                targetLabel: parserName,
                libraryImportUri: importUri,
                factoryKey: fallbackFactoryKey,
                suggestedFactories: [stub],
                hasUnsavedChanges: hasUnsavedChanges,
                unsavedFiles: unsavedFiles,
                hasFlutterImport: false,
                packageConfigPath: packageConfigPath,
                packageConfigRoot: packageConfigRoot,
              );
            }
          }
        }
      }

      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'target_not_found',
        message:
            "Standalone parser '${parserName ?? ''}' not found in '$libraryPath'.",
        targetKind: 'standalone',
        targetLabel: requested,
        libraryImportUri: importUri,
        factoryKey: fallbackFactoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: hasFlutterImport,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    final qualifiedName = standalone.enclosingName != null
        ? '${standalone.enclosingName}.${standalone.name}'
        : standalone.name;
    final factoryKey = '$factoryKeyPrefix#$qualifiedName';
    final matchedFactory = _lookupFactory(
      explicitFactory: explicitFactory,
      factories: factories,
      importUri: importUri,
      relFromPkg: relFromPkg,
      basename: p.basename(libraryPath),
      symbolName: qualifiedName,
    );

    final envFailure = _checkEnvironment(
      libraryPath: libraryPath,
      importUri: importUri,
      targetKind: matchedFactory != null ? 'factory' : 'standalone',
      targetLabel: qualifiedName,
      factoryKey: factoryKey,
      factoryExpression: matchedFactory,
      hasFlutterImport: hasFlutterImport,
      flutterUri: flutterUri,
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
      watchedFiles: watchedFiles,
    );
    if (envFailure != null) return envFailure;

    if (matchedFactory != null) {
      final barrelImport = _computePackageBarrelImport(
        libraryElement: bundle.libraryElement,
        libraryPath: libraryPath,
        importUri: importUri,
      );
      return LiveEligibilityResult(
        eligible: true,
        targetKind: 'factory',
        targetLabel: qualifiedName,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: matchedFactory,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        instantiationExpression: matchedFactory,
        isGrammarTarget: false,
        extraImports: barrelImport == null ? const [] : [barrelImport],
        libraryPath: libraryPath,
        watchedFiles: watchedFiles,
      );
    }

    if (standalone.kind == StandaloneParserKind.localVariable ||
        standalone.kind == StandaloneParserKind.inlineInvocation ||
        standalone.kind == StandaloneParserKind.grammarBuildCall) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'inline_parser',
        message:
            "Inline/local parser '$qualifiedName' cannot be imported by the "
            'Live runner. Extract it to a public top-level declaration, '
            'configure petitparser.live.factories, or stay in Static Mode.',
        targetKind: 'standalone',
        targetLabel: qualifiedName,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    if (standalone.name.startsWith('_') ||
        (standalone.enclosingName?.startsWith('_') ?? false)) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'private_parser',
        message:
            "Private parser '$qualifiedName' cannot be imported by the Live "
            'Dart runner — make it public, expose a public factory in '
            'petitparser.live.factories, or stay in Static Mode.',
        targetKind: 'standalone',
        targetLabel: qualifiedName,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
      );
    }

    if (standalone.kind == StandaloneParserKind.topLevelVariable) {
      return LiveEligibilityResult(
        eligible: true,
        targetKind: 'standalone',
        targetLabel: qualifiedName,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        instantiationExpression: standalone.name,
        isGrammarTarget: false,
        libraryPath: libraryPath,
        watchedFiles: watchedFiles,
      );
    }

    if (standalone.kind == StandaloneParserKind.topLevelFunction) {
      // Check getter vs zero-arg function via LibraryElement.
      for (final getter in bundle.libraryElement.getters) {
        if (getter.name == standalone.name) {
          return LiveEligibilityResult(
            eligible: true,
            targetKind: 'standalone',
            targetLabel: qualifiedName,
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: const [],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
            instantiationExpression: standalone.name,
            isGrammarTarget: false,
            libraryPath: libraryPath,
            watchedFiles: watchedFiles,
          );
        }
      }
      for (final fn in bundle.libraryElement.topLevelFunctions) {
        if (fn.name == standalone.name) {
          final hasRequiredParams = fn.formalParameters.any(
            (p) => p.isRequired,
          );
          if (hasRequiredParams) {
            final stub = _formatCallStub(standalone.name, fn.formalParameters);
            return LiveEligibilityResult(
              eligible: false,
              reasonKind: 'parametrized_function',
              message:
                  "Function '${standalone.name}' requires parameters and "
                  'cannot be invoked automatically. Configure a factory in '
                  'petitparser.live.factories (e.g. $stub).',
              targetKind: 'standalone',
              targetLabel: qualifiedName,
              libraryImportUri: importUri,
              factoryKey: factoryKey,
              suggestedFactories: [stub],
              hasUnsavedChanges: hasUnsavedChanges,
              unsavedFiles: unsavedFiles,
              hasFlutterImport: false,
              packageConfigPath: packageConfigPath,
              packageConfigRoot: packageConfigRoot,
            );
          }
          return LiveEligibilityResult(
            eligible: true,
            targetKind: 'standalone',
            targetLabel: qualifiedName,
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: const [],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
            instantiationExpression: '${standalone.name}()',
            isGrammarTarget: false,
            libraryPath: libraryPath,
            watchedFiles: watchedFiles,
          );
        }
      }
    }

    // Class field / getter / method.
    final enclosingName = standalone.enclosingName;
    if (enclosingName != null) {
      final cls = _findClassElement(bundle.libraryElement, enclosingName);
      if (cls == null) {
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'abstract_class',
          message:
              "Enclosing declaration '$enclosingName' cannot be instantiated "
              'automatically. Configure petitparser.live.factories or stay '
              'in Static Mode.',
          targetKind: 'standalone',
          targetLabel: qualifiedName,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: const [],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }

      // Check field / getter / method on class.
      var isStatic = false;
      var isMethodCall = false;
      List<FormalParameterElement> methodParams = const [];

      for (final field in cls.fields) {
        if (field.name == standalone.name) {
          isStatic = field.isStatic;
          break;
        }
      }
      for (final getter in cls.getters) {
        if (getter.name == standalone.name) {
          isStatic = getter.isStatic;
          break;
        }
      }
      for (final method in cls.methods) {
        if (method.name == standalone.name) {
          isStatic = method.isStatic;
          isMethodCall = true;
          methodParams = method.formalParameters;
          break;
        }
      }

      if (isMethodCall && methodParams.any((p) => p.isRequired)) {
        final receiver = isStatic ? enclosingName : '$enclosingName()';
        final stub = _formatCallStub(
          '$receiver.${standalone.name}',
          methodParams,
        );
        return LiveEligibilityResult(
          eligible: false,
          reasonKind: 'parametrized_function',
          message:
              "Method '$qualifiedName' requires parameters. Configure a "
              'factory in petitparser.live.factories (e.g. $stub).',
          targetKind: 'standalone',
          targetLabel: qualifiedName,
          libraryImportUri: importUri,
          factoryKey: factoryKey,
          suggestedFactories: [stub],
          hasUnsavedChanges: hasUnsavedChanges,
          unsavedFiles: unsavedFiles,
          hasFlutterImport: false,
          packageConfigPath: packageConfigPath,
          packageConfigRoot: packageConfigRoot,
        );
      }

      if (!isStatic) {
        final ctorCheck = _inspectClassInstantiation(cls);
        if (!ctorCheck.canAutoInstantiate) {
          return LiveEligibilityResult(
            eligible: false,
            reasonKind: ctorCheck.reasonKind,
            message: ctorCheck.message,
            targetKind: 'standalone',
            targetLabel: qualifiedName,
            libraryImportUri: importUri,
            factoryKey: factoryKey,
            suggestedFactories: [
              for (final s in ctorCheck.suggestedFactories)
                '$s.${standalone.name}${isMethodCall ? '()' : ''}',
            ],
            hasUnsavedChanges: hasUnsavedChanges,
            unsavedFiles: unsavedFiles,
            hasFlutterImport: false,
            packageConfigPath: packageConfigPath,
            packageConfigRoot: packageConfigRoot,
          );
        }
      }

      final receiver = isStatic ? enclosingName : '$enclosingName()';
      final expr = '$receiver.${standalone.name}${isMethodCall ? '()' : ''}';
      return LiveEligibilityResult(
        eligible: true,
        targetKind: 'standalone',
        targetLabel: qualifiedName,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        instantiationExpression: expr,
        isGrammarTarget: false,
        libraryPath: libraryPath,
        watchedFiles: watchedFiles,
      );
    }

    return LiveEligibilityResult(
      eligible: false,
      reasonKind: 'target_not_found',
      message: "Could not determine how to instantiate '$qualifiedName'.",
      targetKind: 'standalone',
      targetLabel: qualifiedName,
      libraryImportUri: importUri,
      factoryKey: factoryKey,
      suggestedFactories: const [],
      hasUnsavedChanges: hasUnsavedChanges,
      unsavedFiles: unsavedFiles,
      hasFlutterImport: false,
      packageConfigPath: packageConfigPath,
      packageConfigRoot: packageConfigRoot,
    );
  }

  static LiveEligibilityResult? _checkEnvironment({
    required String libraryPath,
    required String importUri,
    required String targetKind,
    required String targetLabel,
    required String factoryKey,
    required String? factoryExpression,
    required bool hasFlutterImport,
    required String? flutterUri,
    required bool hasUnsavedChanges,
    required List<String> unsavedFiles,
    required String? packageConfigPath,
    required String? packageConfigRoot,
    required List<String> watchedFiles,
  }) {
    if (hasFlutterImport) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'flutter_import',
        message:
            "Library transitively imports '$flutterUri', which requires the "
            'Flutter engine (dart:ui) and cannot run under plain `dart`. '
            'Stay in Static Mode, or move the grammar into a pure-Dart library.',
        targetKind: targetKind,
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: factoryExpression,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: true,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    if (!File(libraryPath).existsSync()) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'unsaved_file',
        message:
            'Save the Dart file to disk before running in Live Mode '
            '(Live Mode compiles saved workspace files).',
        targetKind: targetKind,
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: factoryExpression,
        suggestedFactories: const [],
        hasUnsavedChanges: true,
        unsavedFiles: unsavedFiles.isEmpty ? [libraryPath] : unsavedFiles,
        hasFlutterImport: false,
        packageConfigPath: packageConfigPath,
        packageConfigRoot: packageConfigRoot,
        watchedFiles: watchedFiles,
      );
    }

    if (packageConfigPath == null || packageConfigRoot == null) {
      return LiveEligibilityResult(
        eligible: false,
        reasonKind: 'missing_package_config',
        message:
            'Could not find .dart_tool/package_config.json for this project. '
            'Run `dart pub get` before using Live Mode.',
        targetKind: targetKind,
        targetLabel: targetLabel,
        libraryImportUri: importUri,
        factoryKey: factoryKey,
        factoryExpression: factoryExpression,
        suggestedFactories: const [],
        hasUnsavedChanges: hasUnsavedChanges,
        unsavedFiles: unsavedFiles,
        hasFlutterImport: false,
        watchedFiles: watchedFiles,
      );
    }

    return null;
  }

  static ({
    bool canAutoInstantiate,
    String? reasonKind,
    String? message,
    List<String> suggestedFactories,
  })
  _inspectClassInstantiation(ClassElement cls) {
    final name = cls.name ?? 'Grammar';
    final isAbstractLike = cls.isAbstract || cls.isSealed;

    // Collect public constructors that are actually callable from an external
    // library. For abstract/sealed classes, only factory constructors are
    // externally callable.
    final callableConstructors = <ConstructorElement>[
      for (final c in cls.constructors)
        if (!c.isPrivate && (!isAbstractLike || c.isFactory)) c,
    ];

    final unnamedZeroArg = callableConstructors.where((c) {
      final isUnnamed = c.name == 'new' || (c.name?.isEmpty ?? true);
      return isUnnamed && c.formalParameters.every((p) => p.isOptional);
    });

    final suggested = <String>[];
    for (final c in callableConstructors) {
      final cname = c.name;
      final isUnnamed = cname == null || cname.isEmpty || cname == 'new';
      final typeArgs = cls.typeParameters.isNotEmpty
          ? '<${cls.typeParameters.map(_defaultTypeArg).join(', ')}>'
          : '';
      final prefix = isUnnamed ? '$name$typeArgs' : '$name$typeArgs.$cname';
      if (c.formalParameters.every((p) => p.isOptional)) {
        suggested.add('$prefix()');
      } else {
        suggested.add(_formatCallStub(prefix, c.formalParameters));
      }
    }

    if (cls.typeParameters.isNotEmpty) {
      final typeParams = cls.typeParameters.map((t) => t.name).join(', ');
      return (
        canAutoInstantiate: false,
        reasonKind: 'generic_class',
        message:
            "Generic class '$name<$typeParams>' requires explicit type "
            'arguments for reliable Live execution. Configure a factory '
            'in petitparser.live.factories'
            '${suggested.isNotEmpty ? ' (e.g. ${suggested.first})' : ''}.',
        suggestedFactories: suggested,
      );
    }

    if (isAbstractLike && unnamedZeroArg.isEmpty) {
      return (
        canAutoInstantiate: false,
        reasonKind: 'abstract_class',
        message:
            "${cls.isSealed ? 'Sealed' : 'Abstract'} class '$name' cannot be "
            'instantiated automatically. Select a concrete subclass or '
            'configure a factory in petitparser.live.factories'
            '${suggested.isNotEmpty ? ' (e.g. ${suggested.first})' : ''}.',
        suggestedFactories: suggested,
      );
    }

    if (unnamedZeroArg.isEmpty) {
      return (
        canAutoInstantiate: false,
        reasonKind: 'non_zero_arg_constructor',
        message:
            "Class '$name' has no public zero-argument unnamed constructor. "
            'Configure a factory in petitparser.live.factories'
            '${suggested.isNotEmpty ? ' (e.g. ${suggested.first})' : ''}.',
        suggestedFactories: suggested,
      );
    }

    return (
      canAutoInstantiate: true,
      reasonKind: null,
      message: null,
      suggestedFactories: const [],
    );
  }

  static String _defaultTypeArg(TypeParameterElement tp) {
    final bound = tp.bound;
    if (bound != null) {
      return bound.getDisplayString();
    }
    return 'Object?';
  }

  static String _formatCallStub(
    String target,
    List<FormalParameterElement> params,
  ) {
    final reqPos = <String>[];
    final reqNamed = <String>[];
    for (final param in params) {
      if (!param.isRequired) continue;
      final pname = param.name ?? 'arg';
      final ptype = param.type.getDisplayString();
      if (param.isNamed) {
        reqNamed.add('$pname: /* $ptype */');
      } else {
        reqPos.add('/* $ptype $pname */');
      }
    }
    return '$target(${[...reqPos, ...reqNamed].join(', ')})';
  }

  static String? _computePackageBarrelImport({
    required LibraryElement libraryElement,
    required String libraryPath,
    required String importUri,
  }) {
    if (!importUri.startsWith('package:')) return null;
    final pkgName = importUri.substring('package:'.length).split('/').first;
    if (pkgName.isEmpty) return null;
    final barrelUri = 'package:$pkgName/$pkgName.dart';
    if (barrelUri == importUri) return null;

    var dir = Directory(p.dirname(libraryPath));
    Directory? pkgRoot;
    for (var i = 0; i < 32; i++) {
      if (File(p.join(dir.path, 'pubspec.yaml')).existsSync()) {
        pkgRoot = dir;
        break;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    if (pkgRoot == null) return null;

    final barrelFile = File(p.join(pkgRoot.path, 'lib', '$pkgName.dart'));
    if (!barrelFile.existsSync()) return null;
    try {
      final contents = barrelFile.readAsStringSync();
      if (contents.contains('package:flutter/') ||
          contents.contains('dart:ui')) {
        return null;
      }
    } catch (_) {
      return null;
    }

    final hideNames = <String>{'main'};
    for (final name in libraryElement.exportNamespace.definedNames2.keys) {
      if (name.isEmpty || name.startsWith('_') || name.endsWith('=')) {
        continue;
      }
      hideNames.add(name);
    }
    final sorted = hideNames.toList()..sort();
    return "import '$barrelUri' hide ${sorted.join(', ')};";
  }

  static ClassElement? _findClassElement(LibraryElement lib, String name) {
    for (final cls in lib.classes) {
      if (cls.name == name) return cls;
    }
    final exported = lib.exportNamespace.get2(name);
    if (exported is ClassElement) return exported;
    return null;
  }

  static bool _isZeroArgCallableMethod(
    ClassElement cls,
    String methodName,
    LibraryElement lib,
  ) {
    final method = cls.thisType.lookUpMethod(methodName, lib);
    if (method == null) return false;
    return method.formalParameters.every((p) => p.isOptional);
  }

  static bool _isPublicParserGetter(
    ClassElement cls,
    String getterName,
    LibraryElement lib,
  ) {
    if (getterName.startsWith('_')) return false;
    final getter = cls.thisType.lookUpGetter(getterName, lib);
    if (getter == null) return false;
    return PetitParserTypeChecker.isParserType(getter.returnType);
  }

  static bool _classOverridesBuild(ClassElement cls) {
    final visited = <InterfaceElement>{};
    InterfaceElement? current = cls;
    while (current != null && visited.add(current)) {
      final libUri = current.library.uri.toString();
      if (libUri.startsWith('package:petitparser/')) {
        return false;
      }
      for (final m in current.methods) {
        if (m.name == 'build' || m.name == 'buildFrom') {
          return true;
        }
      }
      for (final mixin in current.mixins) {
        final mixinEl = mixin.element;
        if (!mixinEl.library.uri.toString().startsWith(
          'package:petitparser/',
        )) {
          for (final m in mixinEl.methods) {
            if (m.name == 'build' || m.name == 'buildFrom') {
              return true;
            }
          }
        }
      }
      current = current.supertype?.element;
    }
    return false;
  }

  /// Walks the transitive import/export graph of [root] to detect any
  /// `dart:ui` or `package:flutter/...` dependency (including unresolved
  /// Flutter imports when running under a pure-Dart SDK).
  static String? _findTransitiveFlutterImport(LibraryElement root) {
    bool isFlutterUri(String uri) =>
        uri == 'dart:ui' ||
        uri.startsWith('package:flutter/') ||
        uri.startsWith('package:flutter_test/') ||
        uri.startsWith('package:flutter_driver/');

    String? extractDirectiveUri(DirectiveUri uri) {
      if (uri is DirectiveUriWithSource) {
        return uri.relativeUriString;
      }
      if (uri is DirectiveUriWithRelativeUriString) {
        return uri.relativeUriString;
      }
      return null;
    }

    final visited = <LibraryElement>{};
    final queue = <LibraryElement>[root];
    for (var i = 0; i < queue.length; i++) {
      final lib = queue[i];
      if (!visited.add(lib)) continue;
      final uri = lib.uri.toString();
      if (isFlutterUri(uri)) {
        return uri;
      }
      if (uri.startsWith('dart:')) continue;
      for (final fragment in lib.fragments) {
        for (final imp in fragment.libraryImports) {
          final rawUri = extractDirectiveUri(imp.uri);
          if (rawUri != null && isFlutterUri(rawUri)) {
            return rawUri;
          }
          final target = imp.importedLibrary;
          if (target != null && !visited.contains(target)) {
            queue.add(target);
          }
        }
        for (final exp in fragment.libraryExports) {
          final rawUri = extractDirectiveUri(exp.uri);
          if (rawUri != null && isFlutterUri(rawUri)) {
            return rawUri;
          }
          final exported = exp.exportedLibrary;
          if (exported != null && !visited.contains(exported)) {
            queue.add(exported);
          }
        }
      }
    }
    return null;
  }

  static String? _lookupFactory({
    required String? explicitFactory,
    required Map<String, String>? factories,
    required String importUri,
    required String relFromPkg,
    required String basename,
    required String symbolName,
  }) {
    final trimmedExplicit = explicitFactory?.trim();
    if (trimmedExplicit != null && trimmedExplicit.isNotEmpty) {
      return trimmedExplicit;
    }
    if (factories == null || factories.isEmpty) return null;

    final candidates = [
      '$importUri#$symbolName',
      '$relFromPkg#$symbolName',
      '$basename#$symbolName',
      symbolName,
    ];
    for (final key in candidates) {
      final expr = factories[key]?.trim();
      if (expr != null && expr.isNotEmpty) {
        return expr;
      }
    }
    return null;
  }

  static ({String configPath, String rootDir})? _findPackageConfig(
    String libraryPath,
    String contextRoot,
  ) {
    var dir = p.dirname(p.normalize(p.absolute(libraryPath)));
    final limit = p.normalize(p.absolute(contextRoot));
    while (true) {
      final candidate = p.join(dir, '.dart_tool', 'package_config.json');
      if (File(candidate).existsSync()) {
        return (configPath: candidate, rootDir: dir);
      }
      if (p.equals(dir, limit)) break;
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
    // Also check contextRoot directly if libraryPath wasn't inside it.
    final fallback = p.join(limit, '.dart_tool', 'package_config.json');
    if (File(fallback).existsSync()) {
      return (configPath: fallback, rootDir: limit);
    }
    return null;
  }

  static String _findNearestPackageRoot(String filePath, String fallbackRoot) {
    var current = p.dirname(p.normalize(p.absolute(filePath)));
    final limit = p.normalize(p.absolute(fallbackRoot));
    while (true) {
      if (File(p.join(current, 'pubspec.yaml')).existsSync()) {
        return current;
      }
      if (p.equals(current, limit)) break;
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
    return limit;
  }

  static String? _readPackageName(String packageRoot) {
    final pubspecFile = File(p.join(packageRoot, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) return null;
    try {
      final doc = loadYaml(pubspecFile.readAsStringSync());
      if (doc is YamlMap && doc['name'] is String) {
        return doc['name'] as String;
      }
    } catch (_) {
      // Ignore malformed pubspec.yaml.
    }
    return null;
  }

  static String _computeHarnessImportUri({
    required String libraryPath,
    required String packageRoot,
    required String? packageName,
    required String harnessDir,
  }) {
    final normalizedLib = p.normalize(p.absolute(libraryPath));
    final libDir = p.join(packageRoot, 'lib');
    if (packageName != null &&
        packageName.isNotEmpty &&
        p.isWithin(libDir, normalizedLib)) {
      final rel = p.posix.joinAll(
        p.split(p.relative(normalizedLib, from: libDir)),
      );
      return 'package:$packageName/$rel';
    }
    if (p.rootPrefix(normalizedLib) != p.rootPrefix(harnessDir)) {
      return Uri.file(normalizedLib).toString();
    }
    final rel = p.relative(normalizedLib, from: harnessDir);
    return p.posix.joinAll(p.split(rel));
  }

  static String _posixRelative(String target, String from) =>
      p.posix.joinAll(p.split(p.relative(target, from: from)));

  static List<String> _collectWatchedFiles(
    ResolvedGrammarBundle bundle,
    String? packageConfigPath,
  ) {
    final paths = <String>{p.normalize(p.absolute(bundle.libraryPath))};
    for (final path in bundle.lineInfos.keys) {
      if (path.isNotEmpty) {
        paths.add(p.normalize(p.absolute(path)));
      }
    }
    for (final unit in bundle.primaryUnits) {
      final path = unit.declaredFragment?.source.fullName;
      if (path != null && path.isNotEmpty) {
        paths.add(p.normalize(p.absolute(path)));
      }
    }
    for (final dep in bundle.resolvedDependencyPaths) {
      paths.add(p.normalize(p.absolute(dep)));
    }

    // Also include transitive in-workspace imported/exported library files
    // (including pure-Dart AST model files and part files) beyond
    // maxImportedLibraries without re-resolving ASTs.
    final rootDir = p.normalize(p.absolute(bundle.contextRoot));
    final visited = <LibraryElement>{};
    final queue = <LibraryElement>[bundle.libraryElement];
    for (var i = 0; i < queue.length && visited.length < 256; i++) {
      final lib = queue[i];
      if (!visited.add(lib)) continue;
      if (lib.uri.toString().startsWith('dart:')) continue;
      for (final fragment in lib.fragments) {
        final fpath = fragment.source.fullName;
        if (fpath.isNotEmpty) {
          final norm = p.normalize(p.absolute(fpath));
          if (p.isWithin(rootDir, norm)) {
            paths.add(norm);
          }
        }
        for (final imp in fragment.libraryImports) {
          final target = imp.importedLibrary;
          if (target != null && !visited.contains(target)) {
            final tPath = target.firstFragment.source.fullName;
            if (tPath.isNotEmpty && p.isWithin(rootDir, p.normalize(tPath))) {
              queue.add(target);
            }
          }
        }
        for (final exp in fragment.libraryExports) {
          final target = exp.exportedLibrary;
          if (target != null && !visited.contains(target)) {
            final tPath = target.firstFragment.source.fullName;
            if (tPath.isNotEmpty && p.isWithin(rootDir, p.normalize(tPath))) {
              queue.add(target);
            }
          }
        }
      }
    }

    if (packageConfigPath != null) {
      paths.add(p.normalize(p.absolute(packageConfigPath)));
    }
    return paths.toList()..sort();
  }

  static List<String> _collectUnsavedFiles(
    ResolvedGrammarBundle bundle,
    WorkspaceAnalysisManager workspace,
    List<String> watchedFiles,
  ) {
    final unsaved = <String>[];
    for (final path in watchedFiles) {
      if (!path.endsWith('.dart')) continue;
      final overlay = workspace.getOverlayContent(path);
      if (overlay == null) continue;
      final diskFile = File(path);
      if (!diskFile.existsSync()) {
        unsaved.add(path);
        continue;
      }
      try {
        if (diskFile.readAsStringSync() != overlay) {
          unsaved.add(path);
        }
      } catch (_) {
        unsaved.add(path);
      }
    }
    unsaved.sort();
    return unsaved;
  }
}
