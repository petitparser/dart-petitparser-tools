import * as path from 'node:path';
import * as vscode from 'vscode';

import { PetitParserCodeLensProvider } from './codeLensProvider';
import { PetitParserDebugLauncher } from './debugLauncher';
import { PetitParserMcpProvider } from './mcpProvider';
import {
  disposeNavigationResources,
  findRuleAtPosition,
  revealSpan,
} from './navigation';
import { OnboardingManager } from './onboarding';
import { PlaygroundPanelManager } from './playgroundPanel';
import { PetitParserServerClient } from './serverClient';
import {
  ProductionsNode,
  ProductionsTreeDataProvider,
  RuleInspectorTreeDataProvider,
} from './treeViews';
import {
  looksLikePetitParserDart,
  SpanPayload,
  VisualizerTab,
  VisualizerTarget,
} from './types';
import { VisualizerPanelManager } from './visualizerPanel';

export function activate(context: vscode.ExtensionContext): void {
  const output = vscode.window.createOutputChannel('PetitParser Tools');
  const serverClient = new PetitParserServerClient(context, output);
  const onboarding = new OnboardingManager(context, serverClient);
  const codeLensProvider = new PetitParserCodeLensProvider(serverClient);
  const productionsProvider = new ProductionsTreeDataProvider(serverClient);
  const ruleInspectorProvider = new RuleInspectorTreeDataProvider(serverClient);
  const visualizer = new VisualizerPanelManager(context, serverClient);
  const playground = new PlaygroundPanelManager(context, serverClient);
  const debugLauncher = new PetitParserDebugLauncher(serverClient, {
    isSessionLiveDartApproved: () => playground.isSessionLiveDartApproved,
    approveSessionLiveDart: () => playground.approveSessionLiveDart(),
    configureFactory: (target) =>
      playground.configureLiveDartFactory(target, {
        switchPlaygroundToLive: false,
      }),
  });
  playground.setDebugInDartHandler(async (req) => {
    await debugLauncher.launch({
      target: req.target,
      input: req.input,
      optimized: req.optimized,
      promptForInput: false,
    });
  });
  const mcpProvider = new PetitParserMcpProvider(context, serverClient);

  const productionsView = vscode.window.createTreeView(
    'petitparser.productions',
    {
      treeDataProvider: productionsProvider,
      showCollapseAll: true,
    },
  );
  const ruleInspectorView = vscode.window.createTreeView(
    'petitparser.ruleInspector',
    {
      treeDataProvider: ruleInspectorProvider,
      showCollapseAll: true,
    },
  );

  context.subscriptions.push(
    output,
    serverClient,
    codeLensProvider,
    productionsProvider,
    ruleInspectorProvider,
    productionsView,
    ruleInspectorView,
    visualizer,
    playground,
    debugLauncher,
    mcpProvider,
    vscode.languages.registerCodeLensProvider(
      { language: 'dart', scheme: 'file' },
      codeLensProvider,
    ),
  );

  // ---------------------------------------------------------------------------
  // Internal navigation commands (used by TreeView items)
  // ---------------------------------------------------------------------------

  context.subscriptions.push(
    vscode.commands.registerCommand(
      'petitparser._revealSpan',
      async (span?: SpanPayload) => {
        if (span) {
          await revealSpan(span);
        }
      },
    ),
    vscode.commands.registerCommand(
      'petitparser._selectAndRevealRule',
      async (payload?: {
        filePath: string;
        grammarName: string;
        ruleName: string;
        span?: SpanPayload;
      }) => {
        if (!payload) return;
        if (payload.span) {
          await revealSpan(payload.span);
        }
        await ruleInspectorProvider.inspectRule({
          filePath: payload.filePath,
          grammarName: payload.grammarName,
          ruleName: payload.ruleName,
        });
        if (visualizer.isOpen) {
          await visualizer.syncCursorRule(
            payload.filePath,
            payload.grammarName,
            payload.ruleName,
          );
        }
      },
    ),
  );

  // ---------------------------------------------------------------------------
  // Onboarding & lifecycle commands
  // ---------------------------------------------------------------------------

  context.subscriptions.push(
    vscode.commands.registerCommand('petitparser.enableInProject', () =>
      onboarding.enableInProject({ recommendForTeam: false }),
    ),
    vscode.commands.registerCommand(
      'petitparser.enableInProjectWithRecommendation',
      () => onboarding.enableInProject({ recommendForTeam: true }),
    ),
    vscode.commands.registerCommand('petitparser.configureAnalyzerLints', () =>
      onboarding.configureAnalyzerLints(),
    ),
    vscode.commands.registerCommand('petitparser.removeFromProject', () =>
      onboarding.removeFromProject(),
    ),
    vscode.commands.registerCommand('petitparser.restartIdeServer', async () => {
      await serverClient.restart();
      codeLensProvider.refresh();
      await productionsProvider.refreshForEditor(vscode.window.activeTextEditor);
      await ruleInspectorProvider.refresh();
      void vscode.window.showInformationMessage(
        'PetitParser IDE server restarted.',
      );
    }),
  );

  // ---------------------------------------------------------------------------
  // Visualizer, Playground, Rule Inspector & Discovery commands
  // ---------------------------------------------------------------------------

  const openVisualizerTab = async (
    arg: unknown,
    tab?: VisualizerTab,
  ): Promise<void> => {
    const target = resolveCommandTarget(arg, productionsProvider);
    if (!target) {
      void vscode.window.showInformationMessage(
        'Open a Dart file importing package:petitparser first.',
      );
      return;
    }
    await visualizer.open(target, tab);
  };

  context.subscriptions.push(
    vscode.commands.registerCommand('petitparser.openVisualizer', (arg?: unknown) =>
      openVisualizerTab(arg),
    ),
    vscode.commands.registerCommand('petitparser.openRailroad', (arg?: unknown) =>
      openVisualizerTab(arg, 'railroad'),
    ),
    vscode.commands.registerCommand(
      'petitparser.openDependencyGraph',
      (arg?: unknown) => openVisualizerTab(arg, 'dependency'),
    ),
    vscode.commands.registerCommand(
      'petitparser.openOptimizerDiff',
      (arg?: unknown) => openVisualizerTab(arg, 'optimizer'),
    ),
    vscode.commands.registerCommand(
      'petitparser.openPlayground',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        await playground.open(target);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.debugInDart',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        const sameFileAsPlayground =
          Boolean(playground.currentFilePath) &&
          path.resolve(playground.currentFilePath) ===
            path.resolve(target.filePath);
        await debugLauncher.launch({
          target,
          promptForInput: true,
          defaultInput: sameFileAsPlayground ? playground.currentInput : '',
          optimized: sameFileAsPlayground ? playground.currentOptimized : false,
        });
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.generateSample',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        await playground.openWithGeneratedSample(target);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.saveSampleAsTest',
      async () => {
        await playground.saveCurrentSampleAsTest();
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.configureLiveDartFactory',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        await playground.configureLiveDartFactory(target ?? undefined);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.restartLiveDartRunner',
      async () => {
        if (serverClient.isRunning) {
          await serverClient.disposeLiveDartRunners();
        }
        void vscode.window.showInformationMessage(
          'Warm Live Dart runners stopped; a fresh runner will start on the next Live Dart run.',
        );
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.inspectRule',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target || !target.ruleName) {
          void vscode.window.showInformationMessage(
            'Place the cursor on a GrammarDefinition production or select one in Productions & Parsers.',
          );
          return;
        }
        await ruleInspectorProvider.inspectRule({
          filePath: target.filePath,
          grammarName: target.grammarName,
          ruleName: target.ruleName,
        });
        await vscode.commands.executeCommand('petitparser.ruleInspector.focus');
      },
    ),
    vscode.commands.registerCommand('petitparser.refreshTrees', async () => {
      codeLensProvider.refresh();
      await productionsProvider.refreshForEditor(vscode.window.activeTextEditor);
      await ruleInspectorProvider.refresh();
    }),
    vscode.commands.registerCommand(
      'petitparser.filterProductions',
      async () => {
        const query = await vscode.window.showInputBox({
          title: 'Filter Productions, Parsers & Recommendations',
          prompt: 'Enter substring to filter by rule, parser, or recommendation code',
          value: productionsProvider.currentFilter,
        });
        if (query !== undefined) {
          productionsProvider.setFilter(query);
        }
      },
    ),
    vscode.commands.registerCommand('petitparser.clearProductionsFilter', () => {
      productionsProvider.setFilter('');
    }),
    vscode.commands.registerCommand(
      'petitparser.scanWorkspaceParsers',
      async () => {
        const folders = vscode.workspace.workspaceFolders;
        if (!folders || folders.length === 0) {
          void vscode.window.showWarningMessage(
            'Open a Dart workspace folder to scan for parsers.',
          );
          return;
        }

        let targetDir = folders[0].uri.fsPath;
        if (folders.length > 1) {
          const picked = await vscode.window.showQuickPick(
            folders.map((f) => ({
              label: f.name,
              description: f.uri.fsPath,
              fsPath: f.uri.fsPath,
            })),
            { placeHolder: 'Select workspace folder to scan for PetitParser parsers' },
          );
          if (!picked) return;
          targetDir = picked.fsPath;
        }

        await vscode.window.withProgress(
          {
            location: vscode.ProgressLocation.Notification,
            title: 'Scanning workspace for PetitParser parsers...',
          },
          async () => {
            const report = await productionsProvider.scanWorkspace(targetDir);
            void vscode.window.showInformationMessage(
              `Discovered ${report.summary.parserCount} parser(s) in ${report.summary.clusterCount} cluster(s) with ${report.summary.recommendationCount} recommendation(s).`,
            );
          },
        );
      },
    ),
  );

  // ---------------------------------------------------------------------------
  // Document overlay sync, active editor tracking & cursor sync
  // ---------------------------------------------------------------------------

  const overlayTimers = new Map<string, NodeJS.Timeout>();
  let cursorTimer: NodeJS.Timeout | undefined;

  const isPetitParserEditor = (
    editor: vscode.TextEditor | undefined,
  ): editor is vscode.TextEditor =>
    Boolean(
      editor &&
        editor.document.languageId === 'dart' &&
        editor.document.uri.scheme === 'file' &&
        looksLikePetitParserDart(editor.document.getText()),
    );

  const findVisiblePetitParserEditor = (): vscode.TextEditor | undefined => {
    const currentPath = productionsProvider.currentFilePath;
    if (currentPath) {
      const same = vscode.window.visibleTextEditors.find(
        (e) =>
          isPetitParserEditor(e) && e.document.uri.fsPath === currentPath,
      );
      if (same) return same;
    }
    return vscode.window.visibleTextEditors.find((e) =>
      isPetitParserEditor(e),
    );
  };

  const updateActiveEditorState = async (
    editor: vscode.TextEditor | undefined,
  ): Promise<void> => {
    // When focus moves to a Webview (Visualizer / Playground) or Output panel,
    // VS Code fires `onDidChangeActiveTextEditor(undefined)`. Preserve the
    // sidebar TreeViews as long as a PetitParser editor remains visible (or a
    // PetitParser Webview is open).
    if (!editor) {
      const visible = findVisiblePetitParserEditor();
      serverClient.setClientState({ hasActiveEditor: Boolean(visible) });
      if (visible && productionsProvider.currentFilePath !== visible.document.uri.fsPath) {
        await productionsProvider.refreshForEditor(visible);
        syncCursorFromEditor(visible);
      }
      return;
    }

    const isPetitParser = isPetitParserEditor(editor);
    serverClient.setClientState({ hasActiveEditor: isPetitParser });

    if (isPetitParser) {
      void onboarding.maybePromptForOnboarding();
      await productionsProvider.refreshForEditor(editor);
      syncCursorFromEditor(editor);
    } else if (productionsProvider.currentFilePath !== null) {
      await productionsProvider.refreshForEditor(undefined);
      ruleInspectorProvider.clear();
    }
  };

  const syncCursorFromEditor = (editor: vscode.TextEditor): void => {
    const inspect = productionsProvider.currentInspect;
    if (!inspect) return;
    if (
      editor.document.languageId !== 'dart' ||
      editor.document.uri.scheme !== 'file'
    ) {
      return;
    }
    const filePath = editor.document.uri.fsPath;
    const pos = editor.selection.active;
    const offset = editor.document.offsetAt(pos);
    const match = findRuleAtPosition(inspect, filePath, offset, pos.line + 1);
    if (!match) return;

    void ruleInspectorProvider.inspectRule({
      filePath,
      grammarName: match.grammarName,
      ruleName: match.ruleName,
    });
    if (!match.isMacro && visualizer.isOpen) {
      void visualizer.syncCursorRule(
        filePath,
        match.grammarName,
        match.ruleName,
      );
    }
  };

  context.subscriptions.push(
    vscode.window.onDidChangeActiveTextEditor((editor) => {
      void updateActiveEditorState(editor);
    }),

    vscode.window.onDidChangeTextEditorSelection((event) => {
      if (
        event.textEditor.document.languageId !== 'dart' ||
        event.textEditor.document.uri.scheme !== 'file'
      ) {
        return;
      }
      if (cursorTimer) clearTimeout(cursorTimer);
      cursorTimer = setTimeout(() => {
        syncCursorFromEditor(event.textEditor);
      }, 180);
    }),

    vscode.workspace.onDidChangeTextDocument((event) => {
      if (event.contentChanges.length === 0) return;
      const doc = event.document;
      if (doc.languageId !== 'dart' || doc.uri.scheme !== 'file') return;
      const text = doc.getText();
      const filePath = doc.uri.fsPath;
      const isPetitParser = looksLikePetitParserDart(text);
      const watchedByPlayground = playground.isWatchingFile(filePath);
      if (!isPetitParser && !watchedByPlayground) return;

      const existingTimer = overlayTimers.get(filePath);
      if (existingTimer) clearTimeout(existingTimer);

      overlayTimers.set(
        filePath,
        setTimeout(() => {
          overlayTimers.delete(filePath);
          void (async () => {
            try {
              await serverClient.syncOverlay(filePath, doc.getText());
              if (isPetitParser) {
                codeLensProvider.refresh();
                const activeOrVisible =
                  vscode.window.activeTextEditor?.document.uri.fsPath ===
                  filePath
                    ? vscode.window.activeTextEditor
                    : vscode.window.visibleTextEditors.find(
                        (e) => e.document.uri.fsPath === filePath,
                      );
                if (activeOrVisible) {
                  await productionsProvider.refreshForEditor(activeOrVisible);
                  await ruleInspectorProvider.refresh();
                }
                await visualizer.refreshIfShowing(filePath);
              }
              await playground.notifyDocumentChanged(filePath);
            } catch {
              // Transient edit errors are ignored until next keystroke.
            }
          })();
        }, 220),
      );
    }),

    vscode.workspace.onDidSaveTextDocument((doc) => {
      if (doc.languageId !== 'dart' || doc.uri.scheme !== 'file') return;
      const filePath = doc.uri.fsPath;
      // Cancel any debounced overlay timer so saving never re-applies a stale
      // in-memory overlay 220ms after the file was saved cleanly to disk.
      const pendingTimer = overlayTimers.get(filePath);
      if (pendingTimer) {
        clearTimeout(pendingTimer);
        overlayTimers.delete(filePath);
      }
      const isPetitParser = looksLikePetitParserDart(doc.getText());
      const watchedByPlayground = playground.isWatchingFile(filePath);
      if (!isPetitParser && !watchedByPlayground) {
        void serverClient.removeOverlay(filePath);
        return;
      }
      void serverClient.removeOverlay(filePath).then(async () => {
        if (isPetitParser) {
          codeLensProvider.refresh();
          const activeOrVisible =
            vscode.window.activeTextEditor?.document.uri.fsPath === filePath
              ? vscode.window.activeTextEditor
              : vscode.window.visibleTextEditors.find(
                  (e) => e.document.uri.fsPath === filePath,
                );
          if (activeOrVisible) {
            await productionsProvider.refreshForEditor(activeOrVisible);
            await ruleInspectorProvider.refresh();
          }
          await visualizer.refreshIfShowing(filePath);
        }
        await playground.notifyDocumentSaved(filePath);
      });
    }),

    vscode.workspace.onDidCloseTextDocument((doc) => {
      if (doc.languageId !== 'dart' || doc.uri.scheme !== 'file') return;
      const filePath = doc.uri.fsPath;
      const timer = overlayTimers.get(filePath);
      if (timer) {
        clearTimeout(timer);
        overlayTimers.delete(filePath);
      }
      void serverClient.removeOverlay(filePath);
      if (productionsProvider.currentFilePath === filePath) {
        const fallback = findVisiblePetitParserEditor();
        if (fallback) {
          void productionsProvider.refreshForEditor(fallback);
        } else {
          void productionsProvider.refreshForEditor(undefined);
          ruleInspectorProvider.clear();
        }
      }
    }),

    vscode.workspace.onDidChangeConfiguration((event) => {
      if (event.affectsConfiguration('petitparser.codeLens')) {
        codeLensProvider.refresh();
      }
      if (event.affectsConfiguration('petitparser.server')) {
        if (serverClient.isRunning) {
          void serverClient.restart().catch(() => undefined);
        }
      }
      if (
        event.affectsConfiguration('petitparser.playground') ||
        event.affectsConfiguration('petitparser.liveDart')
      ) {
        void playground.notifyConfigurationChanged();
      }
    }),

    vscode.workspace.onDidGrantWorkspaceTrust(() => {
      void onboarding.maybePromptForOnboarding();
      playground.notifyWorkspaceTrustChanged();
    }),

    {
      dispose: () => {
        if (cursorTimer) clearTimeout(cursorTimer);
        for (const timer of overlayTimers.values()) {
          clearTimeout(timer);
        }
        overlayTimers.clear();
        disposeNavigationResources();
      },
    },
  );

  // Lazy initial check if a PetitParser Dart editor is already active on activation.
  void updateActiveEditorState(vscode.window.activeTextEditor);
}

