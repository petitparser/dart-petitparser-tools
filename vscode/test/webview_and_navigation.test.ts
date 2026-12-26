import * as assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vm from 'node:vm';
import { describe, it } from 'node:test';

import { buildCodeLensSpecs } from '../src/codeLensFormat';
import {
  findExplicitTargetAtPosition,
  findRuleAtPosition,
  findTargetAtPosition,
} from '../src/cursorMatch';
import {
  buildDartDebugLaunchConfiguration,
  clampMaxDebugSteps,
  DEFAULT_MAX_DEBUG_STEPS,
  MAX_ALLOWED_DEBUG_STEPS,
} from '../src/debugLaunchConfig';
import {
  buildInspectorProperties,
  INSPECTOR_GROUP_IDS,
  InspectorExpansionState,
} from '../src/inspectorExpansion';
import {
  collectVisibleStandaloneParsers,
  formatWorkspaceFileLabel,
  isEmptyInspectResult,
  isExcludedWorkspaceDartPath,
  looksLikePetitParserDefinitionFile,
} from '../src/parsersTreeCore';
import {
  canConfigureFactoryForReason,
  evaluateLiveAccess,
  sanitizeLiveFactories,
} from '../src/livePolicy';
import {
  RailroadPanelState,
  reconcileRailroadState,
  resolveRailroadOpenState,
} from '../src/railroadCore';
import {
  buildDependenciesHtml,
  buildRailroadHtml,
  buildRunHtml,
} from '../src/panelTemplates';
import {
  InspectGrammarResult,
  looksLikePetitParserDart,
  PrepareDebugHarnessResult,
  RunDebugStepPayload,
} from '../src/types';
import {
  clampScale,
  computeAnchoredZoom,
  computeHeatmapLevel,
  computeHorizontalAlignedScroll,
  resolveSvgClickAction,
  sanitizeSvgStyleText,
  shouldStartDrag,
} from '../src/webview/canvasController';
import {
  buildDisambiguatedFileLabels,
  extractFileBasename,
  formatCompactInputRange,
  formatInputPosition,
  formatInputRange,
  formatMicros,
  formatParserStack,
  formatSourceLocation,
} from '../src/webview/runFormat';
import {
  compareSortValues,
  sortRowsByColumn,
} from '../src/webview/sortableTable';
import {
  buildSynchronizedInputSegments,
  clientXToProgressSvgX,
  findAdjacentOutcomeStepIndex,
  findBoundaryOutcomeStepIndex,
  findFarthestFailureStepIndex,
  findNearestStepIndexForProgressStep,
  findStepIndexForBacktrack,
  findStepIndexForDiagnose,
  findStepIndexForProduction,
  findStepIndexForTraceId,
  findWorstBacktrackCliff,
  getDebugStepLabel,
  getDebugStepRuleName,
  getDebugStepTopRule,
  mapProgressXToStep,
  offsetToLineColumn,
  reconstructDebugCallStack,
  reconstructDebugRuleStack,
} from '../src/webview/timeTravel';
import {
  buildWebviewCsp,
  renderWebviewShell,
  SHARED_WEBVIEW_CSS,
} from '../src/webviewHtml';

describe('looksLikePetitParserDart early-exit gating', () => {
  it('matches PetitParser imports, GrammarDefinition, ExpressionBuilder, and PetitParser part files', () => {
    assert.equal(
      looksLikePetitParserDart("import 'package:petitparser/petitparser.dart';"),
      true,
    );
    assert.equal(
      looksLikePetitParserDart('class Foo extends GrammarDefinition {}'),
      true,
    );
    assert.equal(
      looksLikePetitParserDart('final b = ExpressionBuilder<int>();'),
      true,
    );
    assert.equal(
      looksLikePetitParserDart("part of 'grammar.dart';\nParser numRule() => ref0(digit);"),
      true,
    );
    // Unrelated generated or standard Dart `part of` files must NOT wake the server!
    assert.equal(
      looksLikePetitParserDart("part of 'user.dart';\nclass _$User { final int id = 0; }"),
      false,
    );
    assert.equal(
      looksLikePetitParserDart("void main() { print('hello'); }"),
      false,
    );
  });
});

describe('findRuleAtPosition and findTargetAtPosition cursor synchronization', () => {
  // Notice: declarationSpan.length is only the class name token (11 chars),
  // matching what Dart analyzer actually emits!
  const sampleInspect: InspectGrammarResult = {
    libraryPath: '/repo/lib/calc.dart',
    contextRoot: '/repo',
    resolvedDependencies: [],
    standaloneParsers: [
      {
        name: 'standaloneWord',
        kind: 'topLevelVariable',
        filePath: '/repo/lib/calc.dart',
        span: {
          filePath: '/repo/lib/calc.dart',
          offset: 480,
          length: 40,
          line: 22,
          column: 1,
        },
        nodeCount: 3,
        hasOpaque: false,
        skippedActionKinds: [],
      },
    ],
    grammars: [
      {
        name: 'CalcGrammar',
        filePath: '/repo/lib/calc.dart',
        isMixin: false,
        isAbstract: false,
        hasExternalMixin: false,
        declarationSpan: {
          filePath: '/repo/lib/calc.dart',
          offset: 20,
          length: 11,
          line: 1,
          column: 7,
        },
        startRule: 'start',
        skippedActionKinds: [],
        rules: [
          {
            name: 'start',
            displayName: 'start',
            isDeclaredHere: true,
            isOverride: true,
            isNullable: false,
            isReachableFromStart: true,
            isCyclic: false,
            isLeftRecursive: false,
            hasOpaque: false,
            callees: ['number'],
            callers: [],
            definitionSpan: {
              filePath: '/repo/lib/calc.dart',
              offset: 60,
              length: 5,
              line: 3,
              column: 10,
            },
          },
          {
            name: 'number',
            displayName: 'number',
            isDeclaredHere: true,
            isOverride: false,
            isNullable: false,
            isReachableFromStart: true,
            isCyclic: false,
            isLeftRecursive: false,
            hasOpaque: false,
            callees: [],
            callers: ['start'],
            definitionSpan: {
              filePath: '/repo/lib/calc.dart',
              offset: 180,
              length: 6,
              line: 8,
              column: 10,
            },
          },
        ],
        parametrizedParsers: [
          {
            name: 'token',
            parameterCount: 1,
            callSiteCount: 2,
            definitionSpan: {
              filePath: '/repo/lib/calc.dart',
              offset: 320,
              length: 5,
              line: 14,
              column: 10,
            },
          },
        ],
      },
    ],
  };

  it('matches exact production span and cursor inside production body even when declarationSpan is only class identifier', () => {
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 62),
      { grammarName: 'CalcGrammar', ruleName: 'start', isParametrized: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 120),
      { grammarName: 'CalcGrammar', ruleName: 'start', isParametrized: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 250),
      { grammarName: 'CalcGrammar', ruleName: 'number', isParametrized: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 340),
      { grammarName: 'CalcGrammar', ruleName: 'token', isParametrized: true },
    );
  });

  it('resolves ParserTarget for productions, standalone parsers, and class header', () => {
    assert.deepEqual(
      findTargetAtPosition(sampleInspect, '/repo/lib/calc.dart', 250, 10),
      {
        filePath: '/repo/lib/calc.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'number',
      },
    );
    assert.deepEqual(
      findTargetAtPosition(sampleInspect, '/repo/lib/calc.dart', 490, 22),
      {
        filePath: '/repo/lib/calc.dart',
        parserName: 'standaloneWord',
      },
    );
    // On class declaration line before first production: selects grammar target
    assert.deepEqual(
      findTargetAtPosition(sampleInspect, '/repo/lib/calc.dart', 25, 1),
      {
        filePath: '/repo/lib/calc.dart',
        grammarName: 'CalcGrammar',
      },
    );
  });

  it('does not let a preceding standalone parser swallow a subsequent grammar header or parametrized production', () => {
    const standaloneFirstInspect: InspectGrammarResult = {
      libraryPath: '/repo/lib/lisp.dart',
      contextRoot: '/repo',
      resolvedDependencies: [],
      standaloneParsers: [
        {
          name: 'lispParser',
          kind: 'topLevelVariable',
          filePath: '/repo/lib/lisp.dart',
          span: { filePath: '/repo/lib/lisp.dart', offset: 50, length: 10, line: 4, column: 7 },
          nodeCount: 2,
          hasOpaque: false,
          skippedActionKinds: [],
        },
      ],
      grammars: [
        {
          name: 'LispGrammar',
          filePath: '/repo/lib/lisp.dart',
          isMixin: false,
          isAbstract: false,
          hasExternalMixin: false,
          declarationSpan: {
            filePath: '/repo/lib/lisp.dart',
            offset: 200,
            length: 11,
            line: 10,
            column: 7,
          },
          startRule: 'start',
          skippedActionKinds: [],
          rules: [
            {
              name: 'start',
              displayName: 'LispGrammar.start',
              isDeclaredHere: true,
              isOverride: true,
              isNullable: false,
              isReachableFromStart: true,
              isCyclic: false,
              isLeftRecursive: false,
              hasOpaque: false,
              callees: [],
              callers: [],
              definitionSpan: {
                filePath: '/repo/lib/lisp.dart',
                offset: 260,
                length: 5,
                line: 12,
                column: 10,
              },
            },
          ],
          parametrizedParsers: [
            {
              name: 'token',
              parameterCount: 1,
              callSiteCount: 2,
              definitionSpan: {
                filePath: '/repo/lib/lisp.dart',
                offset: 340,
                length: 5,
                line: 16,
                column: 10,
              },
            },
          ],
        },
      ],
    };

    // Cursor on standalone parser itself
    assert.deepEqual(
      findTargetAtPosition(standaloneFirstInspect, '/repo/lib/lisp.dart', 90, 6),
      { filePath: '/repo/lib/lisp.dart', parserName: 'lispParser' },
    );
    // Cursor on class header below standalone parser must resolve to grammar, NOT standalone!
    assert.deepEqual(
      findTargetAtPosition(standaloneFirstInspect, '/repo/lib/lisp.dart', 205, 10),
      { filePath: '/repo/lib/lisp.dart', grammarName: 'LispGrammar' },
    );
    // Cursor inside parametrized production must resolve to enclosing grammar, NOT earlier standalone!
    assert.deepEqual(
      findTargetAtPosition(standaloneFirstInspect, '/repo/lib/lisp.dart', 355, 17),
      { filePath: '/repo/lib/lisp.dart', grammarName: 'LispGrammar' },
    );
  });

  it('returns null outside grammar declarations or for unrelated files', () => {
    assert.equal(
      findRuleAtPosition(sampleInspect, '/repo/lib/other.dart', 100),
      null,
    );
    assert.equal(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 10),
      null,
    );
    assert.equal(
      findExplicitTargetAtPosition(sampleInspect, '/repo/lib/calc.dart', 10),
      null,
    );
    assert.deepEqual(
      findTargetAtPosition(sampleInspect, '/repo/lib/calc.dart', 10),
      {
        filePath: '/repo/lib/calc.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
      },
    );
  });
});

describe('SvgCanvasController zoom & drag math', () => {
  it('computes left-aligned Railroad scroll and if-needed Dependencies scroll', () => {
    const vp = { left: 0, top: 0, width: 400, height: 300 };
    const offscreenRight = { left: 600, top: 500, width: 200, height: 80 };
    const rrScroll = computeHorizontalAlignedScroll({
      viewportRect: vp,
      elementRect: offscreenRight,
      scrollLeft: 250,
      scrollTop: 100,
      horizontal: 'start',
    });
    assert.equal(rrScroll.shouldScroll, true);
    assert.equal(rrScroll.scrollLeft, 0);
    assert.equal(rrScroll.scrollTop, 490);

    const alreadyVisible = { left: 80, top: 60, width: 120, height: 40 };
    const depNoScroll = computeHorizontalAlignedScroll({
      viewportRect: vp,
      elementRect: alreadyVisible,
      scrollLeft: 50,
      scrollTop: 30,
      horizontal: 'nearest',
    });
    assert.equal(depNoScroll.shouldScroll, false);
    assert.equal(depNoScroll.scrollLeft, 50);
    assert.equal(depNoScroll.scrollTop, 30);

    const depScroll = computeHorizontalAlignedScroll({
      viewportRect: vp,
      elementRect: offscreenRight,
      scrollLeft: 50,
      scrollTop: 30,
      horizontal: 'nearest',
    });
    assert.equal(depScroll.shouldScroll, true);
    assert.equal(depScroll.scrollLeft, 550);
    assert.equal(depScroll.scrollTop, 420);
  });

  it('clamps scale within safe bounds', () => {
    assert.equal(clampScale(0.01), 0.2);
    assert.equal(clampScale(10), 4.0);
    assert.equal(clampScale(1.5), 1.5);
  });

  it('enforces 4px drag threshold before suppressing clicks', () => {
    assert.equal(shouldStartDrag(0, 0), false);
    assert.equal(shouldStartDrag(3, 2), false); // hypot ~3.605
    assert.equal(shouldStartDrag(4, 0), true);
    assert.equal(shouldStartDrag(3, 3), true); // hypot ~4.24
  });

  it('keeps pointer anchor point stationary across anchored zoom', () => {
    const res = computeAnchoredZoom({
      oldScale: 1.0,
      targetScale: 2.0,
      scrollLeft: 100,
      scrollTop: 50,
      anchorX: 200,
      anchorY: 100,
    });
    assert.equal(res.scale, 2.0);
    assert.equal(res.scrollLeft, 400);
    assert.equal(res.scrollTop, 200);
  });
});

