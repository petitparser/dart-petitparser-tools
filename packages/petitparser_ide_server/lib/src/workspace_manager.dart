import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:yaml/yaml.dart';

/// Resolved library bundle containing primary units, transitively resolved
/// cross-library dependency units (mixins, superclasses, helper libraries),
/// per-file [LineInfo] maps, and cached [SymbolicEvaluationResult].
final class ResolvedGrammarBundle {
  ResolvedGrammarBundle({
    required this.libraryPath,
    required this.contextRoot,
    required this.libraryElement,
    required this.primaryUnits,
    required this.supplementaryUnits,
    required this.lineInfos,
    required this.resolvedDependencyPaths,
    required this.evaluation,
    required this.grammarAnalyses,
    required this.ruleAnalyses,
  });

  /// Canonical file path of the defining library.
  final String libraryPath;

  /// Enclosing Dart package or Pub Workspace root.
  final String contextRoot;

  /// Resolved analyzer element for the defining library.
  final LibraryElement libraryElement;

  /// Compilation units of the target library (defining unit + `part` files).
  final List<CompilationUnit> primaryUnits;

  /// Compilation units resolved asynchronously from imported libraries
  /// (cross-library `mixin ... on GrammarDefinition`, base grammars, helper
  /// libraries).
  final List<CompilationUnit> supplementaryUnits;

  /// UTF-16 offset ↔ `(line, col)` line tables keyed by normalized file path.
  final Map<String, LineInfo> lineInfos;

  /// Paths of all imported libraries resolved as [supplementaryUnits].
  final List<String> resolvedDependencyPaths;

  /// Symbolically evaluated grammars & standalone parsers (with full
  /// cross-library resolution).
  final SymbolicEvaluationResult evaluation;

  /// Shared single-`Analyzer` reflection state per evaluated grammar.
  final Map<EvaluatedGrammar, GrammarGraphAnalysis> grammarAnalyses;

  /// Lazy `RuleAnalysis` inspector per evaluated grammar.
  final Map<EvaluatedGrammar, RuleAnalysis> ruleAnalyses;

  /// Converts an [AstSpan] into a JSON-friendly location map with both UTF-16
  /// `offset`/`length` and 1-based `line`/`column` coordinates.
  Map<String, Object?> serializeSpan(AstSpan span) {
    final lineInfo = lineInfos[span.filePath];
    final startLoc = lineInfo?.getLocation(span.offset);
    final endLoc = lineInfo?.getLocation(span.end);
    return {
      'filePath': span.filePath,
      'offset': span.offset,
      'length': span.length,
      if (startLoc != null) 'line': startLoc.lineNumber,
      if (startLoc != null) 'column': startLoc.columnNumber,
      if (endLoc != null) 'endLine': endLoc.lineNumber,
      if (endLoc != null) 'endColumn': endLoc.columnNumber,
      if (span.label != null) 'label': span.label,
    };
  }
}

/// Manages narrowly scoped [AnalysisContextCollection]s, in-memory
/// [OverlayResourceProvider] edits, async cross-library mixin resolution, and
/// multi-file PetitParser discovery.
final class WorkspaceAnalysisManager {
  WorkspaceAnalysisManager({
    this.maxImportedLibraries = 32,
    this.maxDirectoryFiles = 500,
    this.sdkPath,
  }) : _overlayProvider = OverlayResourceProvider(
         PhysicalResourceProvider.INSTANCE,
       );

  /// Maximum transitive imported libraries loaded per target file to bound
  /// memory and latency on huge codebases.
  final int maxImportedLibraries;

  /// Maximum `.dart` files scanned during directory-wide discovery.
  final int maxDirectoryFiles;

  /// Optional custom Dart SDK path for [AnalysisContextCollection].
  final String? sdkPath;
  final OverlayResourceProvider _overlayProvider;
  final Map<String, AnalysisContextCollection> _collectionsByRoot = {};
  final Map<String, ResolvedGrammarBundle> _bundleCache = {};
  final Map<String, LineInfo> _knownLineInfos = {};
  int _overlayStamp = 1;
  bool _disposed = false;

  /// Currently active in-memory overlay file paths.
  Set<String> get activeOverlayPaths => Set.unmodifiable(_overlayContents.keys);
  final Map<String, String> _overlayContents = {};

