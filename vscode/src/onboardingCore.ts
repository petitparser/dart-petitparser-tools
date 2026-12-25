import * as fs from 'node:fs';
import * as path from 'node:path';
import {
  Document,
  isMap,
  isScalar,
  isSeq,
  parseDocument,
  Scalar,
  YAMLMap,
  YAMLSeq,
} from 'yaml';

export const PLUGIN_PACKAGE_NAME = 'petitparser_tools';
export const DEFAULT_PLUGIN_VERSION = '^0.1.0';
export const VSCODE_EXTENSION_ID = 'lukas-renggli.petitparser-tools';
export const MIN_DART_SDK: readonly [number, number, number] = [3, 10, 0];
export const RECOMMENDED_DART_SDK: readonly [number, number, number] = [3, 14, 0];

export interface AnalyzerRuleDescriptor {
  readonly code: string;
  readonly kind: 'warning' | 'lint';
  readonly recommended?: boolean;
  readonly expensive?: boolean;
  readonly summary: string;
}

export const ANALYZER_WARNING_RULES: readonly AnalyzerRuleDescriptor[] = [
  { code: 'direct_call_in_grammar', kind: 'warning', summary: 'Direct parser call instead of ref0..ref9' },
  { code: 'expression_builder_misuse', kind: 'warning', summary: 'Incomplete or unbuilt ExpressionBuilder' },
  { code: 'invalid_pattern', kind: 'warning', summary: 'Invalid or reversed character pattern() range' },
  { code: 'invalid_pick_or_permute_index', kind: 'warning', summary: 'Out-of-bounds pick()/permute() index' },
  { code: 'invalid_repeat_bounds', kind: 'warning', summary: 'Invalid repeat()/times() min/max bounds' },
  { code: 'left_recursion', kind: 'warning', summary: 'Direct or indirect left-recursion cycle' },
  { code: 'nullable_limit', kind: 'warning', summary: 'lazy()/greedy() limit parser can match empty input' },
  { code: 'nullable_lookahead', kind: 'warning', summary: 'and()/not() over a nullable parser' },
  { code: 'nullable_repeater', kind: 'warning', summary: 'Repeater/trim over nullable parser (infinite loop)' },
  { code: 'repeated_choice', kind: 'warning', summary: 'Duplicate identical branches in a choice' },
  { code: 'shadowed_choice', kind: 'warning', summary: 'Earlier choice branch subsumes a later branch' },
  { code: 'unnecessary_resolvable', kind: 'warning', summary: 'Unresolved ResolvableParser outside build()' },
  { code: 'unreachable_choice', kind: 'warning', summary: 'Dead branch following a nullable choice alternative' },
  { code: 'unreachable_optional', kind: 'warning', summary: 'optional() wrapping an already-nullable parser' },
  { code: 'unresolved_settable', kind: 'warning', summary: 'undefined() parser whose set() is never called' },
  { code: 'unused_parser', kind: 'warning', summary: 'Parser unreachable from start()' },
];

export const ANALYZER_LINT_RULES: readonly AnalyzerRuleDescriptor[] = [
  { code: 'avoid_dynamic_parser_type', kind: 'lint', recommended: true, summary: 'Avoid raw Parser / Parser<dynamic> return types' },
  { code: 'avoid_single_char_string', kind: 'lint', recommended: true, summary: 'Use char() instead of single-character string()' },
  { code: 'character_repeater', kind: 'lint', recommended: true, summary: 'Use starString()/plusString() instead of .star().flatten()' },
  { code: 'duplicate_parser', kind: 'lint', expensive: true, summary: 'Structurally identical parser built multiple times (opt-in)' },
  { code: 'merge_string_sequence', kind: 'lint', recommended: true, summary: 'Collapse flattened string/char sequence into string()' },
  { code: 'nested_choice', kind: 'lint', recommended: true, summary: 'Flatten nested ChoiceParser with compatible failureJoiner' },
  { code: 'overlapping_choice', kind: 'lint', expensive: true, summary: 'Inline sequence choice branches sharing leading prefix (opt-in)' },
  { code: 'prefer_to_choice_parser', kind: 'lint', recommended: true, summary: 'Use [...].toChoiceParser() instead of chained | operators' },
  { code: 'prefer_typed_map', kind: 'lint', recommended: true, summary: 'Use .map2()..map9() instead of .map() on record parsers' },
  { code: 'prefer_typed_ref', kind: 'lint', recommended: true, summary: 'Use typed ref0..ref9 instead of untyped ref()' },
  { code: 'prefer_typed_sequence', kind: 'lint', recommended: true, summary: 'Use seq2..seq9 instead of [...].toSequenceParser() or & chains' },
  { code: 'redundant_skip_or_trim', kind: 'lint', recommended: true, summary: 'No-op skip() or duplicate nested trim()' },
  { code: 'unmerged_character_choice', kind: 'lint', recommended: true, summary: 'Merge adjacent char() alternatives into anyOf()/pattern()' },
  { code: 'unnecessary_flatten', kind: 'lint', recommended: true, summary: 'Remove redundant .flatten() on String-producing parser' },
  { code: 'unoptimized_flatten', kind: 'lint', summary: 'Pass message: to .flatten() for fast parsing mode' },
  { code: 'unused_result', kind: 'lint', recommended: true, summary: 'Inner map/pick/token result discarded by outer parser' },
];

