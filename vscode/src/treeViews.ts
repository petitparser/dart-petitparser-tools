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
  ParametrizedParserPayload,
  RuleSetsResult,
  SpanPayload,
  StandaloneParserPayload,
} from './types';

// =============================================================================
// TreeView 1: Parsers (Grammars, Member Parsers, Standalone/Inline Parsers)
// =============================================================================

export type ParsersNode =
  | {
      kind: 'section';
      id: string;
      label: string;
      description?: string;
      icon: string;
      children: ParsersNode[];
      collapsibleState?: vscode.TreeItemCollapsibleState;
    }
  | {
      kind: 'grammar';
      filePath: string;
      grammar: GrammarPayload;
    }
  | {
      kind: 'parser';
      filePath: string;
      grammarName: string;
      parser: GrammarRuleSummaryPayload;
    }
  | {
      kind: 'parametrizedParser';
      filePath: string;
      grammarName: string;
      parser: ParametrizedParserPayload;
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

export class ParsersTreeDataProvider
  implements vscode.TreeDataProvider<ParsersNode>
{
  private readonly onDidChangeTreeDataEmitter = new vscode.EventEmitter<
    ParsersNode | undefined
  >();
  public readonly onDidChangeTreeData = this.onDidChangeTreeDataEmitter.event;

  private activeFilePath: string | null = null;
  private activeInspect: InspectGrammarResult | null = null;
  private activeDiscovery: DiscoverParsersResult | null = null;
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
        `[tree:parsers] Failed for ${filePath}: ${this.lastError}`,
      );
    }
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  getTreeItem(element: ParsersNode): vscode.TreeItem {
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
          ? 'implicit grammar'
          : g.isMixin
            ? 'mixin'
            : g.isAbstract
              ? 'abstract grammar'
              : 'grammar';
        const parserCount = g.rules.length;
        item.description = `${kindLabel} · ${parserCount} parser${parserCount === 1 ? '' : 's'}`;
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
            `Static mode skipped actions: ${g.skippedActionKinds.join(', ')}`,
          );
        }
        item.tooltip = tooltipParts.join('\n');
        return item;
      }
      case 'parser': {
        const p = element.parser;
        const item = new vscode.TreeItem(
          p.name,
          vscode.TreeItemCollapsibleState.None,
        );
        const badges: string[] = [];
        if (p.isNullable) badges.push('ε');
        if (p.isLeftRecursive || p.isCyclic) badges.push('↻');
        if (!p.isReachableFromStart) badges.push('unreachable');
        if (p.hasOpaque) badges.push('opaque');
        if (!p.isDeclaredHere) badges.push('inherited');

        item.description = badges.join(' ');
        item.iconPath = parserStatusIcon(p);
        item.contextValue = 'parser';
        item.tooltip = buildParserTooltip(p);
        item.command = {
          title: 'Select Parser',
          command: 'petitparser._selectAndRevealParser',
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
      case 'parametrizedParser': {
        const m = element.parser;
        const item = new vscode.TreeItem(
          m.name,
          vscode.TreeItemCollapsibleState.None,
        );
        item.description = `parametrized (${m.parameterCount})`;
        item.iconPath = new vscode.ThemeIcon('symbol-function');
        item.contextValue = 'parametrizedParser';
        item.tooltip = `${m.name}() — parametrized parser (${m.parameterCount} parameter${m.parameterCount === 1 ? '' : 's'})`;
        item.command = {
          title: 'Select Parametrized Parser',
          command: 'petitparser._selectAndRevealParser',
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

  getChildren(element?: ParsersNode): ParsersNode[] {
    if (!element) {
      return this.buildRootNodes();
    }
    if (element.kind === 'section') {
      return element.children;
    }
    if (element.kind === 'grammar') {
      const nodes: ParsersNode[] = [];
      for (const parser of element.grammar.rules) {
        if (this.matchesFilter(parser.name, element.grammar.name)) {
          nodes.push({
            kind: 'parser',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            parser,
          });
        }
      }
      const matchingParametrized =
        element.grammar.parametrizedParsers.filter((m) =>
          this.matchesFilter(m.name, element.grammar.name),
        );
      if (matchingParametrized.length > 0) {
        nodes.push({
          kind: 'section',
          id: `parametrized:${element.filePath}:${element.grammar.name}`,
          label: 'Parametrized Parsers',
          description: `${matchingParametrized.length}`,
          icon: 'symbol-method',
          collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
          children: matchingParametrized.map((parser) => ({
            kind: 'parametrizedParser',
            filePath: element.filePath,
            grammarName: element.grammar.name,
            parser,
          })),
        });
      }
      return nodes;
    }
    return [];
  }

  private buildRootNodes(): ParsersNode[] {
    const roots: ParsersNode[] = [];

    if (this.filterQuery) {
      roots.push({
        kind: 'info',
        id: 'active-filter',
        label: `Filter: "${this.filterQuery}"`,
        description: 'Run "Clear Parsers Filter" to reset',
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
      // 1. Grammars (GrammarDefinitions, mixins, and implicit multi-parser definitions).
      for (const grammar of this.activeInspect.grammars) {
        const hasMatch =
          !this.filterQuery ||
          this.matchesFilter(grammar.name) ||
          grammar.rules.some((r) => this.matchesFilter(r.name, grammar.name)) ||
          grammar.parametrizedParsers.some((m) =>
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

    return roots;
  }

  private buildStandaloneAndInlineNodes(
    filePath: string,
    standalones: StandaloneParserPayload[],
    discovered: DiscoveredParserPayload[],
    grammars: GrammarPayload[],
  ): ParsersNode[] {
    const nodes: ParsersNode[] = [];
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
// TreeView 2: Parser Inspector (Pin support; Properties first, then 4 SVG groups)
// =============================================================================

export type ParserInspectorSvgIcon =
  | 'first-consumers'
  | 'following-consumers'
  | 'incoming-references'
  | 'outgoing-references';

export type ParserInspectorNode =
  | {
      kind: 'group';
      id: string;
      label: string;
      description?: string;
      icon: { kind: 'theme'; id: string } | { kind: 'svg'; name: ParserInspectorSvgIcon };
      children: ParserInspectorNode[];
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
      kind: 'refParser';
      direction: 'incoming' | 'outgoing';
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

export class ParserInspectorTreeDataProvider
  implements vscode.TreeDataProvider<ParserInspectorNode>
{
  private readonly onDidChangeTreeDataEmitter = new vscode.EventEmitter<
    ParserInspectorNode | undefined
  >();
  public readonly onDidChangeTreeData = this.onDidChangeTreeDataEmitter.event;

  private target: {
    filePath: string;
    grammarName: string;
    ruleName: string;
  } | null = null;
  private currentResult: RuleSetsResult | null = null;
  private lastError: string | null = null;
  private pinned = false;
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

  get isPinned(): boolean {
    return this.pinned;
  }

  setPinned(pinned: boolean): void {
    this.pinned = pinned;
    this.syncContextKeys();
  }

  syncContextKeys(): void {
    void vscode.commands.executeCommand(
      'setContext',
      'petitparser.parserInspector.pinned',
      this.pinned,
    );
  }

  clear(options: { force?: boolean } = {}): void {
    if (this.pinned && !options.force) return;
    this.target = null;
    this.currentResult = null;
    this.lastError = null;
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  async followParser(target: {
    filePath: string;
    grammarName?: string;
    ruleName: string;
  }): Promise<void> {
    if (this.pinned) return;
    await this.inspectParser(target);
  }

  async inspectParser(target: {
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
    await this.inspectParser(saved);
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  private resolveSvgIcon(name: ParserInspectorSvgIcon): {
    light: vscode.Uri;
    dark: vscode.Uri;
  } {
    return {
      light: vscode.Uri.joinPath(
        this.extensionUri,
        'resources',
        'icons',
        'light',
        `${name}.svg`,
      ),
      dark: vscode.Uri.joinPath(
        this.extensionUri,
        'resources',
        'icons',
        'dark',
        `${name}.svg`,
      ),
    };
  }

  getTreeItem(element: ParserInspectorNode): vscode.TreeItem {
    switch (element.kind) {
      case 'group': {
        const item = new vscode.TreeItem(
          element.label,
          element.collapsibleState ?? vscode.TreeItemCollapsibleState.Expanded,
        );
        item.id = element.id;
        item.description = element.description;
        item.iconPath =
          element.icon.kind === 'theme'
            ? new vscode.ThemeIcon(element.icon.id)
            : this.resolveSvgIcon(element.icon.name);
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
          item.tooltip = formatSpanTooltip(element.span);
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
        item.tooltip = t.span
          ? formatSpanTooltip(t.span)
          : t.owningRule
            ? `${t.label} from ${t.owningRule}()`
            : t.label;
        if (t.span) {
          item.command = {
            title: 'Jump to Consumer',
            command: 'petitparser._revealSpan',
            arguments: [t.span],
          };
        }
        return item;
      }
      case 'refParser': {
        const item = new vscode.TreeItem(
          element.ruleName,
          vscode.TreeItemCollapsibleState.None,
        );
        item.iconPath = this.resolveSvgIcon(
          element.direction === 'incoming'
            ? 'incoming-references'
            : 'outgoing-references',
        );
        item.tooltip = `Inspect ${element.ruleName}()`;
        item.command = {
          title: 'Inspect Referenced Parser',
          command: 'petitparser.inspectParser',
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
        item.tooltip = formatSpanTooltip(element.span);
        item.command = {
          title: 'Jump to Call Site',
          command: 'petitparser._revealSpan',
          arguments: [element.span],
        };
        return item;
      }
    }
  }

  getChildren(element?: ParserInspectorNode): ParserInspectorNode[] {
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
      const nodes: ParserInspectorNode[] = [
        {
          kind: 'property',
          label:
            res.errorKind === 'parametrized_parser'
              ? 'Parametrized Parser'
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
          icon: { kind: 'svg', name: 'incoming-references' },
          children: res.callSites.map((span, idx) => ({
            kind: 'callSite',
            label: formatSpanLocation(span, idx),
            span,
          })),
        });
      }
      return nodes;
    }

    const incomingChildren: ParserInspectorNode[] = [
      ...res.callers.map(
        (name): ParserInspectorNode => ({
          kind: 'refParser',
          direction: 'incoming',
          ruleName: name,
          grammarName: res.grammarName,
          filePath: this.target!.filePath,
        }),
      ),
      ...res.callSites.map(
        (span, idx): ParserInspectorNode => ({
          kind: 'callSite',
          label: formatSpanLocation(span, idx),
          span,
        }),
      ),
    ];

    // Properties directly at the top level, followed by First consumers,
    // Following consumers, Incoming references, and Outgoing references.
    return [
      {
        kind: 'property',
        label: 'Parser',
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
            ? 'Cyclic (↻)'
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
      {
        kind: 'group',
        id: `first:${res.grammarName}:${res.ruleName}`,
        label: 'First consumers',
        description: `${res.firstSet.length}`,
        icon: { kind: 'svg', name: 'first-consumers' },
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children:
          res.firstSet.length > 0
            ? res.firstSet.map((terminal) => ({ kind: 'terminal', terminal }))
            : [{ kind: 'property', label: '(empty)', value: '', icon: 'dash' }],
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
            : [{ kind: 'property', label: '(empty)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: `incoming:${res.grammarName}:${res.ruleName}`,
        label: 'Incoming references',
        description:
          res.callers.length === 0 && res.callSites.length === 0
            ? '0'
            : `${res.callers.length} parser${res.callers.length === 1 ? '' : 's'} · ${res.callSites.length} site${res.callSites.length === 1 ? '' : 's'}`,
        icon: { kind: 'svg', name: 'incoming-references' },
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children:
          incomingChildren.length > 0
            ? incomingChildren
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: `outgoing:${res.grammarName}:${res.ruleName}`,
        label: 'Outgoing references',
        description: `${res.callees.length}`,
        icon: { kind: 'svg', name: 'outgoing-references' },
        collapsibleState: vscode.TreeItemCollapsibleState.Collapsed,
        children:
          res.callees.length > 0
            ? res.callees.map((name) => ({
                kind: 'refParser',
                direction: 'outgoing',
                ruleName: name,
                grammarName: res.grammarName,
                filePath: this.target!.filePath,
              }))
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
    ];
  }
}

// =============================================================================
// Formatting helpers
// =============================================================================

function parserStatusIcon(
  parser: GrammarRuleSummaryPayload,
): vscode.ThemeIcon {
  if (parser.isLeftRecursive) {
    return new vscode.ThemeIcon(
      'error',
      new vscode.ThemeColor('problemsErrorIcon.foreground'),
    );
  }
  if (!parser.isReachableFromStart) {
    return new vscode.ThemeIcon('circle-slash');
  }
  if (parser.isCyclic) {
    return new vscode.ThemeIcon(
      'sync',
      new vscode.ThemeColor('problemsWarningIcon.foreground'),
    );
  }
  if (parser.isNullable) {
    return new vscode.ThemeIcon('circle-outline');
  }
  return new vscode.ThemeIcon('symbol-method');
}

function buildParserTooltip(parser: GrammarRuleSummaryPayload): string {
  const lines = [`${parser.displayName}()`];
  const flags: string[] = [];
  if (parser.isNullable) flags.push('nullable (ε)');
  if (parser.isLeftRecursive) flags.push('left-recursive (↻)');
  else if (parser.isCyclic) flags.push('cyclic (↻)');
  if (!parser.isReachableFromStart) flags.push('unreachable from start()');
  if (parser.hasOpaque) flags.push('contains OpaqueParser');
  if (!parser.isDeclaredHere) flags.push('inherited from mixin/superclass');
  if (flags.length > 0) lines.push(`Status: ${flags.join(', ')}`);
  if (parser.callers.length > 0) {
    lines.push(`Incoming references: ${parser.callers.join(', ')}`);
  }
  if (parser.callees.length > 0) {
    lines.push(`Outgoing references: ${parser.callees.join(', ')}`);
  }
  return lines.join('\n');
}

function formatSpanLocation(span: SpanPayload, index: number): string {
  const base = path.basename(span.filePath);
  if (span.line !== undefined) {
    const col = span.column !== undefined ? `:${span.column}` : '';
    return `${base}:${span.line}${col}`;
  }
  return `${base} #${index + 1}`;
}

function formatSpanTooltip(span: SpanPayload): string {
  if (span.line !== undefined) {
    const col = span.column !== undefined ? `:${span.column}` : '';
    return `${span.filePath}:${span.line}${col}`;
  }
  return span.filePath;
}
