import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vscode from 'vscode';

import { RecommendationDiagnosticsManager } from './diagnostics';
import {
  buildInspectorProperties,
  INSPECTOR_GROUP_IDS,
  InspectorExpansionState,
} from './inspectorExpansion';
import {
  collectVisibleStandaloneParsers,
  formatWorkspaceFileLabel,
  isEmptyInspectResult,
  isExcludedWorkspaceDartPath,
  looksLikePetitParserDefinitionFile,
  WORKSPACE_DART_EXCLUDE,
} from './parsersTreeCore';
import { PetitParserServerClient } from './serverClient';
import {
  AttributedTerminalPayload,
  GrammarPayload,
  GrammarRuleSummaryPayload,
  InspectGrammarResult,
  ParametrizedParserPayload,
  RuleSetsResult,
  SpanPayload,
} from './types';

// =============================================================================
// TreeView 1: Parsers
//   Files → (Grammar definitions → (Parsers | Parametrized parsers)*
//            | Parser declarations)*
// =============================================================================

const FILE_SORT_COLLATOR = new Intl.Collator(undefined, {
  numeric: true,
  sensitivity: 'base',
});
const SCAN_CONCURRENCY = 16;

export type ParsersNode =
  | {
      kind: 'file';
      filePath: string;
      label: string;
      description: string;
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

  private readonly discoveredFiles = new Set<string>();
  private readonly inspectCache = new Map<string, InspectGrammarResult>();
  private readonly inflightInspect = new Map<
    string,
    Promise<InspectGrammarResult>
  >();
  private readonly fileErrors = new Map<string, string>();
  private readonly expansionState = new InspectorExpansionState();

  private workspaceScanned = false;
  private scanPromise: Promise<void> | null = null;
  private activeFilePath: string | null = null;

  constructor(
    private readonly serverClient: PetitParserServerClient,
    private readonly diagnostics?: RecommendationDiagnosticsManager,
  ) {}

  get currentInspect(): InspectGrammarResult | null {
    return this.activeFilePath
      ? (this.inspectCache.get(this.activeFilePath) ?? null)
      : null;
  }

  get currentFilePath(): string | null {
    return this.activeFilePath;
  }

  setNodeExpanded(nodeId: string, expanded: boolean): void {
    this.expansionState.setExpanded(nodeId, expanded);
  }

  async refreshForEditor(editor: vscode.TextEditor | undefined): Promise<void> {
    if (
      !editor ||
      editor.document.languageId !== 'dart' ||
      editor.document.uri.scheme !== 'file' ||
      !looksLikePetitParserDefinitionFile(editor.document.getText())
    ) {
      if (this.activeFilePath !== null) {
        this.activeFilePath = null;
        this.onDidChangeTreeDataEmitter.fire(undefined);
      }
      return;
    }

    const filePath = path.resolve(editor.document.uri.fsPath);
    this.activeFilePath = filePath;
    this.discoveredFiles.add(filePath);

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
      this.fileErrors.delete(filePath);
      this.inspectCache.set(filePath, inspect);
      this.diagnostics?.updateForFile(filePath, discovery.recommendations);
    } catch (err) {
      if (this.activeFilePath !== filePath) return;
      const message = String(err);
      this.fileErrors.set(filePath, message);
      this.serverClient.output.appendLine(
        `[tree:parsers] Failed for ${filePath}: ${message}`,
      );
    }
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  handleDocumentEditedOrSaved(filePath: string, text: string): void {
    const resolved = path.resolve(filePath);
    const roots = this.getWorkspaceRoots();
    const isPetitParser = looksLikePetitParserDefinitionFile(text);
    const excluded = isExcludedWorkspaceDartPath(resolved, roots);

    let changed = this.invalidateWithDependents(resolved);
    this.fileErrors.delete(resolved);

    if (isPetitParser && (!excluded || resolved === this.activeFilePath)) {
      if (!this.discoveredFiles.has(resolved)) {
        this.discoveredFiles.add(resolved);
        changed = true;
      }
    } else if (!isPetitParser && resolved !== this.activeFilePath) {
      if (this.discoveredFiles.delete(resolved)) {
        changed = true;
      }
      this.diagnostics?.clearForFile(resolved);
    }

    if (changed) {
      this.onDidChangeTreeDataEmitter.fire(undefined);
    }
  }

  async handleFileCreatedOrChanged(filePath: string): Promise<void> {
    const resolved = path.resolve(filePath);
    const text = await this.readTextPreferOpen(resolved);
    if (text === null) return;
    this.handleDocumentEditedOrSaved(resolved, text);
  }

  handleFileDeleted(filePath: string): void {
    const resolved = path.resolve(filePath);
    const hadFile = this.discoveredFiles.delete(resolved);
    const hadCache = this.invalidateWithDependents(resolved);
    this.inflightInspect.delete(resolved);
    this.fileErrors.delete(resolved);
    this.diagnostics?.clearForFile(resolved);
    if (this.activeFilePath === resolved) {
      this.activeFilePath = null;
    }
    if (hadFile || hadCache) {
      this.onDidChangeTreeDataEmitter.fire(undefined);
    }
  }

  async refreshAll(): Promise<void> {
    this.inspectCache.clear();
    this.inflightInspect.clear();
    this.fileErrors.clear();
    this.workspaceScanned = false;
    this.scanPromise = null;
    await this.scanWorkspaceFiles();
    const active = vscode.window.activeTextEditor;
    if (
      active &&
      active.document.languageId === 'dart' &&
      active.document.uri.scheme === 'file' &&
      looksLikePetitParserDefinitionFile(active.document.getText())
    ) {
      await this.refreshForEditor(active);
      return;
    }
    this.onDidChangeTreeDataEmitter.fire(undefined);
  }

  dispose(): void {
    this.onDidChangeTreeDataEmitter.dispose();
  }

  getTreeItem(element: ParsersNode): vscode.TreeItem {
    switch (element.kind) {
      case 'file': {
        const key = path.resolve(element.filePath);
        const id = `file:${key}`;
        const defaultExpanded = key === this.activeFilePath;
        const item = new vscode.TreeItem(
          element.label,
          this.expansionState.isExpanded(id, defaultExpanded)
            ? vscode.TreeItemCollapsibleState.Expanded
            : vscode.TreeItemCollapsibleState.Collapsed,
        );
        item.id = id;
        item.resourceUri = vscode.Uri.file(element.filePath);
        item.iconPath = vscode.ThemeIcon.File;
        item.description = element.description || undefined;
        item.contextValue = 'file';
        item.tooltip = element.filePath;
        item.command = {
          title: 'Open File',
          command: 'petitparser._openFile',
          arguments: [element.filePath],
        };
        return item;
      }
      case 'grammar': {
        const g = element.grammar;
        const key = path.resolve(element.filePath);
        const id = `grammar:${key}:${g.name}`;
        const item = new vscode.TreeItem(
          g.name,
          this.expansionState.isExpanded(id, true)
            ? vscode.TreeItemCollapsibleState.Expanded
            : vscode.TreeItemCollapsibleState.Collapsed,
        );
        item.id = id;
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
        item.iconPath = new vscode.ThemeIcon('symbol-variable');
        item.contextValue = 'standalone';
        item.tooltip = `${element.displayName}\n${desc}\n${element.filePath}`;
        item.command = {
          title: 'Select Parser',
          command: 'petitparser._selectStandalone',
          arguments: [
            {
              filePath: element.filePath,
              parserName: element.parserName,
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

  async getChildren(element?: ParsersNode): Promise<ParsersNode[]> {
    if (!element) {
      if (!this.workspaceScanned) {
        await this.scanWorkspaceFiles();
      }
      const roots = this.getWorkspaceRoots();
      const candidates = new Set<string>(this.discoveredFiles);
      if (this.activeFilePath) {
        candidates.add(this.activeFilePath);
      }
      const entries: Array<{
        filePath: string;
        label: string;
        description: string;
        sortKey: string;
      }> = [];
      for (const filePath of candidates) {
        const formatted = formatWorkspaceFileLabel(filePath, roots);
        entries.push({ filePath, ...formatted });
      }
      entries.sort((a, b) => FILE_SORT_COLLATOR.compare(a.sortKey, b.sortKey));
      return entries.map((e) => ({
        kind: 'file',
        filePath: e.filePath,
        label: e.label,
        description: e.description,
      }));
    }

    if (element.kind === 'file') {
      const key = path.resolve(element.filePath);
      let inspect = this.inspectCache.get(key);
      if (!inspect) {
        try {
          inspect = await this.loadInspectForFile(key);
        } catch (err) {
          const message = String(err);
          this.fileErrors.set(key, message);
          return [
            {
              kind: 'info',
              id: `error:${key}`,
              label: 'Analysis error',
              description: message,
              icon: 'error',
            },
          ];
        }
      }
      if (isEmptyInspectResult(inspect)) {
        return [
          {
            kind: 'info',
            id: `empty:${key}`,
            label: 'No parser definitions',
            icon: 'info',
          },
        ];
      }

      const children: ParsersNode[] = [];
      for (const grammar of inspect.grammars) {
        children.push({
          kind: 'grammar',
          filePath: key,
          grammar,
        });
      }
      for (const s of collectVisibleStandaloneParsers(inspect)) {
        const displayName = s.enclosingName
          ? `${s.enclosingName}.${s.name}`
          : s.name;
        const badges: string[] = [`${s.nodeCount} nodes`];
        if (s.hasOpaque) badges.push('opaque');
        children.push({
          kind: 'standalone',
          filePath: key,
          parserName: displayName,
          displayName,
          detail: s.kind,
          span: s.span,
          badges,
        });
      }
      return children;
    }

    if (element.kind === 'grammar') {
      const nodes: ParsersNode[] = [];
      for (const parser of element.grammar.rules) {
        nodes.push({
          kind: 'parser',
          filePath: element.filePath,
          grammarName: element.grammar.name,
          parser,
        });
      }
      for (const parser of element.grammar.parametrizedParsers) {
        nodes.push({
          kind: 'parametrizedParser',
          filePath: element.filePath,
          grammarName: element.grammar.name,
          parser,
        });
      }
      return nodes;
    }

    return [];
  }

  private getWorkspaceRoots(): string[] {
    return (vscode.workspace.workspaceFolders ?? []).map((f) => f.uri.fsPath);
  }

  private invalidateWithDependents(resolvedPath: string): boolean {
    let changed = this.inspectCache.delete(resolvedPath);
    for (const [cachedPath, inspect] of Array.from(this.inspectCache.entries())) {
      if (
        inspect.resolvedDependencies.some(
          (dep) => path.resolve(dep) === resolvedPath,
        )
      ) {
        this.inspectCache.delete(cachedPath);
        changed = true;
      }
    }
    return changed;
  }

  private async readTextPreferOpen(filePath: string): Promise<string | null> {
    const resolved = path.resolve(filePath);
    const openDoc = vscode.workspace.textDocuments.find(
      (doc) =>
        doc.uri.scheme === 'file' && path.resolve(doc.uri.fsPath) === resolved,
    );
    if (openDoc) {
      return openDoc.getText();
    }
    try {
      return await fs.promises.readFile(resolved, 'utf8');
    } catch {
      return null;
    }
  }

  private async scanWorkspaceFiles(): Promise<void> {
    if (this.scanPromise) {
      return this.scanPromise;
    }
    const run = async (): Promise<void> => {
      const nextFiles = new Set<string>();
      const uris = await vscode.workspace.findFiles(
        '**/*.dart',
        WORKSPACE_DART_EXCLUDE,
      );
      const openTextByPath = new Map<string, string>();
      for (const doc of vscode.workspace.textDocuments) {
        if (doc.uri.scheme === 'file' && doc.languageId === 'dart') {
          openTextByPath.set(path.resolve(doc.uri.fsPath), doc.getText());
        }
      }

      for (let i = 0; i < uris.length; i += SCAN_CONCURRENCY) {
        const batch = uris.slice(i, i + SCAN_CONCURRENCY);
        await Promise.all(
          batch.map(async (uri) => {
            const resolved = path.resolve(uri.fsPath);
            let text = openTextByPath.get(resolved);
            if (text === undefined) {
              try {
                text = await fs.promises.readFile(resolved, 'utf8');
              } catch {
                return;
              }
            }
            if (looksLikePetitParserDefinitionFile(text)) {
              nextFiles.add(resolved);
            }
          }),
        );
      }

      this.discoveredFiles.clear();
      for (const f of nextFiles) {
        this.discoveredFiles.add(f);
      }
      if (this.activeFilePath) {
        this.discoveredFiles.add(this.activeFilePath);
      }
      this.workspaceScanned = true;
      this.scanPromise = null;
    };

    this.scanPromise = run();
    return this.scanPromise;
  }

  private async loadInspectForFile(
    resolvedPath: string,
  ): Promise<InspectGrammarResult> {
    const existing = this.inflightInspect.get(resolvedPath);
    if (existing) {
      return existing;
    }
    const task = (async (): Promise<InspectGrammarResult> => {
      const openDoc = vscode.workspace.textDocuments.find(
        (doc) =>
          doc.uri.scheme === 'file' &&
          path.resolve(doc.uri.fsPath) === resolvedPath,
      );
      if (openDoc?.isDirty) {
        await this.serverClient.syncOverlay(resolvedPath, openDoc.getText());
      }
      const inspect = await this.serverClient.inspectGrammar({
        filePath: resolvedPath,
      });
      this.fileErrors.delete(resolvedPath);
      this.inspectCache.set(resolvedPath, inspect);
      return inspect;
    })();
    this.inflightInspect.set(resolvedPath, task);
    try {
      return await task;
    } finally {
      this.inflightInspect.delete(resolvedPath);
    }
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
      tooltip?: string;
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
  private readonly expansionState = new InspectorExpansionState();

  constructor(
    private readonly serverClient: PetitParserServerClient,
    private readonly extensionUri: vscode.Uri,
  ) {}

  setGroupExpanded(groupId: string, expanded: boolean): void {
    this.expansionState.setExpanded(groupId, expanded);
  }

  private collapsibleStateFor(
    groupId: string,
    defaultExpanded = false,
  ): vscode.TreeItemCollapsibleState {
    return this.expansionState.isExpanded(groupId, defaultExpanded)
      ? vscode.TreeItemCollapsibleState.Expanded
      : vscode.TreeItemCollapsibleState.Collapsed;
  }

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
        item.tooltip = element.span
          ? formatSpanTooltip(element.span)
          : element.tooltip;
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
          id: INSPECTOR_GROUP_IDS.parametrizedCallSites,
          label: 'Call sites',
          description: `${res.callSites.length}`,
          icon: { kind: 'svg', name: 'incoming-references' },
          collapsibleState: this.collapsibleStateFor(
            INSPECTOR_GROUP_IDS.parametrizedCallSites,
            true,
          ),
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

    // Properties directly at the top level (Name, Type, Nullable, Recursion,
    // Reachable, Fidelity), followed by First consumers, Following consumers,
    // Incoming references, and Outgoing references.
    return [
      ...buildInspectorProperties(res).map(
        (prop): ParserInspectorNode => ({ kind: 'property', ...prop }),
      ),
      {
        kind: 'group',
        id: INSPECTOR_GROUP_IDS.first,
        label: 'First consumers',
        description: `${res.firstSet.length}`,
        icon: { kind: 'svg', name: 'first-consumers' },
        collapsibleState: this.collapsibleStateFor(INSPECTOR_GROUP_IDS.first),
        children:
          res.firstSet.length > 0
            ? res.firstSet.map((terminal) => ({ kind: 'terminal', terminal }))
            : [{ kind: 'property', label: '(empty)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: INSPECTOR_GROUP_IDS.follow,
        label: 'Following consumers',
        description: `${res.followSet.length}`,
        icon: { kind: 'svg', name: 'following-consumers' },
        collapsibleState: this.collapsibleStateFor(INSPECTOR_GROUP_IDS.follow),
        children:
          res.followSet.length > 0
            ? res.followSet.map((terminal) => ({ kind: 'terminal', terminal }))
            : [{ kind: 'property', label: '(empty)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: INSPECTOR_GROUP_IDS.incoming,
        label: 'Incoming references',
        description:
          res.callers.length === 0 && res.callSites.length === 0
            ? '0'
            : `${res.callers.length} parser${res.callers.length === 1 ? '' : 's'} · ${res.callSites.length} site${res.callSites.length === 1 ? '' : 's'}`,
        icon: { kind: 'svg', name: 'incoming-references' },
        collapsibleState: this.collapsibleStateFor(INSPECTOR_GROUP_IDS.incoming),
        children:
          incomingChildren.length > 0
            ? incomingChildren
            : [{ kind: 'property', label: '(none)', value: '', icon: 'dash' }],
      },
      {
        kind: 'group',
        id: INSPECTOR_GROUP_IDS.outgoing,
        label: 'Outgoing references',
        description: `${res.callees.length}`,
        icon: { kind: 'svg', name: 'outgoing-references' },
        collapsibleState: this.collapsibleStateFor(INSPECTOR_GROUP_IDS.outgoing),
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