export function deactivate(): void {
  disposeNavigationResources();
}

function resolveCommandTarget(
  arg: unknown,
  productionsProvider: ProductionsTreeDataProvider,
): VisualizerTarget | null {
  // 1. Direct VisualizerTarget (e.g. from CodeLens).
  if (arg && typeof arg === 'object' && 'filePath' in arg) {
    const obj = arg as Partial<VisualizerTarget> & Partial<ProductionsNode>;
    if ('kind' in obj) {
      if (obj.kind === 'grammar' && obj.grammar && obj.filePath) {
        return { filePath: obj.filePath, grammarName: obj.grammar.name };
      }
      if (obj.kind === 'discoveredGrammar' && obj.grammarName && obj.filePath) {
        return { filePath: obj.filePath, grammarName: obj.grammarName };
      }
      if (obj.kind === 'rule' && obj.rule && obj.grammarName && obj.filePath) {
        return {
          filePath: obj.filePath,
          grammarName: obj.grammarName,
          ruleName: obj.rule.name,
        };
      }
      if (obj.kind === 'standalone' && obj.parserName && obj.filePath) {
        return { filePath: obj.filePath, parserName: obj.parserName };
      }
    }
    if (typeof obj.filePath === 'string' && obj.filePath.length > 0) {
      return {
        filePath: obj.filePath,
        grammarName: obj.grammarName,
        ruleName: obj.ruleName,
        parserName: obj.parserName,
      };
    }
  }

  // 2. Fallback to active or visible Dart editor (and enclosing rule under cursor if any).
  const candidateEditor =
    vscode.window.activeTextEditor ??
    vscode.window.visibleTextEditors.find(
      (e) =>
        e.document.languageId === 'dart' &&
        e.document.uri.scheme === 'file' &&
        looksLikePetitParserDart(e.document.getText()),
    );
  if (
    candidateEditor &&
    candidateEditor.document.languageId === 'dart' &&
    candidateEditor.document.uri.scheme === 'file' &&
    looksLikePetitParserDart(candidateEditor.document.getText())
  ) {
    const filePath = candidateEditor.document.uri.fsPath;
    const inspect = productionsProvider.currentInspect;
    if (inspect) {
      const pos = candidateEditor.selection.active;
      const match = findRuleAtPosition(
        inspect,
        filePath,
        candidateEditor.document.offsetAt(pos),
        pos.line + 1,
      );
      if (match) {
        return {
          filePath,
          grammarName: match.grammarName,
          ruleName: match.isMacro ? undefined : match.ruleName,
        };
      }
    }
    return { filePath };
  }

  // 3. Fallback to the file currently displayed in the Productions TreeView
  //    (e.g. when a Webview panel has focus).
  if (productionsProvider.currentFilePath) {
    return { filePath: productionsProvider.currentFilePath };
  }

  return null;
}
