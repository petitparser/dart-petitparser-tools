import * as path from 'node:path';
import * as vscode from 'vscode';

import { PetitParserCodeLensProvider } from './codeLensProvider';
import { PetitParserDebugLauncher } from './debugLauncher';
import { DependenciesPanelManager } from './dependenciesPanel';
import { RecommendationDiagnosticsManager } from './diagnostics';
import { PetitParserMcpProvider } from './mcpProvider';
import {
  disposeNavigationResources,
  findRuleAtPosition,
  findTargetAtPosition,
  revealSpan,
} from './navigation';
import { OnboardingManager } from './onboarding';
import { RunPanelManager } from './runPanel';
import { RailroadPanelManager } from './railroadPanel';
import { PetitParserServerClient } from './serverClient';
import {
  ProductionInspectorTreeDataProvider,
  ProductionsNode,
  ProductionsTreeDataProvider,
} from './treeViews';
import {
  looksLikePetitParserDart,
  ParserTarget,
  SpanPayload,
} from './types';

export function activate(context: vscode.ExtensionContext): void {
  const output = vscode.window.createOutputChannel('PetitParser Tools');
  const serverClient = new PetitParserServerClient(context, output);
  const diagnostics = new RecommendationDiagnosticsManager();
  const onboarding = new OnboardingManager(context, serverClient);
  const codeLensProvider = new PetitParserCodeLensProvider(serverClient);
  const productionsProvider = new ProductionsTreeDataProvider(
    serverClient,
    diagnostics,
  );
  const productionInspectorProvider = new ProductionInspectorTreeDataProvider(
    serverClient,
    context.extensionUri,
  );
  const railroad = new RailroadPanelManager(context, serverClient);
  const dependencies = new DependenciesPanelManager(context, serverClient);
  const runPanel = new RunPanelManager(context, serverClient);
  railroad.syncContextKeys();
  dependencies.syncContextKeys();
  runPanel.syncContextKeys();
  const debugLauncher = new PetitParserDebugLauncher(serverClient, {
    isSessionLiveApproved: () => runPanel.isSessionLiveApproved,
    approveSessionLive: () => runPanel.approveSessionLive(),
    configureFactory: (target) =>
      runPanel.configureLiveFactory(target, {
        switchRunToLive: false,
      }),
  });

  runPanel.setDebugInDartHandler(async (req) => {
    await debugLauncher.launch({
      target: req.target,
      input: req.input,
      optimized: req.optimized,
      promptForInput: false,
    });
  });

  railroad.setOnProductionSelected((target) => {
    if (target.ruleName) {
      void productionInspectorProvider.inspectProduction({
        filePath: target.filePath,
        grammarName: target.grammarName,
        ruleName: target.ruleName,
      });
    }
    if (dependencies.isOpen) {
      void dependencies.followSelection(target);
    }
    if (runPanel.isOpen) {
      void runPanel.followSelection(target);
    }
  });

  dependencies.setOnProductionSelected((target) => {
    if (target.ruleName) {
      void productionInspectorProvider.inspectProduction({
        filePath: target.filePath,
        grammarName: target.grammarName,
        ruleName: target.ruleName,
      });
    }
    if (railroad.isOpen) {
      void railroad.followSelection(target);
    }
    if (runPanel.isOpen) {
      void runPanel.followSelection(target);
    }
  });

  const mcpProvider = new PetitParserMcpProvider(context, serverClient);

  const productionsView = vscode.window.createTreeView(
    'petitparser.productions',
    {
      treeDataProvider: productionsProvider,
      showCollapseAll: true,
    },
  );
  const productionInspectorView = vscode.window.createTreeView(
    'petitparser.productionInspector',
    {
      treeDataProvider: productionInspectorProvider,
      showCollapseAll: true,
    },
  );

  context.subscriptions.push(
    output,
    serverClient,
    diagnostics,
    codeLensProvider,
    productionsProvider,
    productionInspectorProvider,
    productionsView,
    productionInspectorView,
    railroad,
    dependencies,
    runPanel,
    debugLauncher,
    mcpProvider,
    vscode.languages.registerCodeLensProvider(
      { language: 'dart', scheme: 'file' },
      codeLensProvider,
    ),
  );

  // ---------------------------------------------------------------------------
  // Internal selection & navigation commands (used by TreeView items)
  // ---------------------------------------------------------------------------

  const followSelectionInPanels = (target: ParserTarget): void => {
    if (railroad.isOpen) {
      void railroad.followSelection(target);
    }
    if (dependencies.isOpen) {
      void dependencies.followSelection(target);
    }
    if (runPanel.isOpen) {
      void runPanel.followSelection(target);
    }
  };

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
      'petitparser._selectGrammar',
      async (payload?: {
        filePath: string;
        grammarName: string;
        ruleName?: string;
        span?: SpanPayload;
      }) => {
        if (!payload) return;
        if (payload.span) {
          await revealSpan(payload.span);
        }
        if (payload.ruleName) {
          await productionInspectorProvider.inspectProduction({
            filePath: payload.filePath,
            grammarName: payload.grammarName,
            ruleName: payload.ruleName,
          });
        }
        followSelectionInPanels({
          filePath: payload.filePath,
          grammarName: payload.grammarName,
          ruleName: payload.ruleName,
        });
      },
    ),
    vscode.commands.registerCommand(
      'petitparser._selectAndRevealProduction',
      async (payload?: {
        filePath: string;
        grammarName: string;
        ruleName: string;
        span?: SpanPayload;
        isParametrized?: boolean;
      }) => {
        if (!payload) return;
        if (payload.span) {
          await revealSpan(payload.span);
        }
        await productionInspectorProvider.inspectProduction({
          filePath: payload.filePath,
          grammarName: payload.grammarName,
          ruleName: payload.ruleName,
        });
        if (!payload.isParametrized) {
          followSelectionInPanels({
            filePath: payload.filePath,
            grammarName: payload.grammarName,
            ruleName: payload.ruleName,
          });
        }
      },
    ),
    vscode.commands.registerCommand(
      'petitparser._selectStandalone',
      async (payload?: {
        filePath: string;
        parserName?: string;
        span?: SpanPayload;
      }) => {
        if (!payload) return;
        if (payload.span) {
          await revealSpan(payload.span);
        }
        if (payload.parserName) {
          followSelectionInPanels({
            filePath: payload.filePath,
            parserName: payload.parserName,
          });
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
      await productionsProvider.refreshForEditor(
        vscode.window.activeTextEditor,
      );
      await productionInspectorProvider.refresh();
      void vscode.window.showInformationMessage(
        'PetitParser IDE server restarted.',
      );
    }),
    vscode.commands.registerCommand(
      'petitparser.importGrammar',
      async (clickedUri?: vscode.Uri, selectedUris?: vscode.Uri[]) => {
        let uris: vscode.Uri[] = [];
        if (selectedUris && selectedUris.length > 0) {
          uris = selectedUris.filter((u) => u.scheme === 'file');
        } else if (clickedUri && clickedUri.scheme === 'file') {
          uris = [clickedUri];
        } else {
          const picked = await vscode.window.showOpenDialog({
            canSelectMany: true,
            openLabel: 'Import Grammar',
            filters: {
              Grammars: ['g4', 'abnf', 'y', 'yacc', 'js', 'json'],
              'All Files': ['*'],
            },
          });
          if (!picked || picked.length === 0) return;
          uris = picked;
        }

        const filePaths = uris.map((u) => u.fsPath);
        const result = await serverClient.importGrammar({ filePaths });

        if (result.diagnostics.length > 0) {
          output.appendLine(
            `[import] ${result.grammarName || filePaths[0]} (${result.diagnostics.length} diagnostic(s)):`,
          );
          for (const d of result.diagnostics) {
            output.appendLine(
              `  [${d.severity}]${d.ruleName ? ` (${d.ruleName})` : ''} ${d.message}`,
            );
          }
        }

        if (!result.ok || !result.dartCode) {
          output.show(true);
          void vscode.window.showErrorMessage(
            `Grammar import failed (${result.diagnostics.length} diagnostic(s)). See PetitParser Tools output.`,
          );
          return;
        }

        const baseName =
          result.grammarName
            .replace(/([a-z0-9])([A-Z])/g, '$1_$2')
            .replace(/[^A-Za-z0-9_]+/g, '_')
            .toLowerCase() || 'imported';
        const folders = vscode.workspace.workspaceFolders;
        const warnings = result.diagnostics.filter(
          (d) => d.severity === 'warning',
        ).length;

        if (folders && folders.length > 0) {
          const defaultUri = vscode.Uri.joinPath(
            folders[0].uri,
            'lib',
            `${baseName}_grammar.dart`,
          );
          const saveUri = await vscode.window.showSaveDialog({
            defaultUri,
            filters: { 'Dart Files': ['dart'] },
            saveLabel: 'Save Imported Grammar',
          });
          if (saveUri) {
            await vscode.workspace.fs.writeFile(
              saveUri,
              Buffer.from(result.dartCode, 'utf8'),
            );
            const doc = await vscode.workspace.openTextDocument(saveUri);
            await vscode.window.showTextDocument(doc);
            void vscode.window.showInformationMessage(
              `Imported ${result.grammarName} (${result.ruleCount} rules` +
                `${warnings > 0 ? `, ${warnings} warning(s)` : ''}).`,
            );
            return;
          }
        }

        const previewDoc = await vscode.workspace.openTextDocument({
          language: 'dart',
          content: result.dartCode,
        });
        await vscode.window.showTextDocument(previewDoc);
        void vscode.window.showInformationMessage(
          `Previewed ${result.grammarName} (${result.ruleCount} rules` +
            `${warnings > 0 ? `, ${warnings} warning(s)` : ''}). Save inside a Dart package to enable analyzer tools.`,
        );
      },
    ),
  );

  // ---------------------------------------------------------------------------
  // Railroad, Dependencies, Run, Production Inspector & Discovery commands
  // ---------------------------------------------------------------------------

  context.subscriptions.push(
    vscode.commands.registerCommand(
      'petitparser.openRailroad',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        await railroad.open(target);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.openDependencies',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        await dependencies.open(target);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.openRun',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target) {
          void vscode.window.showInformationMessage(
            'Open a Dart file importing package:petitparser first.',
          );
          return;
        }
        await runPanel.open(target);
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
        const sameFileAsRun =
          Boolean(runPanel.currentFilePath) &&
          path.resolve(runPanel.currentFilePath) ===
            path.resolve(target.filePath);
        await debugLauncher.launch({
          target,
          promptForInput: true,
          defaultInput: sameFileAsRun ? runPanel.currentInput : '',
          optimized: false,
        });
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.configureLiveFactory',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        await runPanel.configureLiveFactory(target ?? undefined);
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.restartLiveRunner',
      async () => {
        if (serverClient.isRunning) {
          await serverClient.disposeLiveRunners();
        }
        void vscode.window.showInformationMessage(
          'Warm Live runners stopped; a fresh runner will start on the next Live run.',
        );
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.inspectProduction',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, productionsProvider);
        if (!target || !target.ruleName) {
          void vscode.window.showInformationMessage(
            'Place the cursor on a production or select one in Parsers & Productions.',
          );
          return;
        }
        await productionInspectorProvider.inspectProduction({
          filePath: target.filePath,
          grammarName: target.grammarName,
          ruleName: target.ruleName,
        });
        followSelectionInPanels({
          filePath: target.filePath,
          grammarName: target.grammarName,
          ruleName: target.ruleName,
        });
        await vscode.commands.executeCommand(
          'petitparser.productionInspector.focus',
        );
      },
    ),
    vscode.commands.registerCommand('petitparser.refreshTrees', async () => {
      codeLensProvider.refresh();
      await productionsProvider.refreshForEditor(
        vscode.window.activeTextEditor,
      );
      await productionInspectorProvider.refresh();
    }),
    vscode.commands.registerCommand(
      'petitparser.filterProductions',
      async () => {
        const query = await vscode.window.showInputBox({
          title: 'Filter Parsers & Productions',
          prompt: 'Enter substring to filter by production or parser name',
          value: productionsProvider.currentFilter,
        });
        if (query !== undefined) {
          productionsProvider.setFilter(query);
        }
      },
    ),
    vscode.commands.registerCommand(
      'petitparser.clearProductionsFilter',
      () => {
        productionsProvider.setFilter('');
      },
    ),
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
            {
              placeHolder:
                'Select workspace folder to scan for PetitParser parsers',
            },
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
              `Discovered ${report.summary.parserCount} parser(s) in ${report.summary.clusterCount} cluster(s). Any findings have been published to Problems.`,
            );
          },
        );
      },
    ),
    // Editor title toolbar & dropdown commands for Railroad, Dependencies, Run
    vscode.commands.registerCommand('petitparser.railroad.showAllProductions', () =>
      railroad.setAllRules(true),
    ),
    vscode.commands.registerCommand('petitparser.railroad.showSingleProduction', () =>
      railroad.setAllRules(false),
    ),
    vscode.commands.registerCommand('petitparser.railroad.pin', () => {
      railroad.setPinned(true);
    }),
    vscode.commands.registerCommand('petitparser.railroad.unpin', async () => {
      railroad.setPinned(false);
      await syncVisibleEditorNow();
    }),
    vscode.commands.registerCommand('petitparser.railroad.exportSvg', () =>
      railroad.exportSvg(),
    ),
    vscode.commands.registerCommand('petitparser.railroad.resetZoom', () => {
      railroad.resetZoom();
    }),
    vscode.commands.registerCommand('petitparser.dependencies.pin', () => {
      dependencies.setPinned(true);
    }),
    vscode.commands.registerCommand(
      'petitparser.dependencies.unpin',
      async () => {
        dependencies.setPinned(false);
        await syncVisibleEditorNow();
      },
    ),
    vscode.commands.registerCommand('petitparser.dependencies.layout.layered', () =>
      dependencies.setLayout('layered'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.layout.layeredActive',
      () => dependencies.setLayout('layered'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.layout.stress', () =>
      dependencies.setLayout('stress'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.layout.stressActive',
      () => dependencies.setLayout('stress'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.layout.tree', () =>
      dependencies.setLayout('tree'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.layout.treeActive',
      () => dependencies.setLayout('tree'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.layout.radial', () =>
      dependencies.setLayout('radial'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.layout.radialActive',
      () => dependencies.setLayout('radial'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.focus.all', () =>
      dependencies.setHops('all'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.focus.allActive',
      () => dependencies.setHops('all'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.focus.1', () =>
      dependencies.setHops('1'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.focus.1Active',
      () => dependencies.setHops('1'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.focus.2', () =>
      dependencies.setHops('2'),
    ),
    vscode.commands.registerCommand(
      'petitparser.dependencies.focus.2Active',
      () => dependencies.setHops('2'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.exportSvg', () =>
      dependencies.exportFormat('svg'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.exportDot', () =>
      dependencies.exportFormat('dot'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.exportMermaid', () =>
      dependencies.exportFormat('mermaid'),
    ),
    vscode.commands.registerCommand('petitparser.dependencies.resetZoom', () => {
      dependencies.resetZoom();
    }),
    vscode.commands.registerCommand('petitparser.run.pin', () => {
      runPanel.setPinned(true);
    }),
    vscode.commands.registerCommand('petitparser.run.unpin', async () => {
      runPanel.setPinned(false);
      await syncVisibleEditorNow();
    }),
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

  const syncVisibleEditorNow = async (): Promise<void> => {
    const ed = findVisiblePetitParserEditor();
    if (!ed) return;
    if (
      !productionsProvider.currentInspect ||
      !productionsProvider.currentFilePath ||
      path.resolve(productionsProvider.currentFilePath) !==
        path.resolve(ed.document.uri.fsPath)
    ) {
      await productionsProvider.refreshForEditor(ed);
    }
    syncCursorFromEditor(ed);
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
    if (
      productionsProvider.currentFilePath &&
      path.resolve(productionsProvider.currentFilePath) !==
        path.resolve(filePath)
    ) {
      return;
    }

    const pos = editor.selection.active;
    const offset = editor.document.offsetAt(pos);
    const match = findRuleAtPosition(inspect, filePath, offset, pos.line + 1);
    const target = findTargetAtPosition(
      inspect,
      filePath,
      offset,
      pos.line + 1,
    );

    if (match) {
      void productionInspectorProvider.inspectProduction({
        filePath,
        grammarName: match.grammarName,
        ruleName: match.ruleName,
      });
    } else if (
      target?.ruleName &&
      (!productionInspectorProvider.selectedTarget ||
        path.resolve(productionInspectorProvider.selectedTarget.filePath) !==
          path.resolve(filePath))
    ) {
      // Switched to a different PetitParser file while cursor is above the
      // first production (e.g. on imports) — update Production Inspector so it
      // doesn't stay stuck on the previous file.
      void productionInspectorProvider.inspectProduction({
        filePath,
        grammarName: target.grammarName,
        ruleName: target.ruleName,
      });
    }

    if (target) {
      followSelectionInPanels(target);
    }
  };

  const updateActiveEditorState = async (
    editor: vscode.TextEditor | undefined,
  ): Promise<void> => {
    // When focus moves to a Webview (Railroad / Dependencies / Run) or Output
    // panel, VS Code fires `onDidChangeActiveTextEditor(undefined)`. Preserve
    // the sidebar TreeViews as long as a PetitParser editor remains visible.
    if (!editor) {
      const visible = findVisiblePetitParserEditor();
      serverClient.setClientState({ hasActiveEditor: Boolean(visible) });
      if (
        visible &&
        productionsProvider.currentFilePath !== visible.document.uri.fsPath
      ) {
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
      productionInspectorProvider.clear();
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
      }, 150);
    }),

    vscode.workspace.onDidChangeTextDocument((event) => {
      if (event.contentChanges.length === 0) return;
      const doc = event.document;
      if (doc.languageId !== 'dart' || doc.uri.scheme !== 'file') return;
      const text = doc.getText();
      const filePath = doc.uri.fsPath;
      const isPetitParser = looksLikePetitParserDart(text);
      if (!isPetitParser) {
        diagnostics.clearForFile(filePath);
      }
      const watchedByRun = runPanel.isWatchingFile(filePath);
      if (!isPetitParser && !watchedByRun) return;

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
                  await productionInspectorProvider.refresh();
                }
                await Promise.all([
                  railroad.refreshIfShowing(filePath),
                  dependencies.refreshIfShowing(filePath),
                ]);
              }
              await runPanel.notifyDocumentChanged(filePath);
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
      const pendingTimer = overlayTimers.get(filePath);
      if (pendingTimer) {
        clearTimeout(pendingTimer);
        overlayTimers.delete(filePath);
      }
      const isPetitParser = looksLikePetitParserDart(doc.getText());
      const watchedByRun = runPanel.isWatchingFile(filePath);
      if (!isPetitParser && !watchedByRun) {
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
            await productionInspectorProvider.refresh();
          }
          await Promise.all([
            railroad.refreshIfShowing(filePath),
            dependencies.refreshIfShowing(filePath),
          ]);
        }
        await runPanel.notifyDocumentSaved(filePath);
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
          productionInspectorProvider.clear();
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
        event.affectsConfiguration('petitparser.run') ||
        event.affectsConfiguration('petitparser.live')
      ) {
        void runPanel.notifyConfigurationChanged();
      }
    }),

    vscode.workspace.onDidGrantWorkspaceTrust(() => {
      void onboarding.maybePromptForOnboarding();
      runPanel.notifyWorkspaceTrustChanged();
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
): ParserTarget | null {
  // 1. Direct ParserTarget or TreeView node (e.g. from CodeLens or context menu).
  if (arg && typeof arg === 'object' && 'filePath' in arg) {
    const obj = arg as Partial<ParserTarget> & Partial<ProductionsNode>;
    if ('kind' in obj) {
      if (obj.kind === 'grammar' && obj.grammar && obj.filePath) {
        return { filePath: obj.filePath, grammarName: obj.grammar.name };
      }
      if (
        obj.kind === 'discoveredGrammar' &&
        obj.grammarName &&
        obj.filePath
      ) {
        return { filePath: obj.filePath, grammarName: obj.grammarName };
      }
      if (
        obj.kind === 'production' &&
        obj.production &&
        obj.grammarName &&
        obj.filePath
      ) {
        return {
          filePath: obj.filePath,
          grammarName: obj.grammarName,
          ruleName: obj.production.name,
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

  // 2. Fallback to active or visible Dart editor (and target under cursor if any).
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
      const target = findTargetAtPosition(
        inspect,
        filePath,
        candidateEditor.document.offsetAt(pos),
        pos.line + 1,
      );
      if (target) {
        return target;
      }
    }
    return { filePath };
  }

  // 3. Fallback to the file currently displayed in Parsers & Productions
  //    (e.g. when a Webview panel has focus).
  if (productionsProvider.currentFilePath) {
    return { filePath: productionsProvider.currentFilePath };
  }

  return null;
}
