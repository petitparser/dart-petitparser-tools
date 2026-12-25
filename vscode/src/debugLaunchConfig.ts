import { PrepareDebugHarnessResult } from './types';

export const DEFAULT_MAX_DEBUG_STEPS = 100000;
export const MAX_ALLOWED_DEBUG_STEPS = 500000;

/**
 * Pure VS Code `dart` debug configuration payload targeting an ephemeral
 * `.dart_tool/petitparser_ide/debug_<hash>.dart` harness.
 */
export interface DartDebugLaunchConfig {
  type: 'dart';
  name: string;
  request: 'launch';
  program: string;
  cwd: string;
  console: 'debugConsole';
  petitparserHarnessPath: string;
}

/**
 * Clamps the configured `petitparser.run.maxDebugSteps` setting to a
 * safe non-negative integer bounded by [0, MAX_ALLOWED_DEBUG_STEPS].
 */
export function clampMaxDebugSteps(raw: unknown): number {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) {
    return DEFAULT_MAX_DEBUG_STEPS;
  }
  const rounded = Math.floor(raw);
  if (rounded <= 0) return 0;
  return Math.min(MAX_ALLOWED_DEBUG_STEPS, rounded);
}

/**
 * Builds a native `Dart-Code` launch configuration targeting the generated
 * debug harness script from `petitparser/prepareDebugHarness`.
 */
export function buildDartDebugLaunchConfiguration(
  prepared: PrepareDebugHarnessResult,
): DartDebugLaunchConfig {
  if (!prepared.eligible || !prepared.scriptPath || !prepared.workingDirectory) {
    throw new Error(
      prepared.eligibility?.message ??
        'Cannot build Dart debug launch configuration for an ineligible target.',
    );
  }
  return {
    type: 'dart',
    name: `PetitParser Debug: ${prepared.targetLabel}`,
    request: 'launch',
    program: prepared.scriptPath,
    cwd: prepared.workingDirectory,
    console: 'debugConsole',
    petitparserHarnessPath: prepared.scriptPath,
  };
}