export const RECOMMENDED_LINT_RULES: readonly string[] = ANALYZER_LINT_RULES
  .filter((r) => r.recommended)
  .map((r) => r.code);

export const CRITICAL_WARNING_RULES: readonly string[] = [
  'direct_call_in_grammar',
  'invalid_pattern',
  'invalid_pick_or_permute_index',
  'invalid_repeat_bounds',
  'left_recursion',
  'nullable_repeater',
];

export const IGNORED_DIRECTORIES = new Set<string>([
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
]);

export type DiagnosticSeverityValue =
  | boolean
  | 'error'
  | 'warning'
  | 'info'
  | 'ignore';

export interface OptionsPatchResult {
  changed: boolean;
  alreadyConfigured: boolean;
  originalContent: string;
  updatedContent: string;
  warnings: string[];
}

export interface TargetRoot {
  rootDir: string;
  isPubWorkspace: boolean;
  usesPetitParser: boolean;
  memberPackages: string[];
  analysisOptionsPath: string;
  pubspecPath: string;
}

export interface ShadowingOptionsFile {
  filePath: string;
  relativePathToRootOptions: string;
}

export interface PluginConfigInspection {
  isConfigured: boolean;
  hasValidSource: boolean;
  version?: string;
  diagnostics: Record<string, DiagnosticSeverityValue>;
}

/**
 * Checks whether a YAML node represents a valid pub plugin source
 * (non-empty string shorthand or map containing `version`, `path`, or `git`).
 */
export function hasValidPluginSource(node: unknown): boolean {
  if (isScalar(node)) {
    return typeof node.value === 'string' && node.value.trim().length > 0;
  }
  if (typeof node === 'string') {
    return node.trim().length > 0;
  }
  if (isMap(node)) {
    return node.has('version') || node.has('path') || node.has('git');
  }
  if (node && typeof node === 'object') {
    const obj = node as Record<string, unknown>;
    return 'version' in obj || 'path' in obj || 'git' in obj;
  }
  return false;
}

/**
 * Extracts `include:` paths (supporting both scalar string and Dart 3.6+ list
 * syntax) from a parsed YAML document.
 */
export function extractIncludes(doc: Document): string[] {
  if (!isMap(doc.contents)) return [];
  const includeNode = doc.contents.get('include', true);
  if (isScalar(includeNode) && typeof includeNode.value === 'string') {
    return [includeNode.value];
  }
  if (isSeq(includeNode)) {
    const results: string[] = [];
    for (const item of includeNode.items) {
      if (isScalar(item) && typeof item.value === 'string') {
        results.push(item.value);
      }
    }
    return results;
  }
  return [];
}

/**
 * Inspects whether `petitparser_tools` is configured in the given
 * `analysis_options.yaml` text and returns its current `diagnostics:` map.
 */
export function inspectPluginConfig(
  content: string | null | undefined,
): PluginConfigInspection {
  if (!content || content.trim().length === 0) {
    return { isConfigured: false, hasValidSource: false, diagnostics: {} };
  }
  let doc: Document;
  try {
    doc = parseDocument(content);
  } catch {
    return { isConfigured: false, hasValidSource: false, diagnostics: {} };
  }
  if (!isMap(doc.contents)) {
    return { isConfigured: false, hasValidSource: false, diagnostics: {} };
  }
  const plugins = doc.contents.get('plugins', true);
  if (!isMap(plugins) || !plugins.has(PLUGIN_PACKAGE_NAME)) {
    return { isConfigured: false, hasValidSource: false, diagnostics: {} };
  }
  const entry = plugins.get(PLUGIN_PACKAGE_NAME, true);
  const validSource = hasValidPluginSource(entry);
  let version: string | undefined;
  const diagnostics: Record<string, DiagnosticSeverityValue> = {};

  if (isScalar(entry) && typeof entry.value === 'string') {
    version = entry.value;
  } else if (isMap(entry)) {
    const v = entry.get('version');
    if (typeof v === 'string') {
      version = v;
    }
    const diagNode = entry.get('diagnostics', true);
    if (isMap(diagNode)) {
      for (const pair of diagNode.items) {
        const key = isScalar(pair.key) ? String(pair.key.value) : String(pair.key);
        const val = isScalar(pair.value) ? pair.value.value : pair.value;
        if (
          typeof val === 'boolean' ||
          val === 'error' ||
          val === 'warning' ||
          val === 'info' ||
          val === 'ignore'
        ) {
          diagnostics[key] = val;
        }
      }
    }
  }

  return {
    isConfigured: true,
    hasValidSource: validSource,
    version,
    diagnostics,
  };
}

