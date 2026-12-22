import {
  PlaygroundDebugStepOutcome,
  PlaygroundDebugStepPhase,
  PrepareDebugHarnessResult,
} from './types';

export const DEFAULT_MAX_DEBUG_STEPS = 20000;
export const MAX_ALLOWED_DEBUG_STEPS = 200000;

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
 * Clamps the configured `petitparser.playground.maxDebugSteps` setting to a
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

export interface DebugStepDecorationSummary {
  stepIndex: number;
  totalSteps: number;
  label: string;
  phase: PlaygroundDebugStepPhase;
  outcome: PlaygroundDebugStepOutcome;
  startPosition: number;
  endPosition: number;
  position: number;
  failureMessage?: string;
  valuePreview?: string;
}

/**
 * Formats a concise inline editor annotation shown next to the highlighted
 * `.dart` span while stepping in the Level 1 time-travel debugger.
 */
export function formatDebugStepAnnotation(
  summary: DebugStepDecorationSummary,
): string {
  const stepNum = summary.stepIndex + 1;
  const total = Math.max(stepNum, summary.totalSteps);
  if (summary.phase === 'enter') {
    return ` ← Step ${stepNum}/${total}: ENTER ${summary.label} @ ${summary.position}`;
  }
  if (summary.outcome === 'success') {
    const preview = summary.valuePreview
      ? ` => ${clipInline(summary.valuePreview, 36)}`
      : '';
    return ` ← Step ${stepNum}/${total}: OK ${summary.label} [${summary.startPosition}..${summary.endPosition}]${preview}`;
  }
  if (summary.outcome === 'aborted') {
    return ` ← Step ${stepNum}/${total}: ABORT ${summary.label} @ ${summary.position}`;
  }
  const msg = summary.failureMessage
    ? `: ${clipInline(summary.failureMessage, 40)}`
    : '';
  return ` ← Step ${stepNum}/${total}: FAIL ${summary.label} @ ${summary.position}${msg}`;
}

function clipInline(text: string, maxChars: number): string {
  const oneLine = text.replace(/\s+/g, ' ').trim();
  if (oneLine.length <= maxChars) return oneLine;
  return `${oneLine.slice(0, Math.max(1, maxChars - 1))}…`;
}
