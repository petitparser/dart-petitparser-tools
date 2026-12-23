import * as vscode from 'vscode';

import { buildCodeLensSpecs } from './codeLensFormat';
import { spanToRange } from './navigation';
import { PetitParserServerClient } from './serverClient';
import { CodeLensItemPayload, looksLikePetitParserDart } from './types';

/**
 * Provides inline CodeLens actions and compact status badges above
 * `GrammarDefinition` classes, mixins, production methods, parametrized
 * productions, and standalone `Parser` declarations.
 */
export class PetitParserCodeLensProvider implements vscode.CodeLensProvider {
  private readonly onDidChangeCodeLensesEmitter = new vscode.EventEmitter<void>();
  public readonly onDidChangeCodeLenses = this.onDidChangeCodeLensesEmitter.event;

  constructor(private readonly serverClient: PetitParserServerClient) {}

  refresh(): void {
    this.onDidChangeCodeLensesEmitter.fire();
  }

  dispose(): void {
    this.onDidChangeCodeLensesEmitter.dispose();
  }

  async provideCodeLenses(
    document: vscode.TextDocument,
    token: vscode.CancellationToken,
  ): Promise<vscode.CodeLens[]> {
    if (document.languageId !== 'dart' || document.uri.scheme !== 'file') {
      return [];
    }
    const enabled = vscode.workspace
      .getConfiguration('petitparser.codeLens')
      .get<boolean>('enabled', true);
    if (!enabled) return [];

    const text = document.getText();
    if (!looksLikePetitParserDart(text)) {
      return [];
    }

    try {
      if (document.isDirty) {
        await this.serverClient.syncOverlay(document.uri.fsPath, text);
      }
      if (token.isCancellationRequested) return [];

      const result = await this.serverClient.codeLens(document.uri.fsPath);
      if (token.isCancellationRequested) return [];

      const lenses: vscode.CodeLens[] = [];
      for (const item of result.lenses) {
        lenses.push(...buildCodeLensesForItem(document, item));
      }
      return lenses;
    } catch (err) {
      this.serverClient.output.appendLine(
        `[codeLens] Failed for ${document.uri.fsPath}: ${String(err)}`,
      );
      return [];
    }
  }
}

function buildCodeLensesForItem(
  document: vscode.TextDocument,
  item: CodeLensItemPayload,
): vscode.CodeLens[] {
  const fullRange = spanToRange(document, item.span);
  const lineRange = new vscode.Range(
    fullRange.start.line,
    0,
    fullRange.start.line,
    0,
  );
  return buildCodeLensSpecs(document.uri.fsPath, item).map(
    (spec) => new vscode.CodeLens(lineRange, spec),
  );
}