/**
 * Comment- and formatting-preserving enablement of `petitparser_tools`
 * in `analysis_options.yaml`.
 */
export function enablePlugin(
  existingContent: string | null | undefined,
  options: {
    pluginVersion?: string;
    recommended?: boolean;
    baseDir?: string;
  } = {},
): OptionsPatchResult {
  const pluginVersion = options.pluginVersion ?? DEFAULT_PLUGIN_VERSION;
  const recommended = options.recommended ?? false;
  const original = existingContent ?? '';
  const warnings: string[] = [];

  if (original.trim().length === 0) {
    const created = buildMinimalDocument(pluginVersion, recommended);
    return {
      changed: true,
      alreadyConfigured: false,
      originalContent: original,
      updatedContent: created,
      warnings,
    };
  }

  const doc = parseDocument(original, { keepSourceTokens: true });
  if (doc.errors.length > 0) {
    throw new Error(`Invalid YAML in analysis_options.yaml: ${doc.errors[0].message}`);
  }

  if (doc.contents !== null && !isMap(doc.contents)) {
    throw new Error('analysis_options.yaml root must be a YAML mapping.');
  }

  const rootMap = doc.contents as YAMLMap | null;
  if (rootMap) {
    // Warn if legacy `analyzer: plugins:` exists.
    const analyzerSection = rootMap.get('analyzer', true);
    if (isMap(analyzerSection) && analyzerSection.has('plugins')) {
      warnings.push(
        "Found legacy 'analyzer: plugins:' section. Dart 3.10+ analyzer plugins use top-level 'plugins:' instead; leaving legacy section untouched.",
      );
    }

    // Warn if an included local file already declares this plugin.
    if (options.baseDir) {
      const collision = findIncludedPluginCollision(options.baseDir, doc);
      if (collision) {
        warnings.push(
          `Included file '${collision}' already declares '${PLUGIN_PACKAGE_NAME}'. Declaring it again in the root file replaces the included plugin configuration wholesale rather than deep-merging diagnostics.`,
        );
      }
    }

    const existingPlugins = rootMap.get('plugins', true);
    if (isMap(existingPlugins) && existingPlugins.has(PLUGIN_PACKAGE_NAME)) {
      const existingEntry = existingPlugins.get(PLUGIN_PACKAGE_NAME, true);
      if (!hasValidPluginSource(existingEntry)) {
        warnings.push(
          `Existing '${PLUGIN_PACKAGE_NAME}' entry is missing a source ('version:', 'path:', or 'git:') and is silently ignored by the Dart analyzer.`,
        );
      }
      if (!recommended) {
        return {
          changed: false,
          alreadyConfigured: true,
          originalContent: original,
          updatedContent: original,
          warnings,
        };
      }
      const recommendedMap: Record<string, DiagnosticSeverityValue> = {};
      for (const rule of RECOMMENDED_LINT_RULES) {
        recommendedMap[rule] = true;
      }
      const applied = applyDiagnosticsUpdate(doc, original, existingEntry, recommendedMap, {
        pluginVersion,
        mergeOnlyMissing: true,
      });
      return {
        changed: applied !== original,
        alreadyConfigured: true,
        originalContent: original,
        updatedContent: applied,
        warnings,
      };
    }
  }

  if (!rootMap || !rootMap.has('plugins')) {
    const appended = appendPluginsSection(original, pluginVersion, recommended);
    return {
      changed: true,
      alreadyConfigured: false,
      originalContent: original,
      updatedContent: appended,
      warnings,
    };
  }

  const existingPlugins = rootMap.get('plugins', true);
  const entryValue = buildPluginEntryObject(pluginVersion, recommended);
  if (existingPlugins === null || (isScalar(existingPlugins) && existingPlugins.value === null)) {
    // Replace bare empty `plugins:` null scalar cleanly without duplicating key.
    rootMap.set('plugins', doc.createNode({ [PLUGIN_PACKAGE_NAME]: entryValue }));
  } else if (isMap(existingPlugins)) {
    existingPlugins.set(PLUGIN_PACKAGE_NAME, doc.createNode(entryValue));
  } else {
    throw new Error("Top-level 'plugins:' in analysis_options.yaml must be a YAML mapping.");
  }

  return {
    changed: true,
    alreadyConfigured: false,
    originalContent: original,
    updatedContent: ensureTrailingNewline(doc.toString({ indent: 2 })),
    warnings,
  };
}

/**
 * Sets or removes individual diagnostic rules under
 * `plugins: petitparser_tools: diagnostics:` while preserving comments
 * and sibling configuration.
 *
 * Pass `null` for a rule value to remove an override and revert to the plugin
 * default.
 */
