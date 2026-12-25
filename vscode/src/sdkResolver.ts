import { execFile } from 'node:child_process';
import * as crypto from 'node:crypto';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { promisify } from 'node:util';
import { isMap, parseDocument, stringify } from 'yaml';

import { compareSemver, parseDartVersion } from './onboardingCore';

const execFileAsync = promisify(execFile);
const inFlightCompiles = new Map<string, Promise<void>>();
const inFlightEnvSetups = new Map<string, Promise<string>>();

/** Minimum Dart SDK version required to run `petitparser_tools`. */
export const MIN_DART_SDK_VERSION: readonly [number, number, number] = [
  3, 14, 0,
];

export class BundledServerResolutionError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'BundledServerResolutionError';
  }
}

export class DartSdkVersionError extends BundledServerResolutionError {
  constructor(message: string) {
    super(message);
    this.name = 'DartSdkVersionError';
  }
}

/**
 * Verifies that `dartSdk.version` (when parsed) meets `minVersion`.
 *
 * Throws [DartSdkVersionError] with an actionable message if the detected SDK
 * is older than `minVersion`.
 */
export function checkMinimumDartSdk(
  dartSdk: DartSdkInfo,
  minVersion: readonly [number, number, number] = MIN_DART_SDK_VERSION,
): void {
  if (dartSdk.version !== null && compareSemver(dartSdk.version, minVersion) < 0) {
    throw new DartSdkVersionError(
      `PetitParser Tools requires Dart SDK ${minVersion.join('.')} or newer ` +
        `(found ${dartSdk.version.join('.')} at ${dartSdk.executable}). ` +
        `Update your Dart or Flutter SDK, or configure 'petitparser.server.dartExecutable'.`,
    );
  }
}

export interface DartSdkInfo {
  executable: string;
  versionRaw: string;
  version: readonly [number, number, number] | null;
  source: 'setting' | 'dart-code' | 'dart-setting' | 'path';
}

export interface ServerLaunchSpec {
  command: string;
  args: string[];
  cwd?: string;
  usedSnapshot: boolean;
  snapshotPath?: string;
  description: string;
}

export interface ServerLocation {
  kind: 'package' | 'global';
  packageDir?: string;
}

export interface DartResolutionHints {
  configuredDartExecutable?: string;
  dartCodeSdkPath?: string;
  dartSdkSettingPath?: string;
  flutterSdkSettingPath?: string;
}

/**
 * Resolves the Dart executable in priority order:
 * 1. Explicit `petitparser.server.dartExecutable` setting
 * 2. `Dart-Code` extension `exports.sdks.dart`
 * 3. `dart.sdkPath` or `dart.flutterSdkPath` settings
 * 4. `dart` on `PATH`
 */
export async function resolveDartSdk(
  hints: DartResolutionHints,
): Promise<DartSdkInfo> {
  const exeName = process.platform === 'win32' ? 'dart.exe' : 'dart';
  const candidates: Array<{ executable: string; source: DartSdkInfo['source'] }> = [];

  if (hints.configuredDartExecutable?.trim()) {
    candidates.push({
      executable: hints.configuredDartExecutable.trim(),
      source: 'setting',
    });
  }

  if (hints.dartCodeSdkPath?.trim()) {
    const sdkPath = hints.dartCodeSdkPath.trim();
    const candidate = sdkPath.endsWith(exeName)
      ? sdkPath
      : path.join(sdkPath, 'bin', exeName);
    candidates.push({ executable: candidate, source: 'dart-code' });
  }

  if (hints.dartSdkSettingPath?.trim()) {
    candidates.push({
      executable: path.join(hints.dartSdkSettingPath.trim(), 'bin', exeName),
      source: 'dart-setting',
    });
  }

  if (hints.flutterSdkSettingPath?.trim()) {
    candidates.push({
      executable: path.join(
        hints.flutterSdkSettingPath.trim(),
        'bin',
        'cache',
        'dart-sdk',
        'bin',
        exeName,
      ),
      source: 'dart-setting',
    });
  }

  candidates.push({ executable: exeName, source: 'path' });

  let lastError: unknown;
  for (const candidate of candidates) {
    try {
      const { stdout, stderr } = await execFileAsync(candidate.executable, [
        '--version',
      ], { timeout: 5000 });
      const raw = `${stdout}\n${stderr}`.trim();
      return {
        executable: candidate.executable,
        versionRaw: raw,
        version: parseDartVersion(raw),
        source: candidate.source,
      };
    } catch (err) {
      lastError = err;
    }
  }

  throw new Error(
    `Could not locate a working Dart SDK executable. Configure 'petitparser.server.dartExecutable' or install Dart-Code. (${String(lastError)})`,
  );
}