  /// Returns the in-memory overlay content for [filePath], or `null` if no
  /// overlay is active.
  String? getOverlayContent(String filePath) =>
      _overlayContents[_normalizePath(filePath)];

  /// Currently instantiated scoped context root paths.
  Set<String> get scopedRoots => Set.unmodifiable(_collectionsByRoot.keys);

  /// Updates an unsaved in-memory buffer for [filePath] and notifies the
  /// owning [AnalysisContext] immediately without writing to disk.
  Future<void> setOverlay(String filePath, String content) async {
    _checkNotDisposed();
    final normalized = _normalizePath(filePath);
    _overlayProvider.setOverlay(
      normalized,
      content: content,
      modificationStamp: ++_overlayStamp,
    );
    _overlayContents[normalized] = content;
    await _notifyFileChanged(normalized);
  }

  /// Removes an in-memory overlay for [filePath], reverting to disk contents.
  Future<void> removeOverlay(String filePath) async {
    _checkNotDisposed();
    final normalized = _normalizePath(filePath);
    if (_overlayProvider.hasOverlay(normalized)) {
      _overlayProvider.removeOverlay(normalized);
    }
    _overlayContents.remove(normalized);
    await _notifyFileChanged(normalized);
  }

  /// Resolves the library containing [filePath] asynchronously, loading all
  /// in-package / workspace imported libraries needed to resolve cross-library
  /// `mixin ... on GrammarDefinition`, superclasses, and helper parsers with
  /// zero `OpaqueParser` degradation across files.
  Future<ResolvedGrammarBundle> resolveLibrary(
    String filePath, {
    bool forceRefresh = false,
  }) async {
    _checkNotDisposed();
    final normalized = _normalizePath(filePath);
    if (!forceRefresh) {
      final cached = _bundleCache[normalized];
      if (cached != null) return cached;
    }

    return _withRetryOnInconsistent(() async {
      final root = resolveContextRoot(normalized);
      final context = _contextFor(normalized, root);
      final session = context.currentSession;

      final resolvedLib = await _resolveLibraryHandlingParts(
        session,
        normalized,
      );
      if (resolvedLib == null) {
        throw StateError('Could not resolve Dart library for "$normalized".');
      }

      final libraryPath = resolvedLib.element.firstFragment.source.fullName;
      final primaryUnits = <CompilationUnit>[];
      final lineInfos = <String, LineInfo>{};
      for (final unitResult in resolvedLib.units) {
        primaryUnits.add(unitResult.unit);
        lineInfos[unitResult.path] = unitResult.lineInfo;
        _knownLineInfos[unitResult.path] = unitResult.lineInfo;
      }

      // Transitively resolve imported/exported project libraries (skipping
      // dart:* and package:petitparser/*) so cross-library mixins, base
      // classes, and shared parser helpers evaluate completely.
      final supplementaryUnits = <CompilationUnit>[];
      final resolvedDependencyPaths = <String>[];
      final visitedLibs = <String>{libraryPath};
      final queue = <LibraryElement>[resolvedLib.element];

      for (
        var i = 0;
        i < queue.length &&
            resolvedDependencyPaths.length < maxImportedLibraries;
        i++
      ) {
        final currentLib = queue[i];
        final candidates = _collectProjectDependencyLibraries(currentLib);
        for (final depLib in candidates) {
          if (resolvedDependencyPaths.length >= maxImportedLibraries) break;
          final depPath = depLib.firstFragment.source.fullName;
          if (depPath.isEmpty || !visitedLibs.add(depPath)) continue;
          if (!_shouldResolveDependency(depLib, depPath, root)) continue;

          final depSession = _sessionForPath(depPath, fallback: session);
          final depResult = await depSession.getResolvedLibrary(depPath);
          if (depResult is ResolvedLibraryResult) {
            resolvedDependencyPaths.add(depPath);
            for (final unitResult in depResult.units) {
              supplementaryUnits.add(unitResult.unit);
              lineInfos[unitResult.path] = unitResult.lineInfo;
              _knownLineInfos[unitResult.path] = unitResult.lineInfo;
            }
            queue.add(depResult.element);
          }
        }
      }

      final evaluation = SymbolicParserEvaluator.evaluate(
        primaryUnits.first,
        allUnits: primaryUnits,
        supplementaryUnits: supplementaryUnits,
      );
      final grammarAnalyses = <EvaluatedGrammar, GrammarGraphAnalysis>{
        for (final g in evaluation.grammars) g: GrammarGraphAnalysis.build(g),
      };
      final ruleAnalyses = <EvaluatedGrammar, RuleAnalysis>{
        for (final g in evaluation.grammars)
          g: RuleAnalysis(g, graphAnalysis: grammarAnalyses[g]),
      };

      final bundle = ResolvedGrammarBundle(
        libraryPath: libraryPath,
        contextRoot: root,
        libraryElement: resolvedLib.element,
        primaryUnits: List.unmodifiable(primaryUnits),
        supplementaryUnits: List.unmodifiable(supplementaryUnits),
        lineInfos: Map.unmodifiable(lineInfos),
        resolvedDependencyPaths: List.unmodifiable(resolvedDependencyPaths),
        evaluation: evaluation,
        grammarAnalyses: Map.unmodifiable(grammarAnalyses),
        ruleAnalyses: Map.unmodifiable(ruleAnalyses),
      );
      _bundleCache[normalized] = bundle;
      _bundleCache[libraryPath] = bundle;
      return bundle;
    });
  }