describe('Webview CSP, [hidden] CSS rule, HTML escaping, and SVG theme bindings', () => {
  it('enforces strict nonce-based CSP with no unsafe-inline or unsafe-eval', () => {
    const csp = buildWebviewCsp('https://vscode-webview.local', 'abc123');
    assert.ok(csp.includes("default-src 'none'"));
    assert.ok(csp.includes("script-src 'nonce-abc123'"));
    assert.ok(csp.includes("style-src https://vscode-webview.local 'nonce-abc123'"));
    assert.ok(!csp.includes('unsafe-inline'));
    assert.ok(!csp.includes('unsafe-eval'));
  });

  it('enforces [hidden] { display: none !important; } so empty banners and debugger bars never render as stripes', () => {
    assert.match(SHARED_WEBVIEW_CSS, /\[hidden\]\s*\{\s*display:\s*none\s*!important;\s*\}/);
  });

  it('escapes HTML title and maps all --pp-* SVG CSS tokens onto --vscode-* variables', () => {
    const html = renderWebviewShell({
      title: 'Test <script>alert(1)</script>',
      cspSource: 'https://vscode-webview.local',
      nonce: 'n0nce',
      scriptUri: 'https://vscode-webview.local/app.js',
      bodyHtml: '<main></main>',
    });
    assert.ok(html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'));
    assert.ok(!html.includes('<title>Test <script>'));

    for (const token of [
      '--pp-track',
      '--pp-endpoint',
      '--pp-term-bg',
      '--pp-nonterm-bg',
      '--pp-opaque-bg',
      '--pp-edge',
      '--pp-cycle',
      '--pp-start-bg',
      '--pp-surface-bg',
      '--pp-grid',
      '--pp-accent',
      '--pp-success',
      '--pp-danger',
    ]) {
      assert.ok(
        SHARED_WEBVIEW_CSS.includes(`${token}:`),
        `Expected SHARED_WEBVIEW_CSS to bind ${token}`,
      );
    }
  });

  it('contains zero inline HTML style attributes in panel templates', () => {
    const srcDir = path.resolve(__dirname, '..', 'src');
    for (const file of [
      'panelTemplates.ts',
      'railroadPanel.ts',
      'dependenciesPanel.ts',
      'runPanel.ts',
    ]) {
      const source = fs.readFileSync(path.join(srcDir, file), 'utf8');
      assert.equal(
        /\sstyle="[^"]*"/.test(source),
        false,
        `Found CSP-blocked inline style="..." attribute in ${file}`,
      );
    }
  });

  it('binds active production highlight CSS selectors for Railroad and Dependencies and keeps Run value area flexible', () => {
    assert.ok(
      SHARED_WEBVIEW_CSS.includes('.pp-active-rule > text.pp-rr-rule-title'),
      'Expected Railroad active production title CSS rule',
    );
    assert.ok(
      SHARED_WEBVIEW_CSS.includes('[data-rule].pp-active-rule rect'),
      'Expected Dependencies active node CSS rule',
    );
    const runHtml = buildRunHtml({
      cspSource: 'vscode-webview://test',
      nonce: 'n1',
      scriptUri: 'vscode-webview://test/run.js',
    });
    assert.ok(runHtml.includes('table.pp-table.pp-parser-table'));
    assert.ok(runHtml.includes('max-width: 0;'));
    assert.ok(runHtml.includes('.pp-parser-label'));
    assert.ok(runHtml.includes('text-overflow: ellipsis'));
    assert.equal(runHtml.includes('max-width: 36ch'), false);
    assert.equal(runHtml.includes('max-width: 600px;'), false);
    assert.ok(runHtml.includes('height: 200px;'));
    assert.ok(runHtml.includes('.pp-dbg-legend'));
    assert.ok(runHtml.includes('id="run-dbg-legend"'));
    assert.equal(runHtml.includes('.pp-dbg-stack {\n  display: block;\n  overflow-x: auto;\n  border-top:'), false);
    assert.ok(runHtml.includes('.pp-result-container {\n  flex: 1 1 auto;\n  min-height: 0;\n  display: flex;\n  flex-direction: column;\n  gap: 0;\n  padding: 0;'));
    assert.equal(runHtml.includes('.pp-result-box {\n  position: relative;\n  flex: 1 1 auto;\n  min-height: 0;\n  display: flex;\n  flex-direction: column;\n  overflow: hidden;\n  border:'), false);
    assert.equal(runHtml.includes('.pp-result-value-fill {\n  flex: 1 1 auto;\n  min-height: 0;\n  overflow: auto;\n  padding: 8px 10px;\n  margin: 0;\n  border:'), false);
    assert.ok(runHtml.includes('.pp-result-value-fill > p {\n  margin: 0;'));
    assert.equal(runHtml.includes('style="'), false);
    assert.ok(runHtml.includes('id="run-input-backdrop"'));
    assert.ok(runHtml.includes('field-sizing: content;'));
    assert.ok(runHtml.includes('min-block-size: calc(1lh + 10px);'));
    assert.ok(runHtml.includes('max-block-size: calc(10lh + 10px);'));
    assert.ok(runHtml.includes('container-type: inline-size;'));
    assert.ok(runHtml.includes('@container (min-width: 540px)'));
    assert.equal(runHtml.includes('id="run-summary"'), false);
    assert.equal(runHtml.includes('pp-dbg-card'), false);
    assert.equal(runHtml.includes('Live Dart'), false);
    assert.equal(runHtml.includes('Generate'), false);
    assert.equal(runHtml.includes('Clear Highlight'), false);
    assert.equal(runHtml.includes('Breakpoint'), false);
  });

  it('sanitizes dangerous CSS directives inside embedded SVG style tags', () => {
    const cleaned = sanitizeSvgStyleText(
      '@import url("https://evil.example/x.css");\n.pp-rr-track { stroke: var(--pp-track); background: url(javascript:alert(1)); }',
    );
    assert.ok(!cleaned.includes('@import'));
    assert.ok(!cleaned.includes('javascript:'));
    assert.ok(cleaned.includes('stroke: var(--pp-track)'));
  });

  it('gives every interactive control in Webview HTML templates a non-empty title tooltip', () => {
    const templates = [
      ['run', buildRunHtml({ cspSource: 'vscode-webview://test', nonce: 'n1', scriptUri: 'vscode-webview://test/run.js' })],
      ['railroad', buildRailroadHtml({ cspSource: 'vscode-webview://test', nonce: 'n2', scriptUri: 'vscode-webview://test/railroad.js' })],
      ['dependencies', buildDependenciesHtml({ cspSource: 'vscode-webview://test', nonce: 'n3', scriptUri: 'vscode-webview://test/dependencies.js' })],
    ] as const;
    for (const [name, html] of templates) {
      for (const match of html.matchAll(/<(button|select|input|textarea)\b([^>]*)>/g)) {
        const tag = match[1];
        const attrs = match[2];
        const titleMatch = /\btitle="([^"]*)"/.exec(attrs);
        assert.ok(
          titleMatch !== null && titleMatch[1].trim().length > 0,
          `Missing non-empty title tooltip on <${tag}${attrs}> in ${name} template`,
        );
      }
    }
  });
});

describe('SVG click routing and backtrack heatmap levels', () => {
  const spanRule = { filePath: '/repo/a.dart', offset: 10, length: 5 };
  const spanTerm = { filePath: '/repo/a.dart', offset: 40, length: 8 };
  const originSpans = { o1: spanRule, o2: spanTerm };

  it('routes non-terminal boxes and Dependencies nodes to jumpToRule even when data-origin-id is present', () => {
    const action = resolveSvgClickAction({
      originId: 'o1',
      originElementRule: 'number',
      ancestorRule: 'number',
      originSpans,
    });
    assert.deepEqual(action, {
      kind: 'jumpToRule',
      ruleName: 'number',
      fallbackSpan: spanRule,
    });
  });

  it('routes terminal boxes inside All-Productions sections to jumpToSpan', () => {
    const action = resolveSvgClickAction({
      originId: 'o2',
      originElementRule: null,
      ancestorRule: 'expr',
      originSpans,
    });
    assert.deepEqual(action, {
      kind: 'jumpToSpan',
      span: spanTerm,
    });
  });

  it('maps discrete 1..4 heatmap intensities without clamping everything to level 4', () => {
    assert.equal(computeHeatmapLevel(1), 1);
    assert.equal(computeHeatmapLevel(2), 2);
    assert.equal(computeHeatmapLevel(3), 3);
    assert.equal(computeHeatmapLevel(4), 4);
    assert.equal(computeHeatmapLevel(0.25), 1);
    assert.equal(computeHeatmapLevel(0.5), 2);
    assert.equal(computeHeatmapLevel(0.75), 3);
    assert.equal(computeHeatmapLevel(0.95), 4);
  });
});

describe('CodeLens formatting (Run / Debug / Inspect / Railroad / Dependencies order & single-char badges)', () => {
  const dummySpan = { filePath: '/repo/calc.dart', offset: 10, length: 4 };

  it('orders actions as Run, Inspect, Railroad, Dependencies with ε and ↻ badges', () => {
    const parserSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'parser',
      grammarName: 'CalcGrammar',
      ruleName: 'number',
      span: dummySpan,
      incomingCount: 1,
      outgoingCount: 0,
      callSiteCount: 2,
      isNullable: true,
      isCyclic: true,
      isLeftRecursive: false,
      warningCount: 1,
    });
    const parserTitles = parserSpecs.map((s) => s.title);
    assert.deepEqual(parserTitles, [
      '$(play)\u00A0Run',
      '$(inspect)\u00A0Inspect',
      '$(git-branch)\u00A0Railroad',
      '$(references)\u00A0Dependencies',
      'ε ↻ · 1 warning',
    ]);
    assert.equal(
      parserSpecs.some(
        (s) =>
          s.title.includes('Sample') ||
          s.title.includes('Play') ||
          s.title.includes('Optimizer') ||
          s.title.includes(' in · '),
      ),
      false,
    );

    const classSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'grammarClass',
      grammarName: 'CalcGrammar',
      span: dummySpan,
    });
    assert.deepEqual(
      classSpecs.map((s) => s.title),
      [
        '$(play)\u00A0Run',
        '$(git-branch)\u00A0Railroad',
        '$(references)\u00A0Dependencies',
      ],
    );

    const mixinSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'grammarMixin',
      grammarName: 'CalcMixin',
      span: dummySpan,
    });
    assert.deepEqual(
      mixinSpecs.map((s) => s.title),
      [
        '$(play)\u00A0Run',
        '$(git-branch)\u00A0Railroad',
        '$(references)\u00A0Dependencies',
      ],
    );

    const standaloneSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'standalone',
      parserName: 'standaloneWord',
      span: dummySpan,
    });
    assert.deepEqual(
      standaloneSpecs.map((s) => s.title),
      ['$(play)\u00A0Run', '$(git-branch)\u00A0Railroad'],
    );
  });

  it('labels parametrized parsers without macro terminology or in counts', () => {
    const specs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'parametrizedParser',
      grammarName: 'CalcGrammar',
      ruleName: 'spaced',
      parameterCount: 1,
      incomingCount: 3,
      callSiteCount: 3,
      span: dummySpan,
    });
    assert.equal(specs.length, 1);
    assert.equal(specs[0].title, 'parametrized parser (1)');
    assert.equal(specs[0].command, 'petitparser.inspectParser');
    assert.equal(specs[0].tooltip, 'Parametrized parser (3 call sites)');
    assert.equal(specs[0].tooltip?.toLowerCase().includes('macro'), false);

    const parserSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'parser',
      grammarName: 'CalcGrammar',
      ruleName: 'expr',
      span: dummySpan,
    });
    assert.deepEqual(
      parserSpecs.map((s) => s.tooltip),
      [
        'Run parser',
        'Inspect parser',
        'Show Railroad diagram',
        'Show Dependencies graph',
      ],
    );
  });
});

describe('Live Mode Workspace Trust, opt-in policy & factory sanitization', () => {
  it('blocks Live Mode whenever workspace is untrusted, even if setting or session flag is true', () => {
    const blocked1 = evaluateLiveAccess({
      isWorkspaceTrusted: false,
      settingAllowLive: false,
      sessionApproved: false,
    });
    assert.equal(blocked1.status, 'blocked_untrusted');

    const blocked2 = evaluateLiveAccess({
      isWorkspaceTrusted: false,
      settingAllowLive: true,
      sessionApproved: true,
    });
    assert.equal(blocked2.status, 'blocked_untrusted');
  });

  it('requires explicit opt-in or setting in trusted workspaces before allowing Live Mode', () => {
    const needsOptIn = evaluateLiveAccess({
      isWorkspaceTrusted: true,
      settingAllowLive: false,
      sessionApproved: false,
    });
    assert.equal(needsOptIn.status, 'needs_opt_in');

    assert.equal(
      evaluateLiveAccess({
        isWorkspaceTrusted: true,
        settingAllowLive: true,
        sessionApproved: false,
      }).status,
      'allowed',
    );
    assert.equal(
      evaluateLiveAccess({
        isWorkspaceTrusted: true,
        settingAllowLive: false,
        sessionApproved: true,
      }).status,
      'allowed',
    );
  });

  it('distinguishes factory-configurable reasons and sanitizes petitparser.live.factories', () => {
    assert.equal(canConfigureFactoryForReason('non_zero_arg_constructor'), true);
    assert.equal(canConfigureFactoryForReason('abstract_class'), true);
    assert.equal(canConfigureFactoryForReason('generic_class'), true);
    assert.equal(canConfigureFactoryForReason('private_class'), true);
    assert.equal(canConfigureFactoryForReason('flutter_import'), false);
    assert.equal(canConfigureFactoryForReason('missing_package_config'), false);

    assert.deepEqual(
      sanitizeLiveFactories({
        ' CalcGrammar ': ' CalcGrammar(strict: true) ',
        blank: '   ',
        badType: 42,
      }),
      { CalcGrammar: 'CalcGrammar(strict: true)' },
    );
    assert.deepEqual(sanitizeLiveFactories(null), {});
    assert.deepEqual(sanitizeLiveFactories(['not', 'an', 'object']), {});
  });
});