/**
 * Locates the `petitparser_tools` Dart package directory containing
 * `bin/petitparser_ide_server.dart` and `bin/petitparser_mcp_server.dart`:
 * 1. Explicit `petitparser.server.packagePath` setting
 * 2. Parent repository checkout (`<extensionPath>/..`)
 * 3. Bundled copy inside the extension (`<extensionPath>/server/petitparser_tools`)
 * 4. Any open workspace folder containing `bin/petitparser_ide_server.dart`
 * 5. Fallback to `dart pub global run petitparser_tools:...`
 */
export function resolveServerLocation(options: {
  configuredPackagePath?: string;
  extensionPath: string;
  workspaceFolders?: readonly string[];
}): ServerLocation {
  const candidates: string[] = [];
  if (options.configuredPackagePath?.trim()) {
    candidates.push(path.resolve(options.configuredPackagePath.trim()));
  }
  candidates.push(
    path.resolve(options.extensionPath, '..'),
    path.resolve(options.extensionPath, 'server', 'petitparser_tools'),
  );
  for (const folder of options.workspaceFolders ?? []) {
    candidates.push(path.resolve(folder));
  }

  for (const candidate of candidates) {
    const entry = path.join(candidate, 'bin', 'petitparser_ide_server.dart');
    const pubspec = path.join(candidate, 'pubspec.yaml');
    if (fs.existsSync(entry) && fs.existsSync(pubspec)) {
      return { kind: 'package', packageDir: candidate };
    }
  }

  return { kind: 'global' };
}

/**
 * Computes a fast deterministic fingerprint of `petitparser_tools` (`bin/`,
 * `lib/`, and `pubspec.yaml`) so cached snapshots automatically rebuild if Dart
 * server sources change.
 */
export function computePackageFingerprint(packageDir: string): string {
  const hash = crypto.createHash('sha256');
  const files: string[] = [];

  const pubspecPath = path.join(packageDir, 'pubspec.yaml');
  if (fs.existsSync(pubspecPath)) {
    files.push(pubspecPath);
  }
  const overridesPath = path.join(packageDir, 'pubspec_overrides.yaml');
  if (fs.existsSync(overridesPath)) {
    files.push(overridesPath);
  }

  const collect = (dir: string): void => {
    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name === '.dart_tool' || entry.name === 'test' || entry.name === 'build') {
          continue;
        }
        collect(full);
      } else if (entry.isFile() && entry.name.endsWith('.dart')) {
        files.push(full);
      }
    }
  };

  for (const subDir of ['bin', 'lib']) {
    const fullSubDir = path.join(packageDir, subDir);
    if (fs.existsSync(fullSubDir)) {
      collect(fullSubDir);
    }
  }
  files.sort();

  for (const file of files) {
    try {
      const stat = fs.statSync(file);
      hash.update(`${file}:${stat.size}:${Math.floor(stat.mtimeMs)}\n`);
    } catch {
      // Ignore transient stat failures.
    }
  }
  return hash.digest('hex').slice(0, 12);
}

/**
 * Builds the process launch specification for either `petitparser_ide_server`
 * or `petitparser_mcp_server`, compiling and caching a Dart kernel snapshot
 * (`.dill`) in `globalStorageDir/snapshots/<key>/` when enabled and pruning
 * stale snapshots on extension or Dart SDK upgrades.
 */