  /// Discovers ALL parsers (grammars, mixins, top-level, class/method, and
  /// inline code-instantiated parsers), resolves their dependencies, groups
  /// independent clusters, and produces categorized recommendations for either
  /// a single [filePath] or every PetitParser-using library under
  /// [directoryPath].
  Future<({ParserDiscoveryReport report, Map<String, LineInfo> lineInfos})>
  discoverParsers({
    String? filePath,
    String? directoryPath,
    bool includeDependencies = true,
    bool includeOptimizerRecommendations = true,
    bool includeSharedSubparserRecommendations = true,
  }) async {
    _checkNotDisposed();
    if (filePath == null && directoryPath == null) {
      throw ArgumentError('Either filePath or directoryPath must be provided.');
    }

    if (filePath != null) {
      final bundle = await resolveLibrary(filePath);
      final report = ParserDiscovery.discover(
        bundle.primaryUnits,
        supplementaryUnits: includeDependencies
            ? bundle.supplementaryUnits
            : const [],
        includeOptimizerRecommendations: includeOptimizerRecommendations,
        includeSharedSubparserRecommendations:
            includeSharedSubparserRecommendations,
      );
      return (report: report, lineInfos: bundle.lineInfos);
    }

    final normalizedDir = _normalizePath(directoryPath!);
    final candidateFiles = _findCandidateDartFiles(normalizedDir);
    if (candidateFiles.isEmpty) {
      return (
        report: ParserDiscovery.discover(const []),
        lineInfos: const <String, LineInfo>{},
      );
    }

    final primaryUnits = <CompilationUnit>[];
    final supplementaryUnits = <CompilationUnit>[];
    final seenPrimaryPaths = <String>{};
    final seenSupplementaryPaths = <String>{};
    final lineInfos = <String, LineInfo>{};

    for (final file in candidateFiles) {
      try {
        final bundle = await resolveLibrary(file);
        lineInfos.addAll(bundle.lineInfos);
        for (final unit in bundle.primaryUnits) {
          final path = unit.declaredFragment?.source.fullName ?? '';
          if (seenPrimaryPaths.add(path)) {
            primaryUnits.add(unit);
          }
        }
        if (includeDependencies) {
          for (final unit in bundle.supplementaryUnits) {
            final path = unit.declaredFragment?.source.fullName ?? '';
            if (seenSupplementaryPaths.add(path)) {
              supplementaryUnits.add(unit);
            }
          }
        }
      } catch (_) {
        // Skip files that cannot be resolved cleanly (e.g., generated templates
        // or standalone test fixtures outside package config).
      }
    }

    // Do not duplicate primary units in supplementary units.
    final filteredSupplementary = [
      for (final unit in supplementaryUnits)
        if (!seenPrimaryPaths.contains(
          unit.declaredFragment?.source.fullName ?? '',
        ))
          unit,
    ];

    final report = ParserDiscovery.discover(
      primaryUnits,
      supplementaryUnits: filteredSupplementary,
      includeOptimizerRecommendations: includeOptimizerRecommendations,
      includeSharedSubparserRecommendations:
          includeSharedSubparserRecommendations,
    );
    return (
      report: report,
      lineInfos: Map<String, LineInfo>.unmodifiable(lineInfos),
    );
  }