describe('Level 1 Time-Travel Debugger navigation & synchronized input rendering', () => {
  const sampleLabels = ['start', 'branchA', 'word', 'branchB', 'char("x")'];
  const sampleSteps: RunDebugStepPayload[] = [
    {
      index: 0,
      step: 1,
      traceId: 1,
      phase: 'enter',
      labelId: 0,
      ruleNameId: 0,
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      visitCount: 1,
      spanId: 0,
    },
    {
      index: 1,
      step: 2,
      traceId: 2,
      phase: 'enter',
      labelId: 1,
      ruleNameId: 1,
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      parentIndex: 0,
      visitCount: 1,
      spanId: 1,
    },
    {
      index: 2,
      step: 3,
      traceId: 3,
      phase: 'enter',
      labelId: 2,
      ruleNameId: 2,
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      parentIndex: 1,
      visitCount: 1,
      spanId: 2,
    },
    {
      index: 3,
      step: 4,
      traceId: 3,
      phase: 'exit',
      labelId: 2,
      ruleNameId: 2,
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'success',
      parentIndex: 1,
      visitCount: 1,
      durationMicros: 12,
      valuePreview: 'hello',
      spanId: 2,
    },
    {
      index: 4,
      step: 5,
      traceId: 2,
      phase: 'exit',
      labelId: 1,
      ruleNameId: 1,
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'failure',
      parentIndex: 0,
      visitCount: 1,
      durationMicros: 20,
      failureMessage: '"!" expected',
      spanId: 1,
    },
    {
      index: 5,
      step: 6,
      traceId: 4,
      phase: 'enter',
      labelId: 3,
      ruleNameId: 3,
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      parentIndex: 0,
      visitCount: 1,
      spanId: 3,
    },
    {
      index: 6,
      step: 7,
      traceId: 5,
      phase: 'enter',
      labelId: 2,
      ruleNameId: 2,
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      parentIndex: 5,
      visitCount: 2,
      spanId: 2,
    },
    {
      index: 7,
      step: 8,
      traceId: 5,
      phase: 'exit',
      labelId: 2,
      ruleNameId: 2,
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'success',
      parentIndex: 5,
      visitCount: 2,
      durationMicros: 10,
      valuePreview: 'hello',
      spanId: 2,
    },
    {
      index: 8,
      step: 9,
      traceId: 4,
      phase: 'exit',
      labelId: 3,
      ruleNameId: 3,
      isRule: true,
      startPosition: 0,
      endPosition: 6,
      position: 6,
      outcome: 'success',
      parentIndex: 0,
      visitCount: 1,
      durationMicros: 18,
      valuePreview: 'hello?',
      spanId: 3,
    },
    {
      index: 9,
      step: 10,
      traceId: 1,
      phase: 'exit',
      labelId: 0,
      ruleNameId: 0,
      isRule: true,
      startPosition: 0,
      endPosition: 6,
      position: 6,
      outcome: 'success',
      visitCount: 1,
      durationMicros: 45,
      valuePreview: 'hello?',
      spanId: 0,
    },
  ];

  it('reconstructs rule stacks and resolves interned labels safely', () => {
    assert.equal(getDebugStepLabel(sampleSteps[0], sampleLabels), 'start');
    assert.equal(getDebugStepRuleName(sampleSteps[0], sampleLabels), 'start');
    assert.equal(getDebugStepTopRule(sampleSteps, 2, sampleLabels), 'word');
    assert.deepEqual(
      reconstructDebugRuleStack(sampleSteps, 0, sampleLabels),
      ['start'],
    );
    assert.deepEqual(
      reconstructDebugRuleStack(sampleSteps, 3, sampleLabels),
      ['start', 'branchA', 'word'],
    );
    assert.deepEqual(
      reconstructDebugRuleStack(sampleSteps, 6, sampleLabels),
      ['start', 'branchB', 'word'],
    );
    assert.deepEqual(
      reconstructDebugRuleStack(sampleSteps, 9, sampleLabels),
      ['start'],
    );

    // Non-rule leaf inherits enclosing rule stack without appending leaf label.
    const leafSteps: RunDebugStepPayload[] = [
      ...sampleSteps,
      {
        index: 10,
        step: 11,
        phase: 'exit',
        labelId: 4,
        isRule: false,
        startPosition: 0,
        endPosition: 1,
        position: 1,
        outcome: 'failure',
        parentIndex: 6,
        visitCount: 1,
      },
    ];
    assert.equal(getDebugStepRuleName(leafSteps[10], sampleLabels), undefined);
    assert.equal(getDebugStepTopRule(leafSteps, 10, sampleLabels), 'word');
    assert.deepEqual(
      reconstructDebugRuleStack(leafSteps, 10, sampleLabels),
      ['start', 'branchB', 'word'],
    );

    // Cycle guard handles malformed parentIndex >= cur without hanging.
    const cyclic: RunDebugStepPayload[] = [
      { ...sampleSteps[0], parentIndex: 0 },
    ];
    assert.deepEqual(reconstructDebugRuleStack(cyclic, 0, sampleLabels), [
      'start',
      'start',
    ]);

    // Full call stack preserves non-rule combinators while rule stack/topRule skip them.
    const combinatorLabels = ['start', 'seq', 'plus', 'digit expected'];
    const combinatorSteps: RunDebugStepPayload[] = [
      {
        index: 0,
        step: 1,
        phase: 'enter',
        labelId: 0,
        ruleNameId: 0,
        isRule: true,
        startPosition: 0,
        endPosition: 0,
        position: 0,
        outcome: 'pending',
        visitCount: 1,
      },
      {
        index: 1,
        step: 2,
        phase: 'enter',
        labelId: 1,
        isRule: false,
        startPosition: 0,
        endPosition: 0,
        position: 0,
        outcome: 'pending',
        parentIndex: 0,
        visitCount: 1,
      },
      {
        index: 2,
        step: 3,
        phase: 'enter',
        labelId: 2,
        isRule: false,
        startPosition: 0,
        endPosition: 0,
        position: 0,
        outcome: 'pending',
        parentIndex: 1,
        visitCount: 1,
      },
      {
        index: 3,
        step: 4,
        phase: 'exit',
        labelId: 3,
        isRule: false,
        startPosition: 0,
        endPosition: 0,
        position: 0,
        outcome: 'failure',
        parentIndex: 2,
        visitCount: 1,
        failureMessage: 'digit expected',
      },
    ];
    assert.deepEqual(
      reconstructDebugCallStack(combinatorSteps, 3, combinatorLabels).map(
        (f) => f.label,
      ),
      ['start', 'seq', 'plus', 'digit expected'],
    );
    assert.deepEqual(
      reconstructDebugRuleStack(combinatorSteps, 3, combinatorLabels),
      ['start'],
    );
    assert.equal(getDebugStepTopRule(combinatorSteps, 3, combinatorLabels), 'start');

    // Standalone parser with zero rule frames still yields full combinator call stack.
    const standaloneSteps = combinatorSteps.map((s) => ({ ...s, isRule: false }));
    assert.deepEqual(
      reconstructDebugCallStack(standaloneSteps, 3, combinatorLabels).map(
        (f) => f.label,
      ),
      ['start', 'seq', 'plus', 'digit expected'],
    );
    assert.deepEqual(
      reconstructDebugRuleStack(standaloneSteps, 3, combinatorLabels),
      [],
    );
    assert.equal(
      getDebugStepTopRule(standaloneSteps, 3, combinatorLabels),
      undefined,
    );
  });

  it('locates farthest failure, worst backtrack cliff, trace IDs, and progress scrub positions', () => {
    assert.equal(findFarthestFailureStepIndex(sampleSteps, null), 4);
    assert.equal(findFarthestFailureStepIndex([], null), null);

    const cliff = findWorstBacktrackCliff(sampleSteps, sampleLabels);
    assert.ok(cliff);
    assert.equal(cliff.index, 5);
    assert.equal(cliff.fromPosition, 5);
    assert.equal(cliff.toPosition, 0);
    assert.equal(cliff.drop, 5);

    assert.equal(findStepIndexForTraceId(sampleSteps, 3), 3);
    assert.equal(findStepIndexForTraceId(sampleSteps, 999), null);

    assert.equal(mapProgressXToStep(44, 44, 500, 10), 0);
    assert.equal(mapProgressXToStep(294, 44, 500, 10), 5);
    assert.equal(mapProgressXToStep(999, 44, 500, 10), 10);
    assert.equal(findNearestStepIndexForProgressStep(sampleSteps, 6), 5);
    assert.equal(findNearestStepIndexForProgressStep([], 3), null);
  });

  it('builds lossless synchronized input segments layering heatmap, matched/failed range, and cursor', () => {
    const input = 'hello?';
    const heatmap = [{ start: 0, end: 5, intensity: 3, redundantVisits: 2 }];

    const okView = buildSynchronizedInputSegments(input, heatmap, sampleSteps[3]);
    assert.equal(okView.segments.map((s) => s.text).join(''), input);
    assert.equal(okView.cursorOffset, 5);
    assert.equal(okView.cursorAtEnd, false);
    assert.equal(okView.segments[0].heatLevel, 3);
    assert.equal(okView.segments[0].rangeKind, 'matched');
    assert.equal(okView.segments[1].cursorBefore, true);
    assert.equal(okView.segments[1].text, '?');

    const eofView = buildSynchronizedInputSegments(input, heatmap, sampleSteps[9]);
    assert.equal(eofView.segments.map((s) => s.text).join(''), input);
    assert.equal(eofView.cursorAtEnd, true);

    const emptyView = buildSynchronizedInputSegments('', [], sampleSteps[0]);
    assert.deepEqual(emptyView.segments, []);
    assert.equal(emptyView.cursorAtEnd, true);

    assert.deepEqual(offsetToLineColumn('ab\ncd\r\nef', 4), { line: 2, column: 2 });
    assert.deepEqual(offsetToLineColumn('ab\ncd\r\nef', 7), { line: 3, column: 1 });
  });

  it('navigates prev/next success/failure exit steps and resolves Diagnose, Profile, and Backtrack entries', () => {
    // Prev / next exit success and failure (aborted counts as failure)
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 0, 'success', 'next'),
      3,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 3, 'success', 'prev'),
      null,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 0, 'failure', 'next'),
      4,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 4, 'failure', 'next'),
      null,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 7, 'failure', 'prev'),
      4,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(sampleSteps, 4, 'success', 'next'),
      7,
    );
    assert.equal(
      findAdjacentOutcomeStepIndex(
        [{ ...sampleSteps[4], outcome: 'aborted' }],
        null,
        'failure',
        'next',
      ),
      0,
    );
    assert.equal(findAdjacentOutcomeStepIndex([], null, 'success', 'next'), null);

    // First / last boundary exit success and failure (aborted counts as failure)
    assert.equal(
      findBoundaryOutcomeStepIndex(sampleSteps, 'success', 'first'),
      3,
    );
    assert.equal(
      findBoundaryOutcomeStepIndex(sampleSteps, 'success', 'last'),
      9,
    );
    assert.equal(
      findBoundaryOutcomeStepIndex(sampleSteps, 'failure', 'first'),
      4,
    );
    assert.equal(
      findBoundaryOutcomeStepIndex(sampleSteps, 'failure', 'last'),
      4,
    );
    assert.equal(
      findBoundaryOutcomeStepIndex(
        [
          { ...sampleSteps[3], index: 0 },
          { ...sampleSteps[4], index: 1, outcome: 'aborted' },
        ],
        'failure',
        'last',
      ),
      1,
    );
    assert.equal(findBoundaryOutcomeStepIndex([], 'success', 'first'), null);
    assert.equal(
      findBoundaryOutcomeStepIndex([sampleSteps[0]], 'failure', 'last'),
      null,
    );

    // Diagnose lookup: exact failing exit matching label/stack, fallback nearest
    assert.equal(
      findStepIndexForDiagnose(sampleSteps, sampleLabels, {
        position: 5,
        parserLabel: getDebugStepLabel(sampleSteps[4], sampleLabels),
        ruleStack: reconstructDebugRuleStack(sampleSteps, 4, sampleLabels),
      }),
      4,
    );
    assert.equal(
      findStepIndexForDiagnose(sampleSteps, sampleLabels, {
        position: 99,
        parserLabel: 'missing',
        ruleStack: [],
      }),
      8,
    );

    // Profile lookup: prefers failing exit when failures > 0
    assert.equal(
      findStepIndexForProduction(sampleSteps, sampleLabels, {
        label: getDebugStepLabel(sampleSteps[4], sampleLabels),
        ruleName: getDebugStepRuleName(sampleSteps[4], sampleLabels),
        failures: 1,
      }),
      4,
    );
    assert.equal(
      findStepIndexForProduction(sampleSteps, sampleLabels, {
        label: getDebugStepLabel(sampleSteps[3], sampleLabels),
        ruleName: getDebugStepRuleName(sampleSteps[3], sampleLabels),
        failures: 0,
      }),
      3,
    );

    // Backtrack lookup: matches worstOffset with highest visitCount
    assert.equal(
      findStepIndexForBacktrack(sampleSteps, sampleLabels, {
        label: getDebugStepLabel(sampleSteps[7], sampleLabels),
        ruleName: getDebugStepRuleName(sampleSteps[7], sampleLabels),
        worstOffset: sampleSteps[7].startPosition,
      }),
      7,
    );
  });
});

describe('Level 2 Debug in Dart launch configuration & maxDebugSteps', () => {
  it('builds Dart-Code launch configuration and validates ineligible targets', () => {
    const prepared: PrepareDebugHarnessResult = {
      eligible: true,
      scriptPath: '/repo/.dart_tool/petitparser_ide/debug_1234abcd.dart',
      workingDirectory: '/repo',
      packageConfigPath: '/repo/.dart_tool/package_config.json',
      targetLabel: 'CalcGrammar.expr',
      libraryPath: '/repo/lib/calc.dart',
      hasUnsavedChanges: false,
      unsavedFiles: [],
      eligibility: {
        eligible: true,
        targetKind: 'grammar',
        targetLabel: 'CalcGrammar.expr',
        libraryImportUri: 'package:repo/calc.dart',
        factoryKey: 'package:repo/calc.dart#CalcGrammar',
        suggestedFactories: [],
        hasUnsavedChanges: false,
        unsavedFiles: [],
        hasFlutterImport: false,
      },
    };
    const cfg = buildDartDebugLaunchConfiguration(prepared);
    assert.equal(cfg.type, 'dart');
    assert.equal(cfg.request, 'launch');
    assert.equal(cfg.name, 'PetitParser Debug: CalcGrammar.expr');
    assert.equal(cfg.program, prepared.scriptPath);
    assert.equal(cfg.cwd, '/repo');
    assert.equal(cfg.console, 'debugConsole');

    assert.throws(() =>
      buildDartDebugLaunchConfiguration({ ...prepared, eligible: false }),
    );
  });

  it('clamps maxDebugSteps safely', () => {
    assert.equal(clampMaxDebugSteps(undefined), DEFAULT_MAX_DEBUG_STEPS);
    assert.equal(clampMaxDebugSteps(Number.NaN), DEFAULT_MAX_DEBUG_STEPS);
    assert.equal(clampMaxDebugSteps(-5), 0);
    assert.equal(clampMaxDebugSteps(0), 0);
    assert.equal(clampMaxDebugSteps(50000), 50000);
    assert.equal(clampMaxDebugSteps(9999999), MAX_ALLOWED_DEBUG_STEPS);
  });
});

// =============================================================================
// Real compiled Webview bundle execution tests (Node VM + DOM harness)
// =============================================================================

class MockElement {
  tagName: string;
  id = '';
  className = '';
  hidden = false;
  disabled = false;
  checked = false;
  value = '';
  type = '';
  min = '';
  max = '';
  title = '';
  tabIndex = 0;
  nonce = '';
  style: Record<string, string> = {};
  dataset: Record<string, string> = {};
  private _attrs = new Map<string, string>();
  parentNode: MockElement | null = null;
  children: MockElement[] = [];

  get attributes(): Array<{ name: string; value: string }> {
    return [...this._attrs.entries()].map(([name, value]) => ({ name, value }));
  }
  private _textContent = '';
  private listeners = new Map<string, Array<(ev: unknown) => void>>();
  clientWidth = 800;
  clientHeight = 600;
  scrollLeft = 0;
  scrollTop = 0;

  get tHead(): MockElement | null {
    return this.children.find((c) => c.tagName === 'THEAD') ?? null;
  }

  get tBodies(): MockElement[] {
    return this.children.filter((c) => c.tagName === 'TBODY');
  }

  get rows(): MockElement[] {
    return this.children.filter((c) => c.tagName === 'TR');
  }

  get cells(): MockElement[] {
    return this.children.filter(
      (c) => c.tagName === 'TH' || c.tagName === 'TD',
    );
  }

  get cellIndex(): number {
    if (!this.parentNode) return -1;
    return this.parentNode.cells.indexOf(this);
  }

  classList = {
    add: (...names: string[]) => {
      const set = new Set(this.className.split(/\s+/).filter(Boolean));
      for (const n of names) set.add(n);
      this.className = [...set].join(' ');
    },
    remove: (...names: string[]) => {
      const set = new Set(this.className.split(/\s+/).filter(Boolean));
      for (const n of names) set.delete(n);
      this.className = [...set].join(' ');
    },
    toggle: (name: string, force?: boolean) => {
      const set = new Set(this.className.split(/\s+/).filter(Boolean));
      const has = force ?? !set.has(name);
      if (has) set.add(name);
      else set.delete(name);
      this.className = [...set].join(' ');
      return has;
    },
    contains: (name: string) => this.className.split(/\s+/).includes(name),
  };

  constructor(tagName: string) {
    this.tagName = tagName.toUpperCase();
  }

  get textContent(): string {
    if (this.children.length === 0) return this._textContent;
    return (
      this._textContent + this.children.map((c) => c.textContent).join('')
    );
  }

  set textContent(v: string) {
    this._textContent = v;
    this.children = [];
  }

  get childElementCount(): number {
    return this.children.length;
  }

  get options(): MockElement[] {
    return this.children.filter((c) => c.tagName === 'OPTION');
  }

  setAttribute(name: string, val: string): void {
    this._attrs.set(name, String(val));
    if (name === 'id') this.id = String(val);
    if (name === 'class') this.className = String(val);
    if (name === 'hidden') this.hidden = true;
    if (name === 'disabled') this.disabled = true;
    if (name === 'checked') this.checked = true;
    if (name === 'value') this.value = String(val);
    if (name.startsWith('data-')) {
      const key = name
        .slice(5)
        .replace(/-([a-z])/g, (_, ch: string) => ch.toUpperCase());
      this.dataset[key] = String(val);
    }
  }

  getAttribute(name: string): string | null {
    return this._attrs.get(name) ?? null;
  }

  removeAttribute(name: string): void {
    this._attrs.delete(name);
    if (name === 'hidden') this.hidden = false;
  }

  appendChild(child: MockElement): MockElement {
    if (child.parentNode) {
      const idx = child.parentNode.children.indexOf(child);
      if (idx !== -1) child.parentNode.children.splice(idx, 1);
    }
    child.parentNode = this;
    this.children.push(child);
    return child;
  }

  append(...nodes: MockElement[]): void {
    for (const n of nodes) this.appendChild(n);
  }

  replaceChildren(...nodes: MockElement[]): void {
    for (const old of this.children) old.parentNode = null;
    this.children = [];
    this._textContent = '';
    for (const n of nodes) this.appendChild(n);
  }

  closest(selector: string): MockElement | null {
    let curr: MockElement | null = this;
    while (curr) {
      if (matchesSimpleSelector(curr, selector)) return curr;
      curr = curr.parentNode;
    }
    return null;
  }

  addEventListener(type: string, fn: (ev: unknown) => void): void {
    const list = this.listeners.get(type) ?? [];
    list.push(fn);
    this.listeners.set(type, list);
  }

  dispatch(type: string, event: Record<string, unknown> = {}): void {
    for (const fn of this.listeners.get(type) ?? []) {
      fn({
        target: this,
        preventDefault: () => undefined,
        stopPropagation: () => undefined,
        ...event,
      });
    }
  }

  querySelectorAll(selector?: string): MockElement[] {
    if (!selector) return [];
    const results: MockElement[] = [];
    const visit = (node: MockElement): void => {
      for (const child of node.children) {
        if (matchesSimpleSelector(child, selector)) {
          results.push(child);
        }
        visit(child);
      }
    };
    visit(this);
    return results;
  }

  querySelector(selector?: string): MockElement | null {
    return this.querySelectorAll(selector)[0] ?? null;
  }

  focus(): void {
    // no-op
  }

  scrollIntoView(): void {
    // no-op
  }

  getBoundingClientRect() {
    return { left: 0, top: 0, width: this.clientWidth, height: this.clientHeight };
  }

  remove(): void {
    // no-op
  }
}

function matchesSimpleSelector(el: MockElement, selector: string): boolean {
  const s = selector.trim();
  const tagClassMatch = /^([a-zA-Z0-9-]+)\.([a-zA-Z0-9_-]+)$/.exec(s);
  if (tagClassMatch) {
    return (
      el.tagName === tagClassMatch[1].toUpperCase() &&
      el.classList.contains(tagClassMatch[2])
    );
  }
  if (s.startsWith('.')) {
    return el.classList.contains(s.slice(1));
  }
  const attrMatch = /^\[([a-zA-Z0-9-]+)(?:="([^"]*)")?\]$/.exec(s);
  if (attrMatch) {
    const val = el.getAttribute(attrMatch[1]);
    return attrMatch[2] !== undefined ? val === attrMatch[2] : val !== null;
  }
  return el.tagName === s.toUpperCase();
}

