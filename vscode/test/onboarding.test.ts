import * as assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, it } from 'node:test';

import {
  addIncludeToNested,
  addVsCodeRecommendation,
  ANALYZER_LINT_RULES,
  ANALYZER_WARNING_RULES,
  compareSemver,
  configureDiagnostics,
  CRITICAL_WARNING_RULES,
  enablePlugin,
  findShadowingNestedOptions,
  inspectPluginConfig,
  parseDartVersion,
  PLUGIN_PACKAGE_NAME,
  RECOMMENDED_LINT_RULES,
  removePlugin,
  removeVsCodeRecommendation,
  resolveTargetRoots,
  VSCODE_EXTENSION_ID,
} from '../src/onboardingCore';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

describe('onboardingCore: analysis_options.yaml patching', () => {
  it('creates minimal root analysis_options.yaml when missing or empty', () => {
    const res = enablePlugin(null);
    assert.equal(res.changed, true);
    assert.equal(res.alreadyConfigured, false);
    assert.equal(res.warnings.length, 0);
    assert.equal(
      res.updatedContent,
      `plugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`,
    );
  });

  it('preserves comments, scalar include, analyzer, and linter verbatim', () => {
    const existing = [
      '# Top-level comment',
      'include: package:flutter_lints/flutter.yaml',
      '',
      'analyzer:',
      '  # Keep strict mode',
      '  language:',
      '    strict-casts: true',
      '',
      'linter:',
      '  rules:',
      '    - prefer_const_constructors',
      '',
    ].join('\n');

    const res = enablePlugin(existing);
    assert.equal(res.changed, true);
    assert.ok(res.updatedContent.includes('# Top-level comment'));
    assert.ok(res.updatedContent.includes('# Keep strict mode'));
    assert.ok(res.updatedContent.includes('include: package:flutter_lints/flutter.yaml'));
    assert.ok(res.updatedContent.includes(`${PLUGIN_PACKAGE_NAME}: ^0.1.0`));
  });

  it('replaces bare empty plugins: null scalar without duplicating plugins key', () => {
    const existing = [
      '# Existing file with bare plugins key',
      'include: package:lints/recommended.yaml',
      'plugins:',
      '',
    ].join('\n');

    const res = enablePlugin(existing);
    assert.equal(res.changed, true);
    assert.equal(res.updatedContent.match(/^plugins:/gm)?.length, 1);
    const inspected = inspectPluginConfig(res.updatedContent);
    assert.equal(inspected.isConfigured, true);
    assert.equal(inspected.hasValidSource, true);
  });

  it('preserves sibling plugins and dependency_overrides when enabling and removing', () => {
    const existing = [
      'plugins:',
      '  other_plugin: ^1.2.3',
      '  dependency_overrides:',
      '    some_dep: ^2.0.0',
      '',
    ].join('\n');

    const added = enablePlugin(existing);
    assert.equal(added.changed, true);
    assert.ok(added.updatedContent.includes('other_plugin: ^1.2.3'));
    assert.ok(added.updatedContent.includes('dependency_overrides:'));
    assert.ok(added.updatedContent.includes(`${PLUGIN_PACKAGE_NAME}: ^0.1.0`));

    const removed = removePlugin(added.updatedContent);
    assert.equal(removed.changed, true);
    assert.ok(removed.updatedContent.includes('plugins:'));
    assert.ok(removed.updatedContent.includes('other_plugin: ^1.2.3'));
    assert.ok(removed.updatedContent.includes('dependency_overrides:'));
    assert.ok(!removed.updatedContent.includes(PLUGIN_PACKAGE_NAME));
  });

  it('deletes entire plugins: key when sole plugin is removed (never leaves bare null plugins:)', () => {
    const existing = [
      'include: package:lints/recommended.yaml',
      '',
      'plugins:',
      `  ${PLUGIN_PACKAGE_NAME}: ^0.1.0`,
      '',
    ].join('\n');

    const removed = removePlugin(existing);
    assert.equal(removed.changed, true);
    assert.ok(!removed.updatedContent.includes('plugins:'));
    assert.ok(removed.updatedContent.includes('include: package:lints/recommended.yaml'));
  });

  it('returns empty string cleanly when removing the only top-level key (even with leading comments)', () => {
    const existing = `plugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`;
    const removed = removePlugin(existing);
    assert.equal(removed.changed, true);
    assert.equal(removed.updatedContent, '');

    const withComment = `# Leading comment\nplugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`;
    const removedWithComment = removePlugin(withComment);
    assert.equal(removedWithComment.changed, true);
    assert.equal(removedWithComment.updatedContent, '');
  });

  it('warns on legacy analyzer: plugins: and writes top-level plugins:', () => {
    const existing = [
      'analyzer:',
      '  plugins:',
      '    - legacy_plugin',
      '',
    ].join('\n');

    const res = enablePlugin(existing);
    assert.equal(res.changed, true);
    assert.equal(res.warnings.length, 1);
    assert.ok(res.warnings[0].includes('legacy'));
    assert.ok(res.updatedContent.includes('legacy_plugin'));
    assert.ok(res.updatedContent.includes(`\nplugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0`));
  });

  it('warns on source-less plugin entry and is idempotent when already configured', () => {
    const sourceless = [
      'plugins:',
      `  ${PLUGIN_PACKAGE_NAME}:`,
      '    diagnostics:',
      '      character_repeater: true',
      '',
    ].join('\n');
    const res = enablePlugin(sourceless);
    assert.equal(res.changed, false);
    assert.equal(res.alreadyConfigured, true);
    assert.equal(res.warnings.length, 1);
    assert.ok(res.warnings[0].includes('missing a source'));
    assert.equal(inspectPluginConfig(sourceless).hasValidSource, false);

    const valid = `plugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`;
    const second = enablePlugin(valid);
    assert.equal(second.changed, false);
    assert.equal(second.alreadyConfigured, true);
    assert.equal(second.warnings.length, 0);
  });

  it('warns on included local file plugin collision', () => {
    const tmp = makeTempDir('pp-collision-');
    try {
      fs.writeFileSync(
        path.join(tmp, 'shared_options.yaml'),
        `plugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`,
      );
      const rootContent = 'include: shared_options.yaml\n';
      const res = enablePlugin(rootContent, { baseDir: tmp });
      assert.equal(res.warnings.length, 1);
      assert.ok(res.warnings[0].includes('already declares'));
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it('configures diagnostics severities, preserves comments, and collapses back when cleared', () => {
    const existing = [
      '# Keep my comment',
      'plugins:',
      `  ${PLUGIN_PACKAGE_NAME}: ^0.1.0`,
      '',
    ].join('\n');

    const updated = configureDiagnostics(existing, {
      character_repeater: true,
      left_recursion: 'error',
      shadowed_choice: false,
    });
    assert.equal(updated.changed, true);
    assert.ok(updated.updatedContent.includes('# Keep my comment'));

    const inspected = inspectPluginConfig(updated.updatedContent);
    assert.equal(inspected.isConfigured, true);
    assert.equal(inspected.version, '^0.1.0');
    assert.equal(inspected.diagnostics.character_repeater, true);
    assert.equal(inspected.diagnostics.left_recursion, 'error');
    assert.equal(inspected.diagnostics.shadowed_choice, false);

    // Clear all diagnostic overrides -> collapses back to shorthand
    const cleared = configureDiagnostics(updated.updatedContent, {
      character_repeater: null,
      left_recursion: null,
      shadowed_choice: null,
    });
    assert.equal(cleared.changed, true);
    assert.ok(!cleared.updatedContent.includes('diagnostics:'));
    assert.equal(inspectPluginConfig(cleared.updatedContent).version, '^0.1.0');
  });

  it('applies recommended lint preset via enablePlugin(recommended: true)', () => {
    const res = enablePlugin(null, { recommended: true });
    const inspected = inspectPluginConfig(res.updatedContent);
    assert.equal(inspected.isConfigured, true);
    const expectedSorted = [...RECOMMENDED_LINT_RULES].sort();
    assert.deepEqual(RECOMMENDED_LINT_RULES, expectedSorted);
    assert.deepEqual(Object.keys(inspected.diagnostics), expectedSorted);
    for (const rule of RECOMMENDED_LINT_RULES) {
      assert.equal(inspected.diagnostics[rule], true);
    }

    const warningCodes = ANALYZER_WARNING_RULES.map((r) => r.code);
    assert.deepEqual(warningCodes, [...warningCodes].sort());
    const lintCodes = ANALYZER_LINT_RULES.map((r) => r.code);
    assert.deepEqual(lintCodes, [...lintCodes].sort());
    assert.deepEqual(CRITICAL_WARNING_RULES, [...CRITICAL_WARNING_RULES].sort());

    const merged = configureDiagnostics(
      'plugins:\n  petitparser_tools:\n    version: ^0.1.0\n    diagnostics:\n      unused_result: true\n      character_repeater: true\n',
      {
        prefer_typed_map: true,
        avoid_dynamic_parser_type: true,
      },
    );
    const mergedInspected = inspectPluginConfig(merged.updatedContent);
    assert.deepEqual(Object.keys(mergedInspected.diagnostics), [
      'avoid_dynamic_parser_type',
      'character_repeater',
      'prefer_typed_map',
      'unused_result',
    ]);
    for (const added of [
      'prefer_typed_map',
      'prefer_to_choice_parser',
      'merge_string_sequence',
      'avoid_dynamic_parser_type',
      'unnecessary_flatten',
      'nested_choice',
      'unmerged_character_choice',
      'unused_result',
      'redundant_skip_or_trim',
    ]) {
      assert.equal(inspected.diagnostics[added], true);
    }
    for (const optInOnly of [
      'unoptimized_flatten',
      'duplicate_parser',
      'overlapping_choice',
    ]) {
      assert.equal(inspected.diagnostics[optInOnly], undefined);
    }
  });

  it('adds relative root include to nested analysis_options.yaml (missing, scalar, list, idempotent)', () => {
    const missing = addIncludeToNested('linter:\n  rules: []\n', '../../analysis_options.yaml');
    assert.equal(missing.changed, true);
    assert.ok(missing.updatedContent.includes('include: ../../analysis_options.yaml'));

    const scalar = addIncludeToNested(
      '# Nested comment\ninclude: package:flutter_lints/flutter.yaml\n',
      '../../analysis_options.yaml',
    );
    assert.equal(scalar.changed, true);
    assert.ok(scalar.updatedContent.includes('# Nested comment'));
    assert.ok(scalar.updatedContent.includes('../../analysis_options.yaml'));
    assert.ok(scalar.updatedContent.includes('package:flutter_lints/flutter.yaml'));

    const idem = addIncludeToNested(scalar.updatedContent, '../../analysis_options.yaml');
    assert.equal(idem.changed, false);
    assert.equal(idem.alreadyConfigured, true);
  });
});

describe('onboardingCore: workspace root & shadowing nested options discovery', () => {
  it('resolves Pub Workspace root from member package and detects shadowing nested options', () => {
    const tmp = makeTempDir('pp-workspace-');
    try {
      fs.writeFileSync(
        path.join(tmp, 'pubspec.yaml'),
        'name: ws\nworkspace:\n  - packages/app\n',
      );
      fs.writeFileSync(
        path.join(tmp, 'analysis_options.yaml'),
        `plugins:\n  ${PLUGIN_PACKAGE_NAME}: ^0.1.0\n`,
      );
      const appDir = path.join(tmp, 'packages', 'app');
      fs.mkdirSync(path.join(appDir, 'test'), { recursive: true });
      fs.writeFileSync(
        path.join(appDir, 'pubspec.yaml'),
        'name: app\nresolution: workspace\ndependencies:\n  petitparser: ^7.0.0\n',
      );
      // Shadowing nested file (does not include root)
      const shadowingAppOpts = path.join(appDir, 'analysis_options.yaml');
      fs.writeFileSync(
        shadowingAppOpts,
        'include: package:lints/recommended.yaml\n',
      );
      // Nested file with bare null plugins: still shadows!
      const shadowingTestOpts = path.join(appDir, 'test', 'analysis_options.yaml');
      fs.writeFileSync(
        shadowingTestOpts,
        'include: ../../../analysis_options.yaml\nplugins:\n',
      );

      const roots = resolveTargetRoots([appDir]);
      assert.equal(roots.length, 1);
      assert.equal(roots[0].rootDir, path.resolve(tmp));
      assert.equal(roots[0].isPubWorkspace, true);
      assert.equal(roots[0].usesPetitParser, true);

      const shadows = findShadowingNestedOptions(roots[0].rootDir);
      assert.equal(shadows.length, 2);
      assert.ok(shadows.some((s) => s.filePath === path.resolve(shadowingAppOpts)));
      assert.ok(shadows.some((s) => s.filePath === path.resolve(shadowingTestOpts)));

      // Patching shadowingAppOpts removes it from the shadowing list
      const appShadow = shadows.find((s) => s.filePath === path.resolve(shadowingAppOpts))!;
      const patched = addIncludeToNested(
        fs.readFileSync(shadowingAppOpts, 'utf8'),
        appShadow.relativePathToRootOptions,
      );
      fs.writeFileSync(shadowingAppOpts, patched.updatedContent);

      const remaining = findShadowingNestedOptions(roots[0].rootDir);
      assert.equal(remaining.length, 1);
      assert.equal(remaining[0].filePath, path.resolve(shadowingTestOpts));
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it('discovers independent non-workspace PetitParser packages', () => {
    const tmp = makeTempDir('pp-mono-');
    try {
      const pkgA = path.join(tmp, 'pkg_a');
      const pkgB = path.join(tmp, 'pkg_b');
      const pkgNoPp = path.join(tmp, 'pkg_other');
      for (const dir of [pkgA, pkgB, pkgNoPp]) fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(path.join(pkgA, 'pubspec.yaml'), 'name: a\ndependencies:\n  petitparser: ^7.0.0\n');
      fs.writeFileSync(path.join(pkgB, 'pubspec.yaml'), 'name: b\ndev_dependencies:\n  petitparser: ^7.0.0\n');
      fs.writeFileSync(path.join(pkgNoPp, 'pubspec.yaml'), 'name: c\ndependencies:\n  meta: ^1.0.0\n');

      const roots = resolveTargetRoots([tmp]);
      assert.equal(roots.length, 2);
      assert.deepEqual(
        roots.map((r) => path.basename(r.rootDir)),
        ['pkg_a', 'pkg_b'],
      );
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});

describe('onboardingCore: .vscode/extensions.json and Dart semver', () => {
  it('merges and prunes JSONC recommendations cleanly', () => {
    const jsonc = `{\n  // Existing comment\n  "recommendations": [\n    "Dart-Code.dart-code",\n  ]\n}\n`;
    const added = addVsCodeRecommendation(jsonc);
    assert.equal(added.changed, true);
    const parsed = JSON.parse(added.updatedContent);
    assert.deepEqual(parsed.recommendations, [
      'Dart-Code.dart-code',
      VSCODE_EXTENSION_ID,
    ]);

    const idem = addVsCodeRecommendation(added.updatedContent);
    assert.equal(idem.changed, false);

    const removed = removeVsCodeRecommendation(added.updatedContent);
    assert.equal(removed.changed, true);
    assert.equal(removed.shouldDeleteFile, false);
    assert.deepEqual(JSON.parse(removed.updatedContent).recommendations, [
      'Dart-Code.dart-code',
    ]);

    const onlyOurs = addVsCodeRecommendation(null);
    const pruned = removeVsCodeRecommendation(onlyOurs.updatedContent);
    assert.equal(pruned.changed, true);
    assert.equal(pruned.shouldDeleteFile, true);

    // Trailing comma stripping must not corrupt string literals containing `,}` or `,]`.
    const trickyJsonc = `{\n  "note": "keep ,] and ,}",\n  "recommendations": [\n    "Dart-Code.dart-code",\n  ],\n}\n`;
    const addedTricky = addVsCodeRecommendation(trickyJsonc);
    const parsedTricky = JSON.parse(addedTricky.updatedContent);
    assert.equal(parsedTricky.note, 'keep ,] and ,}');
    assert.deepEqual(parsedTricky.recommendations, [
      'Dart-Code.dart-code',
      VSCODE_EXTENSION_ID,
    ]);
  });

  it('parses and compares Dart SDK versions', () => {
    const v = parseDartVersion('Dart SDK version: 3.14.3 (stable) on "macos_arm64"');
    assert.deepEqual(v, [3, 14, 3]);
    assert.ok(compareSemver(v!, [3, 10, 0]) > 0);
    assert.ok(compareSemver([3, 9, 2], [3, 10, 0]) < 0);
    assert.equal(parseDartVersion('not a version'), null);
  });
});
