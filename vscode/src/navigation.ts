import * as path from 'node:path';
import * as vscode from 'vscode';

import { PlayDebugStepOutcome, SpanPayload } from './types';

export {
  ActiveRuleMatch,
  findRuleAtPosition,
  findTargetAtPosition,
} from './cursorMatch';

let highlightDecoration: vscode.TextEditorDecorationType | null = null;
let highlightClearTimer: NodeJS.Timeout | undefined;
let lastHighlightedEditor: vscode.TextEditor | null = null;

let debugPendingDecoration: vscode.TextEditorDecorationType | null = null;
let debugSuccessDecoration: vscode.TextEditorDecorationType | null = null;
let debugFailureDecoration: vscode.TextEditorDecorationType | null = null;
let lastDebugEditor: vscode.TextEditor | null = null;
let lastDebugDecoration: vscode.TextEditorDecorationType | null = null;
let debugHighlightVersion = 0;

/**
 * Opens and reveals a UTF-16 `SpanPayload` in VS Code with a brief visual
 * highlight decoration, preferring an existing editor showing the file or
 * `ViewColumn.One` so Webviews in `ViewColumn.Beside` remain visible.
 */
export async function revealSpan(
  span: SpanPayload,
  options: { preserveFocus?: boolean } = {},
): Promise<vscode.TextEditor | undefined> {
  if (!span.filePath) return undefined;
  const uri = vscode.Uri.file(span.filePath);
  const doc = await vscode.workspace.openTextDocument(uri);

  const existingEditor = vscode.window.visibleTextEditors.find(
    (e) => path.resolve(e.document.uri.fsPath) === path.resolve(span.filePath),
  );
  const viewColumn = existingEditor?.viewColumn ?? vscode.ViewColumn.One;

  const range = spanToRange(doc, span);
  const editor = await vscode.window.showTextDocument(doc, {
    viewColumn,
    selection: range,
    preserveFocus: options.preserveFocus ?? false,
  });

  editor.revealRange(range, vscode.TextEditorRevealType.InCenterIfOutsideViewport);
  flashRange(editor, range);
  return editor;
}

export function spanToRange(
  doc: vscode.TextDocument,
  span: SpanPayload,
): vscode.Range {
  if (
    span.line !== undefined &&
    span.column !== undefined &&
    span.endLine !== undefined &&
    span.endColumn !== undefined
  ) {
    const start = new vscode.Position(
      Math.max(0, span.line - 1),
      Math.max(0, span.column - 1),
    );
    const end = new vscode.Position(
      Math.max(0, span.endLine - 1),
      Math.max(0, span.endColumn - 1),
    );
    return new vscode.Range(start, end);
  }
  const start = doc.positionAt(Math.max(0, span.offset));
  const end = doc.positionAt(Math.max(0, span.offset + Math.max(0, span.length)));
  return new vscode.Range(start, end);
}

/**
 * Applies a persistent live highlight decoration on the corresponding `.dart`
 * production/expression span while stepping in the Level 1 time-travel debugger,
 * preserving focus in the Play Webview by default.
 */
export async function highlightDebugSpan(
  span: SpanPayload,
  options: {
    outcome: PlayDebugStepOutcome;
    annotation: string;
    preserveFocus?: boolean;
  },
): Promise<vscode.TextEditor | undefined> {
  if (!span.filePath) {
    clearDebugHighlight();
    return undefined;
  }
  const version = ++debugHighlightVersion;
  const uri = vscode.Uri.file(span.filePath);
  const doc = await vscode.workspace.openTextDocument(uri);
  if (version !== debugHighlightVersion) {
    return undefined;
  }
  const existingEditor = vscode.window.visibleTextEditors.find(
    (e) => path.resolve(e.document.uri.fsPath) === path.resolve(span.filePath),
  );
  const viewColumn = existingEditor?.viewColumn ?? vscode.ViewColumn.One;
  const range = spanToRange(doc, span);

  const editor = await vscode.window.showTextDocument(doc, {
    viewColumn,
    preserveFocus: options.preserveFocus ?? true,
  });
  if (version !== debugHighlightVersion) {
    return undefined;
  }
  editor.revealRange(
    range,
    vscode.TextEditorRevealType.InCenterIfOutsideViewport,
  );

  clearDebugHighlightInternal();
  const decoration = getDebugDecoration(options.outcome);
  lastDebugEditor = editor;
  lastDebugDecoration = decoration;
  editor.setDecorations(decoration, [
    {
      range,
      renderOptions: {
        after: {
          contentText: options.annotation,
        },
      },
    },
  ]);
  return editor;
}

