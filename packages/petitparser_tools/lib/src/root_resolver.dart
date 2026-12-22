import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'constants.dart';
import 'options_patcher.dart';

/// Describes a resolved analysis context root targeted by `petitparser_tools`.
final class TargetRoot {
  const TargetRoot({
    required this.rootDir,
    required this.isPubWorkspace,
    required this.usesPetitParser,
    required this.memberPackages,
  });

  final Directory rootDir;
  final bool isPubWorkspace;
  final bool usesPetitParser;
  final List<Directory> memberPackages;

  File get analysisOptionsFile =>
      File(p.join(rootDir.path, 'analysis_options.yaml'));

  File get pubspecFile => File(p.join(rootDir.path, 'pubspec.yaml'));
}

/// A nested `analysis_options.yaml` file that does not transitively include
/// the root `analysis_options.yaml` (and therefore silently shadows root
/// `plugins:` configuration).
final class ShadowingOptionsFile {
  const ShadowingOptionsFile({
    required this.file,
    required this.relativePathToRootOptions,
  });

  final File file;
  final String relativePathToRootOptions;
}

/// Discovers Dart package roots, Pub Workspace roots, and shadowing nested
/// `analysis_options.yaml` files.
abstract final class RootResolver {
  /// Resolves target package or workspace root(s) starting from [startDir].
  ///
  /// When [all] is `false`, walks upward from [startDir] to the enclosing
  /// `pubspec.yaml`; if that package declares `resolution: workspace`, walks
  /// upward further to the workspace root declaring `workspace:`.
  ///
  /// When [all] is `true`, scans downward from [startDir] for independent
  /// non-workspace packages depending on `petitparser` (falling back to the
  /// enclosing root if none are found below).
  static List<TargetRoot> resolveTargets(
    Directory startDir, {
    bool all = false,
  }) {
    final normalizedStart = Directory(p.normalize(startDir.absolute.path));

    if (all) {
      final discovered = _findIndependentPetitParserPackages(normalizedStart);
      if (discovered.isNotEmpty) return discovered;
    }

    final enclosingPackage = _findEnclosingPubspecDir(normalizedStart);
    if (enclosingPackage == null) return const [];

    final pubspecMap = _readYamlMap(
      File(p.join(enclosingPackage.path, 'pubspec.yaml')),
    );
    if (pubspecMap != null && pubspecMap['resolution'] == 'workspace') {
      final workspaceRoot = _findWorkspaceRoot(enclosingPackage.parent);
      if (workspaceRoot != null) {
        return [_describeRoot(workspaceRoot)];
      }
    }

    return [_describeRoot(enclosingPackage)];
  }

