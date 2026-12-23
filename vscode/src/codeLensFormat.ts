import { CodeLensItemPayload } from './types';

export interface CodeLensCommandSpec {
  title: string;
  command: string;
  arguments: unknown[];
  tooltip?: string;
}

/**
 * Pure CodeLens command specification builder (no VS Code API dependency) so
 * action order and compact status indicators can be unit-tested in Node.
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
    specs.push(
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
    );
    return specs;
  }

  if (item.kind === 'parser') {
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
        tooltip: 'Open Run panel for this parser',
      },
      {
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip:
          'Launch native Dart-Code breakpoint debugging starting at this parser',
      },
      {
        title: '$(inspect) Inspect',
        command: 'petitparser.inspectParser',
        arguments: [target],
        tooltip: 'Inspect this parser in the Parser Inspector',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Open Railroad diagram for this parser',
      },
      {
        title: '$(references) Dependencies',
        command: 'petitparser.openDependencies',
        arguments: [target],
        tooltip: 'Open Dependencies graph focused on this parser',
      },
    ];

    const symbols: string[] = [];
    const tooltipParts: string[] = [];
    if (item.isNullable) {
      symbols.push('ε');
      tooltipParts.push('Nullable (ε)');
    }
    if (item.isLeftRecursive) {
      symbols.push('↻');
      tooltipParts.push('Left-recursive (↻)');
    } else if (item.isCyclic) {
      symbols.push('↻');
      tooltipParts.push('Cyclic (↻)');
    }

    const badges: string[] = [];
    if (symbols.length > 0) {
      badges.push(symbols.join(' '));
    }
    if (item.warningCount && item.warningCount > 0) {
      const warnLabel = `${item.warningCount} warning${item.warningCount === 1 ? '' : 's'}`;
      badges.push(warnLabel);
      tooltipParts.push(warnLabel);
    }

    if (badges.length > 0) {
      result.push({
        title: badges.join(' · '),
        command: 'petitparser.inspectParser',
        arguments: [target],
        tooltip:
          tooltipParts.length > 0
            ? `${tooltipParts.join(' · ')} — click to inspect`
            : 'Click to inspect this parser in the Parser Inspector',
      });
    }
    return result;
  }

  if (item.kind === 'parametrizedParser') {
    const arity = item.parameterCount ?? 0;
    const inCount = item.incomingCount ?? item.callSiteCount;
    return [
      {
        title: `parametrized parser (${arity})`,
        command: 'petitparser.inspectParser',
        arguments: [
          {
            filePath,
            grammarName: item.grammarName,
            ruleName: item.ruleName,
          },
        ],
        tooltip:
          inCount !== undefined
            ? `Parametrized parser (${inCount} call site${inCount === 1 ? '' : 's'})`
            : 'Parametrized parser (expanded at call sites)',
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
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip:
          'Launch native Dart-Code breakpoint debugging for this standalone parser',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Open Railroad diagram for this parser',
      },
    ];
  }

  return [];
}
