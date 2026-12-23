import { collectVisibleStandaloneParsers } from './parsersTreeCore';
import { InspectGrammarResult, ParserTarget } from './types';

export interface RailroadPanelState {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  allRules: boolean;
  pinned: boolean;
}

/**
 * Pure state transition when explicitly opening Railroad for a target:
 * - Standalone parser or single grammar rule opens single-parser mode.
 * - Grammar definition (no `ruleName`) opens all rules in that grammar.
 * - File-only target opens all grammars and standalone parsers in that file.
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
      allRules: false,
    };
  }
  if (target.ruleName) {
    return {
      ...prev,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: target.ruleName,
      parserName: undefined,
      allRules: false,
    };
  }
  if (target.grammarName) {
    return {
      ...prev,
      filePath: target.filePath,
      grammarName: target.grammarName,
      ruleName: undefined,
      parserName: undefined,
      allRules: true,
    };
  }
  return {
    ...prev,
    filePath: target.filePath,
    grammarName: undefined,
    ruleName: undefined,
    parserName: undefined,
    allRules: true,
  };
}

/**
 * Reconciles desired Railroad panel state against the latest inspected file
 * snapshot without collapsing file-wide or grammar-wide `allRules` views to a
 * single rule.
 */
export function reconcileRailroadState(
  state: RailroadPanelState,
  inspect: InspectGrammarResult,
): RailroadPanelState {
  if (state.allRules) {
    if (!state.grammarName && !state.parserName) {
      return state;
    }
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
    return {
      ...state,
      grammarName: undefined,
      ruleName: undefined,
      parserName: undefined,
    };
  }

  if (state.parserName) {
    const exists = inspect.standaloneParsers.some(
      (s) =>
        s.name === state.parserName ||
        (s.enclosingName &&
          `${s.enclosingName}.${s.name}` === state.parserName),
    );
    if (exists) return state;
  }

  if (inspect.grammars.length > 0) {
    const grammar =
      inspect.grammars.find((g) => g.name === state.grammarName) ??
      inspect.grammars.find((g) => !g.isMixin && g.startRule) ??
      inspect.grammars[0];
    const hasRule =
      state.ruleName !== undefined &&
      grammar.rules.some((r) => r.name === state.ruleName);
    return {
      ...state,
      grammarName: grammar.name,
      ruleName: hasRule
        ? state.ruleName
        : (grammar.startRule ?? grammar.rules[0]?.name),
      parserName: undefined,
    };
  }

  if (inspect.standaloneParsers.length > 0) {
    const first = inspect.standaloneParsers[0];
    return {
      ...state,
      grammarName: undefined,
      ruleName: undefined,
      parserName: first.enclosingName
        ? `${first.enclosingName}.${first.name}`
        : first.name,
    };
  }

  return {
    ...state,
    grammarName: undefined,
    ruleName: undefined,
    parserName: undefined,
  };
}

/**
 * Returns whether the Railroad "Show all parsers" toggle should be enabled for
 * the current panel state and inspected file snapshot.
 */
export function canShowAllRailroadParsers(
  state: RailroadPanelState,
  inspect: InspectGrammarResult | null,
): boolean {
  if (state.allRules) return true;
  if (!inspect) return !state.parserName;
  return (
    inspect.grammars.length > 0 ||
    collectVisibleStandaloneParsers(inspect).length > 1
  );
}
