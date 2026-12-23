import type { RuleSetsFoundResult, SpanPayload } from './types';

export const INSPECTOR_GROUP_IDS = {
  first: 'inspector:first',
  follow: 'inspector:follow',
  incoming: 'inspector:incoming',
  outgoing: 'inspector:outgoing',
  parametrizedCallSites: 'inspector:parametrized-callsites',
} as const;

export interface InspectorPropertySpec {
  label: string;
  value: string;
  icon: string;
  tooltip?: string;
  span?: SpanPayload;
}

/**
 * Builds the top-level Parser Inspector property rows in canonical one-word
 * order: Name, Type, Nullable, Recursion, Reachable, Fidelity.
 */
export function buildInspectorProperties(
  res: RuleSetsFoundResult,
): InspectorPropertySpec[] {
  return [
    {
      label: 'Name',
      value: `${res.grammarName}.${res.ruleName}()`,
      icon: 'symbol-method',
      span: res.definitionSpan,
    },
    {
      label: 'Type',
      value: res.returnType ?? 'Parser<dynamic>',
      icon: 'symbol-type-parameter',
    },
    {
      label: 'Nullable',
      value: res.isNullable ? 'Yes (ε)' : 'No',
      icon: res.isNullable ? 'warning' : 'pass',
    },
    {
      label: 'Recursion',
      value: res.isLeftRecursive
        ? `Left-recursive (${res.leftRecursionCycle.join(' → ')})`
        : res.isCyclic
          ? 'Cyclic (↻)'
          : 'Acyclic',
      icon: res.isLeftRecursive ? 'error' : res.isCyclic ? 'sync' : 'pass',
    },
    {
      label: 'Reachable',
      value: res.isReachableFromStart ? 'Yes' : 'No (unreachable)',
      icon: res.isReachableFromStart ? 'pass' : 'circle-slash',
      tooltip: 'Reachable from start()',
    },
    {
      label: 'Fidelity',
      value: res.hasOpaque
        ? 'Contains OpaqueParser (conservative)'
        : 'Complete static model',
      icon: res.hasOpaque ? 'beaker' : 'verified',
    },
  ];
}

/**
 * Pure expand/collapse tracker for Parser Inspector groups so expansion state
 * persists across parser switches, refreshes, edits, and temporary clears.
 */
export class InspectorExpansionState {
  private readonly state = new Map<string, boolean>();

  setExpanded(groupId: string, expanded: boolean): void {
    this.state.set(groupId, expanded);
  }

  isExpanded(groupId: string, defaultExpanded = false): boolean {
    return this.state.get(groupId) ?? defaultExpanded;
  }
}
