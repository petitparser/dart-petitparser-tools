import * as path from 'node:path';
import * as vscode from 'vscode';

import { PetitParserServerClient } from './serverClient';
import {
  AttributedTerminalPayload,
  DiscoveredParserPayload,
  DiscoverParsersResult,
  GrammarPayload,
  GrammarRuleSummaryPayload,
  InspectGrammarResult,
  looksLikePetitParserDart,
  ParameterizedMacroPayload,
  RecommendationPayload,
  RuleSetsResult,
  SpanPayload,
  StandaloneParserPayload,
} from './types';

// =============================================================================
// TreeView 1: Productions & Parsers (Grammars, Standalone/Inline, Recommendations)
// =============================================================================

export type ProductionsNode =
  | {
      kind: 'section';
      id: string;
      label: string;
      description?: string;
      icon: string;
      children: ProductionsNode[];
      collapsibleState?: vscode.TreeItemCollapsibleState;
    }
  | {
      kind: 'grammar';
      filePath: string;
      grammar: GrammarPayload;
    }
  | {
      kind: 'discoveredGrammar';
      filePath: string;
      grammarName: string;
      displayName: string;
      isMixin: boolean;
      detail: string;
      span: SpanPayload;
      badges: string[];
    }
  | {
      kind: 'rule';
      filePath: string;
      grammarName: string;
      rule: GrammarRuleSummaryPayload;
    }
  | {
      kind: 'macro';
      filePath: string;
      grammarName: string;
      macro: ParameterizedMacroPayload;
    }
  | {
      kind: 'standalone';
      filePath: string;
      parserName: string;
      displayName: string;
      detail: string;
      span: SpanPayload;
      badges: string[];
      canVisualize: boolean;
    }
  | {
      kind: 'recommendation';
      rec: RecommendationPayload;
    }
  | {
      kind: 'info';
      id: string;
      label: string;
      description?: string;
      icon?: string;
    };