export async function buildServerLaunchSpec(options: {
  binaryName: 'petitparser_ide_server' | 'petitparser_mcp_server';
  extraArgs: string[];
  dartSdk: DartSdkInfo;
  serverLocation: ServerLocation;
  extensionVersion: string;
  globalStorageDir: string;
  useCachedSnapshot: boolean;
  allowCompile?: boolean;
  log?: (message: string) => void;
  onProgress?: (message: string) => void;
}): Promise<ServerLaunchSpec> {
  const {
    binaryName,
    extraArgs,
    dartSdk,
    serverLocation,
    extensionVersion,
    globalStorageDir,
    useCachedSnapshot,
    allowCompile = true,
    log,
    onProgress,
  } = options;

  const packageMinSdk =
    serverLocation.kind === 'package' && serverLocation.packageDir
      ? parseDartVersion(readSdkConstraint(serverLocation.packageDir) ?? '')
      : null;
  checkMinimumDartSdk(dartSdk, packageMinSdk ?? MIN_DART_SDK_VERSION);

  if (serverLocation.kind === 'global' || !serverLocation.packageDir) {
    return {
      command: dartSdk.executable,
      args: [
        'pub',
        'global',
        'run',
        `petitparser_tools:${binaryName}`,
        ...extraArgs,
      ],
      usedSnapshot: false,
      description: `dart pub global run petitparser_tools:${binaryName}`,
    };
  }

  const packageDir = serverLocation.packageDir;
  const entryScript = path.join(packageDir, 'bin', `${binaryName}.dart`);
  const sdkTag = dartSdk.version ? dartSdk.version.join('.') : 'unknown-sdk';
  const fingerprint = computePackageFingerprint(packageDir);
  const cacheKey = sanitizeCacheKey(
    `v${extensionVersion}-dart${sdkTag}-${fingerprint}`,
  );

  // If `packageDir` lives inside a read-only VSIX bundle without a resolved
  // `.dart_tool/package_config.json`, materialize a writable package resolution
  // directory inside `globalStorageDir/server-env/<cacheKey>/`.
  const hasLocalPackageConfig =
    findExistingPackageConfigForPackage(packageDir, 'petitparser_tools') !==
    null;
  let explicitPackagesPath: string | undefined;
  let packagesAttempted = false;
  let packagesError: unknown;
  const resolvePackagesIfNeeded = async (): Promise<string | undefined> => {
    if (hasLocalPackageConfig || !globalStorageDir) return undefined;
    if (packagesAttempted) {
      if (packagesError !== undefined) throw packagesError;
      return explicitPackagesPath;
    }
    packagesAttempted = true;
    try {
      explicitPackagesPath = await ensureBundledServerPackageConfig({
        packageDir,
        dartSdk,
        globalStorageDir,
        cacheKey,
        log,
        onProgress,
      });
      return explicitPackagesPath;
    } catch (err) {
      packagesError = err;
      throw err;
    }
  };

  if (useCachedSnapshot && globalStorageDir) {
    const snapshotsRoot = path.join(globalStorageDir, 'snapshots');
    const cacheDir = path.join(snapshotsRoot, cacheKey);
    const snapshotPath = path.join(cacheDir, `${binaryName}.dill`);

    if (fs.existsSync(snapshotPath)) {
      return {
        command: dartSdk.executable,
        args: [snapshotPath, ...extraArgs],
        cwd: packageDir,
        usedSnapshot: true,
        snapshotPath,
        description: `cached snapshot (${cacheKey}/${binaryName}.dill)`,
      };
    }

    if (allowCompile) {
      try {
        let compilePromise = inFlightCompiles.get(snapshotPath);
        if (!compilePromise) {
          compilePromise = (async () => {
            const packagesFile = await resolvePackagesIfNeeded();
            fs.mkdirSync(cacheDir, { recursive: true });
            const tmpSnapshot = `${snapshotPath}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
            log?.(
              `Compiling cached Dart kernel snapshot for ${binaryName} (${cacheKey})...`,
            );
            onProgress?.(
              'Compiling PetitParser Tools server snapshot (first run)...',
            );
            const compileArgs = [
              'compile',
              'kernel',
              ...(packagesFile ? [`--packages=${packagesFile}`] : []),
              entryScript,
              '-o',
              tmpSnapshot,
            ];
            try {
              await execFileAsync(dartSdk.executable, compileArgs, {
                cwd: packagesFile ? path.dirname(path.dirname(packagesFile)) : packageDir,
                timeout: 120000,
              });
              fs.renameSync(tmpSnapshot, snapshotPath);
              pruneStaleSnapshots(snapshotsRoot, cacheKey, log);
            } catch (err) {
              fs.rmSync(tmpSnapshot, { force: true });
              throw err;
            }
          })().finally(() => {
            inFlightCompiles.delete(snapshotPath);
          });
          inFlightCompiles.set(snapshotPath, compilePromise);
        }
        await compilePromise;
        return {
          command: dartSdk.executable,
          args: [snapshotPath, ...extraArgs],
          cwd: packageDir,
          usedSnapshot: true,
          snapshotPath,
          description: `compiled snapshot (${cacheKey}/${binaryName}.dill)`,
        };
      } catch (err) {
        if (err instanceof BundledServerResolutionError) {
          throw err;
        }
        log?.(
          `Cached snapshot compilation failed for ${binaryName}; falling back to 'dart run': ${String(err)}`,
        );
      }
    }
  }

  let runPackagesFile: string | undefined;
  if (!hasLocalPackageConfig && globalStorageDir) {
    if (allowCompile) {
      runPackagesFile = await resolvePackagesIfNeeded();
    } else {
      // Reuse an already-materialized server-env package_config.json without
      // triggering `dart pub get` during lazy MCP definition listing.
      const cachedEnvConfig = path.join(
        globalStorageDir,
        'server-env',
        cacheKey,
        '.dart_tool',
        'package_config.json',
      );
      if (fs.existsSync(cachedEnvConfig)) {
        runPackagesFile = cachedEnvConfig;
      }
    }
  }

  if (runPackagesFile) {
    // Invoke the Dart VM directly with `--packages=...` (NOT `dart run`, which
    // runs `pub ensurePubspecResolved` and attempts to write `pubspec.lock`
    // into the read-only extension bundle directory).
    return {
      command: dartSdk.executable,
      args: [`--packages=${runPackagesFile}`, entryScript, ...extraArgs],
      cwd: path.dirname(path.dirname(runPackagesFile)),
      usedSnapshot: false,
      description: `dart --packages bin/${binaryName}.dart`,
    };
  }

  return {
    command: dartSdk.executable,
    args: ['run', entryScript, ...extraArgs],
    cwd: packageDir,
    usedSnapshot: false,
    description: `dart run bin/${binaryName}.dart`,
  };
}

/**
 * Walks upward from `packageDir` checking whether a `.dart_tool/package_config.json`
 * already resolves `packageName` (true inside a local monorepo checkout, false
 * inside an installed universal VSIX).
 */
export function findExistingPackageConfigForPackage(
  packageDir: string,
  packageName: string,
): string | null {
  let current = path.resolve(packageDir);
  while (true) {
    const candidate = path.join(current, '.dart_tool', 'package_config.json');
    if (fs.existsSync(candidate)) {
      try {
        const parsed = JSON.parse(fs.readFileSync(candidate, 'utf8')) as {
          packages?: Array<{ name?: string }>;
        };
        if (parsed.packages?.some((pkg) => pkg.name === packageName)) {
          return candidate;
        }
      } catch {
        // Ignore malformed package_config.json and continue walking up.
      }
    }
    const parent = path.dirname(current);
    if (parent === current) return null;
    current = parent;
  }
}

/**
 * Prepares a writable pub resolution directory under
 * `<globalStorageDir>/server-env/<cacheKey>/` pointing at the read-only bundled
 * `petitparser_tools` package, runs `dart pub get --no-precompile`, and
 * returns the resulting `.dart_tool/package_config.json` path.
 */
async function ensureBundledServerPackageConfig(options: {
  packageDir: string;
  dartSdk: DartSdkInfo;
  globalStorageDir: string;
  cacheKey: string;
  log?: (message: string) => void;
  onProgress?: (message: string) => void;
}): Promise<string> {
  const envDir = path.join(options.globalStorageDir, 'server-env', options.cacheKey);
  const packageConfigPath = path.join(envDir, '.dart_tool', 'package_config.json');
  if (fs.existsSync(packageConfigPath)) {
    return packageConfigPath;
  }

  const existingPromise = inFlightEnvSetups.get(packageConfigPath);
  if (existingPromise) {
    return existingPromise;
  }

  const setupPromise = (async () => {
    fs.mkdirSync(envDir, { recursive: true });
    const normalizedPkgPath = path.resolve(options.packageDir).replace(/\\/g, '/');
    const sdkConstraint = readSdkConstraint(options.packageDir) ?? '^3.14.0';
    const overridesYaml = readDependencyOverridesYaml(options.packageDir);
    const syntheticPubspec = [
      'name: petitparser_tools_runtime_env',
      'publish_to: none',
      'environment:',
      `  sdk: ${JSON.stringify(sdkConstraint)}`,
      'dependencies:',
      '  petitparser_tools:',
      `    path: ${JSON.stringify(normalizedPkgPath)}`,
      ...(overridesYaml ? [overridesYaml] : []),
      '',
    ].join('\n');
    fs.writeFileSync(path.join(envDir, 'pubspec.yaml'), syntheticPubspec, 'utf8');

    options.log?.(
      `Resolving bundled petitparser_tools dependencies in ${envDir}...`,
    );
    options.onProgress?.(
      'Resolving PetitParser Tools server dependencies (first run)...',
    );
    try {
      await execFileAsync(
        options.dartSdk.executable,
        ['pub', 'get', '--no-precompile'],
        { cwd: envDir, timeout: 120000 },
      );
    } catch (err) {
      throw new BundledServerResolutionError(
        `Failed to resolve bundled petitparser_tools dependencies in globalStorageUri ` +
          `(ensure network access or a populated Dart pub cache, and Dart SDK >= 3.14): ${String(err)}`,
      );
    }

    if (!fs.existsSync(packageConfigPath)) {
      throw new BundledServerResolutionError(
        `dart pub get completed without creating ${packageConfigPath}.`,
      );
    }
    pruneStaleSnapshots(
      path.join(options.globalStorageDir, 'server-env'),
      options.cacheKey,
      options.log,
    );
    return packageConfigPath;
  })().finally(() => {
    inFlightEnvSetups.delete(packageConfigPath);
  });

  inFlightEnvSetups.set(packageConfigPath, setupPromise);
  return setupPromise;
}

function readSdkConstraint(packageDir: string): string | null {
  try {
    const pubspec = fs.readFileSync(path.join(packageDir, 'pubspec.yaml'), 'utf8');
    const match = pubspec.match(/^\s*sdk:\s*['"]?([^'"\n#]+)['"]?/m);
    return match ? match[1].trim() : null;
  } catch {
    return null;
  }
}

function readDependencyOverridesYaml(packageDir: string): string | null {
  const merged: Record<string, unknown> = {};
  for (const fileName of ['pubspec.yaml', 'pubspec_overrides.yaml']) {
    const filePath = path.join(packageDir, fileName);
    if (!fs.existsSync(filePath)) continue;
    try {
      const raw = fs.readFileSync(filePath, 'utf8');
      const doc = parseDocument(raw);
      if (!isMap(doc.contents) || !doc.contents.has('dependency_overrides')) {
        continue;
      }
      const parsed = doc.toJS() as Record<string, unknown>;
      const rawOverrides = parsed['dependency_overrides'];
      if (
        !rawOverrides ||
        typeof rawOverrides !== 'object' ||
        Array.isArray(rawOverrides)
      ) {
        continue;
      }
      const overrides = rawOverrides as Record<string, unknown>;
      for (const key of Object.keys(overrides)) {
        const value = overrides[key];
        if (value && typeof value === 'object' && !Array.isArray(value)) {
          const entry = { ...(value as Record<string, unknown>) };
          if (
            typeof entry['path'] === 'string' &&
            !path.isAbsolute(entry['path'])
          ) {
            entry['path'] = path
              .resolve(packageDir, entry['path'])
              .replace(/\\/g, '/');
          }
          merged[key] = entry;
        } else {
          merged[key] = value;
        }
      }
    } catch {
      // Ignore unreadable or malformed optional override files.
    }
  }
  if (Object.keys(merged).length === 0) return null;
  return stringify({ dependency_overrides: merged }).trimEnd();
}

/**
 * Deletes stale snapshot cache directories that do not match `keepCacheKey`.
 */
export function pruneStaleSnapshots(
  snapshotsRoot: string,
  keepCacheKey: string,
  log?: (message: string) => void,
): void {
  if (!fs.existsSync(snapshotsRoot)) return;
  let entries: fs.Dirent[];
  try {
    entries = fs.readdirSync(snapshotsRoot, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    if (!entry.isDirectory() || entry.name === keepCacheKey) continue;
    const staleDir = path.join(snapshotsRoot, entry.name);
    try {
      fs.rmSync(staleDir, { recursive: true, force: true });
      log?.(`Pruned stale snapshot cache: ${entry.name}`);
    } catch {
      // Best-effort cleanup.
    }
  }
}

function sanitizeCacheKey(raw: string): string {
  return raw.replace(/[^a-zA-Z0-9._-]/g, '_');
}
