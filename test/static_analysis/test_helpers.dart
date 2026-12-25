import 'dart:convert';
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

/// Copies [sourceConfig] (defaults to [locateWorkspacePackageConfig]) to
/// [targetConfig], resolving every relative `rootUri` into an absolute
/// `file://` URI so temporary test packages under [Directory.systemTemp]
/// resolve local `path:` / `pubspec_overrides.yaml` dependencies correctly.
///
/// When [extraPackage] is provided, it is appended (replacing any existing
/// entry with the same `name`).
void writeResolvedPackageConfig(
  File targetConfig, {
  File? sourceConfig,
  Map<String, Object?>? extraPackage,
}) {
  final source = sourceConfig ?? locateWorkspacePackageConfig();
  final baseUri = source.parent.uri;
  final config = jsonDecode(source.readAsStringSync()) as Map<String, Object?>;
  final rawPackages = (config['packages'] as List<Object?>)
      .cast<Map<String, Object?>>();
  final extraName = extraPackage?['name'] as String?;

  final resolved = <Map<String, Object?>>[
    for (final pkg in rawPackages)
      if (extraName == null || pkg['name'] != extraName)
        {...pkg, 'rootUri': _resolveRootUri(pkg['rootUri'] as String, baseUri)},
    ?extraPackage,
  ];

  targetConfig.parent.createSync(recursive: true);
  targetConfig.writeAsStringSync(
    const JsonEncoder.withIndent('  ')
        .convert({...config, 'packages': resolved}),
  );
}

String _resolveRootUri(String rawRootUri, Uri baseUri) {
  final parsed = Uri.parse(rawRootUri);
  if (parsed.hasScheme) return rawRootUri;
  return baseUri.resolveUri(parsed).toString();
}
