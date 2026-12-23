import * as path from 'node:path';
import * as vscode from 'vscode';

import { PetitParserCodeLensProvider } from './codeLensProvider';
import { PetitParserDebugLauncher } from './debugLauncher';
import { DependenciesPanelManager } from './dependenciesPanel';
import { RecommendationDiagnosticsManager } from './diagnostics';
import { PetitParserMcpProvider } from './mcpProvider';
import {
  disposeNavigationResources,
  findExplicitTargetAtPosition,
  findRuleAtPosition,
  findTargetAtPosition,
  revealSpan,
} from './navigation';
import { OnboardingManager } from './onboarding';
import { RunPanelManager } from './runPanel';
import { RailroadPanelManager } from './railroadPanel';
import { PetitParserServerClient } from './serverClient';
import {
  ParserInspectorTreeDataProvider,
  ParsersNode,
  ParsersTreeDataProvider,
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
  const parsersProvider = new ParsersTreeDataProvider(
    serverClient,
    diagnostics,
  );
  const parserInspectorProvider = new ParserInspectorTreeDataProvider(
    serverClient,
    context.extensionUri,
  );
  const railroad = new RailroadPanelManager(context, serverClient);
  const dependencies = new DependenciesPanelManager(context, serverClient);
  const runPanel = new RunPanelManager(context, serverClient);
  parserInspectorProvider.syncContextKeys();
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

  railroad.setOnParserSelected((target) => {
    if (target.ruleName) {
      void parserInspectorProvider.followParser({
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

  dependencies.setOnParserSelected((target) => {
    if (target.ruleName) {
      void parserInspectorProvider.followParser({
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

  const parsersView = vscode.window.createTreeView(
    'petitparser.parsers',
    {
      treeDataProvider: parsersProvider,
      showCollapseAll: true,
    },
  );
  const parserInspectorView = vscode.window.createTreeView(
    'petitparser.parserInspector',
    {
      treeDataProvider: parserInspectorProvider,
      showCollapseAll: true,
    },
  );

  context.subscriptions.push(
    parsersView.onDidExpandElement((e) => {
      const el = e.element;
      if (el.kind === 'file') {
        parsersProvider.setNodeExpanded(`file:${path.resolve(el.filePath)}`, true);
      } else if (el.kind === 'grammar') {
        parsersProvider.setNodeExpanded(
          `grammar:${path.resolve(el.filePath)}:${el.grammar.name}`,
          true,
        );
      }
    }),
    parsersView.onDidCollapseElement((e) => {
      const el = e.element;
      if (el.kind === 'file') {
        parsersProvider.setNodeExpanded(
          `file:${path.resolve(el.filePath)}`,
          false,
        );
      } else if (el.kind === 'grammar') {
        parsersProvider.setNodeExpanded(
          `grammar:${path.resolve(el.filePath)}:${el.grammar.name}`,
          false,
        );
      }
    }),
    parserInspectorView.onDidExpandElement((e) => {
      if (e.element.kind === 'group') {
        parserInspectorProvider.setGroupExpanded(e.element.id, true);
      }
    }),
    parserInspectorView.onDidCollapseElement((e) => {
      if (e.element.kind === 'group') {
        parserInspectorProvider.setGroupExpanded(e.element.id, false);
      }
    }),
  );

  context.subscriptions.push(
    output,
    serverClient,
    diagnostics,
    codeLensProvider,
    parsersProvider,
    parserInspectorProvider,
    parsersView,
    parserInspectorView,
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
      'petitparser._openFile',
      async (filePath?: string) => {
        if (!filePath) return;
        const doc = await vscode.workspace.openTextDocument(
          vscode.Uri.file(filePath),
        );
        await vscode.window.showTextDocument(doc, { preview: true });
      },
    ),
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
          await parserInspectorProvider.followParser({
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
      'petitparser._selectAndRevealParser',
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
        await parserInspectorProvider.inspectParser({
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
      await parsersProvider.refreshAll();
      await parserInspectorProvider.refresh();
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
              `Imported ${result.grammarName} (${result.ruleCount} ${result.ruleCount === 1 ? 'parser' : 'parsers'}` +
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
          `Previewed ${result.grammarName} (${result.ruleCount} ${result.ruleCount === 1 ? 'parser' : 'parsers'}` +
            `${warnings > 0 ? `, ${warnings} warning(s)` : ''}). Save inside a Dart package to enable analyzer tools.`,
        );
      },
    ),
  );

  // ---------------------------------------------------------------------------
  // Railroad, Dependencies, Run, Parser Inspector & Discovery commands
  // ---------------------------------------------------------------------------

  context.subscriptions.push(
    vscode.commands.registerCommand(
      'petitparser.openRailroad',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, parsersProvider, {
          preferFileOnFallback: true,
        });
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
        const target = resolveCommandTarget(arg, parsersProvider);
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
        const target = resolveCommandTarget(arg, parsersProvider);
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
        const target = resolveCommandTarget(arg, parsersProvider);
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
        const target = resolveCommandTarget(arg, parsersProvider);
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
      'petitparser.inspectParser',
      async (arg?: unknown) => {
        const target = resolveCommandTarget(arg, parsersProvider);
        if (!target || !target.ruleName) {
          void vscode.window.showInformationMessage(
            'Place the cursor on a parser or select one in Parsers.',
          );
          return;
        }
        await parserInspectorProvider.inspectParser({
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
          'petitparser.parserInspector.focus',
        );
      },
    ),
    vscode.commands.registerCommand('petitparser.parserInspector.pin', () => {
      parserInspectorProvider.setPinned(true);
    }),
    vscode.commands.registerCommand(
      'petitparser.parserInspector.unpin',
      async () => {
        parserInspectorProvider.setPinned(false);
        await syncVisibleEditorNow();
      },
    ),
    vscode.commands.registerCommand('petitparser.refreshTrees', async () => {
      codeLensProvider.refresh();
      await parsersProvider.refreshAll();
      await parserInspectorProvider.refresh();
    }),
    // Editor title toolbar & dropdown commands for Railroad, Dependencies, Run
    vscode.commands.registerCommand('petitparser.railroad.showAllParsers', () =>
      railroad.setAllRules(true),
    ),
    vscode.commands.registerCommand('petitparser.railroad.showSingleParser', () =>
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
    const currentPath = parsersProvider.currentFilePath;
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
      !parsersProvider.currentInspect ||
      !parsersProvider.currentFilePath ||
      path.resolve(parsersProvider.currentFilePath) !==
        path.resolve(ed.document.uri.fsPath)
    ) {
      await parsersProvider.refreshForEditor(ed);
    }
    syncCursorFromEditor(ed);
  };

  const syncCursorFromEditor = (editor: vscode.TextEditor): void => {
    const inspect = parsersProvider.currentInspect;
    if (!inspect) return;
    if (
      editor.document.languageId !== 'dart' ||
      editor.document.uri.scheme !== 'file'
    ) {
      return;
    }
    const filePath = editor.document.uri.fsPath;
    if (
      parsersProvider.currentFilePath &&
      path.resolve(parsersProvider.currentFilePath) !==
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
      void parserInspectorProvider.followParser({
        filePath,
        grammarName: match.grammarName,
        ruleName: match.ruleName,
      });
    } else if (
      target?.ruleName &&
      (!parserInspectorProvider.selectedTarget ||
        path.resolve(parserInspectorProvider.selectedTarget.filePath) !==
          path.resolve(filePath))
    ) {
      // Switched to a different PetitParser file while cursor is above the
      // first parser (e.g. on imports) — update Parser Inspector so it
      // doesn't stay stuck on the previous file.
      void parserInspectorProvider.followParser({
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
        parsersProvider.currentFilePath !== visible.document.uri.fsPath
      ) {
        await parsersProvider.refreshForEditor(visible);
        syncCursorFromEditor(visible);
      }
      return;
    }

    const isPetitParser = isPetitParserEditor(editor);
    serverClient.setClientState({ hasActiveEditor: isPetitParser });

    if (isPetitParser) {
      void onboarding.maybePromptForOnboarding();
      await parsersProvider.refreshForEditor(editor);
      syncCursorFromEditor(editor);
    } else if (parsersProvider.currentFilePath !== null) {
      await parsersProvider.refreshForEditor(undefined);
      parserInspectorProvider.clear();
    }
  };

  const dartFileWatcher =
    vscode.workspace.createFileSystemWatcher('**/*.dart');
  context.subscriptions.push(
    dartFileWatcher,
    dartFileWatcher.onDidCreate((uri) => {
      if (uri.scheme === 'file') {
        void parsersProvider.handleFileCreatedOrChanged(uri.fsPath);
      }
    }),
    dartFileWatcher.onDidChange((uri) => {
      if (uri.scheme === 'file') {
        void parsersProvider.handleFileCreatedOrChanged(uri.fsPath);
      }
    }),
    dartFileWatcher.onDidDelete((uri) => {
      if (uri.scheme === 'file') {
        parsersProvider.handleFileDeleted(uri.fsPath);
      }
    }),
    vscode.workspace.onDidChangeWorkspaceFolders(() => {
      void parsersProvider.refreshAll();
    }),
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
      parsersProvider.handleDocumentEditedOrSaved(filePath, text);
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
                  await parsersProvider.refreshForEditor(activeOrVisible);
                  await parserInspectorProvider.refresh();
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
      const text = doc.getText();
      const isPetitParser = looksLikePetitParserDart(text);
      parsersProvider.handleDocumentEditedOrSaved(filePath, text);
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
            await parsersProvider.refreshForEditor(activeOrVisible);
            await parserInspectorProvider.refresh();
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
      if (parsersProvider.currentFilePath === filePath) {
        const fallback = findVisiblePetitParserEditor();
        if (fallback) {
          void parsersProvider.refreshForEditor(fallback);
        } else {
          void parsersProvider.refreshForEditor(undefined);
          parserInspectorProvider.clear();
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
  parsersProvider: ParsersTreeDataProvider,
  options: { preferFileOnFallback?: boolean } = {},
): ParserTarget | null {
  const preferFile = options.preferFileOnFallback === true;

  // 0. Resource URI (e.g. from editor context menu or Explorer command).
  if (arg instanceof vscode.Uri) {
    if (arg.scheme !== 'file') return null;
    const filePath = arg.fsPath;
    const active = vscode.window.activeTextEditor;
    if (
      active &&
      active.document.uri.scheme === 'file' &&
      path.resolve(active.document.uri.fsPath) === path.resolve(filePath)
    ) {
      const inspect = parsersProvider.currentInspect;
      if (inspect) {
        const pos = active.selection.active;
        const resolved = preferFile
          ? findExplicitTargetAtPosition(
              inspect,
              filePath,
              active.document.offsetAt(pos),
              pos.line + 1,
            )
          : findTargetAtPosition(
              inspect,
              filePath,
              active.document.offsetAt(pos),
              pos.line + 1,
            );
        if (resolved) return resolved;
      }
    }
    return { filePath };
  }

  // 1. Direct ParserTarget or TreeView node (e.g. from CodeLens or context menu).
  if (arg && typeof arg === 'object' && 'filePath' in arg) {
    const obj = arg as Partial<ParserTarget> & Partial<ParsersNode>;
    if ('kind' in obj) {
      if (obj.kind === 'file' && obj.filePath) {
        return { filePath: obj.filePath };
      }
      if (obj.kind === 'grammar' && obj.grammar && obj.filePath) {
        return { filePath: obj.filePath, grammarName: obj.grammar.name };
      }
      if (
        obj.kind === 'parser' &&
        obj.parser &&
        obj.grammarName &&
        obj.filePath
      ) {
        return {
          filePath: obj.filePath,
          grammarName: obj.grammarName,
          ruleName: obj.parser.name,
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
    const inspect = parsersProvider.currentInspect;
    if (inspect) {
      const pos = candidateEditor.selection.active;
      const target = preferFile
        ? findExplicitTargetAtPosition(
            inspect,
            filePath,
            candidateEditor.document.offsetAt(pos),
            pos.line + 1,
          )
        : findTargetAtPosition(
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

  // 3. Fallback to the file currently displayed in Parsers
  //    (e.g. when a Webview panel has focus).
  if (parsersProvider.currentFilePath) {
    return { filePath: parsersProvider.currentFilePath };
  }

  return null;
}