export function configureDiagnostics(
  existingContent: string | null | undefined,
  updates: Record<string, DiagnosticSeverityValue | null>,
  options: {
    pluginVersion?: string;
    baseDir?: string;
  } = {},
): OptionsPatchResult {
  const pluginVersion = options.pluginVersion ?? DEFAULT_PLUGIN_VERSION;
  const original = existingContent ?? '';

  // Ensure the plugin entry exists first if missing.
  const baseResult = enablePlugin(original, {
    pluginVersion,
    recommended: false,
    baseDir: options.baseDir,
  });
  const doc = parseDocument(baseResult.updatedContent, { keepSourceTokens: true });
  if (!isMap(doc.contents)) {
    throw new Error('analysis_options.yaml root must be a YAML mapping.');
  }
  const plugins = doc.contents.get('plugins', true);
  if (!isMap(plugins)) {
    throw new Error("Top-level 'plugins:' in analysis_options.yaml must be a YAML mapping.");
  }
  const existingEntry = plugins.get(PLUGIN_PACKAGE_NAME, true);
  const updated = applyDiagnosticsUpdate(doc, baseResult.updatedContent, existingEntry, updates, {
    pluginVersion,
    mergeOnlyMissing: false,
  });

  return {
    changed: updated !== original,
    alreadyConfigured: baseResult.alreadyConfigured,
    originalContent: original,
    updatedContent: updated,
    warnings: baseResult.warnings,
  };
}

/**
 * Removes `petitparser_tools` from `analysis_options.yaml`.
 *
 * Preserves sibling plugins and `dependency_overrides:`. When
 * `petitparser_tools` was the sole key under `plugins:`, deletes the
 * entire `plugins:` key cleanly so it is never left as a bare empty `plugins:`
 * null scalar (which sets `clearsExisting: true` in `package:analyzer`).
 */
export function removePlugin(existingContent: string): OptionsPatchResult {
  if (existingContent.trim().length === 0) {
    return {
      changed: false,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: existingContent,
      warnings: [],
    };
  }

  let doc: Document;
  try {
    doc = parseDocument(existingContent, { keepSourceTokens: true });
  } catch {
    return {
      changed: false,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: existingContent,
      warnings: [],
    };
  }

  if (!isMap(doc.contents)) {
    return {
      changed: false,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: existingContent,
      warnings: [],
    };
  }

  const plugins = doc.contents.get('plugins', true);
  if (!isMap(plugins) || !plugins.has(PLUGIN_PACKAGE_NAME)) {
    return {
      changed: false,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: existingContent,
      warnings: [],
    };
  }

  if (plugins.items.length === 1) {
    doc.contents.delete('plugins');
  } else {
    plugins.delete(PLUGIN_PACKAGE_NAME);
  }

  let updated: string;
  if (doc.contents.items.length === 0) {
    updated = '';
  } else {
    updated = doc.toString({ indent: 2 });
    if (updated.trim() === '{}' || updated.trim() === 'null') {
      updated = '';
    } else if (updated.length > 0) {
      updated = ensureTrailingNewline(updated);
    }
  }

  return {
    changed: true,
    alreadyConfigured: true,
    originalContent: existingContent,
    updatedContent: updated,
    warnings: [],
  };
}

/**
 * Adds `relativeRootPath` to a nested `analysis_options.yaml`'s `include:`
 * directive (upgrading scalar `include:` to Dart 3.6+ list syntax when needed)
 * while preserving comments and other keys.
 */
export function addIncludeToNested(
  existingContent: string,
  relativeRootPath: string,
): OptionsPatchResult {
  const normalizedTarget = relativeRootPath.replace(/\\/g, '/');
  if (existingContent.trim().length === 0) {
    return {
      changed: true,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: `include: ${normalizedTarget}\n`,
      warnings: [],
    };
  }

  const doc = parseDocument(existingContent, { keepSourceTokens: true });
  if (!isMap(doc.contents)) {
    const trimmed = existingContent.trimEnd();
    return {
      changed: true,
      alreadyConfigured: false,
      originalContent: existingContent,
      updatedContent: `${trimmed}\n\ninclude: ${normalizedTarget}\n`,
      warnings: [],
    };
  }

  const includes = extractIncludes(doc);
  if (includes.includes(normalizedTarget)) {
    return {
      changed: false,
      alreadyConfigured: true,
      originalContent: existingContent,
      updatedContent: existingContent,
      warnings: [],
    };
  }

  const rootMap = doc.contents as unknown as YAMLMap<unknown, unknown>;
  const currentInclude = rootMap.get('include', true);
  if (!rootMap.has('include') || currentInclude === null || (isScalar(currentInclude) && currentInclude.value === null)) {
    rootMap.set('include', normalizedTarget);
  } else if (isSeq(currentInclude)) {
    currentInclude.items.unshift(doc.createNode(normalizedTarget));
  } else {
    const seq = new YAMLSeq();
    seq.add(doc.createNode(normalizedTarget));
    for (const inc of includes) {
      seq.add(doc.createNode(inc));
    }
    rootMap.set('include', seq);
  }

  return {
    changed: true,
    alreadyConfigured: false,
    originalContent: existingContent,
    updatedContent: ensureTrailingNewline(doc.toString({ indent: 2 })),
    warnings: [],
  };
}