function bootWebviewBundle(params: {
  html: string;
  bundlePath: string;
  persistedState?: unknown;
}) {
  const byId = new Map<string, MockElement>();
  // Parse all elements with `id="..."` out of the actual HTML template!
  const tagRegex = /<([a-zA-Z0-9-]+)([^>]*)>/g;
  let m: RegExpExecArray | null;
  while ((m = tagRegex.exec(params.html)) !== null) {
    const tag = m[1];
    const attrs = m[2];
    const idMatch = /\bid="([^"]+)"/.exec(attrs);
    if (!idMatch) continue;
    const el = new MockElement(tag);
    el.id = idMatch[1];
    if (/\bhidden(?:\s|=|$)/.test(attrs)) el.hidden = true;
    if (/\bdisabled(?:\s|=|$)/.test(attrs)) el.disabled = true;
    if (/\bchecked(?:\s|=|$)/.test(attrs)) el.checked = true;
    const dataTabMatch = /\bdata-tab="([^"]+)"/.exec(attrs);
    if (dataTabMatch) el.setAttribute('data-tab', dataTabMatch[1]);
    const ariaPressedMatch = /\baria-pressed="([^"]+)"/.exec(attrs);
    if (ariaPressedMatch) el.setAttribute('aria-pressed', ariaPressedMatch[1]);
    const ariaCheckedMatch = /\baria-checked="([^"]+)"/.exec(attrs);
    if (ariaCheckedMatch) el.setAttribute('aria-checked', ariaCheckedMatch[1]);
    const roleMatch = /\brole="([^"]+)"/.exec(attrs);
    if (roleMatch) el.setAttribute('role', roleMatch[1]);
    const tabindexMatch = /\btabindex="([^"]+)"/.exec(attrs);
    if (tabindexMatch) el.setAttribute('tabindex', tabindexMatch[1]);
    const titleMatch = /\btitle="([^"]+)"/.exec(attrs);
    if (titleMatch) {
      el.title = titleMatch[1];
      el.setAttribute('title', titleMatch[1]);
    }
    const ariaLabelMatch = /\baria-label="([^"]+)"/.exec(attrs);
    if (ariaLabelMatch) el.setAttribute('aria-label', ariaLabelMatch[1]);
    byId.set(el.id, el);
  }

  const postedMessages: unknown[] = [];
  let savedState: unknown = params.persistedState;
  const windowListeners = new Map<string, Array<(ev: unknown) => void>>();

  const mockDocument = {
    currentScript: { nonce: 'test-nonce' },
    activeElement: null,
    getElementById: (id: string) => byId.get(id) ?? null,
    querySelector: () => null,
    querySelectorAll: () => [],
    createElement: (tag: string) => new MockElement(tag),
    createElementNS: (_ns: string, tag: string) => new MockElement(tag),
    createTextNode: (text: string) => {
      const el = new MockElement('#text');
      el.textContent = text;
      return el;
    },
    importNode: (node: MockElement) => node,
    createTreeWalker: () => ({ nextNode: () => null }),
  };

  class MockDOMParser {
    parseFromString(markup: string) {
      const svg = new MockElement('svg');
      const openTagMatch = /<svg\b([^>]*)>/i.exec(markup);
      if (openTagMatch) {
        const attrs = openTagMatch[1];
        const vbMatch = /\bviewBox="([^"]+)"/.exec(attrs);
        if (vbMatch) svg.setAttribute('viewBox', vbMatch[1]);
        const dataAttrRegex = /\b(data-[a-zA-Z0-9-]+)="([^"]*)"/g;
        let dataMatch: RegExpExecArray | null;
        while ((dataMatch = dataAttrRegex.exec(attrs)) !== null) {
          svg.setAttribute(dataMatch[1], dataMatch[2]);
        }
      }
      // Parse nested elements for simple SVG fixtures (e.g. `<g><text>...</text></g>`).
      const stack: MockElement[] = [svg];
      const tokenRegex = /<(\/)?([a-zA-Z0-9-]+)([^>]*?)(\/)?>|([^<]+)/g;
      let tok: RegExpExecArray | null;
      let insideSvg = false;
      while ((tok = tokenRegex.exec(markup)) !== null) {
        const [, isClose, tagName, rawAttrs = '', selfClose, text] = tok;
        if (text !== undefined) {
          if (insideSvg && stack.length > 0 && text.trim().length > 0) {
            stack[stack.length - 1].textContent += text;
          }
          continue;
        }
        const lowerTag = tagName.toLowerCase();
        if (lowerTag === 'svg') {
          insideSvg = !isClose && !selfClose;
          continue;
        }
        if (!insideSvg) continue;
        if (isClose) {
          if (stack.length > 1) stack.pop();
          continue;
        }
        const el = new MockElement(lowerTag);
        const attrRegex = /\b([a-zA-Z0-9:-]+)="([^"]*)"/g;
        let attrMatch: RegExpExecArray | null;
        while ((attrMatch = attrRegex.exec(rawAttrs)) !== null) {
          el.setAttribute(attrMatch[1], attrMatch[2]);
        }
        stack[stack.length - 1].appendChild(el);
        if (!selfClose) stack.push(el);
      }
      return {
        documentElement: markup.includes('<svg') ? svg : null,
        querySelector: () => null,
        createTreeWalker: () => ({ nextNode: () => null }),
      };
    }
  }

  const mockWindow: Record<string, unknown> = {
    addEventListener: (type: string, fn: (ev: unknown) => void) => {
      const list = windowListeners.get(type) ?? [];
      list.push(fn);
      windowListeners.set(type, list);
    },
    setTimeout: (fn: () => void) => {
      fn();
      return 1;
    },
    clearTimeout: () => undefined,
  };

  const sandbox: Record<string, unknown> = {
    window: mockWindow,
    document: mockDocument,
    DOMParser: MockDOMParser,
    Element: MockElement,
    HTMLTextAreaElement: MockElement,
    HTMLSelectElement: MockElement,
    HTMLInputElement: MockElement,
    NodeFilter: { SHOW_ELEMENT: 1 },
    setTimeout: mockWindow.setTimeout,
    clearTimeout: mockWindow.clearTimeout,
    acquireVsCodeApi: () => ({
      postMessage: (msg: unknown) =>
        postedMessages.push(JSON.parse(JSON.stringify(msg))),
      getState: () => savedState,
      setState: (s: unknown) => {
        savedState = JSON.parse(JSON.stringify(s));
      },
    }),
    console,
  };

  const code = fs.readFileSync(params.bundlePath, 'utf8');
  vm.runInNewContext(code, sandbox, { filename: params.bundlePath });

  return {
    byId,
    postedMessages,
    sendMessage: (data: unknown) => {
      for (const fn of windowListeners.get('message') ?? []) {
        fn({ data });
      }
    },
  };
}

describe('Run location formatting, sortable table helpers, and package.json editor/title menus', () => {
  it('formats multi-file Dart source spans and input positions clearly without L36 or (#36)', () => {
    assert.equal(extractFileBasename('/repo/lib/calc_grammar.dart'), 'calc_grammar.dart');
    assert.equal(extractFileBasename('C:\\repo\\lib\\token_mixin.dart'), 'token_mixin.dart');

    const fullLoc = formatSourceLocation({
      filePath: '/repo/lib/token_mixin.dart',
      offset: 120,
      length: 10,
      line: 36,
      column: 5,
    });
    assert.equal(fullLoc.text, 'token_mixin.dart:36');
    assert.equal(fullLoc.tooltip, '/repo/lib/token_mixin.dart:36:5');

    const noLine = formatSourceLocation({
      filePath: '/repo/lib/calc.dart',
      offset: 0,
      length: 5,
    });
    assert.equal(noLine.text, 'calc.dart');

    const pos = formatInputPosition(3, 2, 36);
    assert.equal(pos.text, 'line 3, col 2');
    assert.equal(pos.tooltip, 'Input offset 36 (line 3, column 2)');

    // Disambiguates colliding basenames across multiple directories
    const labels = buildDisambiguatedFileLabels([
      '/repo/lib/sql/grammar.dart',
      '/repo/lib/expr/grammar.dart',
      '/repo/lib/shared/tokens.dart',
    ]);
    assert.equal(labels.get('/repo/lib/sql/grammar.dart'), 'sql/grammar.dart');
    assert.equal(labels.get('/repo/lib/expr/grammar.dart'), 'expr/grammar.dart');
    assert.equal(labels.get('/repo/lib/shared/tokens.dart'), 'tokens.dart');
    assert.equal(
      formatSourceLocation(
        { filePath: '/repo/lib/sql/grammar.dart', offset: 10, length: 4, line: 15, column: 2 },
        labels,
      ).text,
      'sql/grammar.dart:15',
    );

    // Input ranges format clearly for single-line, multi-line, and zero-width spans
    assert.equal(formatInputRange(1, 1, 1, 6, 0, 5).text, 'line 1, col 1–6');
    assert.equal(formatInputRange(1, 3, 2, 4, 2, 12).text, 'line 1, col 3 – line 2, col 4');
    assert.equal(formatInputRange(2, 5, 2, 5, 10, 10).text, 'line 2, col 5');

    // Compact input ranges ($a:$b) and middle-ellipsized production stacks
    assert.equal(formatCompactInputRange(2, 5, 2, 5, 10, 10).text, '2:5');
    assert.equal(formatCompactInputRange(1, 1, 1, 6, 0, 5).text, '1:1–6');
    assert.equal(formatCompactInputRange(1, 3, 2, 4, 2, 12).text, '1:3–2:4');

    assert.deepEqual(formatParserStack([]), { text: '—', tooltip: '' });
    assert.deepEqual(formatParserStack(['start']), {
      text: 'start',
      tooltip: 'start',
    });
    assert.deepEqual(formatParserStack(['start', 'expr']), {
      text: 'start → expr',
      tooltip: 'start → expr',
    });
    assert.deepEqual(
      formatParserStack(['start', 'stmt', 'expr', 'term', 'number']),
      {
        text: 'start → … → number',
        tooltip: 'start → stmt → expr → term → number',
      },
    );

    // Stretched (default 'none') and letterboxed ('meet') Progress SVG clientX -> viewBox X conversion
    assert.equal(
      clientXToProgressSvgX(500, { left: 0, width: 1000, height: 96 }, 560, 100),
      280,
    );
    assert.equal(
      clientXToProgressSvgX(0, { left: 0, width: 1000, height: 96 }, 560, 100),
      0,
    );
    assert.equal(
      clientXToProgressSvgX(400, { left: 0, width: 800, height: 180 }, 560, 180, 'meet'),
      280,
    );
    assert.equal(
      clientXToProgressSvgX(120, { left: 0, width: 800, height: 180 }, 560, 180, 'meet'),
      0,
    );

    assert.equal(formatMicros(450), '450 µs');
    assert.equal(formatMicros(1500), '1.50 ms');
    assert.equal(formatMicros(2_500_000), '2.50 s');
  });

  it('sorts text with Intl.Collator numeric ordering and numbers accurately while keeping missing values last', () => {
    assert.ok(compareSortValues('rule2', 'rule10', 'text', 'ascending') < 0);
    assert.ok(compareSortValues('2', '10', 'number', 'ascending') < 0);
    assert.ok(compareSortValues('2', '10', 'number', 'descending') > 0);
    // Missing/empty text sorts to the bottom in BOTH directions
    assert.ok(compareSortValues('', 'a.dart:1', 'text', 'ascending') > 0);
    assert.ok(compareSortValues('', 'a.dart:1', 'text', 'descending') > 0);
    assert.ok(compareSortValues('a.dart:1', '', 'text', 'ascending') < 0);
    assert.ok(compareSortValues('a.dart:1', '', 'text', 'descending') < 0);

    const rows = [
      { id: 'a', calls: '10' },
      { id: 'b', calls: '2' },
      { id: 'c', calls: '10' },
    ];
    const asc = sortRowsByColumn(rows, (r) => r.calls, 'number', 'ascending');
    assert.deepEqual(asc.map((r) => r.id), ['b', 'a', 'c']);
    const desc = sortRowsByColumn(rows, (r) => r.calls, 'number', 'descending');
    assert.deepEqual(desc.map((r) => r.id), ['a', 'c', 'b']);
  });

  it('contributes standard editor/title icons and dropdown menus for Railroad, Dependencies, and Run', () => {
    const pkgPath = path.resolve(__dirname, '..', 'package.json');
    const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8')) as {
      contributes: {
        viewsWelcome?: Array<{ view: string; contents: string }>;
        commands: Array<{
          command: string;
          icon?: string;
          title: string;
          shortTitle?: string;
        }>;
        submenus?: Array<{ id: string; label: string }>;
        menus: Record<string, Array<{ command?: string; submenu?: string; when?: string; group?: string }>>;
      };
    };

    for (const welcome of pkg.contributes.viewsWelcome ?? []) {
      assert.equal(
        welcome.contents.includes('**'),
        false,
        `Unexpected "**" in viewsWelcome for ${welcome.view}`,
      );
      assert.equal(
        welcome.contents.includes('`'),
        false,
        `Unexpected backtick in viewsWelcome for ${welcome.view}`,
      );
    }

    const commands = new Map(pkg.contributes.commands.map((c) => [c.command, c]));
    const editorTitle = pkg.contributes.menus['editor/title'] ?? [];

    assert.equal(commands.get('petitparser.openRun')?.title, 'Run Parser');
    assert.equal(commands.get('petitparser.openRun')?.shortTitle, 'Run');
    assert.equal(commands.get('petitparser.debugInDart')?.shortTitle, 'Debug');
    assert.equal(commands.get('petitparser.inspectParser')?.shortTitle, 'Inspect');
    assert.equal(commands.get('petitparser.openRailroad')?.shortTitle, 'Railroad');
    assert.equal(
      commands.get('petitparser.openDependencies')?.shortTitle,
      'Dependencies',
    );

    // Railroad: Pin/Unpin icon in navigation, export in dropdown (single/all toggle removed)
    assert.equal(commands.has('petitparser.railroad.showAllParsers'), false);
    assert.equal(commands.has('petitparser.railroad.showSingleParser'), false);
    assert.equal(commands.get('petitparser.railroad.pin')?.icon, '$(pin)');
    assert.equal(commands.get('petitparser.railroad.pin')?.title, 'Pin');
    assert.equal(commands.get('petitparser.railroad.unpin')?.icon, '$(pinned)');
    assert.equal(commands.get('petitparser.railroad.unpin')?.title, 'Unpin');
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.railroad.pin' && m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.railroad.exportSvg' && !m.group?.startsWith('navigation')));

    // Parser Inspector: Pin/Unpin in view/title, workspace scan and filter removed
    assert.equal(commands.get('petitparser.parserInspector.pin')?.title, 'Pin');
    assert.equal(commands.get('petitparser.parserInspector.unpin')?.title, 'Unpin');
    assert.equal(commands.has('petitparser.scanWorkspaceParsers'), false);
    assert.equal(commands.has('petitparser.filterParsers'), false);
    assert.equal(commands.has('petitparser.clearParsersFilter'), false);
    const viewTitle = pkg.contributes.menus['view/title'] ?? [];
    assert.ok(viewTitle.some((m) => m.command === 'petitparser.parserInspector.pin' && m.group?.startsWith('navigation')));
    assert.ok(viewTitle.some((m) => m.command === 'petitparser.parserInspector.unpin' && m.group?.startsWith('navigation')));

    // Dependencies: Pin/Unpin in navigation, Layout/Focus submenus & exports in dropdown
    assert.equal(commands.get('petitparser.dependencies.pin')?.icon, '$(pin)');
    assert.equal(commands.get('petitparser.dependencies.pin')?.title, 'Pin');
    assert.equal(commands.get('petitparser.dependencies.unpin')?.icon, '$(pinned)');
    assert.equal(commands.get('petitparser.dependencies.unpin')?.title, 'Unpin');
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.dependencies.pin' && m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.submenu === 'petitparser.dependencies.layoutMenu' && !m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.submenu === 'petitparser.dependencies.focusMenu' && !m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.dependencies.exportSvg' && !m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.dependencies.exportDot' && !m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.dependencies.exportMermaid' && !m.group?.startsWith('navigation')));

    // Run: Pin/Unpin in navigation
    assert.equal(commands.get('petitparser.run.pin')?.icon, '$(pin)');
    assert.equal(commands.get('petitparser.run.pin')?.title, 'Pin');
    assert.equal(commands.get('petitparser.run.unpin')?.icon, '$(pinned)');
    assert.equal(commands.get('petitparser.run.unpin')?.title, 'Unpin');
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.run.pin' && m.group?.startsWith('navigation')));
    assert.ok(editorTitle.some((m) => m.command === 'petitparser.run.unpin' && m.group?.startsWith('navigation')));

    // editor/context order: Run, Debug, Inspect, Railroad, Dependencies
    const editorCtx = (pkg.contributes.menus['editor/context'] ?? [])
      .filter((m) => m.when === 'resourceLangId == dart')
      .sort((a, b) => (a.group ?? '').localeCompare(b.group ?? ''))
      .map((m) => m.command);
    assert.deepEqual(editorCtx, [
      'petitparser.openRun',
      'petitparser.debugInDart',
      'petitparser.inspectParser',
      'petitparser.openRailroad',
      'petitparser.openDependencies',
    ]);
    assert.equal(commands.has('petitparser.generateSample'), false);
    assert.equal(commands.has('petitparser.openPlay'), false);

    // Parsers view/item/context enables Railroad on file items too
    const treeItemMenu = pkg.contributes.menus['view/item/context'] ?? [];
    const railroadTreeItem = treeItemMenu.find(
      (m) => m.command === 'petitparser.openRailroad',
    );
    assert.ok(railroadTreeItem !== undefined);
    assert.equal(
      railroadTreeItem.when,
      'view == petitparser.parsers && viewItem =~ /^(file|grammar|parser|standalone)$/',
    );
  });
});

