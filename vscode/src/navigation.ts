import * as path from 'node:path';
import * as vscode from 'vscode';

import { SpanPayload } from './types';

export {
  ActiveRuleMatch,
  findExplicitTargetAtPosition,
  findRuleAtPosition,
  findTargetAtPosition,
} from './cursorMatch';

let highlightDecoration: vscode.TextEditorDecorationType | null = null;
let highlightClearTimer: NodeJS.Timeout | undefined;
let lastHighlightedEditor: vscode.TextEditor | null = null;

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