  /// Looks up a previously loaded [LineInfo] for [filePath], if known.
  LineInfo? lineInfoFor(String filePath) =>
      _knownLineInfos[_normalizePath(filePath)];

  /// Walks upward from [targetPath] to locate the narrowly scoped Dart package
  /// root (or enclosing Pub Workspace root when `resolution: workspace` is set).
  String resolveContextRoot(String targetPath) {
    final normalized = _normalizePath(targetPath);
    var dir = FileSystemEntity.isDirectorySync(normalized)
        ? normalized
        : p.dirname(normalized);

    String? nearestPackageRoot;
    while (true) {
      final pubspecPath = p.join(dir, 'pubspec.yaml');
      if (_fileExists(pubspecPath)) {
        nearestPackageRoot ??= dir;
        if (_isWorkspaceRoot(pubspecPath)) {
          return dir;
        }
        if (!_usesWorkspaceResolution(pubspecPath)) {
          return dir;
        }
      }
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }

    return nearestPackageRoot ??
        (FileSystemEntity.isDirectorySync(normalized)
            ? normalized
            : p.dirname(normalized));
  }

  /// Disposes all open [AnalysisContextCollection]s and clears caches.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _bundleCache.clear();
    _knownLineInfos.clear();
    final collections = _collectionsByRoot.values.toList(growable: false);
    _collectionsByRoot.clear();
    for (final collection in collections) {
      await collection.dispose();
    }
  }

  Future<T> _withRetryOnInconsistent<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on InconsistentAnalysisException {
      for (final collection in _collectionsByRoot.values) {
        for (final context in collection.contexts) {
          await context.applyPendingFileChanges();
        }
      }
      return action();
    }
  }

  Future<void> _notifyFileChanged(String normalizedPath) async {
    _bundleCache.clear();
    for (final collection in _collectionsByRoot.values) {
      for (final context in collection.contexts) {
        if (context.contextRoot.isAnalyzed(normalizedPath)) {
          context.changeFile(normalizedPath);
          await context.applyPendingFileChanges();
        }
      }
    }
  }

  AnalysisContext _contextFor(String filePath, String root) {
    // Reuse any existing collection whose root already covers `filePath`.
    for (final entry in _collectionsByRoot.entries) {
      if (p.isWithin(entry.key, filePath) || p.equals(entry.key, filePath)) {
        try {
          return entry.value.contextFor(filePath);
        } on StateError {
          // Fall through and create/lookup under `root`.
        }
      }
    }

    final collection = _collectionsByRoot.putIfAbsent(
      root,
      () => AnalysisContextCollection(
        includedPaths: [root],
        resourceProvider: _overlayProvider,
        sdkPath: sdkPath,
      ),
    );
    return collection.contextFor(filePath);
  }

  AnalysisSession _sessionForPath(
    String filePath, {
    required AnalysisSession fallback,
  }) {
    for (final collection in _collectionsByRoot.values) {
      for (final context in collection.contexts) {
        if (context.contextRoot.isAnalyzed(filePath)) {
          return context.currentSession;
        }
      }
    }
    try {
      final depRoot = resolveContextRoot(filePath);
      return _contextFor(filePath, depRoot).currentSession;
    } on StateError {
      return fallback;
    }
  }

  Future<ResolvedLibraryResult?> _resolveLibraryHandlingParts(
    AnalysisSession session,
    String filePath,
  ) async {
    final result = await session.getResolvedLibrary(filePath);
    if (result is ResolvedLibraryResult) {
      return result;
    }
    if (result is NotLibraryButPartResult) {
      final unitResult = await session.getResolvedUnit(filePath);
      if (unitResult is ResolvedUnitResult) {
        final definingPath =
            unitResult.libraryElement.firstFragment.source.fullName;
        if (definingPath.isNotEmpty && definingPath != filePath) {
          final libResult = await session.getResolvedLibrary(definingPath);
          if (libResult is ResolvedLibraryResult) {
            return libResult;
          }
        }
      }
    }
    return null;
  }

  List<LibraryElement> _collectProjectDependencyLibraries(
    LibraryElement library,
  ) {
    final deps = <LibraryElement>[];
    final seen = <LibraryElement>{};
    for (final fragment in library.fragments) {
      for (final imported in fragment.importedLibraries) {
        if (seen.add(imported)) deps.add(imported);
      }
      for (final exp in fragment.libraryExports) {
        final exported = exp.exportedLibrary;
        if (exported != null && seen.add(exported)) {
          deps.add(exported);
        }
      }
    }
    return deps;
  }

  bool _shouldResolveDependency(
    LibraryElement depLib,
    String depPath,
    String contextRoot,
  ) {
    final uriStr = depLib.uri.toString();
    if (uriStr.startsWith('dart:')) return false;
    if (uriStr.startsWith('package:petitparser/')) return false;
    // Resolve files within the active package/workspace root, or any imported
    // library that directly uses PetitParser (e.g., path-dep grammar package).
    if (p.isWithin(contextRoot, depPath)) {
      return true;
    }
    return PetitParserTypeChecker.usesPetitParser(depLib);
  }

  /// Fast pre-scan finding `.dart` files under [directoryPath] that mention
  /// `petitparser` or `GrammarDefinition` (or are active overlays) before
  /// paying full `getResolvedLibrary` costs.
  List<String> _findCandidateDartFiles(String directoryPath) {
    final dir = Directory(directoryPath);
    if (!dir.existsSync()) return const [];
    final results = <String>[];
    final seen = <String>{};

    void scan(Directory current) {
      if (results.length >= maxDirectoryFiles) return;
      List<FileSystemEntity> entities;
      try {
        entities = current.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final entity in entities) {
        if (results.length >= maxDirectoryFiles) break;
        final name = p.basename(entity.path);
        if (name.startsWith('.') ||
            name == 'build' ||
            name == 'node_modules' ||
            name == '.dart_tool') {
          continue;
        }
        if (entity is Directory) {
          scan(entity);
        } else if (entity is File && name.endsWith('.dart')) {
          final normalized = _normalizePath(entity.path);
          if (!seen.add(normalized)) continue;
          final content = _readText(normalized);
          if (content != null && _looksLikePetitParserFile(content)) {
            results.add(normalized);
          }
        }
      }
    }

    scan(dir);

    // Include any unsaved in-memory overlay files inside `directoryPath` that
    // may not exist on disk yet.
    for (final overlayPath in _overlayContents.keys) {
      if (results.length >= maxDirectoryFiles) break;
      if (overlayPath.endsWith('.dart') &&
          p.isWithin(directoryPath, overlayPath) &&
          seen.add(overlayPath)) {
        final content = _readText(overlayPath);
        if (content != null && _looksLikePetitParserFile(content)) {
          results.add(overlayPath);
        }
      }
    }

    results.sort();
    return results;
  }

  static bool _looksLikePetitParserFile(String content) =>
      content.contains('petitparser') ||
      content.contains('GrammarDefinition') ||
      content.contains('ExpressionBuilder') ||
      content.contains('Parser<') ||
      content.contains('.parse(') ||
      content.contains('.build(') ||
      content.contains('.buildFrom(') ||
      content.contains('.accept(') ||
      content.contains('.allMatches(') ||
      content.contains('.fastParseOn(');

  String? _readText(String normalizedPath) {
    try {
      final file = _overlayProvider.getFile(normalizedPath);
      if (file.exists) {
        return file.readAsStringSync();
      }
    } catch (_) {
      // Ignore unreadable files.
    }
    return null;
  }

  bool _fileExists(String path) => _overlayProvider.getFile(path).exists;

  bool _isWorkspaceRoot(String pubspecPath) {
    final text = _readText(pubspecPath);
    if (text == null) return false;
    try {
      final doc = loadYaml(text);
      return doc is YamlMap && doc['workspace'] is YamlList;
    } catch (_) {
      return false;
    }
  }

  bool _usesWorkspaceResolution(String pubspecPath) {
    final text = _readText(pubspecPath);
    if (text == null) return false;
    try {
      final doc = loadYaml(text);
      return doc is YamlMap && doc['resolution'] == 'workspace';
    } catch (_) {
      return false;
    }
  }

  String _normalizePath(String path) => p.normalize(p.absolute(path));

  void _checkNotDisposed() {
    if (_disposed) {
      throw StateError('WorkspaceAnalysisManager has been disposed.');
    }
  }
}