describe('Compiled Webview bundles execute cleanly against actual panel HTML templates', () => {
  const distWebviewDir = path.resolve(__dirname, '..', 'dist', 'webview');

  it('dist/webview/run.js renders backdrop highlights, Text/Tree views, compact Trace icons, ellipsized Diagnose stacks, responsive Profile bars, and non-scrolling Debug Progress', () => {
    const html = buildRunHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n1',
      scriptUri: 'https://vscode-webview.local/run.js',
    });
    // Removed legacy controls, Sample button, Play naming, Breakpoints card, Clear Highlight
    assert.equal(html.includes('Save as Unit Test'), false);
    assert.equal(html.includes('<h1'), false);
    assert.equal(html.includes('id="run-generate"'), false);
    assert.equal(html.includes('id="run-dbg-exit"'), false);
    assert.equal(html.includes('id="run-dbg-bp-card"'), false);
    assert.equal(html.includes('pp-bp-gutter'), false);
    assert.equal(html.includes('Live Dart'), false);
    assert.equal(html.includes('id="run-summary"'), false);
    assert.equal(html.includes('pp-dbg-card'), false);
    assert.ok(html.includes('field-sizing: content;'));
    assert.ok(html.includes('@container (min-width: 540px)'));
    assert.ok(html.includes('container-type: inline-size;'));
    assert.ok(html.includes('height: 100%;'));
    // Verify Debug layout: controls -> full-width fixed-height progress -> top-aligned step body
    assert.equal(html.includes('id="run-dbg-note"'), false);
    assert.equal(html.includes('id="run-tab-progress"'), false);
    assert.equal(html.includes('max-width: 600px;'), false);
    assert.ok(html.includes('height: 200px;'));
    assert.ok(
      html.indexOf('id="run-dbg-controls"') <
        html.indexOf('id="run-dbg-progress"'),
    );
    assert.ok(
      html.indexOf('id="run-dbg-progress"') <
        html.indexOf('id="run-dbg-body"'),
    );
    // Sticky header table uses border-collapse: separate, flush scrollports, and horizontal overflow
    assert.ok(SHARED_WEBVIEW_CSS.includes('border-collapse: separate;'));
    assert.ok(SHARED_WEBVIEW_CSS.includes('z-index: 2;'));
    assert.ok(SHARED_WEBVIEW_CSS.includes('min-width: 100%;'));
    assert.ok(SHARED_WEBVIEW_CSS.includes('width: max-content;'));
    assert.ok(SHARED_WEBVIEW_CSS.includes('white-space: nowrap;'));
    assert.ok(html.includes('pp-panel-scroll-flush'));
    assert.equal(html.includes('pp-row-clickable'), false);
    assert.ok(html.includes('id="run-content-diagnose" tabindex="0"'));
    assert.ok(html.includes('id="run-content-profile" tabindex="0"'));
    assert.ok(html.includes('id="run-content-backtrack" tabindex="0"'));

    // Tab order: Result, Debug, Trace, Diagnose, Profile, Backtrack
    const tabMatches = [...html.matchAll(/data-tab="([^"]+)"/g)].map((m) => m[1]);
    assert.deepEqual(tabMatches, [
      'result',
      'debug',
      'trace',
      'diagnose',
      'profile',
      'backtrack',
    ]);
    // Every tab button carries a minimal tooltip
    for (const tabId of tabMatches) {
      assert.ok(
        new RegExp(`id="run-tab-${tabId}"[^>]*title="[^"]+"`).test(html),
        `Expected tooltip on #run-tab-${tabId}`,
      );
    }
    assert.ok(
      html.includes(
        'title="Launch the Dart debugger on this parser with the current input so you can set breakpoints in Dart code"',
      ),
    );
    assert.ok(html.includes('>Expand all</button>'));
    assert.ok(html.includes('>Collapse all</button>'));

    const env = bootWebviewBundle({
      html,
      bundlePath: path.join(distWebviewDir, 'run.js'),
      // Corrupted persisted state falls back safely to Result tab + Text view
      persistedState: { tab: 'nonexistent-tab', history: null },
    });

    assert.deepEqual(env.postedMessages[0], { type: 'ready' });
    assert.equal(env.byId.get('run-live-notice')?.hidden, true);
    assert.equal(env.byId.get('run-error')?.hidden, true);
    assert.equal(env.byId.get('run-mode-badge')?.hidden, true);
    assert.equal(env.byId.get('run-clear')?.disabled, true);
    assert.equal(env.byId.get('run-examples')?.disabled, true);
    assert.equal(env.byId.get('run-save-example')?.disabled, true);
    assert.equal(env.byId.get('run-remove-example')?.disabled, true);
    assert.ok(html.includes('max-width: 140px;'));
    for (const iconBtnId of [
      'run-save-example',
      'run-remove-example',
      'run-clear',
    ]) {
      const btnMatch = new RegExp(
        `<button[^>]*id="${iconBtnId}"[^>]*>\\s*<svg\\b`,
      ).exec(html);
      assert.ok(btnMatch !== null, `${iconBtnId} should render an SVG icon`);
    }

    const sampleSpanA = {
      filePath: '/repo/lib/calc_grammar.dart',
      offset: 100,
      length: 8,
      line: 12,
      column: 3,
    };
    const sampleSpanB = {
      filePath: '/repo/lib/token_mixin.dart',
      offset: 240,
      length: 6,
      line: 36,
      column: 5,
    };

    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1+2',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 3,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 3,
        trailingLength: 0,
        valuePreview: '(1, +, 2)',
        valueType: 'Record(3)',
        valueTree: {
          type: 'Record(3)',
          summary: '(3 fields)',
          children: [
            { key: '$1', type: 'String', summary: '"1"' },
            { key: '$2', type: 'String', summary: '"+"' },
            { key: '$3', type: 'String', summary: '"2"' },
          ],
        },
        abortedByStepBudget: false,
        totalSteps: 5,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: ['.map'],
        fatalErrors: [],
        trace: [
          {
            id: 1,
            label: 'start',
            ruleName: 'start',
            isRule: true,
            startPosition: 0,
            endPosition: 3,
            isSuccess: true,
            durationMicros: 30,
            originSpan: sampleSpanA,
            children: [
              {
                id: 2,
                label: 'number',
                ruleName: 'number',
                isRule: true,
                startPosition: 0,
                endPosition: 1,
                isSuccess: true,
                durationMicros: 12,
                valuePreview: '1',
                originSpan: sampleSpanB,
              },
            ],
          },
        ],
        traceTruncated: false,
        farthestFailurePosition: 2,
        diagnose: [
          {
            position: 2,
            line: 1,
            column: 3,
            message: 'digit expected',
            parserLabel: 'digit',
            ruleStack: ['start', 'expr', 'term', 'number'],
            originSpan: sampleSpanB,
          },
          {
            position: 0,
            line: 1,
            column: 1,
            message: '"(" expected',
            parserLabel: 'char("(")',
            ruleStack: ['start'],
            originSpan: sampleSpanA,
          },
        ],
        profile: [
          {
            label: 'start',
            ruleName: 'start',
            invocations: 1,
            successes: 1,
            failures: 0,
            inclusiveMicros: 30,
            originSpan: sampleSpanA,
          },
          {
            label: 'number',
            ruleName: 'number',
            invocations: 5,
            successes: 4,
            failures: 1,
            inclusiveMicros: 12,
            originSpan: sampleSpanB,
          },
        ],
        backtrackHotspots: [
          {
            label: 'number',
            ruleName: 'number',
            redundantVisits: 3,
            maxVisitsAtSingleOffset: 4,
            worstOffset: 2,
            totalInvocations: 5,
            originSpan: sampleSpanB,
          },
          {
            label: 'expr',
            ruleName: 'expr',
            redundantVisits: 1,
            maxVisitsAtSingleOffset: 2,
            worstOffset: 0,
            totalInvocations: 2,
            originSpan: sampleSpanA,
          },
        ],
        heatmap: [{ start: 0, end: 3, intensity: 2, redundantVisits: 3 }],
        progress: [{ step: 1, position: 3, isSuccess: true, ruleLabel: 'start' }],
        progressSvg:
          '<svg viewBox="0 0 560 200" data-vb-w="560" data-vb-h="200" data-pad-left="8" data-pad-right="8" data-pad-top="10" data-pad-bottom="10" data-max-step="2" data-max-pos="3" data-max-depth="3"><line class="pp-prog-backtrack" x1="10" y1="20" x2="30" y2="90"/></svg>',
        debugLabels: ['start', 'number'],
        debugSteps: [
          {
            index: 0,
            step: 1,
            traceId: 1,
            phase: 'enter',
            labelId: 0,
            ruleNameId: 0,
            isRule: true,
            startPosition: 0,
            endPosition: 0,
            position: 0,
            outcome: 'pending',
            visitCount: 1,
            spanId: 0,
          },
          {
            index: 1,
            step: 2,
            traceId: 2,
            phase: 'exit',
            labelId: 1,
            ruleNameId: 1,
            isRule: true,
            startPosition: 0,
            endPosition: 1,
            position: 1,
            outcome: 'success',
            parentIndex: 0,
            visitCount: 1,
            durationMicros: 12,
            valuePreview: '1',
            spanId: 1,
          },
        ],
        debugStepsTruncated: false,
        debugSpans: [sampleSpanA, sampleSpanB],
      },
    });

    assert.ok(env.byId.get('run-status-icon')?.querySelector('.pp-status-icon-ok') !== null);
    assert.equal(env.byId.get('run-status-icon')?.hidden, false);
    assert.ok(env.byId.get('run-status-meta')?.textContent.includes('5 steps'));
    assert.equal(env.byId.get('run-status-meta')?.textContent.includes('Record(3)'), false);
    assert.equal(env.byId.get('run-count-diagnose')?.textContent, '2');
    assert.equal(env.byId.get('run-count-backtrack')?.textContent, '2');
    // Static tooltip carries skipped-action details without a persistent banner
    assert.ok(env.byId.get('run-mode-static')?.title.includes('.map'));

    // Result tab highlights match directly in the shared input backdrop
    const backdrop = env.byId.get('run-input-backdrop')!;
    assert.ok(backdrop.querySelector('.pp-hl-matched') !== null);
    assert.equal(backdrop.textContent, '1+2');

    // Result tab defaults to Tree view, with Tree icon FIRST and Text icon SECOND
    // pinned consistently to the upper-right of the borderless full-bleed .pp-result-box
    const resultContainer = env.byId.get('run-content-result')!;
    assert.ok(resultContainer.querySelector('.pp-result-box') !== null);
    assert.ok(resultContainer.querySelector('.pp-result-value-fill') !== null);
    assert.ok(resultContainer.querySelector('.pp-result-view-toggle') !== null);
    for (const btn of resultContainer.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Result button: ${btn.textContent}`);
    }
    assert.ok(resultContainer.querySelector('[role="tree"]') !== null);
    assert.ok(resultContainer.textContent.includes('Record(3)'));
    const viewButtons = resultContainer.querySelectorAll('.pp-view-icon-btn');
    assert.equal(viewButtons.length, 2);
    assert.equal(viewButtons[0].title, 'Inspect the parsed output value as an expandable tree');
    assert.equal(viewButtons[1].title, 'Display the parsed output value as plain text');
    assert.equal(viewButtons[0].getAttribute('aria-checked'), 'true');
    assert.equal(viewButtons[1].getAttribute('aria-checked'), 'false');
    // Toggle to Text view
    viewButtons[1].dispatch('click');
    assert.equal(resultContainer.querySelector('[role="tree"]'), null);
    assert.equal(resultContainer.textContent.includes('Record(3)'), false);

    // Labeled toggle is visible when parser has labeled boundaries
    assert.equal(env.byId.get('run-labeled-only')?.hidden, false);
    // Labeled parsers toggle in header posts setLabeledOnly
    env.byId.get('run-labeled-only')!.dispatch('click');
    assert.equal(
      env.byId.get('run-labeled-only')?.getAttribute('aria-checked'),
      'false',
    );
    assert.deepEqual(env.postedMessages[env.postedMessages.length - 1], {
      type: 'setLabeledOnly',
      labeledOnly: false,
    });

    // Trace root expands horizontally for deep nesting and trace container is keyboard-scrollable
    assert.ok(html.includes('width: max-content;'));
    assert.ok(html.includes('min-width: 100%;'));
    assert.equal(env.byId.get('run-content-trace')?.getAttribute('tabindex'), '0');

    // Switch to Debug tab: flat controls + status icon & stack directly below (no progress SVG or orange note),
    // First/Prev/Next/Last Success/Failure icons, tooltips on all controls, and NEVER posts debugStepChanged/debugClear!
    assert.equal(env.byId.get('run-dbg-first-ok')?.title, 'Jump to the first successful parser exit');
    assert.equal(env.byId.get('run-dbg-last-ok')?.title, 'Jump to the last successful parser exit');
    assert.equal(env.byId.get('run-dbg-first-fail')?.title, 'Jump to the first failing parser exit');
    assert.equal(env.byId.get('run-dbg-last-fail')?.title, 'Jump to the last failing parser exit');
    const postedBeforeDebug = env.postedMessages.length;
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-debug'),
    });
    assert.equal(env.byId.get('run-dbg-controls')?.hidden, false);
    assert.equal(env.byId.get('run-dbg-body')?.hidden, false);
    assert.equal(env.byId.get('run-dbg-first-ok')?.disabled, false);
    assert.equal(env.byId.get('run-dbg-next-ok')?.disabled, false);
    assert.equal(env.byId.get('run-dbg-last-ok')?.disabled, false);
    assert.equal(env.byId.get('run-dbg-prev-ok')?.disabled, true);
    assert.equal(env.byId.get('run-dbg-first-fail')?.disabled, true);
    assert.equal(env.byId.get('run-dbg-next-fail')?.disabled, true);
    assert.equal(env.byId.get('run-dbg-last-fail')?.disabled, true);
    assert.ok(env.byId.get('run-dbg-meta')?.querySelector('.pp-row-actions') !== null);
    assert.ok(env.byId.get('run-dbg-meta')?.querySelector('.pp-status-icon') !== null);
    // At root step 0, call stack has no enclosing callers and stays hidden (no "Stack:" label).
    assert.equal(env.byId.get('run-dbg-stack')?.hidden, true);
    assert.equal(env.byId.get('run-dbg-stack')?.textContent.includes('Stack:'), false);
    assert.ok(backdrop.querySelector('.pp-input-caret') !== null);
    // Debug tab highlights active step cleanly without bleeding Backtrack heatmap
    assert.equal(backdrop.querySelector('.pp-heat-2'), null);
    // Clicking Last Success advances to step 1, shows caller 'start' in a table matching
    // Diagnose/Profile/Backtrack (without "Stack:" prefix), with Debug & Code row actions.
    env.byId.get('run-dbg-last-ok')!.dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('2 / 2'));
    const stackEl = env.byId.get('run-dbg-stack')!;
    assert.equal(stackEl.hidden, false);
    assert.equal(stackEl.textContent.includes('Stack:'), false);
    const stackTable = stackEl.querySelector('table.pp-table');
    assert.ok(stackTable !== null);
    for (const btn of stackTable!.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Debug stack button: ${btn.textContent}`);
    }
    assert.equal(stackTable!.classList.contains('pp-parser-table'), true);
    assert.equal(
      stackTable!.tHead?.rows[0]?.cells[0]?.classList.contains('pp-parser-col'),
      true,
    );
    const stackParserCell = stackTable!.tBodies[0].rows[0].cells[0];
    assert.equal(stackParserCell.classList.contains('pp-parser-col'), true);
    assert.ok(stackParserCell.querySelector('.pp-parser-label') !== null);
    assert.equal(stackParserCell.title, 'start');
    assert.ok(stackEl.textContent.includes('start'));
    assert.ok(stackEl.textContent.includes('line 1, col 1'));
    const stackActions = stackEl.querySelector('.pp-row-actions');
    assert.ok(stackActions !== null);
    const stackBtns = stackActions!.querySelectorAll('button');
    assert.equal(stackBtns.length, 2);
    // Clicking the stack row's Debug button navigates back to step 0 (1 / 2).
    stackBtns[0].dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('1 / 2'));
    // Step back to step 1 for remaining assertions.
    env.byId.get('run-dbg-last-ok')!.dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('2 / 2'));
    assert.equal(env.byId.get('run-dbg-first-ok')?.disabled, true);
    assert.equal(env.byId.get('run-dbg-last-ok')?.disabled, true);
    // Jump back to step 0 and verify First Success also lands on step 1
    env.byId.get('run-dbg-first')!.dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('1 / 2'));
    env.byId.get('run-dbg-first-ok')!.dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('2 / 2'));
    assert.equal(env.postedMessages.length, postedBeforeDebug);
    assert.equal(
      env.postedMessages.some(
        (m) =>
          (m as Record<string, unknown>).type === 'debugStepChanged' ||
          (m as Record<string, unknown>).type === 'debugClear',
      ),
      false,
    );

    // Switch to Trace tab: custom square SVG icons, compact `$a:$b · $c µs → $r`,
    // no BP dots, hover-only Debug & Open in Code icons, and no truncation banner
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-trace'),
    });
    const traceContainer = env.byId.get('run-content-trace')!;
    assert.equal(traceContainer.querySelector('[role="tree"]') !== null, true);
    const traceTwisties = traceContainer.querySelectorAll('.pp-tree-twistie');
    assert.ok(traceTwisties.length >= 1);
    assert.equal(traceTwisties[0].title, 'Collapse nested parser calls');
    assert.ok(traceContainer.querySelectorAll('.pp-tree-twistie-spacer').length >= 1);
    assert.equal(traceContainer.querySelectorAll('.pp-bp-gutter').length, 0);
    assert.ok(traceContainer.querySelectorAll('.pp-status-icon-ok').length >= 2);
    assert.ok(traceContainer.querySelectorAll('.pp-row-actions').length >= 2);
    const traceRows = traceContainer.querySelectorAll('.pp-trace-row');
    assert.ok(traceRows.length >= 2);
    for (const row of traceRows) {
      assert.equal(row.title, '');
    }
    const traceItems = traceContainer.querySelectorAll('[role="treeitem"]');
    assert.ok(traceItems.length >= 2);
    const parentTraceRow = traceRows[0];
    const leafTraceRow = traceRows[1];
    // Debug is currently on step 2 (traceId: 2), so Trace highlights and selects it automatically.
    assert.equal(leafTraceRow.classList.contains('pp-trace-row-active'), true);
    assert.equal(traceItems[1].getAttribute('aria-selected'), 'true');
    assert.equal(parentTraceRow.classList.contains('pp-trace-row-active'), false);
    assert.equal(traceItems[0].getAttribute('aria-selected'), null);
    assert.equal(parentTraceRow.classList.contains('pp-trace-row-static'), false);
    assert.equal(leafTraceRow.classList.contains('pp-trace-row-static'), true);
    // Collapse all in Trace, step to step 1 (traceId: 1) in Debug, switch back to Trace:
    // Debug -> Trace sync updates selection and expands ancestors even when Trace isn't dirty.
    env.byId.get('run-trace-collapse')!.dispatch('click');
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-debug'),
    });
    env.byId.get('run-dbg-first')!.dispatch('click');
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('1 / 2'));
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-trace'),
    });
    assert.equal(parentTraceRow.classList.contains('pp-trace-row-active'), true);
    assert.equal(traceItems[0].getAttribute('aria-selected'), 'true');
    assert.equal(leafTraceRow.classList.contains('pp-trace-row-active'), false);
    assert.equal(traceItems[1].getAttribute('aria-selected'), null);
    env.byId.get('run-trace-expand')!.dispatch('click');
    // Clicking a parent Trace row toggles expand/collapse without navigating to Debug
    parentTraceRow.dispatch('click');
    assert.equal(traceTwisties[0].getAttribute('aria-expanded'), 'false');
    assert.equal(env.byId.get('run-tab-trace')?.getAttribute('aria-selected'), 'true');
    assert.equal(env.byId.get('run-tab-debug')?.getAttribute('aria-selected'), 'false');
    parentTraceRow.dispatch('click');
    assert.equal(traceTwisties[0].getAttribute('aria-expanded'), 'true');
    assert.equal(env.byId.get('run-tab-trace')?.getAttribute('aria-selected'), 'true');
    // Clicking a leaf Trace row does not navigate to Debug
    leafTraceRow.dispatch('click');
    assert.equal(env.byId.get('run-tab-trace')?.getAttribute('aria-selected'), 'true');
    assert.equal(env.byId.get('run-tab-debug')?.getAttribute('aria-selected'), 'false');
    assert.ok(traceContainer.textContent.includes('1:1–4 · 30 µs'));
    assert.ok(traceContainer.textContent.includes('1:1–2 · 12 µs → 1'));
    assert.equal(traceContainer.textContent.includes('line 1, col'), false);
    assert.equal(traceContainer.textContent.includes('truncated'), false);
    // Clicking the hover-only Debug action button still opens the Debug tab
    const traceDebugBtn = traceRows[0]
      .querySelectorAll('.pp-row-action-btn')
      .find((b) => b.title === 'Jump to this invocation in the Debug tab');
    assert.ok(traceDebugBtn !== undefined);
    for (const btn of traceContainer.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Trace button: ${btn.textContent}`);
    }
    traceDebugBtn.dispatch('click');
    assert.equal(env.byId.get('run-tab-debug')?.getAttribute('aria-selected'), 'true');
    // Switch back to Trace tab before continuing
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-trace'),
    });

    // Switch to Profile tab: responsive bar chart column, hover-only actions, non-clickable rows, default Time desc sort
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-profile'),
    });
    const profileContainer = env.byId.get('run-content-profile')!;
    const profileTable = profileContainer.querySelector('table')!;
    for (const btn of profileTable.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Profile button: ${btn.textContent}`);
    }
    assert.equal(profileTable.classList.contains('pp-parser-table'), true);
    assert.equal(
      profileTable.tHead?.rows[0]?.cells[0]?.classList.contains('pp-parser-col'),
      true,
    );
    const profileParserCell = profileTable.tBodies[0].rows[0].cells[0];
    assert.equal(profileParserCell.classList.contains('pp-parser-col'), true);
    assert.ok(profileParserCell.querySelector('.pp-parser-label') !== null);
    assert.equal(profileTable.querySelectorAll('.pp-profile-bar').length, 2);
    assert.equal(profileTable.querySelectorAll('.pp-row-actions').length, 2);
    assert.equal(
      profileTable.querySelectorAll('.pp-sort-btn')[1].title,
      'Sort table by Calls',
    );
    assert.equal(
      profileTable.tBodies[0].rows[0].className.includes('pp-row-clickable'),
      false,
    );
    assert.equal(profileTable.tBodies[0].rows[0].title, '');
    assert.equal(
      profileTable.tHead?.rows[0]?.cells[5]?.getAttribute('aria-sort'),
      'descending',
    );
    const beforeProfileRowClick = env.postedMessages.length;
    profileTable.tBodies[0].rows[0].dispatch('click');
    assert.equal(env.postedMessages.length, beforeProfileRowClick);
    const profileCodeBtn = profileTable.tBodies[0].rows[0]
      .querySelectorAll('.pp-row-action-btn')
      .find((b) => b.title.startsWith('Reveal parser definition in the code editor'));
    assert.ok(profileCodeBtn !== undefined);
    profileCodeBtn.dispatch('click');
    assert.equal(
      (env.postedMessages[env.postedMessages.length - 1] as Record<string, unknown>).type,
      'jumpToSpan',
    );
    const callsSortBtn = profileTable.querySelectorAll('.pp-sort-btn')[1];
    callsSortBtn.dispatch('click');
    const profileRowsAsc = profileTable.tBodies[0].rows.map((r) => r.cells[0].textContent);
    assert.deepEqual(profileRowsAsc, ['start', 'number']);
    callsSortBtn.dispatch('click');
    const profileRowsDesc = profileTable.tBodies[0].rows.map((r) => r.cells[0].textContent);
    assert.deepEqual(profileRowsDesc, ['number', 'start']);

    // Switch to Diagnose tab: middle-ellipsized production stack with full tooltip, non-clickable rows & hover icons
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-diagnose'),
    });
    const diagContainer = env.byId.get('run-content-diagnose')!;
    assert.ok(diagContainer.textContent.includes('line 1, col 3'));
    assert.ok(diagContainer.textContent.includes('start → … → number'));
    const diagTable = diagContainer.querySelector('table')!;
    for (const btn of diagTable.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Diagnose button: ${btn.textContent}`);
    }
    assert.equal(diagTable.classList.contains('pp-parser-table'), true);
    assert.equal(
      diagTable.tHead?.rows[0]?.cells[0]?.classList.contains('pp-parser-col'),
      true,
    );
    const diagParserCell = diagTable.tBodies[0].rows[0].cells[0];
    assert.equal(diagParserCell.classList.contains('pp-parser-col'), true);
    assert.ok(diagParserCell.querySelector('.pp-parser-label') !== null);
    assert.equal(diagParserCell.title, 'digit');
    assert.equal(diagTable.querySelectorAll('.pp-row-actions').length, 2);
    assert.equal(
      diagTable.tBodies[0].rows[0].className.includes('pp-row-clickable'),
      false,
    );
    assert.equal(diagTable.tBodies[0].rows[0].title, '');
    const beforeDiagRowClick = env.postedMessages.length;
    diagTable.tBodies[0].rows[0].dispatch('click');
    assert.equal(env.postedMessages.length, beforeDiagRowClick);
    const diagCodeBtn = diagTable.tBodies[0].rows[0]
      .querySelectorAll('.pp-row-action-btn')
      .find((b) => b.title.startsWith('Reveal parser definition in the code editor'));
    assert.ok(diagCodeBtn !== undefined);
    diagCodeBtn.dispatch('click');
    assert.equal(
      (env.postedMessages[env.postedMessages.length - 1] as Record<string, unknown>).type,
      'jumpToSpan',
    );
    const firstStackCell = diagTable.tBodies[0].rows[0].cells[3];
    assert.equal(firstStackCell.textContent, 'start → … → number');
    assert.equal(firstStackCell.title, 'start → expr → term → number');
    const posSortBtn = diagTable.querySelectorAll('.pp-sort-btn')[1];
    posSortBtn.dispatch('click');
    const diagRowsAsc = diagTable.tBodies[0].rows.map((r) => r.cells[1].textContent);
    assert.deepEqual(diagRowsAsc, ['line 1, col 1', 'line 1, col 3']);

    // Clicking Diagnose row's open-in-debugger icon switches to Debug tab
    const diagDebugBtn = diagTable.tBodies[0].rows[0].querySelectorAll('.pp-row-action-btn')[0];
    diagDebugBtn.dispatch('click');
    assert.equal(env.byId.get('run-tab-debug')?.getAttribute('aria-selected'), 'true');

    // Switch to Backtrack tab: heatmap renders in shared input box, hover icons & non-clickable rows
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-backtrack'),
    });
    assert.ok(backdrop.querySelector('.pp-heat-2') !== null);
    const btContainer = env.byId.get('run-content-backtrack')!;
    assert.equal(btContainer.querySelector('.pp-heatmap-box'), null);
    const btTable = btContainer.querySelector('table')!;
    for (const btn of btTable.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on Backtrack button: ${btn.textContent}`);
    }
    assert.equal(btTable.classList.contains('pp-parser-table'), true);
    assert.equal(
      btTable.tHead?.rows[0]?.cells[0]?.classList.contains('pp-parser-col'),
      true,
    );
    const btParserCell = btTable.tBodies[0].rows[0].cells[0];
    assert.equal(btParserCell.classList.contains('pp-parser-col'), true);
    assert.ok(btParserCell.querySelector('.pp-parser-label') !== null);
    assert.equal(btTable.querySelectorAll('.pp-row-actions').length, 2);
    assert.ok(btTable.textContent.includes('Max at Position'));
    assert.equal(btTable.textContent.includes('Max @ Offset'), false);
    assert.equal(
      btTable.tBodies[0].rows[0].className.includes('pp-row-clickable'),
      false,
    );
    assert.equal(btTable.tBodies[0].rows[0].title, '');
    const beforeBtRowClick = env.postedMessages.length;
    btTable.tBodies[0].rows[0].dispatch('click');
    assert.equal(env.postedMessages.length, beforeBtRowClick);
    const btCodeBtn = btTable.tBodies[0].rows[0]
      .querySelectorAll('.pp-row-action-btn')
      .find((b) => b.title.startsWith('Reveal parser definition in the code editor'));
    assert.ok(btCodeBtn !== undefined);
    btCodeBtn.dispatch('click');
    assert.equal(
      (env.postedMessages[env.postedMessages.length - 1] as Record<string, unknown>).type,
      'jumpToSpan',
    );
    assert.equal(
      btTable.tHead?.rows[0]?.cells[1]?.getAttribute('aria-sort'),
      'descending',
    );
    const redSortBtn = btTable.querySelectorAll('.pp-sort-btn')[1];
    redSortBtn.dispatch('click');
    const btRowsAsc = btTable.tBodies[0].rows.map((r) => r.cells[0].textContent);
    assert.deepEqual(btRowsAsc, ['expr', 'number']);
    redSortBtn.dispatch('click');
    const btRowsDesc = btTable.tBodies[0].rows.map((r) => r.cells[0].textContent);
    assert.deepEqual(btRowsDesc, ['number', 'expr']);

    // Switch to Debug tab: verify embedded scrubbable Progress chart, cursor sync, and backdrop highlight
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-debug'),
    });
    const dbgProgress = env.byId.get('run-dbg-progress')!;
    const dbgLegend = env.byId.get('run-dbg-legend')!;
    const dbgProgressWrap = env.byId.get('run-dbg-progress-wrap')!;
    assert.equal(dbgProgress.hidden, false);
    assert.equal(dbgLegend.hidden, false);
    assert.deepEqual(
      dbgLegend.querySelectorAll('.pp-dbg-legend-item').map((el) => el.textContent),
      ['Input Position', 'Backtrack', 'Stack Depth'],
    );
    assert.equal(dbgProgress.title, 'Click or drag horizontally across the chart to scrub execution steps');
    assert.equal(env.byId.get('run-dbg-scroll')?.hidden, false);
    assert.equal(env.byId.get('run-dbg-body')?.hidden, false);
    const progressSvg = dbgProgressWrap.querySelector('svg')!;
    assert.equal(progressSvg.getAttribute('preserveAspectRatio'), 'none');
    assert.ok(progressSvg.classList.contains('pp-progress-scrubbable'));
    assert.ok(progressSvg.querySelector('.pp-prog-cursor-line') !== null);
    assert.ok(progressSvg.querySelector('.pp-prog-cursor-dot') !== null);
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('1 / 2'));
    assert.ok(env.byId.get('run-dbg-meta')?.textContent.includes('start'));
    assert.ok(backdrop.querySelector('.pp-input-caret') !== null);

    // Scrub chart toward step 2 across a stretched full-width chart (1000x200).
    progressSvg.clientWidth = 1000;
    progressSvg.clientHeight = 200;
    progressSvg.dispatch('pointerdown', { clientX: 990, pointerId: 1 });
    assert.ok(env.byId.get('run-dbg-counter')?.textContent.includes('2 / 2'));
    assert.ok(env.byId.get('run-dbg-meta')?.textContent.includes('number'));
    assert.ok(backdrop.querySelector('.pp-hl-matched') !== null);

    // Re-running preserves user sort preference on Profile (Calls descending) and enables Save/Clear
    env.byId.get('run-input')!.value = '99';
    env.byId.get('run-input')!.dispatch('input');
    env.byId.get('run-execute')!.dispatch('click');
    // Switching tabs while a new run is in-flight must NOT paint stale backdrop highlights
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-result'),
    });
    assert.equal(backdrop.children.length, 0);
    assert.equal(env.byId.get('run-clear')?.disabled, false);
    assert.equal(env.byId.get('run-save-example')?.disabled, false);
    assert.equal(env.byId.get('run-remove-example')?.disabled, true);
    assert.equal(env.byId.get('run-examples')?.disabled, true);
    const lastMsg = env.postedMessages[env.postedMessages.length - 1] as Record<
      string,
      unknown
    >;
    assert.equal(lastMsg.type, 'run');
    assert.equal(lastMsg.input, '99');

    // Switching targets loads the first saved example by default and syncs icon button states
    const examplesSel = env.byId.get('run-examples')!;
    const saveBtn = env.byId.get('run-save-example')!;
    const removeBtn = env.byId.get('run-remove-example')!;
    const clearBtn = env.byId.get('run-clear')!;
    const inputEl = env.byId.get('run-input')!;

    env.sendMessage({
      type: 'targets',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'expr',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1+2',
        examples: [
          { label: 'Addition', input: '1+2' },
          { label: 'Multiply', input: '3*4' },
        ],
      },
      inspect: {
        filePath: '/repo/lib/calc_grammar.dart',
        resolvedDependencies: [],
        grammars: [],
        standaloneParsers: [],
      },
    });
    assert.equal(inputEl.value, '1+2');
    assert.equal(examplesSel.disabled, false);
    assert.equal(examplesSel.value, '0');
    assert.equal(examplesSel.children[1]?.textContent, 'Addition');
    assert.equal(examplesSel.children[2]?.textContent, 'Multiply');
    assert.equal(saveBtn.disabled, true);
    assert.equal(removeBtn.disabled, false);
    assert.equal(clearBtn.disabled, false);

    // Editing the input makes it saveable again immediately
    inputEl.value = '1+2+3';
    inputEl.dispatch('input');
    assert.equal(examplesSel.value, '');
    assert.equal(saveBtn.disabled, false);
    assert.equal(removeBtn.disabled, true);

    // Saving posts saveExample; host update marks it saved and selects it
    saveBtn.dispatch('click');
    const saveMsg = env.postedMessages[env.postedMessages.length - 1] as Record<
      string,
      unknown
    >;
    assert.deepEqual(saveMsg, { type: 'saveExample', input: '1+2+3' });
    env.sendMessage({
      type: 'examples',
      examples: [
        { label: 'Addition', input: '1+2' },
        { label: 'Multiply', input: '3*4' },
        { label: 'Sum of 3', input: '1+2+3' },
      ],
    });
    assert.equal(examplesSel.value, '2');
    assert.equal(examplesSel.children.length, 4);
    assert.equal(examplesSel.children[3]?.textContent, 'Sum of 3');
    assert.equal(saveBtn.disabled, true);
    assert.equal(removeBtn.disabled, false);

    // Removing posts removeExample with label and input; host update re-enables Save
    removeBtn.dispatch('click');
    const removeMsg = env.postedMessages[
      env.postedMessages.length - 1
    ] as Record<string, unknown>;
    assert.deepEqual(removeMsg, {
      type: 'removeExample',
      label: 'Sum of 3',
      input: '1+2+3',
    });
    env.sendMessage({
      type: 'examples',
      examples: [
        { label: 'Addition', input: '1+2' },
        { label: 'Multiply', input: '3*4' },
      ],
    });
    assert.equal(inputEl.value, '1+2+3');
    assert.equal(examplesSel.value, '');
    assert.equal(saveBtn.disabled, false);
    assert.equal(removeBtn.disabled, true);

    // Selecting another example loads it and triggers a run
    examplesSel.value = '1';
    examplesSel.dispatch('change');
    assert.equal(inputEl.value, '3*4');
    assert.equal(saveBtn.disabled, true);
    assert.equal(removeBtn.disabled, false);
    const selectRunMsg = env.postedMessages[
      env.postedMessages.length - 1
    ] as Record<string, unknown>;
    assert.equal(selectRunMsg.type, 'run');
    assert.equal(selectRunMsg.input, '3*4');

    // Clear icon empties input and disables Save, Remove, and Clear
    clearBtn.dispatch('click');
    assert.equal(inputEl.value, '');
    assert.equal(clearBtn.disabled, true);
    assert.equal(saveBtn.disabled, true);
    assert.equal(removeBtn.disabled, true);
    const clearRunMsg = env.postedMessages[
      env.postedMessages.length - 1
    ] as Record<string, unknown>;
    assert.equal(clearRunMsg.type, 'run');
    assert.equal(clearRunMsg.input, '');

    // Verify Debug tab still shows read-only Progress timeline when maxDebugSteps == 0 (debugSteps: [])
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '99',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 2,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 2,
        trailingLength: 0,
        valuePreview: '99',
        abortedByStepBudget: false,
        totalSteps: 2,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [
          {
            label: 'start',
            ruleName: 'start',
            invocations: 1,
            successes: 1,
            failures: 0,
            inclusiveMicros: 30,
            originSpan: sampleSpanA,
          },
          {
            label: 'number',
            ruleName: 'number',
            invocations: 5,
            successes: 4,
            failures: 1,
            inclusiveMicros: 12,
            originSpan: sampleSpanB,
          },
        ],
        backtrackHotspots: [],
        heatmap: [],
        progress: [{ step: 1, position: 2, isSuccess: true, ruleLabel: 'start' }],
        progressSvg: '<svg viewBox="0 0 560 180"></svg>',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
        liveReflection: {
          nodeCount: 3,
          isRootNullable: false,
          cycleCount: 0,
          firstSet: ['digit'],
          followSet: [],
          linterIssues: [
            { type: 'warning', title: 'Unused', description: 'Unused rule' },
          ],
        },
      },
    });
    // Profile preserved user's Calls descending sort across re-run!
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-profile'),
    });
    const reProfileTable = env.byId.get('run-content-profile')!.querySelector('table')!;
    assert.deepEqual(
      reProfileTable.tBodies[0].rows.map((r) => r.cells[0].textContent),
      ['number', 'start'],
    );
    // Result tab wraps Live Reflection linter table in collapsible details
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-result'),
    });
    const inlineTableWrap = env.byId
      .get('run-content-result')!
      .querySelector('.pp-inline-table-wrap');
    assert.ok(inlineTableWrap !== null);
    assert.equal(inlineTableWrap.getAttribute('tabindex'), '0');
    // Debug tab shows read-only Progress chart and empty message when debugSteps is empty
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-debug'),
    });
    assert.equal(env.byId.get('run-dbg-controls')?.hidden, true);
    assert.equal(env.byId.get('run-dbg-body')?.hidden, true);
    assert.equal(env.byId.get('run-dbg-empty')?.hidden, false);
    assert.equal(env.byId.get('run-dbg-scroll')?.hidden, false);
    assert.equal(env.byId.get('run-dbg-progress')?.hidden, false);
    assert.equal(
      env.byId.get('run-dbg-progress')?.getAttribute('title'),
      null,
    );
    assert.equal(
      env.byId
        .get('run-dbg-progress-wrap')
        ?.querySelector('svg')
        ?.classList.contains('pp-progress-scrubbable'),
      false,
    );

    // Partial match highlights matched (green) + trailing (yellow) directly in backdrop
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-result'),
    });
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '99xyz',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 5,
        isSuccess: true,
        isFullMatch: false,
        matchedPosition: 2,
        trailingLength: 3,
        valuePreview: '99',
        abortedByStepBudget: false,
        totalSteps: 2,
        optimized: false,
        labeledOnly: false,
        hasLabeledParsers: false,
        hasOpaque: true,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(backdrop.querySelector('.pp-hl-matched')?.textContent, '99');
    assert.equal(backdrop.querySelector('.pp-hl-trailing')?.textContent, 'xyz');
    assert.equal(env.byId.get('run-labeled-only')?.hidden, true);
    assert.ok(env.byId.get('run-mode-static')?.title.includes('custom'));
    const staticNotice = env.byId.get('run-live-notice')!;
    assert.equal(staticNotice.hidden, false);
    assert.ok(staticNotice.textContent.includes('Static mode may be inaccurate'));
    assert.ok(staticNotice.textContent.includes('dynamic / custom parser'));
    const switchBtn = staticNotice.querySelectorAll('button')[0];
    assert.ok(switchBtn !== undefined);
    assert.equal(switchBtn.textContent, 'Switch to Live');
    assert.ok(switchBtn.title.trim().length > 0);
    switchBtn.dispatch('click');
    assert.deepEqual(env.postedMessages[env.postedMessages.length - 1], {
      type: 'setMode',
      mode: 'live',
    });

    // Static result skipping only pure .map() value transforms keeps the banner hidden.
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 1,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 1,
        trailingLength: 0,
        valuePreview: '1',
        abortedByStepBudget: false,
        totalSteps: 1,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: ['.map'],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(staticNotice.hidden, true);

    // Static result skipping .where() and .callCC() warns cleanly.
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 1,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 1,
        trailingLength: 0,
        valuePreview: '1',
        abortedByStepBudget: false,
        totalSteps: 1,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: ['.where', '.callCC'],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(staticNotice.hidden, false);
    assert.ok(staticNotice.textContent.includes('.where() predicate and .callCC() continuation'));

    // Static result with staticLimitations renders clickable source reference link.
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 1,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 1,
        trailingLength: 0,
        valuePreview: '1',
        abortedByStepBudget: false,
        totalSteps: 1,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: true,
        skippedActionKinds: ['opaque'],
        staticLimitations: [
          {
            kind: 'custom',
            label: 'indent.during(...)',
            count: 3,
            span: sampleSpanA,
          },
        ],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(staticNotice.hidden, false);
    assert.ok(staticNotice.textContent.includes('dynamic / custom parsers ('));
    assert.ok(staticNotice.textContent.includes('+2 more'));
    const refBtn = staticNotice.querySelector('.pp-link-btn');
    assert.ok(refBtn !== null);
    assert.ok(refBtn!.title.trim().length > 0);
    refBtn!.dispatch('click');
    assert.deepEqual(env.postedMessages[env.postedMessages.length - 1], {
      type: 'jumpToSpan',
      span: sampleSpanA,
    });

    // Failure on empty input highlights EOF failure marker cleanly in backdrop
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 0,
        isSuccess: false,
        isFullMatch: false,
        matchedPosition: 0,
        trailingLength: 0,
        failureMessage: 'digit expected',
        failurePosition: 0,
        failureLine: 1,
        failureColumn: 1,
        abortedByStepBudget: false,
        totalSteps: 1,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.ok(backdrop.querySelector('.pp-hl-fail-eof') !== null);

    // Mid-input failure highlights the exact failing character in red
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1+x',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 3,
        isSuccess: false,
        isFullMatch: false,
        matchedPosition: 0,
        trailingLength: 0,
        failureMessage: 'digit expected',
        failurePosition: 2,
        failureLine: 1,
        failureColumn: 3,
        abortedByStepBudget: false,
        totalSteps: 2,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(backdrop.querySelector('.pp-hl-fail')?.textContent, 'x');
    assert.equal(backdrop.textContent, '1+x');

    // Failure positioned at a newline renders a visible zero-width marker before '\n'
    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/lib/calc_grammar.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        labeledOnly: true,
        pinned: true,
        input: '1+\n2',
      },
      result: {
        mode: 'static',
        targetLabel: 'CalcGrammar.start',
        inputLength: 4,
        isSuccess: false,
        isFullMatch: false,
        matchedPosition: 0,
        trailingLength: 0,
        failureMessage: 'digit expected',
        failurePosition: 2,
        failureLine: 1,
        failureColumn: 3,
        abortedByStepBudget: false,
        totalSteps: 2,
        optimized: false,
        labeledOnly: true,
        hasLabeledParsers: true,
        hasOpaque: false,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [
          {
            label: 'hot',
            ruleName: 'hot',
            invocations: 10000,
            successes: 9999,
            failures: 1,
            inclusiveMicros: 500,
          },
          {
            label: 'cold',
            ruleName: 'cold',
            invocations: 1,
            successes: 1,
            failures: 0,
            inclusiveMicros: 1,
          },
        ],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.ok(backdrop.querySelector('.pp-hl-fail-eof') !== null);
    assert.equal(backdrop.textContent, '1+\n2');

    // Debug tab hides progress container when progressSvg is empty
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-debug'),
    });
    assert.equal(env.byId.get('run-dbg-progress')?.hidden, true);
    assert.equal(env.byId.get('run-dbg-scroll')?.hidden, true);
    assert.equal(env.byId.get('run-dbg-empty')?.hidden, false);

    // Tiny nonzero Profile bar counts stay visible (minimum sliver >= 1.5)
    env.byId.get('run-tablist')!.dispatch('click', {
      target: env.byId.get('run-tab-profile'),
    });
    const tinyBars = env.byId
      .get('run-content-profile')!
      .querySelectorAll('.pp-bar-ok');
    assert.ok(tinyBars.length === 2);
    assert.ok(Number.parseFloat(tinyBars[1].getAttribute('width') ?? '0') >= 1.5);

    // Explicit Live mode switch shows ineligible notice, and a subsequent Static result clears it
    env.sendMessage({
      type: 'modeNotice',
      mode: 'static',
      labeledOnly: false,
      notice: {
        kind: 'ineligible',
        reasonKind: 'private_parser',
        message: "Private parser '_replaceTemplateParser' cannot be imported.",
        canConfigureFactory: true,
      },
    });
    const liveNotice = env.byId.get('run-live-notice')!;
    assert.equal(liveNotice.hidden, false);
    assert.ok(liveNotice.textContent.includes('_replaceTemplateParser'));
    assert.ok(liveNotice.textContent.includes('Configure Factory...'));
    for (const btn of liveNotice.querySelectorAll('button')) {
      assert.ok(btn.title.trim().length > 0, `Missing title on live notice button: ${btn.textContent}`);
    }

    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/regex_replace.dart',
        parserName: '_replaceTemplateParser',
        mode: 'static',
        labeledOnly: false,
        pinned: false,
        input: 'hello',
      },
      result: {
        mode: 'static',
        targetLabel: '_replaceTemplateParser',
        inputLength: 5,
        isSuccess: true,
        isFullMatch: true,
        matchedPosition: 5,
        trailingLength: 0,
        abortedByStepBudget: false,
        totalSteps: 1,
        optimized: false,
        labeledOnly: false,
        hasLabeledParsers: false,
        hasOpaque: false,
        skippedActionKinds: [],
        fatalErrors: [],
        trace: [],
        traceTruncated: false,
        diagnose: [],
        profile: [],
        backtrackHotspots: [],
        heatmap: [],
        progress: [],
        progressSvg: '',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });
    assert.equal(liveNotice.hidden, true);
  });

  it('dist/webview/run.js migrates persisted legacy progress tab to debug tab', () => {
    const html = buildRunHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n1b',
      scriptUri: 'https://vscode-webview.local/run.js',
    });
    const env = bootWebviewBundle({
      html,
      bundlePath: path.join(distWebviewDir, 'run.js'),
      persistedState: { tab: 'progress', history: [] },
    });
    assert.equal(env.byId.get('run-tab-debug')?.getAttribute('aria-selected'), 'true');
    assert.equal(env.byId.get('run-panel-debug')?.hidden, false);
  });

  it('dist/webview/railroad.js removes header and footer, defaults zoom to 100%, and handles resetZoom', () => {
    const html = buildRailroadHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n2',
      scriptUri: 'https://vscode-webview.local/railroad.js',
    });
    assert.equal(html.includes('<header'), false);
    assert.equal(html.includes('<footer'), false);
    assert.equal(html.includes('<h1'), false);
    assert.equal(html.includes('Optimizer'), false);

    const env = bootWebviewBundle({
      html,
      bundlePath: path.join(distWebviewDir, 'railroad.js'),
    });
    assert.deepEqual(env.postedMessages[0], { type: 'ready' });

    // Send a wide 2000x300 SVG — must stay at 100% (NOT shrunk by auto-fit!)
    env.sendMessage({
      type: 'data',
      state: {
        filePath: '/repo/calc.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'expr',
        pinned: false,
      },
      railroad: {
        targetKind: 'grammar',
        svg: '<svg viewBox="0 0 2000 300"></svg>',
        width: 2000,
        height: 300,
        originSpans: {},
      },
    });
    const renderedSvg = env.byId.get('canvas-railroad')?.children[0];
    assert.equal(renderedSvg?.style.width, '2000px');

    env.sendMessage({ type: 'resetZoom' });
    assert.equal(renderedSvg?.style.width, '2000px');

    // Multi-grammar highlightParser matches both data-grammar and data-rule,
    // and standalone parserName matches data-standalone.
    env.sendMessage({
      type: 'data',
      state: {
        filePath: '/repo/multi.dart',
        pinned: false,
      },
      railroad: {
        targetKind: 'file',
        allRules: true,
        svg:
          '<svg viewBox="0 0 400 260">' +
          '<g class="pp-rr-rule-section" data-grammar="GrammarA" data-rule="start"><text class="pp-rr-rule-title" data-grammar="GrammarA" data-rule="start">GrammarA.start</text></g>' +
          '<g class="pp-rr-rule-section" data-grammar="GrammarB" data-rule="start"><text class="pp-rr-rule-title" data-grammar="GrammarB" data-rule="start">GrammarB.start</text></g>' +
          '<g class="pp-rr-rule-section" data-standalone="extra"><text class="pp-rr-rule-title">extra</text></g>' +
          '</svg>',
        width: 400,
        height: 260,
        originSpans: {},
      },
    });
    env.sendMessage({
      type: 'highlightParser',
      grammarName: 'GrammarB',
      ruleName: 'start',
      state: {
        filePath: '/repo/multi.dart',
        ruleName: 'start',
        pinned: false,
      },
    });
    const sections = env.byId
      .get('canvas-railroad')!
      .querySelectorAll('g.pp-rr-rule-section');
    assert.equal(sections.length, 3);
    assert.equal(sections[0].classList.contains('pp-active-rule'), false);
    assert.equal(sections[1].classList.contains('pp-active-rule'), true);
    assert.equal(sections[2].classList.contains('pp-active-rule'), false);

    env.sendMessage({
      type: 'highlightParser',
      parserName: 'extra',
      state: {
        filePath: '/repo/multi.dart',
        parserName: 'extra',
        pinned: false,
      },
    });
    assert.equal(sections[0].classList.contains('pp-active-rule'), false);
    assert.equal(sections[1].classList.contains('pp-active-rule'), false);
    assert.equal(sections[2].classList.contains('pp-active-rule'), true);

    // Clicking a qualified grammar title includes grammarName in jumpToParser
    env.byId.get('canvas-railroad')!.dispatch('click', {
      target: sections[0].querySelector('text')!,
    });
    const lastPost = env.postedMessages[env.postedMessages.length - 1] as Record<
      string,
      unknown
    >;
    assert.equal(lastPost.type, 'jumpToParser');
    assert.equal(lastPost.grammarName, 'GrammarA');
    assert.equal(lastPost.ruleName, 'start');
  });

  it('dist/webview/dependencies.js removes header and footer, defaults zoom to 100%, and handles resetZoom', () => {
    const html = buildDependenciesHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n3',
      scriptUri: 'https://vscode-webview.local/dependencies.js',
    });
    assert.equal(html.includes('<header'), false);
    assert.equal(html.includes('<footer'), false);
    assert.equal(html.includes('<h1'), false);
    assert.equal(html.includes('Optimizer'), false);

    const env = bootWebviewBundle({
      html,
      bundlePath: path.join(distWebviewDir, 'dependencies.js'),
    });
    assert.deepEqual(env.postedMessages[0], { type: 'ready' });

    env.sendMessage({
      type: 'data',
      state: {
        filePath: '/repo/calc.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'expr',
        layout: 'layered',
        hops: 'all',
        pinned: false,
      },
      dependency: {
        grammarName: 'CalcGrammar',
        layout: 'layered',
        nodeCount: 3,
        edgeCount: 2,
        stronglyConnectedComponents: [],
        nodes: [],
        edges: [],
        svg: '<svg viewBox="0 0 1800 900"></svg>',
        originSpans: {},
      },
    });
    const renderedSvg = env.byId.get('canvas-dependencies')?.children[0];
    assert.equal(renderedSvg?.style.width, '1800px');

    env.sendMessage({ type: 'resetZoom' });
    assert.equal(renderedSvg?.style.width, '1800px');
  });
});