/**
 * Clears any active Level 1 time-travel debugger highlight decoration from the
 * `.dart` editor and invalidates any in-flight async highlight requests.
 */
export function clearDebugHighlight(): void {
  debugHighlightVersion++;
  clearDebugHighlightInternal();
}

function clearDebugHighlightInternal(): void {
  if (lastDebugEditor && lastDebugDecoration) {
    lastDebugEditor.setDecorations(lastDebugDecoration, []);
  }
  lastDebugEditor = null;
  lastDebugDecoration = null;
}

export function disposeNavigationResources(): void {
  if (highlightClearTimer) {
    clearTimeout(highlightClearTimer);
    highlightClearTimer = undefined;
  }
  if (lastHighlightedEditor && highlightDecoration) {
    lastHighlightedEditor.setDecorations(highlightDecoration, []);
  }
  lastHighlightedEditor = null;
  highlightDecoration?.dispose();
  highlightDecoration = null;

  clearDebugHighlight();
  debugPendingDecoration?.dispose();
  debugPendingDecoration = null;
  debugSuccessDecoration?.dispose();
  debugSuccessDecoration = null;
  debugFailureDecoration?.dispose();
  debugFailureDecoration = null;
}

function getDebugDecoration(
  outcome: PlayDebugStepOutcome,
): vscode.TextEditorDecorationType {
  if (outcome === 'success') {
    if (!debugSuccessDecoration) {
      debugSuccessDecoration = vscode.window.createTextEditorDecorationType({
        backgroundColor: new vscode.ThemeColor(
          'diffEditor.insertedTextBackground',
        ),
        borderWidth: '1px',
        borderStyle: 'solid',
        borderColor: new vscode.ThemeColor('testing.iconPassed'),
        borderRadius: '2px',
        isWholeLine: false,
        after: {
          color: new vscode.ThemeColor('testing.iconPassed'),
          margin: '0 0 0 10px',
          fontStyle: 'italic',
        },
      });
    }
    return debugSuccessDecoration;
  }
  if (outcome === 'failure' || outcome === 'aborted') {
    if (!debugFailureDecoration) {
      debugFailureDecoration = vscode.window.createTextEditorDecorationType({
        backgroundColor: new vscode.ThemeColor(
          'diffEditor.removedTextBackground',
        ),
        borderWidth: '1px',
        borderStyle: 'solid',
        borderColor: new vscode.ThemeColor('editorError.foreground'),
        borderRadius: '2px',
        isWholeLine: false,
        after: {
          color: new vscode.ThemeColor('editorError.foreground'),
          margin: '0 0 0 10px',
          fontStyle: 'italic',
        },
      });
    }
    return debugFailureDecoration;
  }
  if (!debugPendingDecoration) {
    debugPendingDecoration = vscode.window.createTextEditorDecorationType({
      backgroundColor: new vscode.ThemeColor(
        'editor.focusedStackFrameHighlightBackground',
      ),
      borderWidth: '1px',
      borderStyle: 'solid',
      borderColor: new vscode.ThemeColor('focusBorder'),
      borderRadius: '2px',
      isWholeLine: false,
      after: {
        color: new vscode.ThemeColor('descriptionForeground'),
        margin: '0 0 0 10px',
        fontStyle: 'italic',
      },
    });
  }
  return debugPendingDecoration;
}

function flashRange(editor: vscode.TextEditor, range: vscode.Range): void {
  if (!highlightDecoration) {
    highlightDecoration = vscode.window.createTextEditorDecorationType({
      backgroundColor: new vscode.ThemeColor(
        'editor.findMatchHighlightBackground',
      ),
      borderRadius: '2px',
    });
  }
  if (highlightClearTimer) {
    clearTimeout(highlightClearTimer);
  }
  if (lastHighlightedEditor && lastHighlightedEditor !== editor) {
    lastHighlightedEditor.setDecorations(highlightDecoration, []);
  }
  lastHighlightedEditor = editor;
  editor.setDecorations(highlightDecoration, [range]);
  highlightClearTimer = setTimeout(() => {
    if (highlightDecoration && lastHighlightedEditor) {
      lastHighlightedEditor.setDecorations(highlightDecoration, []);
    }
    lastHighlightedEditor = null;
    highlightClearTimer = undefined;
  }, 1100);
}
