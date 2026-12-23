import { InspectGrammarResult, ParserTarget } from './types';

export interface RailroadPanelState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  pinned: boolean;
}

/**
 * Pure state transition when opening Railroad for a target. The Railroad panel
 * always renders the full grammar (or whole file for file/standalone targets)
 * and uses `ruleName` / `parserName` solely to highlight and scroll to the
 * active section.
 */
export function resolveRailroadOpenState(
  prev: RailroadPanelState,
  target: ParserTarget,
): RailroadPanelState {
  if (target.parserName) {
    return {
      ...prev,
      filePath: target.filePath,
      grammarName: undefined,
      ruleName: undefined,
      parserName: target.parserName,
    };
  }
  if (target.ruleName) {
    return {
      ...prev,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: undefined,
    };
  }
  if (target.grammarName) {
    return {
      ...prev,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: undefined,
      parserName: undefined,
    };
  }
  return {
    ...prev,
    filePath: target.filePath,
    grammarName: undefined,
    ruleName: undefined,
    parserName: undefined,
  };
}

/**
 * Reconciles Railroad panel state against the latest inspected file snapshot,
 * preserving grammar-wide and file-wide full diagram views.
 */
export function reconcileRailroadState(
  state: RailroadPanelState,
  inspect: InspectGrammarResult,
): RailroadPanelState {
  if (state.grammarName) {
    const grammar = inspect.grammars.find(
      (g) => g.name === state.grammarName,
    );
    if (!grammar) {
      return {
        ...state,
        grammarName: undefined,
        ruleName: undefined,
        parserName: undefined,
      };
    }
    const hasRule =
      state.ruleName !== undefined &&
      grammar.rules.some((r) => r.name === state.ruleName);
    return {
      ...state,
      ruleName: hasRule ? state.ruleName : undefined,
      parserName: undefined,
    };
  }

  const hasStandalone =
    state.parserName !== undefined &&
    inspect.standaloneParsers.some(
      (s) =>
        s.name === state.parserName ||
        (s.enclosingName &&
          `${s.enclosingName}.${s.name}` === state.parserName),
    );
  const hasRule =
    state.ruleName !== undefined &&
    inspect.grammars.some((g) =>
      g.rules.some((r) => r.name === state.ruleName),
    );
  return {
    ...state,
    grammarName: undefined,
    ruleName: hasRule ? state.ruleName : undefined,
    parserName: hasStandalone ? state.parserName : undefined,
  };
}
