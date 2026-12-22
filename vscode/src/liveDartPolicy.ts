export interface LiveDartAccessCheck {
  isWorkspaceTrusted: boolean;
  settingAllowLiveDart: boolean;
  sessionApproved: boolean;
}

export type LiveDartAccessDecision =
  | { status: 'allowed' }
  | { status: 'blocked_untrusted'; message: string }
  | { status: 'needs_opt_in'; message: string };

/**
 * Pure security policy enforcing the two-layer gate required for Live Dart Mode:
 * 1. VS Code Workspace Trust (`vscode.workspace.isTrusted === true`)
 * 2. Explicit user opt-in (`petitparser.playground.allowLiveDart` or explicit
 *    per-session approval after clicking the Live Dart toggle).
 */
export function evaluateLiveDartAccess(
  check: LiveDartAccessCheck,
): LiveDartAccessDecision {
  if (!check.isWorkspaceTrusted) {
    return {
      status: 'blocked_untrusted',
      message:
        'Live Dart Mode requires a trusted workspace because it compiles and executes your project Dart code. Trust this workspace or continue in safe Static Mode.',
    };
  }
  if (!check.settingAllowLiveDart && !check.sessionApproved) {
    return {
      status: 'needs_opt_in',
      message:
        'Live Dart Mode compiles and executes your project Dart parser inside a warm runner under .dart_tool/petitparser_ide/. Enable Live Dart Mode?',
    };
  }
  return { status: 'allowed' };
}

const FACTORY_CONFIGURABLE_REASONS = new Set<string>([
  'abstract_class',
  'generic_class',
  'non_zero_arg_constructor',
  'mixin',
  'private_class',
  'private_parser',
  'parameterized_function',
  'inline_parser',
]);

/**
 * Returns true when configuring a custom factory expression in
 * `petitparser.liveDart.factories` can resolve an ineligibility reason.
 */
export function canConfigureFactoryForReason(reasonKind?: string): boolean {
  return Boolean(reasonKind && FACTORY_CONFIGURABLE_REASONS.has(reasonKind));
}

/**
 * Normalizes a `petitparser.liveDart.factories` setting object to a clean
 * string-to-string map, ignoring non-string or blank values.
 */
export function sanitizeLiveDartFactories(
  raw: unknown,
): Record<string, string> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {};
  }
  const clean: Record<string, string> = {};
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    const trimmedKey = key.trim();
    if (trimmedKey && typeof value === 'string' && value.trim()) {
      clean[trimmedKey] = value.trim();
    }
  }
  return clean;
}