/**
 * Checks whether any local `include:` chain from `baseDir` already declares
 * `petitparser_tools` under top-level `plugins:`.
 */
export function findIncludedPluginCollision(
  baseDir: string,
  rootDoc: Document,
): string | null {
  const visited = new Set<string>();
  const walk = (currentDir: string, currentDoc: Document): string | null => {
    for (const inc of extractIncludes(currentDoc)) {
      if (inc.startsWith('package:')) continue;
      const targetPath = path.resolve(currentDir, inc);
      if (visited.has(targetPath)) continue;
      visited.add(targetPath);
      if (!fs.existsSync(targetPath)) continue;
      const targetDoc = readYamlDocument(targetPath);
      if (!targetDoc || !isMap(targetDoc.contents)) continue;
      const plugins = targetDoc.contents.get('plugins', true);
      if (isMap(plugins) && plugins.has(PLUGIN_PACKAGE_NAME)) {
        return targetPath;
      }
      const nested = walk(path.dirname(targetPath), targetDoc);
      if (nested) return nested;
    }
    return null;
  };
  return walk(baseDir, rootDoc);
}

/**
 * Resolves analysis context target root(s) across one or more workspace folders:
 * - Walks upward from each folder to find the enclosing `pubspec.yaml`; if it
 *   has `resolution: workspace`, walks upward further to the workspace root
 *   declaring `workspace:`.
 * - Also scans downward inside each folder for independent non-workspace
 *   packages (or nested Pub Workspaces) depending on `petitparser`.
 */
export function resolveTargetRoots(startDirs: readonly string[]): TargetRoot[] {
  const byRootDir = new Map<string, TargetRoot>();

  for (const rawDir of startDirs) {
    const normalizedStart = path.resolve(rawDir);
    if (!fs.existsSync(normalizedStart)) continue;

    // 1. Check enclosing package / Pub Workspace root.
    const enclosing = findEnclosingPubspecDir(normalizedStart);
    if (enclosing) {
      const pubspec = readYamlDocument(path.join(enclosing, 'pubspec.yaml'));
      let chosenRoot = enclosing;
      if (pubspec && isMap(pubspec.contents) && pubspec.contents.get('resolution') === 'workspace') {
        const wsRoot = findWorkspaceRoot(path.dirname(enclosing));
        if (wsRoot) {
          chosenRoot = wsRoot;
        }
      }
      const described = describeRoot(chosenRoot);
      if (described.usesPetitParser) {
        byRootDir.set(described.rootDir, described);
      }
    }

    // 2. Scan downward for independent non-workspace packages (e.g. Melos / multi-package repos).
    for (const discovered of findIndependentPetitParserPackages(normalizedStart)) {
      if (!byRootDir.has(discovered.rootDir)) {
        byRootDir.set(discovered.rootDir, discovered);
      }
    }
  }

  return Array.from(byRootDir.values()).sort((a, b) => a.rootDir.localeCompare(b.rootDir));
}

/**
 * Finds all nested `analysis_options.yaml` files below `rootDir` that do not
 * transitively `include:` the root `analysis_options.yaml` and do not declare
 * `petitparser_tools` with a valid source under `plugins:`.
 */
export function findShadowingNestedOptions(rootDir: string): ShadowingOptionsFile[] {
  const normalizedRoot = path.resolve(rootDir);
  const rootOptionsPath = path.resolve(normalizedRoot, 'analysis_options.yaml');
  const results: ShadowingOptionsFile[] = [];

  const scan = (dir: string): void => {
    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const fullPath = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (IGNORED_DIRECTORIES.has(entry.name)) continue;
        scan(fullPath);
      } else if (entry.isFile() && entry.name === 'analysis_options.yaml') {
        const filePath = path.resolve(fullPath);
        if (filePath === rootOptionsPath) continue;
        if (!includesOrDeclaresPlugin(filePath, rootOptionsPath, new Set<string>())) {
          const rel = path.relative(path.dirname(filePath), rootOptionsPath).replace(/\\/g, '/');
          results.push({
            filePath,
            relativePathToRootOptions: rel,
          });
        }
      }
    }
  };

  scan(normalizedRoot);
  results.sort((a, b) => a.filePath.localeCompare(b.filePath));
  return results;
}