describe('ParserInspector expansion state preservation', () => {
  it('keeps stable distinct IDs and preserves expand/collapse overrides over defaults', () => {
    const ids = Object.values(INSPECTOR_GROUP_IDS);
    assert.equal(new Set(ids).size, ids.length);
    assert.deepEqual(ids, [
      'inspector:first',
      'inspector:follow',
      'inspector:incoming',
      'inspector:outgoing',
      'inspector:parametrized-callsites',
    ]);

    const expansion = new InspectorExpansionState();
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.first), false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.follow), false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.incoming), false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.outgoing), false);
    assert.equal(
      expansion.isExpanded(INSPECTOR_GROUP_IDS.parametrizedCallSites, true),
      true,
    );

    expansion.setExpanded(INSPECTOR_GROUP_IDS.first, true);
    expansion.setExpanded(INSPECTOR_GROUP_IDS.outgoing, true);
    expansion.setExpanded(INSPECTOR_GROUP_IDS.parametrizedCallSites, false);

    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.first), true);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.follow), false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.incoming), false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.outgoing), true);
    assert.equal(
      expansion.isExpanded(INSPECTOR_GROUP_IDS.parametrizedCallSites, true),
      false,
    );

    expansion.setExpanded(INSPECTOR_GROUP_IDS.first, false);
    assert.equal(expansion.isExpanded(INSPECTOR_GROUP_IDS.first, true), false);
  });

  it('builds top-level one-word properties in canonical order', () => {
    const props = buildInspectorProperties({
      ok: true,
      grammarName: 'CalcGrammar',
      ruleName: 'expr',
      displayName: 'CalcGrammar.expr',
      returnType: 'Parser<int>',
      isNullable: false,
      isReachableFromStart: true,
      isCyclic: true,
      isLeftRecursive: false,
      leftRecursionCycle: [],
      hasOpaque: false,
      callees: ['number'],
      callers: ['start'],
      callSites: [],
      firstSet: [],
      followSet: [],
    });
    assert.deepEqual(
      props.map((p) => p.label),
      ['Name', 'Type', 'Nullable', 'Recursion', 'Reachable', 'Fidelity'],
    );
    assert.equal(props[0].value, 'CalcGrammar.expr()');
    assert.equal(props[1].value, 'Parser<int>');
    assert.equal(props[2].value, 'No');
    assert.equal(props[3].value, 'Cyclic (↻)');
    assert.equal(props[4].value, 'Yes');
    assert.equal(props[4].tooltip, 'Reachable from start()');
    assert.equal(props[5].value, 'Complete static model');

    const fallbackProps = buildInspectorProperties({
      ok: true,
      grammarName: 'CalcGrammar',
      ruleName: 'raw',
      displayName: 'CalcGrammar.raw',
      isNullable: true,
      isReachableFromStart: false,
      isCyclic: false,
      isLeftRecursive: false,
      leftRecursionCycle: [],
      hasOpaque: true,
      callees: [],
      callers: [],
      callSites: [],
      firstSet: [],
      followSet: [],
    });
    assert.equal(fallbackProps[1].value, 'Parser<dynamic>');
    assert.equal(fallbackProps[2].value, 'Yes (ε)');
    assert.equal(fallbackProps[4].value, 'No (unreachable)');
    assert.equal(fallbackProps[5].value, 'Contains OpaqueParser (conservative)');
  });
});

