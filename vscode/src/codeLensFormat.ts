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
        tooltip: 'Run grammar',
      },
    ];
    if (item.kind === 'grammarClass') {
      specs.push({
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip: 'Debug grammar in Dart',
      });
    }
    specs.push(
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Show Railroad diagram',
      },
      {
        title: '$(references) Dependencies',
        command: 'petitparser.openDependencies',
        arguments: [target],
        tooltip: 'Show Dependencies graph',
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
        tooltip: 'Run parser',
      },
      {
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip: 'Debug parser in Dart',
      },
      {
        title: '$(inspect) Inspect',
        command: 'petitparser.inspectParser',
        arguments: [target],
        tooltip: 'Inspect parser',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Show Railroad diagram',
      },
      {
        title: '$(references) Dependencies',
        command: 'petitparser.openDependencies',
        arguments: [target],
        tooltip: 'Show Dependencies graph',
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
            ? `${tooltipParts.join(' · ')} — Inspect`
            : 'Inspect parser',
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
            : 'Parametrized parser',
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
        tooltip: 'Run parser',
      },
      {
        title: '$(debug-alt) Debug',
        command: 'petitparser.debugInDart',
        arguments: [target],
        tooltip: 'Debug parser in Dart',
      },
      {
        title: '$(git-branch) Railroad',
        command: 'petitparser.openRailroad',
        arguments: [target],
        tooltip: 'Show Railroad diagram',
      },
    ];
  }

  return [];
}