export interface ExtensionsJsonPatchResult {
  changed: boolean;
  updatedContent: string;
  shouldDeleteFile: boolean;
}

/**
 * Adds `extensionId` to `.vscode/extensions.json` (`recommendations`),
 * tolerating JSONC comments and preserving existing entries.
 */
export function addVsCodeRecommendation(
  existingContent: string | null | undefined,
  extensionId: string = VSCODE_EXTENSION_ID,
): ExtensionsJsonPatchResult {
  const parsed = parseJsoncObject(existingContent);
  const existing = Array.isArray(parsed.recommendations)
    ? parsed.recommendations.filter((x): x is string => typeof x === 'string')
    : [];

  if (existing.includes(extensionId)) {
    return {
      changed: false,
      updatedContent: existingContent ?? '',
      shouldDeleteFile: false,
    };
  }

  const next = {
    ...parsed,
    recommendations: [...existing, extensionId],
  };
  return {
    changed: true,
    updatedContent: `${JSON.stringify(next, null, 2)}\n`,
    shouldDeleteFile: false,
  };
}

/**
 * Removes `extensionId` from `.vscode/extensions.json`. Sets
 * `shouldDeleteFile: true` when the file becomes empty after removal.
 */
export function removeVsCodeRecommendation(
  existingContent: string | null | undefined,
  extensionId: string = VSCODE_EXTENSION_ID,
): ExtensionsJsonPatchResult {
  if (!existingContent || existingContent.trim().length === 0) {
    return { changed: false, updatedContent: existingContent ?? '', shouldDeleteFile: false };
  }
  const parsed = parseJsoncObject(existingContent);
  const existing = Array.isArray(parsed.recommendations)
    ? parsed.recommendations.filter((x): x is string => typeof x === 'string')
    : [];
  if (!existing.includes(extensionId)) {
    return { changed: false, updatedContent: existingContent, shouldDeleteFile: false };
  }
  const remaining = existing.filter((id) => id !== extensionId);
  const next: Record<string, unknown> = { ...parsed };
  if (remaining.length > 0) {
    next.recommendations = remaining;
  } else {
    delete next.recommendations;
  }
  if (Object.keys(next).length === 0) {
    return { changed: true, updatedContent: '', shouldDeleteFile: true };
  }
  return {
    changed: true,
    updatedContent: `${JSON.stringify(next, null, 2)}\n`,
    shouldDeleteFile: false,
  };
}

/**
 * Parses a Dart version string such as `Dart SDK version: 3.14.3 (stable) ...`
 * or `3.14.3`.
 */
export function parseDartVersion(
  text: string,
): readonly [number, number, number] | null {
  const match = text.match(/\b(\d+)\.(\d+)\.(\d+)\b/);
  if (!match) return null;
  return [Number(match[1]), Number(match[2]), Number(match[3])];
}

export function compareSemver(
  a: readonly [number, number, number],
  b: readonly [number, number, number],
): number {
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] - b[i];
  }
  return 0;
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

function applyDiagnosticsUpdate(
  doc: Document,
  original: string,
  existingEntry: unknown,
  updates: Record<string, DiagnosticSeverityValue | null>,
  opts: { pluginVersion: string; mergeOnlyMissing: boolean },
): string {
  const rootMap = doc.contents as unknown as YAMLMap<unknown, unknown>;
  const plugins = rootMap.get('plugins', true) as unknown as YAMLMap<unknown, unknown>;
  let modified = false;

  let entryMap: YAMLMap<unknown, unknown>;
  if (isScalar(existingEntry) && typeof existingEntry.value === 'string') {
    const versionStr = existingEntry.value;
    entryMap = doc.createNode({ version: versionStr }) as unknown as YAMLMap<unknown, unknown>;
    plugins.set(PLUGIN_PACKAGE_NAME, entryMap);
    modified = true;
  } else if (isMap(existingEntry)) {
    entryMap = existingEntry as unknown as YAMLMap<unknown, unknown>;
  } else {
    entryMap = doc.createNode({ version: opts.pluginVersion }) as unknown as YAMLMap<unknown, unknown>;
    plugins.set(PLUGIN_PACKAGE_NAME, entryMap);
    modified = true;
  }

  let diagNode: unknown = entryMap.get('diagnostics', true);
  if (!isMap(diagNode)) {
    const nonNullUpdates = Object.entries(updates).filter(([, v]) => v !== null);
    if (nonNullUpdates.length === 0) {
      return original;
    }
    diagNode = new YAMLMap();
    entryMap.set('diagnostics', diagNode);
    modified = true;
  }

  const typedDiag = diagNode as YAMLMap<unknown, unknown>;
  for (const [rule, value] of Object.entries(updates)) {
    if (value === null) {
      if (typedDiag.has(rule)) {
        typedDiag.delete(rule);
        modified = true;
      }
      continue;
    }
    if (opts.mergeOnlyMissing && typedDiag.has(rule)) {
      continue;
    }
    const existing = typedDiag.get(rule);
    if (existing !== value) {
      typedDiag.set(rule, value);
      modified = true;
    }
  }

  if (typedDiag.items.length === 0) {
    entryMap.delete('diagnostics');
    // Collapse back to shorthand version string if only `version` remains.
    if (entryMap.items.length === 1 && entryMap.has('version')) {
      const ver = entryMap.get('version');
      if (typeof ver === 'string') {
        plugins.set(PLUGIN_PACKAGE_NAME, new Scalar(ver));
      }
    }
    modified = true;
  } else if (modified && typedDiag.items.length > 1) {
    typedDiag.items.sort((a, b) => {
      const keyA = String(isScalar(a.key) ? a.key.value : a.key);
      const keyB = String(isScalar(b.key) ? b.key.value : b.key);
      return keyA < keyB ? -1 : keyA > keyB ? 1 : 0;
    });
  }

  if (!modified) return original;
  return ensureTrailingNewline(doc.toString({ indent: 2 }));
}

