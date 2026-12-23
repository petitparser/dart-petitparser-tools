import { CodeLensItemPayload } from './types';

export interface CodeLensCommandSpec {
  title: string;
  command: string;
  arguments: unknown[];
  tooltip?: string;
}

/**
 * Pure CodeLens command specification builder (no VS Code API dependency) so
 * formatting and incoming/outgoing reference badges can be unit-tested in Node.
 */
export function buildCodeLensSpecs(
  filePath: string,
  item: CodeLensItemPayload,
): CodeLensCommandSpec[] {
  if (item.kind === 'grammarClass' || item.kind === 'grammarMixin') {
    const target = { filePath, grammarName: item.grammarName };
    const specs: CodeLensCommandSpec[] = [
      {
        title: '$(play) Run',
        command: 'petitparser.openRun',
        arguments: [target],
        tooltip: 'Open Run panel for this grammar',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Open Railroad diagram for this grammar',
      },
      {
        title: '$(references) Dependencies',
        command: 'petitparser.openDependencies',
        arguments: [target],
        tooltip: 'Open Dependencies graph for this grammar',
      },
    ];
    if (item.kind === 'grammarClass') {
      specs.push({
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip:
          'Launch native Dart-Code breakpoint debugging for this GrammarDefinition',
      });
    }
    return specs;
  }

  if (item.kind === 'production') {
    const target = {
      filePath,
      grammarName: item.grammarName,
      ruleName: item.ruleName,
    };

    const result: CodeLensCommandSpec[] = [
      {
        title: '$(play) Run',
        command: 'petitparser.openRun',
        arguments: [target],
        tooltip: 'Open Run panel for this production',
      },
      {
        title: '$(inspect) Inspect',
        command: 'petitparser.inspectProduction',
        arguments: [target],
        tooltip: 'Inspect this production in the Production Inspector',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Open Railroad diagram for this production',
      },
      {
        title: '$(references) Dependencies',
        command: 'petitparser.openDependencies',
        arguments: [target],
        tooltip: 'Open Dependencies graph focused on this production',
      },
      {
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip:
          'Launch native Dart-Code breakpoint debugging starting at this production',
      },
    ];

    if (item.incomingCount !== undefined || item.outgoingCount !== undefined) {
      const inCount = item.incomingCount ?? 0;
      const outCount = item.outgoingCount ?? 0;
      const callSites = item.callSiteCount;
      const callSiteNote =
        callSites !== undefined && callSites !== inCount
          ? ` (${callSites} call site${callSites === 1 ? '' : 's'})`
          : '';
      result.push({
        title: `${inCount} in · ${outCount} out`,
        command: 'petitparser.inspectProduction',
        arguments: [target],
        tooltip:
          `${inCount} calling production${inCount === 1 ? '' : 's'}${callSiteNote}, ` +
          `${outCount} called production${outCount === 1 ? '' : 's'} — click to inspect`,
      });
    }

    const badges: string[] = [];
    if (item.isLeftRecursive) badges.push('left-recursive');
    else if (item.isCyclic) badges.push('cyclic');
    if (item.isNullable) badges.push('nullable ε');
    if (item.warningCount && item.warningCount > 0) {
      badges.push(
        `${item.warningCount} warning${item.warningCount === 1 ? '' : 's'}`,
      );
    }

    if (badges.length > 0) {
      result.push({
        title: badges.join(' · '),
        command: 'petitparser.inspectProduction',
        arguments: [target],
        tooltip: 'Click to inspect this production in the Production Inspector',
      });
    }
    return result;
  }

  if (item.kind === 'parametrizedProduction') {
    const arity = item.parameterCount ?? 0;
    const inCount = item.incomingCount ?? item.callSiteCount;
    const title =
      inCount !== undefined
        ? `parametrized production (${arity}) · ${inCount} in`
        : `parametrized production (${arity})`;
    return [
      {
        title,
        command: 'petitparser.inspectProduction',
        arguments: [
          {
            filePath,
            grammarName: item.grammarName,
            ruleName: item.ruleName,
          },
        ],
        tooltip:
          inCount !== undefined
            ? `Parametrized production (${inCount} call site${inCount === 1 ? '' : 's'})`
            : 'Parametrized production (expanded at call sites)',
      },
    ];
  }

  if (item.kind === 'standalone') {
    const target = { filePath, parserName: item.parserName };
    return [
      {
        title: '$(play) Run',
        command: 'petitparser.openRun',
        arguments: [target],
        tooltip: 'Open Run panel for this parser',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Open Railroad diagram for this parser',
      },
      {
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip:
          'Launch native Dart-Code breakpoint debugging for this standalone parser',
      },
    ];
  }

  return [];
}