export class ProductionsTreeDataProvider
  implements vscode.TreeDataProvider<ProductionsNode>
{
  private readonly onDidChangeTreeDataEmitter = new vscode.EventEmitter<
    ProductionsNode | undefined
  >();
  public readonly onDidChangeTreeData = this.onDidChangeTreeDataEmitter.event;

  private activeFilePath: string | null = null;
  private activeInspect: InspectGrammarResult | null = null;
  private activeDiscovery: DiscoverParsersResult | null = null;
  private workspaceDiscovery: {
    directoryPath: string;
    result: DiscoverParsersResult;
  } | null = null;
  private filterQuery = '';
  private lastError: string | null = null;

  constructor(private readonly serverClient: PetitParserServerClient) {}

  get currentInspect(): InspectGrammarResult | null {
    return this.activeInspect;
  }

  get currentFilePath(): string | null {
    return this.activeFilePath;
  }

  get currentFilter(): string {
    return this.filterQuery;
  }

  setFilter(query: string): void {
    this.filterQuery = query.trim().toLowerCase();
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  clearWorkspaceScan(): void {
    this.workspaceDiscovery = null;
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  async refreshForEditor(editor: vscode.TextEditor | undefined): Promise<void> {
    if (
      !editor ||
      editor.document.languageId !== 'dart' ||
      editor.document.uri.scheme !== 'file' ||
      !looksLikePetitParserDart(editor.document.getText())
    ) {
      this.activeFilePath = null;
      this.activeInspect = null;
      this.activeDiscovery = null;
      this.lastError = null;
      this.onDidChangeTreeDataEmitter.fire(undefined);
      return;
    }

    const filePath = editor.document.uri.fsPath;
    this.activeFilePath = filePath;
    try {
      if (editor.document.isDirty) {
        await this.serverClient.syncOverlay(filePath, editor.document.getText());
      }
      const [inspect, discovery] = await Promise.all([
        this.serverClient.inspectGrammar({ filePath }),
        this.serverClient.discoverParsers({
          filePath,
          includeDependencies: true,
          includeOptimizerRecommendations: true,
          includeSharedSubparserRecommendations: true,
        }),
      ]);
      // Guard against stale async completion after switching tabs.
      if (this.activeFilePath !== filePath) return;
      this.activeInspect = inspect;
      this.activeDiscovery = discovery;
      this.lastError = null;
    } catch (err) {
      if (this.activeFilePath !== filePath) return;
      this.lastError = String(err);
      this.serverClient.output.appendLine(
        `[tree:productions] Failed for ${filePath}: ${this.lastError}`,
      );
    }
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  async scanWorkspace(directoryPath: string): Promise<DiscoverParsersResult> {
    const result = await this.serverClient.discoverParsers({
      directoryPath,
      includeDependencies: true,
      includeOptimizerRecommendations: true,
      includeSharedSubparserRecommendations: true,
    });
    this.workspaceDiscovery = { directoryPath, result };
    this.onDidChangeTreeDataEmitter.fire(undefined);
    return result;
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  getTreeItem(element: ProductionsNode): vscode.TreeItem {
    switch (element.kind) {
      case 'section': {
        const item = new vscode.TreeItem(
          element.label,
          element.collapsibleState ?? vscode.TreeItemCollapsibleState.Expanded,
        );
        item.id = element.id;
        item.description = element.description;
        item.iconPath = new vscode.ThemeIcon(element.icon);
        item.contextValue = 'section';
        return item;
      }
      case 'grammar': {
        const g = element.grammar;
        const item = new vscode.TreeItem(
          g.name,
          vscode.TreeItemCollapsibleState.Expanded,
        );
        const kindLabel = g.isMixin
          ? 'mixin'
          : g.isAbstract
            ? 'abstract grammar'
            : 'grammar';
        item.description = `${kindLabel} · ${g.rules.length} rules`;
        item.iconPath = new vscode.ThemeIcon(
          g.isMixin ? 'symbol-interface' : 'symbol-class',
        );
        item.contextValue = 'grammar';
        item.command = {
          title: 'Jump to Grammar',
          command: 'petitparser._revealSpan',
          arguments: [g.declarationSpan],
        };
        const tooltipParts = [`${g.name} (${kindLabel})`];
        if (g.startRule) tooltipParts.push(`start: ${g.startRule}()`);
        if (g.skippedActionKinds.length > 0) {
          tooltipParts.push(
            `Static Mode skipped actions: ${g.skippedActionKinds.join(', ')}`,
          );
        }
        item.tooltip = tooltipParts.join('\n');
        return item;
      }
      case 'discoveredGrammar': {
        const item = new vscode.TreeItem(
          element.displayName,
          vscode.TreeItemCollapsibleState.None,
        );
        const desc = [element.detail, ...element.badges].filter(Boolean).join(' · ');
        item.description = desc;
        item.iconPath = new vscode.ThemeIcon(
          element.isMixin ? 'symbol-interface' : 'symbol-class',
        );
        item.contextValue = 'grammar';
        item.tooltip = `${element.displayName}\n${desc}\n${element.filePath}`;
        item.command = {
          title: 'Jump to Grammar',
          command: 'petitparser._revealSpan',
          arguments: [element.span],
        };
        return item;
      }
      case 'rule': {
        const r = element.rule;
        const item = new vscode.TreeItem(
          r.name,
          vscode.TreeItemCollapsibleState.None,
        );
        const badges: string[] = [];
        if (r.isLeftRecursive) badges.push('left-rec');
        else if (r.isCyclic) badges.push('cycle');
        if (r.isNullable) badges.push('ε');
        if (!r.isReachableFromStart) badges.push('unreachable');
        if (r.hasOpaque) badges.push('opaque');
        if (!r.isDeclaredHere) badges.push('inherited');

        item.description = badges.join(' · ');
        item.iconPath = ruleStatusIcon(r);
        item.contextValue = 'rule';
        item.tooltip = buildRuleTooltip(r);
        item.command = {
          title: 'Jump to Production',
          command: 'petitparser._selectAndRevealRule',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              ruleName: r.name,
              span: r.definitionSpan,
            },
          ],
        };
        return item;
      }
      case 'macro': {
        const m = element.macro;
        const item = new vscode.TreeItem(
          m.name,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = `macro (${m.parameterCount}) · ${m.callSiteCount} call${m.callSiteCount === 1 ? '' : 's'}`;
        item.iconPath = new vscode.ThemeIcon('symbol-function');
        item.contextValue = 'macro';
        item.command = {
          title: 'Jump to Macro',
          command: 'petitparser._selectAndRevealRule',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              ruleName: m.name,
              span: m.definitionSpan,
            },
          ],
        };
        return item;
      }
      case 'standalone': {
        const item = new vscode.TreeItem(
          element.displayName,
          vscode.TreeItemCollapsibleState.None,
        );
        const desc = [element.detail, ...element.badges].filter(Boolean).join(' · ');
        item.description = desc;
        item.iconPath = new vscode.ThemeIcon(
          element.canVisualize ? 'symbol-variable' : 'code',
        );
        item.contextValue = element.canVisualize ? 'standalone' : 'inlineParser';
        item.tooltip = `${element.displayName}\n${desc}\n${element.filePath}`;
        item.command = {
          title: 'Jump to Parser',
          command: 'petitparser._revealSpan',
          arguments: [element.span],
        };
        return item;
      }
      case 'recommendation': {
        const rec = element.rec;
        const item = new vscode.TreeItem(
          `${rec.code}: ${rec.parserName}`,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = rec.message;
        item.iconPath = severityIcon(rec.severity);
        item.contextValue = 'recommendation';
        const md = new vscode.MarkdownString();
        md.appendMarkdown(`**${rec.code}** (${rec.severity} · ${rec.category})\n\n`);
        md.appendMarkdown(`${rec.message}\n\n`);
        md.appendMarkdown(`**Suggestion:** ${rec.suggestion}`);
        item.tooltip = md;
        if (rec.span) {
          item.command = {
            title: 'Jump to Recommendation',
            command: 'petitparser._revealSpan',
            arguments: [rec.span],
          };
        }
        return item;
      }
      case 'info': {
        const item = new vscode.TreeItem(
          element.label,
          vscode.TreeItemCollapsibleState.None,
        );
        item.id = element.id;
        item.description = element.description;
        if (element.icon) {
          item.iconPath = new vscode.ThemeIcon(element.icon);
        }
        return item;
      }
    }
  }

  getChildren(element?: ProductionsNode): ProductionsNode[] {
    if (!element) {
      return this.buildRootNodes();
    }
    if (element.kind === 'section') {
      return element.children;
    }
    if (element.kind === 'grammar') {
      const nodes: ProductionsNode[] = [];
      for (const rule of element.grammar.rules) {
        if (this.matchesFilter(rule.name, element.grammar.name)) {
          nodes.push({
            kind: 'rule',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            rule,
          });
        }
      }
      const matchingMacros = element.grammar.parameterizedMacros.filter((m) =>
        this.matchesFilter(m.name, element.grammar.name),
      );
      if (matchingMacros.length > 0) {
        nodes.push({
          kind: 'section',
          id: `macros:${element.filePath}:${element.grammar.name}`,
          label: 'Parameterized Macros',
          description: `${matchingMacros.length}`,
          icon: 'symbol-method',
          collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
          children: matchingMacros.map((macro) => ({
            kind: 'macro',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            macro,
          })),
        });
      }
      return nodes;
    }
    return [];
  }

  private buildRootNodes(): ProductionsNode[] {
    const roots: ProductionsNode[] = [];

    if (this.filterQuery) {
      roots.push({
        kind: 'info',
        id: 'active-filter',
        label: `Filter: "${this.filterQuery}"`,
        description: 'Run "Clear Productions Filter" to reset',
        icon: 'filter',
      });
    }

    if (this.lastError) {
      roots.push({
        kind: 'info',
        id: 'error',
        label: 'Analysis error',
        description: this.lastError,
        icon: 'error',
      });
    }

    if (this.activeInspect && this.activeFilePath) {
      // 1. GrammarDefinitions & mixins in active file.
      for (const grammar of this.activeInspect.grammars) {
        const hasMatch =
          !this.filterQuery ||
          this.matchesFilter(grammar.name) ||
          grammar.rules.some((r) => this.matchesFilter(r.name, grammar.name)) ||
          grammar.parameterizedMacros.some((m) =>
            this.matchesFilter(m.name, grammar.name),
          );
        if (hasMatch) {
          roots.push({
            kind: 'grammar',
            filePath: this.activeFilePath,
            grammar,
          });
        }
      }

      // 2. Standalone & inline discovered parsers in active file.
      const standaloneNodes = this.buildStandaloneAndInlineNodes(
        this.activeFilePath,
        this.activeInspect.standaloneParsers,
        this.activeDiscovery?.parsers ?? [],
      );
      if (standaloneNodes.length > 0) {
        roots.push({
          kind: 'section',
          id: `standalone:${this.activeFilePath}`,
          label: 'Standalone & Inline Parsers',
          description: `${standaloneNodes.length}`,
          icon: 'symbol-variable',
          collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
          children: standaloneNodes,
        });
      }

      // 3. Collapsible Recommendations node for the active file.
      const recs = (this.activeDiscovery?.recommendations ?? []).filter((r) =>
        this.matchesFilter(r.code, r.parserName, r.message),
      );
      if (recs.length > 0) {
        roots.push({
          kind: 'section',
          id: `recommendations:${this.activeFilePath}`,
          label: 'Recommendations',
          description: `${recs.length}`,
          icon: 'lightbulb',
          collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
          children: sortRecommendations(recs).map((rec) => ({
            kind: 'recommendation',
            rec,
          })),
        });
      }
    }

    // 4. Optional Workspace Discovery section (populated by `Scan Workspace`).
    if (this.workspaceDiscovery) {
      const { directoryPath, result } = this.workspaceDiscovery;
      const wsChildren: ProductionsNode[] = [];
      const wsParsers = result.parsers.filter((p) =>
        this.matchesFilter(p.displayName, p.name, p.kind, p.filePath),
      );

      if (wsParsers.length > 0) {
        wsChildren.push({
          kind: 'section',
          id: `ws-parsers:${directoryPath}`,
          label: 'Discovered Parsers',
          description: `${wsParsers.length} across ${result.summary.clusterCount} cluster(s)`,
          icon: 'list-tree',
          collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
          children: wsParsers.map((p) => discoveredParserToNode(p, directoryPath)),
        });
      }

      const wsRecs = result.recommendations.filter((r) =>
        this.matchesFilter(r.code, r.parserName, r.message),
      );
      if (wsRecs.length > 0) {
        wsChildren.push({
          kind: 'section',
          id: `ws-recs:${directoryPath}`,
          label: 'Workspace Recommendations',
          description: `${wsRecs.length}`,
          icon: 'lightbulb',
          collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
          children: sortRecommendations(wsRecs).map((rec) => ({
            kind: 'recommendation',
            rec,
          })),
        });
      }

      if (wsChildren.length > 0) {
        roots.push({
          kind: 'section',
          id: `workspace:${directoryPath}`,
          label: `Workspace Scan (${path.basename(directoryPath)})`,
          description: `${result.summary.parserCount} parsers · ${result.summary.recommendationCount} recs`,
          icon: 'folder-library',
          collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
          children: wsChildren,
        });
      }
    }

    return roots;
  }

  private buildStandaloneAndInlineNodes(
    filePath: string,
    standalones: StandaloneParserPayload[],
    discovered: DiscoveredParserPayload[],
  ): ProductionsNode[] {
    const nodes: ProductionsNode[] = [];
    const seenKeys = new Set<string>();

    // First include evaluated standalone parsers (which support Railroad/Playground).
    for (const s of standalones) {
      const displayName = s.enclosingName ? `${s.enclosingName}.${s.name}` : s.name;
      if (!this.matchesFilter(displayName, s.name, s.kind)) continue;
      seenKeys.add(`${s.filePath}:${s.span.offset}`);
      const badges: string[] = [`${s.nodeCount} nodes`];
      if (s.hasOpaque) badges.push('opaque');
      nodes.push({
        kind: 'standalone',
        filePath,
        parserName: displayName,
        displayName,
        detail: s.kind,
        span: s.span,
        badges,
        canVisualize: true,
      });
    }

    // Add additional inline / local / call-site parsers found by ParserDiscovery.
    for (const d of discovered) {
      if (d.kind === 'grammarClass' || d.kind === 'grammarMixin') continue;
      const key = `${d.filePath}:${d.span.offset}`;
      if (seenKeys.has(key)) continue;
      if (!this.matchesFilter(d.displayName, d.name, d.kind)) continue;
      const badges: string[] = [];
      if (d.isInsideLoop) badges.push('in loop');
      if (d.isRebuiltPerCall) badges.push('rebuilt/call');
      if (d.hasOpaque) badges.push('opaque');
      nodes.push({
        kind: 'standalone',
        filePath: d.filePath,
        parserName: d.name,
        displayName: d.displayName,
        detail: d.kind,
        span: d.span,
        badges,
        canVisualize: false,
      });
    }

    return nodes;
  }

  private matchesFilter(...fields: Array<string | undefined>): boolean {
    if (!this.filterQuery) return true;
    return fields.some(
      (f) => f !== undefined && f.toLowerCase().includes(this.filterQuery),
    );
  }
}

// =============================================================================
// TreeView 2: Cursor-Synced Rule Inspector (Properties, FIRST/FOLLOW, Callers/Callees)
// =============================================================================

export type RuleInspectorNode =
  | {
      kind: 'group';
      id: string;
      label: string;
      description?: string;
      icon: string;
      children: RuleInspectorNode[];
      collapsibleState?: vscode.TreeItemCollapsibleState;
    }
  | {
      kind: 'property';
      label: string;
      value: string;
      icon: string;
      span?: SpanPayload;
    }
  | {
      kind: 'terminal';
      terminal: AttributedTerminalPayload;
    }
  | {
      kind: 'refRule';
      direction: 'caller' | 'callee';
      ruleName: string;
      grammarName: string;
      filePath: string;
      span?: SpanPayload;
    }
  | {
      kind: 'callSite';
      label: string;
      span: SpanPayload;
    };

export class RuleInspectorTreeDataProvider
  implements vscode.TreeDataProvider<RuleInspectorNode>
{
  private readonly onDidChangeTreeDataEmitter = new vscode.EventEmitter<
    RuleInspectorNode | undefined
  >();
  public readonly onDidChangeTreeData = this.onDidChangeTreeDataEmitter.event;

  private target: {
    filePath: string;
    grammarName: string;
    ruleName: string;
  } | null = null;
  private currentResult: RuleSetsResult | null = null;
  private lastError: string | null = null;
  private requestCounter = 0;

  constructor(private readonly serverClient: PetitParserServerClient) {}

  get selectedTarget(): {
    filePath: string;
    grammarName: string;
    ruleName: string;
  } | null {
    return this.target;
  }

  clear(): void {
    this.target = null;
    this.currentResult = null;
    this.lastError = null;
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  async inspectRule(target: {
    filePath: string;
    grammarName?: string;
    ruleName: string;
  }): Promise<void> {
    if (
      this.target &&
      this.target.filePath === target.filePath &&
      this.target.ruleName === target.ruleName &&
      (!target.grammarName || this.target.grammarName === target.grammarName) &&
      this.currentResult
    ) {
      return;
    }

    const reqId = ++this.requestCounter;
    try {
      const result = await this.serverClient.ruleSets({
        filePath: target.filePath,
        grammarName: target.grammarName,
        ruleName: target.ruleName,
      });
      if (reqId !== this.requestCounter) return;
      this.target = {
        filePath: target.filePath,
        grammarName: result.grammarName,
        ruleName: target.ruleName,
      };
      this.currentResult = result;
      this.lastError = null;
    } catch (err) {
      if (reqId !== this.requestCounter) return;
      this.lastError = String(err);
      this.currentResult = null;
    }
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  async refresh(): Promise<void> {
    if (!this.target) return;
    const saved = { ...this.target };
    this.currentResult = null;
    await this.inspectRule(saved);
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  getTreeItem(element: RuleInspectorNode): vscode.TreeItem {
    switch (element.kind) {
      case 'group': {
        const item = new vscode.TreeItem(
          element.label,
          element.collapsibleState ?? vscode.TreeItemCollapsibleState.Expanded,
        );
        item.id = element.id;
        item.description = element.description;
        item.iconPath = new vscode.ThemeIcon(element.icon);
        return item;
      }
      case 'property': {
        const item = new vscode.TreeItem(
          element.label,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = element.value;
        item.iconPath = new vscode.ThemeIcon(element.icon);
        if (element.span) {
          item.command = {
            title: 'Jump to Source',
            command: 'petitparser._revealSpan',
            arguments: [element.span],
          };
        }
        return item;
      }
      case 'terminal': {
        const t = element.terminal;
        const item = new vscode.TreeItem(
          t.isEpsilon ? 'ε (epsilon)' : t.label,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = t.owningRule ? `from ${t.owningRule}()` : undefined;
        item.iconPath = new vscode.ThemeIcon(
          t.isEpsilon ? 'circle-outline' : 'symbol-string',
        );
        if (t.span) {
          item.command = {
            title: 'Jump to Terminal',
            command: 'petitparser._revealSpan',
            arguments: [t.span],
          };
        }
        return item;
      }
      case 'refRule': {
        const item = new vscode.TreeItem(
          element.ruleName,
          vscode.TreeItemCollapsibleState.None,
        );
        item.iconPath = new vscode.ThemeIcon(
          element.direction === 'caller' ? 'call-incoming' : 'call-outgoing',
        );
        item.command = {
          title: 'Inspect Referenced Rule',
          command: 'petitparser.inspectRule',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              ruleName: element.ruleName,
            },
          ],
        };
        return item;
      }
      case 'callSite': {
        const item = new vscode.TreeItem(
          element.label,
          vscode.TreeItemCollapsibleState.None,
        );
        item.iconPath = new vscode.ThemeIcon('references');
        item.command = {
          title: 'Jump to Call Site',
          command: 'petitparser._revealSpan',
          arguments: [element.span],
        };
        return item;
      }
    }
  }

  getChildren(element?: RuleInspectorNode): RuleInspectorNode[] {
    if (element) {
      return element.kind === 'group' ? element.children : [];
    }

    if (this.lastError) {
      return [
        {
          kind: 'property',
          label: 'Error',
          value: this.lastError,
          icon: 'error',
        },
      ];
    }

    if (!this.currentResult || !this.target) {
      return [];
    }

    const res = this.currentResult;
    if (!res.ok) {
      const nodes: RuleInspectorNode[] = [
        {
          kind: 'property',
          label: res.errorKind === 'parameterized_macro' ? 'Parameterized Macro' : 'Notice',
          value: res.message,
          icon: 'info',
        },
      ];
      if (res.callSites && res.callSites.length > 0) {
        nodes.push({
          kind: 'group',
          id: 'macro-callsites',
          label: 'Call Sites',
          description: `${res.callSites.length}`,
          icon: 'references',
          children: res.callSites.map((span, idx) => ({
            kind: 'callSite',
            label: formatSpanLocation(span, idx),
            span,
          })),
        });
      }
      return nodes;
    }

    const propChildren: RuleInspectorNode[] = [
      {
        kind: 'property',
        label: 'Rule',
        value: `${res.grammarName}.${res.ruleName}()`,
        icon: 'symbol-method',
        span: res.definitionSpan,
      },
      {
        kind: 'property',
        label: 'Nullable',
        value: res.isNullable ? 'Yes (ε)' : 'No',
        icon: res.isNullable ? 'warning' : 'pass',
      },
      {
        kind: 'property',
        label: 'Reachable from start()',
        value: res.isReachableFromStart ? 'Yes' : 'No (unreachable)',
        icon: res.isReachableFromStart ? 'pass' : 'circle-slash',
      },
      {
        kind: 'property',
        label: 'Recursion',
        value: res.isLeftRecursive
          ? `Left-recursive (${res.leftRecursionCycle.join(' → ')})`
          : res.isCyclic
            ? 'Cyclic'
            : 'Acyclic',
        icon: res.isLeftRecursive
          ? 'error'
          : res.isCyclic
            ? 'sync'
            : 'pass',
      },
      {
        kind: 'property',
        label: 'Static Fidelity',
        value: res.hasOpaque
          ? 'Contains OpaqueParser (conservative)'
          : 'Complete static model',
        icon: res.hasOpaque ? 'beaker' : 'verified',
      },
    ];

    const groups: RuleInspectorNode[] = [
      {
        kind: 'group',
        id: `props:${res.grammarName}:${res.ruleName}`,
        label: 'Properties',
        icon: 'info',
        children: propChildren,
      },
      {
        kind: 'group',
        id: `first:${res.grammarName}:${res.ruleName}`,
        label: 'FIRST Set',
        description: `${res.firstSet.length}`,
        icon: 'arrow-right',
        children:
          res.firstSet.length > 0
            ? res.firstSet.map((terminal) => ({ kind: 'terminal', terminal }))
            : [
                {
                  kind: 'property',
                  label: '(empty)',
                  value: '',
                  icon: 'dash',
                },
              ],
      },
      {
        kind: 'group',
        id: `follow:${res.grammarName}:${res.ruleName}`,
        label: 'FOLLOW Set',
        description: `${res.followSet.length}`,
        icon: 'arrow-left',
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children:
          res.followSet.length > 0
            ? res.followSet.map((terminal) => ({ kind: 'terminal', terminal }))
            : [
                {
                  kind: 'property',
                  label: '(empty)',
                  value: '',
                  icon: 'dash',
                },
              ],
      },
      {
        kind: 'group',
        id: `callees:${res.grammarName}:${res.ruleName}`,
        label: 'Callees',
        description: `${res.callees.length}`,
        icon: 'call-outgoing',
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children:
          res.callees.length > 0
            ? res.callees.map((name) => ({
                kind: 'refRule',
                direction: 'callee',
                ruleName: name,
                grammarName: res.grammarName,
                filePath: this.target!.filePath,
              }))
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: `callers:${res.grammarName}:${res.ruleName}`,
        label: 'Callers & Call Sites',
        description: `${res.callers.length} rule(s) · ${res.callSites.length} site(s)`,
        icon: 'call-incoming',
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children: [
          ...res.callers.map(
            (name): RuleInspectorNode => ({
              kind: 'refRule',
              direction: 'caller',
              ruleName: name,
              grammarName: res.grammarName,
              filePath: this.target!.filePath,
            }),
          ),
          ...res.callSites.map(
            (span, idx): RuleInspectorNode => ({
              kind: 'callSite',
              label: formatSpanLocation(span, idx),
              span,
            }),
          ),
        ],
      },
    ];

    return groups;
  }
}

// =============================================================================
// Formatting helpers
// =============================================================================

function ruleStatusIcon(rule: GrammarRuleSummaryPayload): vscode.ThemeIcon {
  if (rule.isLeftRecursive) {
    return new vscode.ThemeIcon(
      'error',
      new vscode.ThemeColor('problemsErrorIcon.foreground'),
    );
  }
  if (!rule.isReachableFromStart) {
    return new vscode.ThemeIcon('circle-slash');
  }
  if (rule.isCyclic) {
    return new vscode.ThemeIcon(
      'sync',
      new vscode.ThemeColor('problemsWarningIcon.foreground'),
    );
  }
  if (rule.isNullable) {
    return new vscode.ThemeIcon('circle-outline');
  }
  return new vscode.ThemeIcon('symbol-method');
}

function severityIcon(severity: string): vscode.ThemeIcon {
  if (severity === 'error') {
    return new vscode.ThemeIcon(
      'error',
      new vscode.ThemeColor('problemsErrorIcon.foreground'),
    );
  }
  if (severity === 'warning') {
    return new vscode.ThemeIcon(
      'warning',
      new vscode.ThemeColor('problemsWarningIcon.foreground'),
    );
  }
  return new vscode.ThemeIcon(
    'info',
    new vscode.ThemeColor('problemsInfoIcon.foreground'),
  );
}

function buildRuleTooltip(rule: GrammarRuleSummaryPayload): string {
  const lines = [`${rule.displayName}()`];
  const flags: string[] = [];
  if (rule.isNullable) flags.push('nullable (ε)');
  if (rule.isLeftRecursive) flags.push('left-recursive');
  else if (rule.isCyclic) flags.push('cyclic');
  if (!rule.isReachableFromStart) flags.push('unreachable from start()');
  if (rule.hasOpaque) flags.push('contains OpaqueParser');
  if (!rule.isDeclaredHere) flags.push('inherited from mixin/superclass');
  if (flags.length > 0) lines.push(`Status: ${flags.join(', ')}`);
  if (rule.callees.length > 0) lines.push(`Callees: ${rule.callees.join(', ')}`);
  if (rule.callers.length > 0) lines.push(`Callers: ${rule.callers.join(', ')}`);
  return lines.join('\n');
}

function discoveredParserToNode(
  p: DiscoveredParserPayload,
  workspaceRoot: string,
): ProductionsNode {
  const rel = path.relative(workspaceRoot, p.filePath).replace(/\\/g, '/');
  const badges: string[] = [rel];
  if (p.isInsideLoop) badges.push('in loop');
  if (p.isRebuiltPerCall) badges.push('rebuilt/call');
  if (p.hasOpaque) badges.push('opaque');

  if (p.kind === 'grammarClass' || p.kind === 'grammarMixin') {
    return {
      kind: 'discoveredGrammar',
      filePath: p.filePath,
      grammarName: p.name,
      displayName: p.displayName,
      isMixin: p.kind === 'grammarMixin',
      detail: `${p.kind} · ${p.ruleCount} rules`,
      span: p.span,
      badges,
    };
  }

  const qualifiedName = p.enclosingName ? `${p.enclosingName}.${p.name}` : p.name;
  return {
    kind: 'standalone',
    filePath: p.filePath,
    parserName: qualifiedName,
    displayName: p.displayName,
    detail: p.kind,
    span: p.span,
    badges,
    canVisualize: p.kind !== 'inlineExpression' && p.kind !== 'localVariable',
  };
}

function sortRecommendations(
  recs: RecommendationPayload[],
): RecommendationPayload[] {
  const rank = (s: string): number =>
    s === 'error' ? 0 : s === 'warning' ? 1 : 2;
  return [...recs].sort((a, b) => rank(a.severity) - rank(b.severity));
}

function formatSpanLocation(span: SpanPayload, index: number): string {
  const base = path.basename(span.filePath);
  if (span.line !== undefined) {
    const col = span.column !== undefined ? `:${span.column}` : '';
    return `${base}:${span.line}${col}`;
  }
  return `${base} #${index + 1}`;
}