function buildPluginEntryObject(
  pluginVersion: string,
  recommended: boolean,
): string | Record<string, unknown> {
  if (!recommended) return pluginVersion;
  const diagnostics: Record<string, boolean> = {};
  for (const rule of RECOMMENDED_LINT_RULES) {
    diagnostics[rule] = true;
  }
  return {
    version: pluginVersion,
    diagnostics,
  };
}

function buildMinimalDocument(
  pluginVersion: string,
  recommended: boolean,
): string {
  const lines = ['plugins:'];
  if (!recommended) {
    lines.push(`  ${PLUGIN_PACKAGE_NAME}: ${pluginVersion}`);
  } else {
    lines.push(`  ${PLUGIN_PACKAGE_NAME}:`);
    lines.push(`    version: ${pluginVersion}`);
    lines.push('    diagnostics:');
    for (const rule of RECOMMENDED_LINT_RULES) {
      lines.push(`      ${rule}: true`);
    }
  }
  return `${lines.join('\n')}\n`;
}

function appendPluginsSection(
  original: string,
  pluginVersion: string,
  recommended: boolean,
): string {
  const trimmedEnd = original.trimEnd();
  const block = buildMinimalDocument(pluginVersion, recommended);
  return `${trimmedEnd}\n\n${block}`;
}

function ensureTrailingNewline(content: string): string {
  return content.endsWith('\n') ? content : `${content}\n`;
}

function includesOrDeclaresPlugin(
  optionsFilePath: string,
  rootOptionsPath: string,
  visited: Set<string>,
): boolean {
  const normalized = path.resolve(optionsFilePath);
  if (visited.has(normalized)) return false;
  visited.add(normalized);

  const doc = readYamlDocument(normalized);
  if (!doc || !isMap(doc.contents)) return false;

  // Bare empty `plugins:` null scalar sets `clearsExisting: true` in analyzer.
  if (doc.contents.has('plugins')) {
    const pluginsNode = doc.contents.get('plugins', true);
    if (pluginsNode === null || (isScalar(pluginsNode) && pluginsNode.value === null)) {
      return false;
    }
    if (
      isMap(pluginsNode) &&
      pluginsNode.has(PLUGIN_PACKAGE_NAME) &&
      hasValidPluginSource(pluginsNode.get(PLUGIN_PACKAGE_NAME, true))
    ) {
      return true;
    }
  }

  for (const inc of extractIncludes(doc)) {
    if (inc.startsWith('package:')) continue;
    const resolved = path.resolve(path.dirname(normalized), inc);
    if (resolved === rootOptionsPath) return true;
    if (
      fs.existsSync(resolved) &&
      includesOrDeclaresPlugin(resolved, rootOptionsPath, visited)
    ) {
      return true;
    }
  }

  return false;
}

function describeRoot(rootDir: string): TargetRoot {
  const normalizedRoot = path.resolve(rootDir);
  const pubspecPath = path.join(normalizedRoot, 'pubspec.yaml');
  const doc = readYamlDocument(pubspecPath);
  const rootMap = doc && isMap(doc.contents) ? doc.contents : null;
  const workspaceNode = rootMap?.get('workspace', true);
  const isWorkspace = isSeq(workspaceNode);
  const members: string[] = [];
  let usesPetitParser = pubspecDependsOnPetitParser(rootMap);

  if (isWorkspace) {
    for (const item of workspaceNode.items) {
      if (!isScalar(item) || typeof item.value !== 'string') continue;
      const memberDir = path.resolve(normalizedRoot, item.value);
      if (!fs.existsSync(memberDir)) continue;
      members.push(memberDir);
      const memberDoc = readYamlDocument(path.join(memberDir, 'pubspec.yaml'));
      if (memberDoc && isMap(memberDoc.contents) && pubspecDependsOnPetitParser(memberDoc.contents)) {
        usesPetitParser = true;
      }
    }
  }

  return {
    rootDir: normalizedRoot,
    isPubWorkspace: isWorkspace,
    usesPetitParser,
    memberPackages: members,
    analysisOptionsPath: path.join(normalizedRoot, 'analysis_options.yaml'),
    pubspecPath,
  };
}