describe('ParsersTreeView workspace file helpers', () => {
  it('excludes test, build, and tool directories relative to workspace root', () => {
    const roots = ['/repo'];
    assert.equal(isExcludedWorkspaceDartPath('/repo/lib/grammar.dart', roots), false);
    assert.equal(isExcludedWorkspaceDartPath('/repo/lib/test.dart', roots), false);
    assert.equal(isExcludedWorkspaceDartPath('/repo/test/grammar_test.dart', roots), true);
    assert.equal(isExcludedWorkspaceDartPath('/repo/.dart_tool/out.dart', roots), true);
    assert.equal(isExcludedWorkspaceDartPath('/repo/build/gen.dart', roots), true);
    assert.equal(isExcludedWorkspaceDartPath('/repo/pkg/test/a.dart', roots), true);
  });

  it('formats single-root, multi-root, and outside-workspace file labels cleanly', () => {
    assert.deepEqual(
      formatWorkspaceFileLabel('/repo/lib/src/json/definition.dart', ['/repo']),
      {
        label: 'definition.dart',
        description: 'lib/src/json',
        sortKey: 'lib/src/json/definition.dart',
      },
    );
    assert.deepEqual(formatWorkspaceFileLabel('/repo/main.dart', ['/repo']), {
      label: 'main.dart',
      description: '',
      sortKey: 'main.dart',
    });
    assert.deepEqual(
      formatWorkspaceFileLabel('/ws/pkg_a/lib/g.dart', ['/ws/pkg_a', '/ws/pkg_b']),
      {
        label: 'g.dart',
        description: 'pkg_a/lib',
        sortKey: 'pkg_a/lib/g.dart',
      },
    );
    assert.deepEqual(
      formatWorkspaceFileLabel('/other/dir/custom.dart', ['/repo']),
      {
        label: 'custom.dart',
        description: 'dir',
        sortKey: '/other/dir/custom.dart',
      },
    );
  });

  it('detects empty inspect results and deduplicates standalone parsers promoted into implicit grammars', () => {
    const empty: InspectGrammarResult = {
      libraryPath: '/repo/lib/empty.dart',
      contextRoot: '/repo',
      resolvedDependencies: [],
      grammars: [],
      standaloneParsers: [],
    };
    assert.equal(isEmptyInspectResult(empty), true);

    const inspect: InspectGrammarResult = {
      libraryPath: '/repo/lib/uri.dart',
      contextRoot: '/repo',
      resolvedDependencies: [],
      grammars: [
        {
          name: 'uri',
          filePath: '/repo/lib/uri.dart',
          isMixin: false,
          isAbstract: false,
          isImplicit: true,
          hasExternalMixin: false,
          declarationSpan: { filePath: '/repo/lib/uri.dart', offset: 10, length: 3 },
          skippedActionKinds: [],
          rules: [
            {
              name: 'uri',
              displayName: 'uri.uri',
              isNullable: false,
              isReachableFromStart: true,
              isCyclic: false,
              isLeftRecursive: false,
              hasOpaque: false,
              isDeclaredHere: true,
              isOverride: false,
              callers: [],
              callees: [],
              definitionSpan: { filePath: '/repo/lib/uri.dart', offset: 10, length: 3 },
            },
          ],
          parametrizedParsers: [],
        },
      ],
      standaloneParsers: [
        {
          name: 'uri',
          kind: 'topLevelVariable',
          filePath: '/repo/lib/uri.dart',
          span: { filePath: '/repo/lib/uri.dart', offset: 10, length: 3 },
          nodeCount: 4,
          hasOpaque: false,
          skippedActionKinds: [],
        },
        {
          name: 'helper',
          kind: 'topLevelVariable',
          filePath: '/repo/lib/uri.dart',
          span: { filePath: '/repo/lib/uri.dart', offset: 80, length: 6 },
          nodeCount: 2,
          hasOpaque: false,
          skippedActionKinds: [],
        },
        {
          name: 'helper',
          kind: 'topLevelVariable',
          filePath: '/repo/lib/uri.dart',
          span: { filePath: '/repo/lib/uri.dart', offset: 80, length: 6 },
          nodeCount: 2,
          hasOpaque: false,
          skippedActionKinds: [],
        },
      ],
    };
    assert.equal(isEmptyInspectResult(inspect), false);
    const visible = collectVisibleStandaloneParsers(inspect);
    assert.deepEqual(
      visible.map((s) => s.name),
      ['helper'],
    );
  });

  it('distinguishes parser definition files from doc-comment, AST, and consumer files', () => {
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        /// Example:
        /// \`\`\`dart
        /// import 'package:petitparser/stream.dart';
        /// \`\`\`
        library;
        export 'src/foo.dart';
      `),
      false,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        const s = 'extends GrammarDefinition';
      `),
      false,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        import 'package:petitparser/petitparser.dart';
        class Node { final Token token; Node(this.token); }
      `),
      false,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        import 'package:petitparser/petitparser.dart';
        dynamic evalString(Parser<List<dynamic>> parser, String input) =>
            parser.parse(input).value;
      `),
      false,
    );

    assert.equal(
      looksLikePetitParserDefinitionFile(
        `class G extends GrammarDefinition { @override Parser start() => any(); }`,
      ),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(
        `mixin M on GrammarDefinition { Parser a() => char('a'); }`,
      ),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(
        `final b = ExpressionBuilder<int>();`,
      ),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        import 'package:petitparser/petitparser.dart';
        final Parser<String> p = _def.build();
      `),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        import 'package:petitparser/petitparser.dart';
        final p = ref(expr);
      `),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        import 'package:petitparser/petitparser.dart';
        final uri = seq2(_scheme, _path);
      `),
      true,
    );
    assert.equal(
      looksLikePetitParserDefinitionFile(`
        part of 'grammar.dart';
        Parser expr() => digit().plus();
      `),
      true,
    );
  });
});

describe('railroadCore state transitions', () => {
  const baseState: RailroadPanelState = {
    filePath: '/repo/lib/calc.dart',
    pinned: false,
  };

  const multiInspect: InspectGrammarResult = {
    libraryPath: '/repo/lib/multi.dart',
    contextRoot: '/repo',
    resolvedDependencies: [],
    standaloneParsers: [
      {
        name: 'extra',
        kind: 'topLevelVariable',
        filePath: '/repo/lib/multi.dart',
        span: { filePath: '/repo/lib/multi.dart', offset: 200, length: 5 },
        nodeCount: 1,
        hasOpaque: false,
        skippedActionKinds: [],
      },
    ],
    grammars: [
      {
        name: 'GrammarA',
        filePath: '/repo/lib/multi.dart',
        isMixin: false,
        isAbstract: false,
        hasExternalMixin: false,
        declarationSpan: {
          filePath: '/repo/lib/multi.dart',
          offset: 0,
          length: 8,
        },
        startRule: 'start',
        skippedActionKinds: [],
        rules: [
          {
            name: 'start',
            displayName: 'GrammarA.start',
            isDeclaredHere: true,
            isOverride: true,
            isNullable: false,
            isReachableFromStart: true,
            isCyclic: false,
            isLeftRecursive: false,
            hasOpaque: false,
            callees: [],
            callers: [],
          },
          {
            name: 'item',
            displayName: 'GrammarA.item',
            isDeclaredHere: true,
            isOverride: false,
            isNullable: false,
            isReachableFromStart: true,
            isCyclic: false,
            isLeftRecursive: false,
            hasOpaque: false,
            callees: [],
            callers: [],
          },
        ],
        parametrizedParsers: [],
      },
    ],
  };

  it('always resolves to full grammar or file views while tracking the highlighted target', () => {
    const fileState = resolveRailroadOpenState(baseState, {
      filePath: '/repo/lib/multi.dart',
    });
    assert.deepEqual(fileState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: undefined,
      ruleName: undefined,
      parserName: undefined,
      pinned: false,
    });

    const grammarState = resolveRailroadOpenState(baseState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: 'GrammarA',
    });
    assert.deepEqual(grammarState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: 'GrammarA',
      ruleName: undefined,
      parserName: undefined,
      pinned: false,
    });

    const ruleState = resolveRailroadOpenState(grammarState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: 'GrammarA',
      ruleName: 'item',
    });
    assert.deepEqual(ruleState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: 'GrammarA',
      ruleName: 'item',
      parserName: undefined,
      pinned: false,
    });

    const standaloneState = resolveRailroadOpenState(fileState, {
      filePath: '/repo/lib/multi.dart',
      parserName: 'extra',
    });
    assert.deepEqual(standaloneState, {
      filePath: '/repo/lib/multi.dart',
      grammarName: undefined,
      ruleName: undefined,
      parserName: 'extra',
      pinned: false,
    });
  });

  it('preserves full grammar and file views during reconciliation and clears removed targets', () => {
    const fileReconciled = reconcileRailroadState(
      { filePath: '/repo/lib/multi.dart', ruleName: 'item', pinned: false },
      multiInspect,
    );
    assert.equal(fileReconciled.grammarName, undefined);
    assert.equal(fileReconciled.ruleName, 'item');
    assert.equal(fileReconciled.parserName, undefined);

    const fileStandaloneReconciled = reconcileRailroadState(
      { filePath: '/repo/lib/multi.dart', parserName: 'extra', pinned: false },
      multiInspect,
    );
    assert.equal(fileStandaloneReconciled.grammarName, undefined);
    assert.equal(fileStandaloneReconciled.parserName, 'extra');

    const grammarReconciled = reconcileRailroadState(
      {
        filePath: '/repo/lib/multi.dart',
        grammarName: 'GrammarA',
        ruleName: 'removedRule',
        pinned: false,
      },
      multiInspect,
    );
    assert.equal(grammarReconciled.grammarName, 'GrammarA');
    assert.equal(grammarReconciled.ruleName, undefined);

    const missingGrammarReconciled = reconcileRailroadState(
      {
        filePath: '/repo/lib/multi.dart',
        grammarName: 'RemovedGrammar',
        ruleName: 'start',
        pinned: false,
      },
      multiInspect,
    );
    assert.equal(missingGrammarReconciled.grammarName, undefined);
    assert.equal(missingGrammarReconciled.ruleName, undefined);
    assert.equal(missingGrammarReconciled.parserName, undefined);

    const missingStandaloneReconciled = reconcileRailroadState(
      { filePath: '/repo/lib/multi.dart', parserName: 'gone', pinned: false },
      multiInspect,
    );
    assert.equal(missingStandaloneReconciled.grammarName, undefined);
    assert.equal(missingStandaloneReconciled.parserName, undefined);
  });
});
