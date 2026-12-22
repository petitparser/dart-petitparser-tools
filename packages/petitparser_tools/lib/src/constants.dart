/// Shared constants for `petitparser_tools`.
abstract final class ToolConstants {
  /// Pub package name of the PetitParser analyzer plugin.
  static const String pluginPackageName = 'petitparser_analyzer_plugin';

  /// Default pub version constraint written into `analysis_options.yaml`.
  static const String defaultPluginVersion = '^0.1.0';

  /// VS Code Marketplace / Open VSX extension identifier.
  static const String vscodeExtensionId = 'lukas-renggli.petitparser-tools';

  /// Minimum Dart SDK version supported by `petitparser_analyzer_plugin`.
  static const (int, int, int) minDartSdk = (3, 14, 0);

  /// Minimum Flutter SDK version bundling Dart 3.10+.
  static const (int, int, int) minFlutterSdk = (3, 38, 0);

  /// Curated opt-in performance and idiomatic lint rules enabled by
  /// `petitparser_tools init --recommended`.
  static const List<String> recommendedLintRules = [
    'character_repeater',
    'unoptimized_flatten',
    'prefer_typed_ref',
    'prefer_typed_sequence',
    'avoid_single_char_string',
    'missing_end_on_start',
  ];

  /// Supported VS Code-compatible editor CLIs in preference order.
  static const List<String> editorClis = [
    'code',
    'code-insiders',
    'cursor',
    'windsurf',
    'codium',
  ];

  /// Directory names skipped during workspace/package scans.
  static const Set<String> ignoredDirectories = {
    '.dart_tool',
    '.git',
    '.idea',
    '.vscode',
    'build',
    'node_modules',
    'ios',
    'android',
    'macos',
    'linux',
    'windows',
    'web',
  };
}