function findIndependentPetitParserPackages(startDir: string): TargetRoot[] {
  const roots: TargetRoot[] = [];

  const scan = (dir: string): void => {
    const pubspecPath = path.join(dir, 'pubspec.yaml');
    if (fs.existsSync(pubspecPath)) {
      const doc = readYamlDocument(pubspecPath);
      if (doc && isMap(doc.contents)) {
        if (isSeq(doc.contents.get('workspace', true))) {
          const root = describeRoot(dir);
          if (root.usesPetitParser) roots.push(root);
          return;
        }
        if (
          doc.contents.get('resolution') !== 'workspace' &&
          pubspecDependsOnPetitParser(doc.contents)
        ) {
          roots.push(describeRoot(dir));
        }
      }
    }

    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (entry.isSymbolicLink() || !entry.isDirectory()) continue;
      if (IGNORED_DIRECTORIES.has(entry.name)) continue;
      scan(path.join(dir, entry.name));
    }
  };

  scan(startDir);
  return roots;
}

function findEnclosingPubspecDir(startDir: string): string | null {
  let current = path.resolve(startDir);
  while (true) {
    if (fs.existsSync(path.join(current, 'pubspec.yaml'))) {
      return current;
    }
    const parent = path.dirname(current);
    if (parent === current) return null;
    current = parent;
  }
}

function findWorkspaceRoot(startDir: string): string | null {
  let current = path.resolve(startDir);
  while (true) {
    const pubspecPath = path.join(current, 'pubspec.yaml');
    if (fs.existsSync(pubspecPath)) {
      const doc = readYamlDocument(pubspecPath);
      if (doc && isMap(doc.contents) && isSeq(doc.contents.get('workspace', true))) {
        return current;
      }
    }
    const parent = path.dirname(current);
    if (parent === current) return null;
    current = parent;
  }
}

function pubspecDependsOnPetitParser(pubspec: YAMLMap | null): boolean {
  if (!pubspec) return false;
  const deps = pubspec.get('dependencies', true);
  const devDeps = pubspec.get('dev_dependencies', true);
  return (
    (isMap(deps) && deps.has('petitparser')) ||
    (isMap(devDeps) && devDeps.has('petitparser'))
  );
}

function readYamlDocument(filePath: string): Document | null {
  if (!fs.existsSync(filePath)) return null;
  try {
    return parseDocument(fs.readFileSync(filePath, 'utf8'));
  } catch {
    return null;
  }
}

/**
 * Strips `//` and block comments plus trailing commas outside string literals
 * so `.vscode/extensions.json` JSONC files can be safely parsed and updated.
 */
function parseJsoncObject(content: string | null | undefined): Record<string, unknown> {
  if (!content || content.trim().length === 0) return {};
  let stripped = '';
  let inString = false;
  let escaped = false;
  let i = 0;

  while (i < content.length) {
    const ch = content[i];
    const next = content[i + 1];

    if (inString) {
      stripped += ch;
      if (escaped) {
        escaped = false;
      } else if (ch === '\\') {
        escaped = true;
      } else if (ch === '"') {
        inString = false;
      }
      i++;
      continue;
    }

    if (ch === '"') {
      inString = true;
      stripped += ch;
      i++;
      continue;
    }
    if (ch === '/' && next === '/') {
      i += 2;
      while (i < content.length && content[i] !== '\n') i++;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < content.length && !(content[i] === '*' && content[i + 1] === '/')) {
        i++;
      }
      i += 2;
      continue;
    }
    stripped += ch;
    i++;
  }

  // Remove trailing commas before `]` or `}` outside string literals.
  let withoutTrailingCommas = '';
  inString = false;
  escaped = false;
  for (let j = 0; j < stripped.length; j++) {
    const ch = stripped[j];
    if (inString) {
      withoutTrailingCommas += ch;
      if (escaped) {
        escaped = false;
      } else if (ch === '\\') {
        escaped = true;
      } else if (ch === '"') {
        inString = false;
      }
      continue;
    }
    if (ch === '"') {
      inString = true;
      withoutTrailingCommas += ch;
      continue;
    }
    if (ch === ',') {
      let k = j + 1;
      while (k < stripped.length && /\s/.test(stripped[k])) k++;
      if (stripped[k] === '}' || stripped[k] === ']') {
        continue;
      }
    }
    withoutTrailingCommas += ch;
  }
  try {
    const parsed = JSON.parse(withoutTrailingCommas);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : {};
  } catch {
    return {};
  }
}
