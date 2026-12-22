import { execFile } from 'node:child_process';
import * as crypto from 'node:crypto';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { promisify } from 'node:util';

import { parseDartVersion } from './onboardingCore';

const execFileAsync = promisify(execFile);
const inFlightCompiles = new Map<string, Promise<void>>();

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
 * Locates the `petitparser_ide_server` Dart package directory:
 * 1. Explicit `petitparser.server.packagePath` setting
 * 2. Sibling monorepo checkout (`<extensionPath>/../packages/petitparser_ide_server`)
 * 3. Bundled copy inside the extension (`<extensionPath>/server/petitparser_ide_server`)
 * 4. Any open workspace folder containing `packages/petitparser_ide_server`
 * 5. Fallback to `dart pub global run petitparser_ide_server:...`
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
    path.resolve(options.extensionPath, '..', 'packages', 'petitparser_ide_server'),
    path.resolve(options.extensionPath, 'server', 'petitparser_ide_server'),
  );
  for (const folder of options.workspaceFolders ?? []) {
    candidates.push(
      path.resolve(folder, 'packages', 'petitparser_ide_server'),
      path.resolve(folder),
    );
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
 * Computes a fast deterministic fingerprint of `petitparser_ide_server`
 * (and sibling workspace packages when running inside a monorepo checkout) so
 * cached snapshots automatically rebuild if Dart server sources change.
 */
export function computePackageFingerprint(packageDir: string): string {
  const hash = crypto.createHash('sha256');
  const roots = [packageDir];
  const siblingStatic = path.resolve(
    packageDir,
    '..',
    'petitparser_static_analysis',
  );
  if (fs.existsSync(siblingStatic)) {
    roots.push(siblingStatic);
  }

  const files: string[] = [];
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
      } else if (
        entry.isFile() &&
        (entry.name.endsWith('.dart') || entry.name === 'pubspec.yaml')
      ) {
        files.push(full);
      }
    }
  };

  for (const root of roots) {
    collect(root);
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
  } = options;

  if (serverLocation.kind === 'global' || !serverLocation.packageDir) {
    return {
      command: dartSdk.executable,
      args: [
        'pub',
        'global',
        'run',
        `petitparser_ide_server:${binaryName}`,
        ...extraArgs,
      ],
      usedSnapshot: false,
      description: `dart pub global run petitparser_ide_server:${binaryName}`,
    };
  }

  const packageDir = serverLocation.packageDir;
  const entryScript = path.join(packageDir, 'bin', `${binaryName}.dart`);

  if (useCachedSnapshot && globalStorageDir) {
    const sdkTag = dartSdk.version ? dartSdk.version.join('.') : 'unknown-sdk';
    const fingerprint = computePackageFingerprint(packageDir);
    const cacheKey = sanitizeCacheKey(
      `v${extensionVersion}-dart${sdkTag}-${fingerprint}`,
    );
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
            fs.mkdirSync(cacheDir, { recursive: true });
            const tmpSnapshot = `${snapshotPath}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
            log?.(
              `Compiling cached Dart kernel snapshot for ${binaryName} (${cacheKey})...`,
            );
            try {
              await execFileAsync(
                dartSdk.executable,
                ['compile', 'kernel', entryScript, '-o', tmpSnapshot],
                { cwd: packageDir, timeout: 60000 },
              );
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
        log?.(
          `Cached snapshot compilation failed for ${binaryName}; falling back to 'dart run': ${String(err)}`,
        );
      }
    }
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
