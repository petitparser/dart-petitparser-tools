import * as path from 'node:path';
import * as vscode from 'vscode';

import {
  buildRecommendationDiagnosticSpecs,
  DiagnosticSpec,
  ExistingDiagnosticKey,
} from './diagnosticSpecs';
import { RecommendationPayload } from './types';

export {
  buildRecommendationDiagnosticSpecs,
  DiagnosticSpec,
  ExistingDiagnosticKey,
} from './diagnosticSpecs';

/**
 * Publishes PetitParser discovery recommendations to VS Code's standard
 * **Problems** window (`DiagnosticCollection`) instead of cluttering the
 * **Parsers & Productions** TreeView.
 */
export class RecommendationDiagnosticsManager implements vscode.Disposable {
  private readonly collection =
    vscode.languages.createDiagnosticCollection('petitparser');
  private readonly cachedRecommendations = new Map<
    string,
    readonly RecommendationPayload[]
  >();
  private readonly diagnosticChangeListener: vscode.Disposable;
  private isApplying = false;

  constructor() {
    // Re-deduplicate asynchronously whenever the Dart Analysis Server
    // (`petitparser_analyzer_plugin`) publishes or clears diagnostics for a
    // file we are currently tracking.
    this.diagnosticChangeListener = vscode.languages.onDidChangeDiagnostics(
      (event) => {
        if (this.isApplying) return;
        for (const uri of event.uris) {
          if (uri.scheme !== 'file') continue;
          const normalized = path.resolve(uri.fsPath);
          const recs = this.cachedRecommendations.get(normalized);
          if (recs) {
            this.applyForNormalizedFile(normalized, recs);
          }
        }
      },
    );
  }

  updateForFile(
    filePath: string,
    recommendations: readonly RecommendationPayload[],
  ): void {
    const normalized = path.resolve(filePath);
    const fileRecs = recommendations.filter(
      (r) => r.span?.filePath && path.resolve(r.span.filePath) === normalized,
    );
    if (fileRecs.length === 0) {
      this.cachedRecommendations.delete(normalized);
      this.isApplying = true;
      try {
        this.collection.delete(vscode.Uri.file(normalized));
      } finally {
        this.isApplying = false;
      }
      return;
    }
    this.cachedRecommendations.set(normalized, fileRecs);
    this.applyForNormalizedFile(normalized, fileRecs);
  }

  updateForWorkspace(recommendations: readonly RecommendationPayload[]): void {
    this.cachedRecommendations.clear();
    this.isApplying = true;
    try {
      this.collection.clear();
    } finally {
      this.isApplying = false;
    }
    const byFile = new Map<string, RecommendationPayload[]>();
    for (const rec of recommendations) {
      if (!rec.span?.filePath) continue;
      const key = path.resolve(rec.span.filePath);
      const list = byFile.get(key) ?? [];
      list.push(rec);
      byFile.set(key, list);
    }

    for (const [filePath, recs] of byFile.entries()) {
      this.cachedRecommendations.set(filePath, recs);
      this.applyForNormalizedFile(filePath, recs);
    }
  }

  clearForFile(filePath: string): void {
    const normalized = path.resolve(filePath);
    this.cachedRecommendations.delete(normalized);
    this.isApplying = true;
    try {
      this.collection.delete(vscode.Uri.file(normalized));
    } finally {
      this.isApplying = false;
    }
  }

  clear(): void {
    this.cachedRecommendations.clear();
    this.isApplying = true;
    try {
      this.collection.clear();
    } finally {
      this.isApplying = false;
    }
  }

  dispose(): void {
    this.diagnosticChangeListener.dispose();
    this.cachedRecommendations.clear();
    this.collection.dispose();
  }

  private applyForNormalizedFile(
    normalized: string,
    fileRecs: readonly RecommendationPayload[],
  ): void {
    const uri = vscode.Uri.file(normalized);
    const existingByFile = new Map<string, ExistingDiagnosticKey[]>([
      [normalized, readExternalDiagnostics(uri)],
    ]);
    const specs = buildRecommendationDiagnosticSpecs(fileRecs, existingByFile);
    this.isApplying = true;
    try {
      if (specs.length === 0) {
        this.collection.delete(uri);
      } else {
        this.collection.set(
          uri,
          specs.map((s) => specToDiagnostic(s)),
        );
      }
    } finally {
      this.isApplying = false;
    }
  }
}

function readExternalDiagnostics(uri: vscode.Uri): ExistingDiagnosticKey[] {
  const results: ExistingDiagnosticKey[] = [];
  for (const diag of vscode.languages.getDiagnostics(uri)) {
    if (diag.source === 'PetitParser') continue;
    const rawCode =
      typeof diag.code === 'object' && diag.code !== null
        ? String(diag.code.value)
        : diag.code !== undefined
          ? String(diag.code)
          : '';
    if (!rawCode) continue;
    results.push({
      code: rawCode,
      line: diag.range.start.line,
    });
  }
  return results;
}

function specToDiagnostic(spec: DiagnosticSpec): vscode.Diagnostic {
  const range = new vscode.Range(
    spec.startLine,
    spec.startChar,
    spec.endLine,
    spec.endChar,
  );
  const severity =
    spec.severity === 'error'
      ? vscode.DiagnosticSeverity.Error
      : spec.severity === 'warning'
        ? vscode.DiagnosticSeverity.Warning
        : vscode.DiagnosticSeverity.Information;
  const diag = new vscode.Diagnostic(range, spec.message, severity);
  diag.source = 'PetitParser';
  diag.code = spec.code;
  if (spec.related.length > 0) {
    diag.relatedInformation = spec.related.map(
      (r) =>
        new vscode.DiagnosticRelatedInformation(
          new vscode.Location(
            vscode.Uri.file(r.filePath),
            new vscode.Range(r.startLine, r.startChar, r.endLine, r.endChar),
          ),
          r.message,
        ),
    );
  }
  return diag;
}