  /// Finds all nested `analysis_options.yaml` files below [rootDir] that do
  /// not transitively `include:` the root `analysis_options.yaml` and do not
  /// declare `petitparser_analyzer_plugin` directly under `plugins:`.
  static List<ShadowingOptionsFile> findShadowingNestedOptions(
    Directory rootDir,
  ) {
    final normalizedRoot = p.normalize(rootDir.absolute.path);
    final rootOptionsPath = p.normalize(
      p.join(normalizedRoot, 'analysis_options.yaml'),
    );
    final results = <ShadowingOptionsFile>[];

    void scan(Directory dir) {
      final List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final entity in entries) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (ToolConstants.ignoredDirectories.contains(name)) continue;
          scan(entity);
        } else if (entity is File && name == 'analysis_options.yaml') {
          final filePath = p.normalize(entity.absolute.path);
          if (filePath == rootOptionsPath) continue;
          if (!_includesOrDeclaresPlugin(
            entity,
            rootOptionsPath: rootOptionsPath,
            visited: <String>{},
          )) {
            final relativeToRoot = p.posix.normalize(
              p
                  .relative(rootOptionsPath, from: entity.parent.absolute.path)
                  .replaceAll(r'\', '/'),
            );
            results.add(
              ShadowingOptionsFile(
                file: entity,
                relativePathToRootOptions: relativeToRoot,
              ),
            );
          }
        }
      }
    }

    scan(Directory(normalizedRoot));
    results.sort((a, b) => a.file.path.compareTo(b.file.path));
    return results;
  }

  /// Extracts `include:` paths (supporting both scalar string and Dart 3.6+
  /// list syntax) from a parsed `analysis_options.yaml` map.
  static List<String> extractIncludes(YamlMap map) {
    final include = map['include'];
    if (include is String) return [include];
    if (include is YamlList) {
      return [
        for (final item in include)
          if (item is String) item,
      ];
    }
    return const [];
  }

  /// Checks whether any local `include:` chain from [optionsFile] already
  /// declares `petitparser_analyzer_plugin` under top-level `plugins:`.
  static File? findIncludedPluginCollision(Directory baseDir, YamlMap rootMap) {
    final visited = <String>{};
    File? checkIncludes(Directory currentDir, YamlMap currentMap) {
      for (final inc in extractIncludes(currentMap)) {
        if (inc.startsWith('package:')) continue;
        final targetPath = p.normalize(p.join(currentDir.path, inc));
        if (!visited.add(targetPath)) continue;
        final targetFile = File(targetPath);
        if (!targetFile.existsSync()) continue;
        final targetMap = _readYamlMap(targetFile);
        if (targetMap == null) continue;
        final plugins = targetMap['plugins'];
        if (plugins is YamlMap &&
            plugins.containsKey(ToolConstants.pluginPackageName)) {
          return targetFile;
        }
        final nested = checkIncludes(targetFile.parent, targetMap);
        if (nested != null) return nested;
      }
      return null;
    }

    return checkIncludes(baseDir, rootMap);
  }

  /// Finds all nested `analysis_options.yaml` files below [rootDir] that
  /// declare a top-level `plugins:` key (flagged on Dart SDKs `< 3.13` where
  /// `plugins_in_inner_options` forbids nested plugin declarations).
  static List<File> findNestedPluginDeclarations(Directory rootDir) {
    final normalizedRoot = p.normalize(rootDir.absolute.path);
    final rootOptionsPath = p.normalize(
      p.join(normalizedRoot, 'analysis_options.yaml'),
    );
    final results = <File>[];

    void scan(Directory dir) {
      final List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final entity in entries) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (ToolConstants.ignoredDirectories.contains(name)) continue;
          scan(entity);
        } else if (entity is File && name == 'analysis_options.yaml') {
          final filePath = p.normalize(entity.absolute.path);
          if (filePath == rootOptionsPath) continue;
          final map = _readYamlMap(entity);
          if (map != null && map.containsKey('plugins')) {
            results.add(entity);
          }
        }
      }
    }

    scan(Directory(normalizedRoot));
    results.sort((a, b) => a.path.compareTo(b.path));
    return results;
  }

  static bool _includesOrDeclaresPlugin(
    File optionsFile, {
    required String rootOptionsPath,
    required Set<String> visited,
  }) {
    final normalizedPath = p.normalize(optionsFile.absolute.path);
    if (!visited.add(normalizedPath)) return false;

    final map = _readYamlMap(optionsFile);
    if (map == null) return false;

    // A bare empty `plugins:` null scalar sets `clearsExisting: true` in
    // `package:analyzer`, wiping out all plugins inherited via `include:`.
    if (map.containsKey('plugins') && map['plugins'] == null) {
      return false;
    }

    final plugins = map['plugins'];
    if (plugins is YamlMap &&
        plugins.containsKey(ToolConstants.pluginPackageName) &&
        OptionsPatcher.hasValidPluginSource(
          plugins[ToolConstants.pluginPackageName],
        )) {
      return true;
    }

    for (final inc in extractIncludes(map)) {
      if (inc.startsWith('package:')) continue;
      final resolved = p.normalize(
        p.join(optionsFile.parent.absolute.path, inc),
      );
      if (resolved == rootOptionsPath) return true;
      final includedFile = File(resolved);
      if (includedFile.existsSync() &&
          _includesOrDeclaresPlugin(
            includedFile,
            rootOptionsPath: rootOptionsPath,
            visited: visited,
          )) {
        return true;
      }
    }

    return false;
  }

  static TargetRoot _describeRoot(Directory rootDir) {
    final pubspec = _readYamlMap(File(p.join(rootDir.path, 'pubspec.yaml')));
    final workspaceEntries = pubspec?['workspace'];
    final isWorkspace = workspaceEntries is YamlList;
    final members = <Directory>[];
    var usesPetitParser = _pubspecDependsOnPetitParser(pubspec);

    if (isWorkspace) {
      for (final entry in workspaceEntries) {
        if (entry is! String) continue;
        final memberDir = Directory(p.normalize(p.join(rootDir.path, entry)));
        if (!memberDir.existsSync()) continue;
        members.add(memberDir);
        final memberPubspec = _readYamlMap(
          File(p.join(memberDir.path, 'pubspec.yaml')),
        );
        if (_pubspecDependsOnPetitParser(memberPubspec)) {
          usesPetitParser = true;
        }
      }
    }

    return TargetRoot(
      rootDir: rootDir,
      isPubWorkspace: isWorkspace,
      usesPetitParser: usesPetitParser,
      memberPackages: members,
    );
  }

  static List<TargetRoot> _findIndependentPetitParserPackages(
    Directory startDir,
  ) {
    final roots = <TargetRoot>[];

    void scan(Directory dir) {
      final pubspecFile = File(p.join(dir.path, 'pubspec.yaml'));
      if (pubspecFile.existsSync()) {
        final map = _readYamlMap(pubspecFile);
        if (map != null) {
          if (map['workspace'] is YamlList) {
            final root = _describeRoot(dir);
            if (root.usesPetitParser) roots.add(root);
            return;
          }
          if (map['resolution'] != 'workspace' &&
              _pubspecDependsOnPetitParser(map)) {
            roots.add(_describeRoot(dir));
          }
        }
      }

      final List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final entity in entries) {
        if (entity is Directory &&
            !ToolConstants.ignoredDirectories.contains(
              p.basename(entity.path),
            )) {
          scan(entity);
        }
      }
    }

    scan(startDir);
    roots.sort((a, b) => a.rootDir.path.compareTo(b.rootDir.path));
    return roots;
  }

  static Directory? _findEnclosingPubspecDir(Directory startDir) {
    var current = startDir;
    while (true) {
      if (File(p.join(current.path, 'pubspec.yaml')).existsSync()) {
        return current;
      }
      final parent = current.parent;
      if (parent.path == current.path) return null;
      current = parent;
    }
  }

  static Directory? _findWorkspaceRoot(Directory startDir) {
    var current = startDir;
    while (true) {
      final pubspec = File(p.join(current.path, 'pubspec.yaml'));
      if (pubspec.existsSync()) {
        final map = _readYamlMap(pubspec);
        if (map != null && map['workspace'] is YamlList) {
          return current;
        }
      }
      final parent = current.parent;
      if (parent.path == current.path) return null;
      current = parent;
    }
  }

  static bool _pubspecDependsOnPetitParser(YamlMap? pubspec) {
    if (pubspec == null) return false;
    final deps = pubspec['dependencies'];
    final devDeps = pubspec['dev_dependencies'];
    return (deps is YamlMap && deps.containsKey('petitparser')) ||
        (devDeps is YamlMap && devDeps.containsKey('petitparser'));
  }

  static YamlMap? _readYamlMap(File file) {
    if (!file.existsSync()) return null;
    try {
      final doc = loadYaml(file.readAsStringSync());
      return doc is YamlMap ? doc : null;
    } on Object {
      return null;
    }
  }
}
