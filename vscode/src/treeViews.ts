import * as path from 'node:path';
import * as vscode from 'vscode';

import { RecommendationDiagnosticsManager } from './diagnostics';
import { PetitParserServerClient } from './serverClient';
import {
  AttributedTerminalPayload,
  DiscoveredParserPayload,
  DiscoverParsersResult,
  GrammarPayload,
  GrammarRuleSummaryPayload,
  InspectGrammarResult,
  looksLikePetitParserDart,
  ParametrizedProductionPayload,
  RuleSetsResult,
  SpanPayload,
  StandaloneParserPayload,
} from './types';

// =============================================================================
// TreeView 1: Parsers & Productions (Grammars, Productions, Standalone/Inline)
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
      kind: 'production';
      filePath: string;
      grammarName: string;
      production: GrammarRuleSummaryPayload;
    }
  | {
      kind: 'parametrizedProduction';
      filePath: string;
      grammarName: string;
      production: ParametrizedProductionPayload;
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

  constructor(
    private readonly serverClient: PetitParserServerClient,
    private readonly diagnostics?: RecommendationDiagnosticsManager,
  ) {}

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
          includeSharedSubparserRecommendations: true,
        }),
      ]);
      // Guard against stale async completion after switching tabs.
      if (this.activeFilePath !== filePath) return;
      this.activeInspect = inspect;
      this.activeDiscovery = discovery;
      this.lastError = null;
      this.diagnostics?.updateForFile(filePath, discovery.recommendations);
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
      includeSharedSubparserRecommendations: true,
    });
    this.workspaceDiscovery = { directoryPath, result };
    this.diagnostics?.updateForWorkspace(result.recommendations);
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
        const kindLabel = g.isImplicit
          ? 'parser'
          : g.isMixin
            ? 'mixin'
            : g.isAbstract
              ? 'abstract grammar'
              : 'grammar';
        const prodCount = g.rules.length;
        item.description = `${kindLabel} · ${prodCount} production${prodCount === 1 ? '' : 's'}`;
        item.iconPath = new vscode.ThemeIcon(
          g.isImplicit
            ? 'symbol-variable'
            : g.isMixin
              ? 'symbol-interface'
              : 'symbol-class',
        );
        item.contextValue = 'grammar';
        item.command = {
          title: 'Select Grammar',
          command: 'petitparser._selectGrammar',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: g.name,
              ruleName: g.startRule ?? g.rules[0]?.name,
              span: g.declarationSpan,
            },
          ],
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
        const desc = [element.detail, ...element.badges]
          .filter(Boolean)
          .join(' · ');
        item.description = desc;
        item.iconPath = new vscode.ThemeIcon(
          element.isMixin ? 'symbol-interface' : 'symbol-class',
        );
        item.contextValue = 'grammar';
        item.tooltip = `${element.displayName}\n${desc}\n${element.filePath}`;
        item.command = {
          title: 'Select Grammar',
          command: 'petitparser._selectGrammar',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              span: element.span,
            },
          ],
        };
        return item;
      }
      case 'production': {
        const p = element.production;
        const item = new vscode.TreeItem(
          p.name,
          vscode.TreeItemCollapsibleState.None,
        );
        const badges: string[] = [];
        if (p.isLeftRecursive) badges.push('left-rec');
        else if (p.isCyclic) badges.push('cycle');
        if (p.isNullable) badges.push('ε');
        if (!p.isReachableFromStart) badges.push('unreachable');
        if (p.hasOpaque) badges.push('opaque');
        if (!p.isDeclaredHere) badges.push('inherited');

        item.description = badges.join(' · ');
        item.iconPath = productionStatusIcon(p);
        item.contextValue = 'production';
        item.tooltip = buildProductionTooltip(p);
        item.command = {
          title: 'Select Production',
          command: 'petitparser._selectAndRevealProduction',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              ruleName: p.name,
              span: p.definitionSpan,
            },
          ],
        };
        return item;
      }
      case 'parametrizedProduction': {
        const m = element.production;
        const item = new vscode.TreeItem(
          m.name,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = `parametrized (${m.parameterCount}) · ${m.callSiteCount} call${m.callSiteCount === 1 ? '' : 's'}`;
        item.iconPath = new vscode.ThemeIcon('symbol-function');
        item.contextValue = 'parametrizedProduction';
        item.command = {
          title: 'Select Parametrized Production',
          command: 'petitparser._selectAndRevealProduction',
          arguments: [
            {
              filePath: element.filePath,
              grammarName: element.grammarName,
              ruleName: m.name,
              span: m.definitionSpan,
              isParametrized: true,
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
        const desc = [element.detail, ...element.badges]
          .filter(Boolean)
          .join(' · ');
        item.description = desc;
        item.iconPath = new vscode.ThemeIcon(
          element.canVisualize ? 'symbol-variable' : 'code',
        );
        item.contextValue = element.canVisualize ? 'standalone' : 'inlineParser';
        item.tooltip = `${element.displayName}\n${desc}\n${element.filePath}`;
        item.command = {
          title: 'Select Parser',
          command: 'petitparser._selectStandalone',
          arguments: [
            {
              filePath: element.filePath,
              parserName: element.canVisualize ? element.parserName : undefined,
              span: element.span,
            },
          ],
        };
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
      for (const production of element.grammar.rules) {
        if (this.matchesFilter(production.name, element.grammar.name)) {
          nodes.push({
            kind: 'production',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            production,
          });
        }
      }
      const matchingParametrized =
        element.grammar.parametrizedProductions.filter((m) =>
          this.matchesFilter(m.name, element.grammar.name),
        );
      if (matchingParametrized.length > 0) {
        nodes.push({
          kind: 'section',
          id: `parametrized:${element.filePath}:${element.grammar.name}`,
          label: 'Parametrized Productions',
          description: `${matchingParametrized.length}`,
          icon: 'symbol-method',
          collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
          children: matchingParametrized.map((production) => ({
            kind: 'parametrizedProduction',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            production,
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
      // 1. Grammars (GrammarDefinitions, mixins, and implicit multi-production parsers).
      for (const grammar of this.activeInspect.grammars) {
        const hasMatch =
          !this.filterQuery ||
          this.matchesFilter(grammar.name) ||
          grammar.rules.some((r) => this.matchesFilter(r.name, grammar.name)) ||
          grammar.parametrizedProductions.some((m) =>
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
        this.activeInspect.grammars,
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
    }

    // 3. Optional Workspace Discovery section (populated by `Scan Workspace`).
    // Recommendations are published to VS Code's Problems window.
    if (this.workspaceDiscovery) {
      const { directoryPath, result } = this.workspaceDiscovery;
      const wsParsers = result.parsers.filter((p) =>
        this.matchesFilter(p.displayName, p.name, p.kind, p.filePath),
      );

      if (wsParsers.length > 0) {
        roots.push({
          kind: 'section',
          id: `workspace:${directoryPath}`,
          label: `Workspace Scan (${path.basename(directoryPath)})`,
          description: `${wsParsers.length} parser${wsParsers.length === 1 ? '' : 's'} · ${result.summary.clusterCount} cluster${result.summary.clusterCount === 1 ? '' : 's'}`,
          icon: 'folder-library',
          collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
          children: wsParsers.map((p) => discoveredParserToNode(p, directoryPath)),
        });
      }
    }

    return roots;
  }

  private buildStandaloneAndInlineNodes(
    filePath: string,
    standalones: StandaloneParserPayload[],
    discovered: DiscoveredParserPayload[],
    grammars: GrammarPayload[],
  ): ProductionsNode[] {
    const nodes: ProductionsNode[] = [];
    const seenKeys = new Set<string>();

    // Exclude declarations already promoted into an implicit grammar.
    for (const g of grammars) {
      if (!g.isImplicit) continue;
      for (const r of g.rules) {
        if (r.definitionSpan) {
          seenKeys.add(`${r.definitionSpan.filePath}:${r.definitionSpan.offset}`);
        }
      }
    }

    // First include evaluated standalone parsers (which support Railroad/Run).
    for (const s of standalones) {
      const displayName = s.enclosingName ? `${s.enclosingName}.${s.name}` : s.name;
      if (!this.matchesFilter(displayName, s.name, s.kind)) continue;
      const key = `${s.filePath}:${s.span.offset}`;
      if (seenKeys.has(key)) continue;
      seenKeys.add(key);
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
// TreeView 2: Cursor-Synced Production Inspector
// Order: Calling productions, Called productions, First consumers, Following consumers, Properties
// =============================================================================

export type ProductionInspectorGroupIcon =
  | { kind: 'theme'; id: string }
  | { kind: 'svg'; name: 'first-consumers' | 'following-consumers' };

export type ProductionInspectorNode =
  | {
      kind: 'group';
      id: string;
      label: string;
      description?: string;
      icon: ProductionInspectorGroupIcon;
      children: ProductionInspectorNode[];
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
      kind: 'refProduction';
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

export class ProductionInspectorTreeDataProvider
  implements vscode.TreeDataProvider<ProductionInspectorNode>
{
  private readonly onDidChangeTreeDataEmitter = new vscode.EventEmitter<
    ProductionInspectorNode | undefined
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

  constructor(
    private readonly serverClient: PetitParserServerClient,
    private readonly extensionUri: vscode.Uri,
  ) {}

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

  async inspectProduction(target: {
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
    await this.inspectProduction(saved);
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  private resolveGroupIcon(
    icon: ProductionInspectorGroupIcon,
  ): vscode.ThemeIcon | { light: vscode.Uri; dark: vscode.Uri } {
    if (icon.kind === 'theme') {
      return new vscode.ThemeIcon(icon.id);
    }
    return {
      light: vscode.Uri.joinPath(
        this.extensionUri,
        'resources',
        'icons',
        'light',
        `${icon.name}.svg`,
      ),
      dark: vscode.Uri.joinPath(
        this.extensionUri,
        'resources',
        'icons',
        'dark',
        `${icon.name}.svg`,
      ),
    };
  }

  getTreeItem(element: ProductionInspectorNode): vscode.TreeItem {
    switch (element.kind) {
      case 'group': {
        const item = new vscode.TreeItem(
          element.label,
          element.collapsibleState ?? vscode.TreeItemCollapsibleState.Expanded,
        );
        item.id = element.id;
        item.description = element.description;
        item.iconPath = this.resolveGroupIcon(element.icon);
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
            title: 'Jump to Consumer',
            command: 'petitparser._revealSpan',
            arguments: [t.span],
          };
        }
        return item;
      }
      case 'refProduction': {
        const item = new vscode.TreeItem(
          element.ruleName,
          vscode.TreeItemCollapsibleState.None,
        );
        item.iconPath = new vscode.ThemeIcon(
          element.direction === 'caller' ? 'call-incoming' : 'call-outgoing',
        );
        item.command = {
          title: 'Inspect Referenced Production',
          command: 'petitparser.inspectProduction',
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

  getChildren(element?: ProductionInspectorNode): ProductionInspectorNode[] {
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
      const nodes: ProductionInspectorNode[] = [
        {
          kind: 'property',
          label:
            res.errorKind === 'parametrized_production'
              ? 'Parametrized Production'
              : 'Notice',
          value: res.message,
          icon: 'info',
        },
      ];
      if (res.callSites && res.callSites.length > 0) {
        nodes.push({
          kind: 'group',
          id: 'parametrized-callsites',
          label: 'Call sites',
          description: `${res.callSites.length}`,
          icon: { kind: 'theme', id: 'references' },
          children: res.callSites.map((span, idx) => ({
            kind: 'callSite',
            label: formatSpanLocation(span, idx),
            span,
          })),
        });
      }
      return nodes;
    }

    const callingChildren: ProductionInspectorNode[] = [
      ...res.callers.map(
        (name): ProductionInspectorNode => ({
          kind: 'refProduction',
          direction: 'caller',
          ruleName: name,
          grammarName: res.grammarName,
          filePath: this.target!.filePath,
        }),
      ),
      ...res.callSites.map(
        (span, idx): ProductionInspectorNode => ({
          kind: 'callSite',
          label: formatSpanLocation(span, idx),
          span,
        }),
      ),
    ];

    const propChildren: ProductionInspectorNode[] = [
      {
        kind: 'property',
        label: 'Production',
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
        label: 'Static fidelity',
        value: res.hasOpaque
          ? 'Contains OpaqueParser (conservative)'
          : 'Complete static model',
        icon: res.hasOpaque ? 'beaker' : 'verified',
      },
    ];

    const groups: ProductionInspectorNode[] = [
      {
        kind: 'group',
        id: `callers:${res.grammarName}:${res.ruleName}`,
        label: 'Calling productions',
        description:
          res.callers.length === 0 && res.callSites.length === 0
            ? '0'
            : `${res.callers.length} production${res.callers.length === 1 ? '' : 's'} · ${res.callSites.length} site${res.callSites.length === 1 ? '' : 's'}`,
        icon: { kind: 'theme', id: 'call-incoming' },
        collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
        children:
          callingChildren.length > 0
            ? callingChildren
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: `callees:${res.grammarName}:${res.ruleName}`,
        label: 'Called productions',
        description: `${res.callees.length}`,
        icon: { kind: 'theme', id: 'call-outgoing' },
        collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
        children:
          res.callees.length > 0
            ? res.callees.map((name) => ({
                kind: 'refProduction',
                direction: 'callee',
                ruleName: name,
                grammarName: res.grammarName,
                filePath: this.target!.filePath,
              }))
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: `first:${res.grammarName}:${res.ruleName}`,
        label: 'First consumers',
        description: `${res.firstSet.length}`,
        icon: { kind: 'svg', name: 'first-consumers' },
        collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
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
        label: 'Following consumers',
        description: `${res.followSet.length}`,
        icon: { kind: 'svg', name: 'following-consumers' },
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
        id: `props:${res.grammarName}:${res.ruleName}`,
        label: 'Properties',
        icon: { kind: 'theme', id: 'info' },
        collapsibleState: vscode.TreeItemCollapsibleState.Expanded,
        children: propChildren,
      },
    ];

    return groups;
  }
}

// =============================================================================
// Formatting helpers
// =============================================================================

function productionStatusIcon(
  production: GrammarRuleSummaryPayload,
): vscode.ThemeIcon {
  if (production.isLeftRecursive) {
    return new vscode.ThemeIcon(
      'error',
      new vscode.ThemeColor('problemsErrorIcon.foreground'),
    );
  }
  if (!production.isReachableFromStart) {
    return new vscode.ThemeIcon('circle-slash');
  }
  if (production.isCyclic) {
    return new vscode.ThemeIcon(
      'sync',
      new vscode.ThemeColor('problemsWarningIcon.foreground'),
    );
  }
  if (production.isNullable) {
    return new vscode.ThemeIcon('circle-outline');
  }
  return new vscode.ThemeIcon('symbol-method');
}

function buildProductionTooltip(production: GrammarRuleSummaryPayload): string {
  const lines = [`${production.displayName}()`];
  const flags: string[] = [];
  if (production.isNullable) flags.push('nullable (ε)');
  if (production.isLeftRecursive) flags.push('left-recursive');
  else if (production.isCyclic) flags.push('cyclic');
  if (!production.isReachableFromStart) flags.push('unreachable from start()');
  if (production.hasOpaque) flags.push('contains OpaqueParser');
  if (!production.isDeclaredHere) flags.push('inherited from mixin/superclass');
  if (flags.length > 0) lines.push(`Status: ${flags.join(', ')}`);
  if (production.callers.length > 0) {
    lines.push(`Calling productions: ${production.callers.join(', ')}`);
  }
  if (production.callees.length > 0) {
    lines.push(`Called productions: ${production.callees.join(', ')}`);
  }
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
    const prodCount = p.ruleCount;
    return {
      kind: 'discoveredGrammar',
      filePath: p.filePath,
      grammarName: p.name,
      displayName: p.displayName,
      isMixin: p.kind === 'grammarMixin',
      detail: `${p.kind} · ${prodCount} production${prodCount === 1 ? '' : 's'}`,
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

function formatSpanLocation(span: SpanPayload, index: number): string {
  const base = path.basename(span.filePath);
  if (span.line !== undefined) {
    const col = span.column !== undefined ? `:${span.column}` : '';
    return `${base}:${span.line}${col}`;
  }
  return `${base} #${index + 1}`;
}
