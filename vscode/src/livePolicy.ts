export interface LiveAccessCheck {
  isWorkspaceTrusted: boolean;
  settingAllowLive: boolean;
  sessionApproved: boolean;
}

export type LiveAccessDecision =
  | { status: 'allowed' }
  | { status: 'blocked_untrusted'; message: string }
  | { status: 'needs_opt_in'; message: string };

/**
 * Pure security policy enforcing the two-layer gate required for Live mode:
 * 1. VS Code Workspace Trust (`vscode.workspace.isTrusted === true`)
 * 2. Explicit user opt-in (`petitparser.run.allowLive` or explicit
 *    per-session approval after clicking the Live toggle).
 */
export function evaluateLiveAccess(
  check: LiveAccessCheck,
): LiveAccessDecision {
  if (!check.isWorkspaceTrusted) {
    return {
      status: 'blocked_untrusted',
      message:
        'Live mode requires a trusted workspace because it compiles and executes your project Dart code. Trust this workspace or continue in safe Static mode.',
    };
  }
  if (!check.settingAllowLive && !check.sessionApproved) {
    return {
      status: 'needs_opt_in',
      message:
        'Live mode compiles and executes your project Dart parser inside a warm runner under .dart_tool/petitparser_ide/. Enable Live mode?',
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
  'parametrized_function',
  'inline_parser',
]);

/**
 * Returns true when configuring a custom factory expression in
 * `petitparser.live.factories` can resolve an ineligibility reason.
 */
export function canConfigureFactoryForReason(reasonKind?: string): boolean {
  return Boolean(reasonKind && FACTORY_CONFIGURABLE_REASONS.has(reasonKind));
}

/**
 * Normalizes a `petitparser.live.factories` setting object to a clean
 * string-to-string map, ignoring non-string or blank values.
 */
export function sanitizeLiveFactories(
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
