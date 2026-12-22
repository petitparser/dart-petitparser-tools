import 'dart:io';
import 'dart:isolate';

/// Locates the workspace `.dart_tool/package_config.json` regardless of whether
/// `dart test` is invoked from the workspace root or a package subdirectory.
File locateWorkspacePackageConfig() {
  final isolateConfig = Isolate.packageConfigSync;
  if (isolateConfig != null && isolateConfig.isScheme('file')) {
    final file = File.fromUri(isolateConfig);
    if (file.existsSync()) return file;
  }

  var dir = Directory.current.absolute;
  while (true) {
    final candidate = File(
      '${dir.path}${Platform.pathSeparator}.dart_tool'
      '${Platform.pathSeparator}package_config.json',
    );
    if (candidate.existsSync()) return candidate;
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError(
        'Could not locate .dart_tool/package_config.json at or above '
        '${Directory.current.path}.',
      );
    }
    dir = parent;
  }
}
