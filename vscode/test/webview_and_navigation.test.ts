import * as assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vm from 'node:vm';
import { describe, it } from 'node:test';

import { buildCodeLensSpecs } from '../src/codeLensFormat';
import { findRuleAtPosition, findTargetAtPosition } from '../src/cursorMatch';
import {
  buildDartDebugLaunchConfiguration,
  clampMaxDebugSteps,
  DEFAULT_MAX_DEBUG_STEPS,
  formatDebugStepAnnotation,
  MAX_ALLOWED_DEBUG_STEPS,
} from '../src/debugLaunchConfig';
import { buildRecommendationDiagnosticSpecs } from '../src/diagnosticSpecs';
import {
  canConfigureFactoryForReason,
  evaluateLiveDartAccess,
  sanitizeLiveDartFactories,
} from '../src/liveDartPolicy';
import {
  buildDependenciesHtml,
  buildPlayHtml,
  buildRailroadHtml,
} from '../src/panelTemplates';
import {
  InspectGrammarResult,
  looksLikePetitParserDart,
  PlayDebugStepPayload,
  PrepareDebugHarnessResult,
} from '../src/types';
import {
  clampScale,
  computeAnchoredZoom,
  computeHeatmapLevel,
  resolveSvgClickAction,
  sanitizeSvgStyleText,
  shouldStartDrag,
} from '../src/webview/canvasController';
import {
  buildSynchronizedInputSegments,
  findFarthestFailureStepIndex,
  findNearestStepIndexForProgressStep,
  findNextBreakpointStepIndex,
  findStepIndexForTraceId,
  findWorstBacktrackCliff,
  mapProgressXToStep,
  offsetToLineColumn,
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
        parameterizedMacros: [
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
      { grammarName: 'CalcGrammar', ruleName: 'start', isMacro: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 120),
      { grammarName: 'CalcGrammar', ruleName: 'start', isMacro: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 250),
      { grammarName: 'CalcGrammar', ruleName: 'number', isMacro: false },
    );
    assert.deepEqual(
      findRuleAtPosition(sampleInspect, '/repo/lib/calc.dart', 340),
      { grammarName: 'CalcGrammar', ruleName: 'token', isMacro: true },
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

  it('does not let a preceding standalone parser swallow a subsequent grammar header or macro', () => {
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
          parameterizedMacros: [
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
    // Cursor inside parameterized macro must resolve to enclosing grammar, NOT earlier standalone!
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
  });
});

describe('buildRecommendationDiagnosticSpecs (Problems window integration)', () => {
  it('filters verify_with_live_mode, deduplicates against analyzer plugin diagnostics, and preserves related spans', () => {
    const specs = buildRecommendationDiagnosticSpecs(
      [
        {
          code: 'verify_with_live_mode',
          severity: 'info',
          category: 'correctness',
          parserId: 'p1',
          parserName: 'MyGrammar',
          message: 'Static mode notice',
          suggestion: 'Use Live Dart',
          span: { filePath: '/repo/lib/a.dart', offset: 10, length: 5, line: 2, column: 3 },
          relatedSpans: [],
        },
        {
          code: 'left_recursion',
          severity: 'error',
          category: 'correctness',
          parserId: 'p2',
          parserName: 'MyGrammar.expr',
          message: 'Direct left recursion detected.',
          suggestion: 'Refactor into repetition.',
          span: { filePath: '/repo/lib/a.dart', offset: 40, length: 4, line: 5, column: 10 },
          relatedSpans: [],
        },
        {
          code: 'add_end_matcher',
          severity: 'info',
          category: 'correctness',
          parserId: 'p3',
          parserName: 'MyGrammar.start',
          message: 'Start parser does not end with .end().',
          suggestion: 'Append .end().',
          span: { filePath: '/repo/lib/a.dart', offset: 80, length: 5, line: 9, column: 10 },
          relatedSpans: [
            { filePath: '/repo/lib/a.dart', offset: 120, length: 4, line: 12, column: 5, label: 'expr' },
          ],
        },
      ],
      new Map([
        [
          path.resolve('/repo/lib/a.dart'),
          [{ code: 'petitparser_analyzer_plugin/left_recursion', line: 4 }],
        ],
      ]),
    );

    assert.equal(specs.length, 1);
    assert.equal(specs[0].code, 'add_end_matcher');
    assert.equal(specs[0].severity, 'info');
    assert.equal(specs[0].startLine, 8);
    assert.equal(specs[0].related.length, 1);
    assert.equal(specs[0].related[0].message, 'Related: expr');
  });
});

describe('SvgCanvasController zoom & drag math', () => {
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
      'playPanel.ts',
    ]) {
      const source = fs.readFileSync(path.join(srcDir, file), 'utf8');
      assert.equal(
        /\sstyle="[^"]*"/.test(source),
        false,
        `Found CSP-blocked inline style="..." attribute in ${file}`,
      );
    }
  });

  it('binds active production highlight CSS selectors for Railroad and Dependencies and keeps Play output scrollable', () => {
    assert.ok(
      SHARED_WEBVIEW_CSS.includes('.pp-active-rule > text.pp-rr-rule-title'),
      'Expected Railroad active production title CSS rule',
    );
    assert.ok(
      SHARED_WEBVIEW_CSS.includes('[data-rule].pp-active-rule rect'),
      'Expected Dependencies active node CSS rule',
    );
    const playHtml = buildPlayHtml({
      cspSource: 'vscode-webview://test',
      nonce: 'n1',
      scriptUri: 'vscode-webview://test/play.js',
    });
    assert.ok(playHtml.includes('overflow-y: auto;'));
    assert.ok(playHtml.includes('min-height: 200px;'));
  });

  it('sanitizes dangerous CSS directives inside embedded SVG style tags', () => {
    const cleaned = sanitizeSvgStyleText(
      '@import url("https://evil.example/x.css");\n.pp-rr-track { stroke: var(--pp-track); background: url(javascript:alert(1)); }',
    );
    assert.ok(!cleaned.includes('@import'));
    assert.ok(!cleaned.includes('javascript:'));
    assert.ok(cleaned.includes('stroke: var(--pp-track)'));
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

describe('CodeLens formatting (consistent terminology & no Optimizer Diff)', () => {
  const dummySpan = { filePath: '/repo/calc.dart', offset: 10, length: 4 };

  it('uses consistent Railroad / Dependencies / Play / Inspect / Sample / Debug labels and omits Optimizer Diff', () => {
    const prodSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'production',
      grammarName: 'CalcGrammar',
      ruleName: 'number',
      span: dummySpan,
      incomingCount: 1,
      outgoingCount: 0,
      callSiteCount: 2,
      isNullable: false,
      isCyclic: false,
      isLeftRecursive: false,
      warningCount: 1,
    });
    const prodTitles = prodSpecs.map((s) => s.title);
    assert.ok(prodTitles.includes('$(git-branch) Railroad'));
    assert.ok(prodTitles.includes('$(references) Dependencies'));
    assert.ok(prodTitles.includes('$(play) Play'));
    assert.ok(prodTitles.includes('$(inspect) Inspect'));
    assert.ok(prodTitles.includes('$(sparkle) Sample'));
    assert.ok(prodTitles.includes('$(debug-alt) Debug'));
    assert.ok(prodTitles.includes('1 in · 0 out'));
    assert.ok(prodTitles.includes('1 warning'));
    assert.equal(
      prodSpecs.some((s) => s.title.includes('Optimizer') || s.title.includes('Playground')),
      false,
    );

    const classSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'grammarClass',
      grammarName: 'CalcGrammar',
      span: dummySpan,
    });
    const classTitles = classSpecs.map((s) => s.title);
    assert.deepEqual(classTitles, [
      '$(git-branch) Railroad',
      '$(references) Dependencies',
      '$(play) Play',
      '$(sparkle) Sample',
      '$(debug-alt) Debug',
    ]);

    const mixinSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'grammarMixin',
      grammarName: 'CalcMixin',
      span: dummySpan,
    });
    assert.equal(
      mixinSpecs.some((s) => s.command === 'petitparser.debugInDart'),
      false,
    );

    const standaloneSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'standalone',
      parserName: 'standaloneWord',
      span: dummySpan,
    });
    assert.deepEqual(
      standaloneSpecs.map((s) => s.title),
      [
        '$(git-branch) Railroad',
        '$(play) Play',
        '$(sparkle) Sample',
        '$(debug-alt) Debug',
      ],
    );
  });

  it('includes incoming call-site counts on parameterized macros', () => {
    const specs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'macro',
      grammarName: 'CalcGrammar',
      ruleName: 'spaced',
      parameterCount: 1,
      incomingCount: 3,
      callSiteCount: 3,
      span: dummySpan,
    });
    assert.equal(specs.length, 1);
    assert.equal(specs[0].title, 'macro (1) · 3 in');
    assert.equal(specs[0].command, 'petitparser.inspectProduction');
  });
});

describe('Live Dart Mode Workspace Trust, opt-in policy & factory sanitization', () => {
  it('blocks Live Dart Mode whenever workspace is untrusted, even if setting or session flag is true', () => {
    const blocked1 = evaluateLiveDartAccess({
      isWorkspaceTrusted: false,
      settingAllowLiveDart: false,
      sessionApproved: false,
    });
    assert.equal(blocked1.status, 'blocked_untrusted');

    const blocked2 = evaluateLiveDartAccess({
      isWorkspaceTrusted: false,
      settingAllowLiveDart: true,
      sessionApproved: true,
    });
    assert.equal(blocked2.status, 'blocked_untrusted');
  });

  it('requires explicit opt-in or setting in trusted workspaces before allowing Live Dart Mode', () => {
    const needsOptIn = evaluateLiveDartAccess({
      isWorkspaceTrusted: true,
      settingAllowLiveDart: false,
      sessionApproved: false,
    });
    assert.equal(needsOptIn.status, 'needs_opt_in');

    assert.equal(
      evaluateLiveDartAccess({
        isWorkspaceTrusted: true,
        settingAllowLiveDart: true,
        sessionApproved: false,
      }).status,
      'allowed',
    );
    assert.equal(
      evaluateLiveDartAccess({
        isWorkspaceTrusted: true,
        settingAllowLiveDart: false,
        sessionApproved: true,
      }).status,
      'allowed',
    );
  });

  it('distinguishes factory-configurable reasons and sanitizes petitparser.liveDart.factories', () => {
    assert.equal(canConfigureFactoryForReason('non_zero_arg_constructor'), true);
    assert.equal(canConfigureFactoryForReason('abstract_class'), true);
    assert.equal(canConfigureFactoryForReason('generic_class'), true);
    assert.equal(canConfigureFactoryForReason('private_class'), true);
    assert.equal(canConfigureFactoryForReason('flutter_import'), false);
    assert.equal(canConfigureFactoryForReason('missing_package_config'), false);

    assert.deepEqual(
      sanitizeLiveDartFactories({
        ' CalcGrammar ': ' CalcGrammar(strict: true) ',
        blank: '   ',
        badType: 42,
      }),
      { CalcGrammar: 'CalcGrammar(strict: true)' },
    );
    assert.deepEqual(sanitizeLiveDartFactories(null), {});
    assert.deepEqual(sanitizeLiveDartFactories(['not', 'an', 'object']), {});
  });
});

describe('Level 1 Time-Travel Debugger navigation & synchronized input rendering', () => {
  const sampleSteps: PlayDebugStepPayload[] = [
    {
      index: 0,
      step: 1,
      traceId: 1,
      phase: 'enter',
      label: 'start',
      ruleName: 'start',
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      ruleStack: ['start'],
      visitCount: 1,
      spanId: 0,
    },
    {
      index: 1,
      step: 2,
      traceId: 2,
      phase: 'enter',
      label: 'branchA',
      ruleName: 'branchA',
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      ruleStack: ['start', 'branchA'],
      visitCount: 1,
      spanId: 1,
    },
    {
      index: 2,
      step: 3,
      traceId: 3,
      phase: 'enter',
      label: 'word',
      ruleName: 'word',
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      ruleStack: ['start', 'branchA', 'word'],
      visitCount: 1,
      spanId: 2,
    },
    {
      index: 3,
      step: 4,
      traceId: 3,
      phase: 'exit',
      label: 'word',
      ruleName: 'word',
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'success',
      ruleStack: ['start', 'branchA', 'word'],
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
      label: 'branchA',
      ruleName: 'branchA',
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'failure',
      ruleStack: ['start', 'branchA'],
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
      label: 'branchB',
      ruleName: 'branchB',
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      ruleStack: ['start', 'branchB'],
      visitCount: 1,
      spanId: 3,
    },
    {
      index: 6,
      step: 7,
      traceId: 5,
      phase: 'enter',
      label: 'word',
      ruleName: 'word',
      isRule: true,
      startPosition: 0,
      endPosition: 0,
      position: 0,
      outcome: 'pending',
      ruleStack: ['start', 'branchB', 'word'],
      visitCount: 2,
      spanId: 2,
    },
    {
      index: 7,
      step: 8,
      traceId: 5,
      phase: 'exit',
      label: 'word',
      ruleName: 'word',
      isRule: true,
      startPosition: 0,
      endPosition: 5,
      position: 5,
      outcome: 'success',
      ruleStack: ['start', 'branchB', 'word'],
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
      label: 'branchB',
      ruleName: 'branchB',
      isRule: true,
      startPosition: 0,
      endPosition: 6,
      position: 6,
      outcome: 'success',
      ruleStack: ['start', 'branchB'],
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
      label: 'start',
      ruleName: 'start',
      isRule: true,
      startPosition: 0,
      endPosition: 6,
      position: 6,
      outcome: 'success',
      ruleStack: ['start'],
      visitCount: 1,
      durationMicros: 45,
      valuePreview: 'hello?',
      spanId: 0,
    },
  ];

  it('locates farthest failure, worst backtrack cliff, production breakpoints, trace IDs, and progress scrub positions', () => {
    assert.equal(findFarthestFailureStepIndex(sampleSteps, null), 4);
    assert.equal(findFarthestFailureStepIndex([], null), null);

    const cliff = findWorstBacktrackCliff(sampleSteps);
    assert.ok(cliff);
    assert.equal(cliff.index, 5);
    assert.equal(cliff.fromPosition, 5);
    assert.equal(cliff.toPosition, 0);
    assert.equal(cliff.drop, 5);

    const bps = new Set(['word']);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, null, bps, 'forward'), 2);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 2, bps, 'forward'), 6);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 6, bps, 'forward'), null);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 9, bps, 'backward'), 6);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 6, bps, 'backward'), 2);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 2, bps, 'backward'), null);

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
});

describe('Level 2 Debug in Dart launch configuration & step decoration formatting', () => {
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

  it('clamps maxDebugSteps safely and formats inline editor step annotations', () => {
    assert.equal(clampMaxDebugSteps(undefined), DEFAULT_MAX_DEBUG_STEPS);
    assert.equal(clampMaxDebugSteps(Number.NaN), DEFAULT_MAX_DEBUG_STEPS);
    assert.equal(clampMaxDebugSteps(-5), 0);
    assert.equal(clampMaxDebugSteps(0), 0);
    assert.equal(clampMaxDebugSteps(50000), 50000);
    assert.equal(clampMaxDebugSteps(9999999), MAX_ALLOWED_DEBUG_STEPS);

    const enterText = formatDebugStepAnnotation({
      stepIndex: 0,
      totalSteps: 10,
      label: 'expr',
      phase: 'enter',
      outcome: 'pending',
      startPosition: 0,
      endPosition: 0,
      position: 0,
    });
    assert.ok(enterText.includes('Step 1/10'));
    assert.ok(enterText.includes('ENTER expr @ 0'));

    const okText = formatDebugStepAnnotation({
      stepIndex: 3,
      totalSteps: 10,
      label: 'word',
      phase: 'exit',
      outcome: 'success',
      startPosition: 0,
      endPosition: 5,
      position: 5,
      valuePreview: 'hello',
    });
    assert.ok(okText.includes('OK word [0..5] => hello'));

    const failText = formatDebugStepAnnotation({
      stepIndex: 4,
      totalSteps: 10,
      label: 'branchA',
      phase: 'exit',
      outcome: 'failure',
      startPosition: 0,
      endPosition: 5,
      position: 5,
      failureMessage: '"!" expected',
    });
    assert.ok(failText.includes('FAIL branchA @ 5: "!" expected'));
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
    this.children.push(child);
    return child;
  }

  append(...nodes: MockElement[]): void {
    for (const n of nodes) this.children.push(n);
  }

  replaceChildren(...nodes: MockElement[]): void {
    this.children = [];
    this._textContent = '';
    for (const n of nodes) this.children.push(n);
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

  querySelectorAll(): MockElement[] {
    return [];
  }

  querySelector(): MockElement | null {
    return null;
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
      const vbMatch = /\bviewBox="([^"]+)"/.exec(markup);
      if (vbMatch) svg.setAttribute('viewBox', vbMatch[1]);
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

describe('Compiled Webview bundles execute cleanly against actual panel HTML templates', () => {
  const distWebviewDir = path.resolve(__dirname, '..', 'dist', 'webview');

  it('dist/webview/play.js handles corrupted persisted state, runs parse, renders Full Match, and keeps hidden banners hidden', () => {
    const html = buildPlayHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n1',
      scriptUri: 'https://vscode-webview.local/play.js',
    });
    // Ensure Save as Unit Test is completely gone from Play HTML!
    assert.equal(html.includes('Save as Unit Test'), false);
    assert.equal(html.includes('pg-save-test'), false);

    const env = bootWebviewBundle({
      html,
      bundlePath: path.join(distWebviewDir, 'play.js'),
      // Simulate corrupted / stale persisted state from an older version!
      persistedState: { tab: 'nonexistent-tab', history: null, breakpoints: 123 },
    });

    assert.deepEqual(env.postedMessages[0], { type: 'ready' });
    assert.equal(env.byId.get('play-live-notice')?.hidden, true);
    assert.equal(env.byId.get('play-transparency')?.hidden, true);
    assert.equal(env.byId.get('play-error')?.hidden, true);

    env.sendMessage({
      type: 'result',
      state: {
        filePath: '/repo/calc.dart',
        grammarName: 'CalcGrammar',
        ruleName: 'start',
        mode: 'static',
        optimized: false,
        labeledOnly: true,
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
        valuePreview: '1+2',
        abortedByStepBudget: false,
        totalSteps: 5,
        optimized: false,
        labeledOnly: true,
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
        progressSvg: '<svg viewBox="0 0 560 180"></svg>',
        debugSteps: [],
        debugStepsTruncated: false,
        debugSpans: [],
      },
    });

    assert.ok(env.byId.get('play-summary')?.textContent.includes('Full Match'));
    assert.equal(env.byId.get('play-live-notice')?.hidden, true);
    assert.equal(env.byId.get('play-transparency')?.hidden, true);
    assert.equal(env.byId.get('play-error')?.hidden, true);

    // Typing input & clicking Run posts `{ type: 'run', ... }`
    env.byId.get('play-input')!.value = '99';
    env.byId.get('play-run')!.dispatch('click');
    const lastMsg = env.postedMessages[env.postedMessages.length - 1] as Record<
      string,
      unknown
    >;
    assert.equal(lastMsg.type, 'run');
    assert.equal(lastMsg.input, '99');
  });

  it('dist/webview/railroad.js defaults zoom to 100%, exposes only All productions + Pin + Export SVG', () => {
    const html = buildRailroadHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n2',
      scriptUri: 'https://vscode-webview.local/railroad.js',
    });
    assert.equal(html.includes('Optimizer'), false);
    assert.equal(html.includes('All productions'), true);
    assert.equal(html.includes('Export SVG'), true);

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
        allRules: false,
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
    assert.equal(env.byId.get('btn-zoom-reset')?.textContent, '100%');
    const renderedSvg = env.byId.get('canvas-railroad')?.children[0];
    assert.equal(renderedSvg?.style.width, '2000px');

    // Pin toggle updates aria-pressed and posts setPinned
    env.byId.get('btn-pin')!.dispatch('click');
    assert.equal(env.byId.get('btn-pin')?.getAttribute('aria-pressed'), 'true');
    assert.deepEqual(env.postedMessages[env.postedMessages.length - 1], {
      type: 'setPinned',
      pinned: true,
    });
  });

  it('dist/webview/dependencies.js defaults zoom to 100%, exposes Layout + Focus + Pin + Exports', () => {
    const html = buildDependenciesHtml({
      cspSource: 'https://vscode-webview.local',
      nonce: 'n3',
      scriptUri: 'https://vscode-webview.local/dependencies.js',
    });
    assert.equal(html.includes('Optimizer'), false);
    assert.equal(html.includes('Layout'), true);
    assert.equal(html.includes('Focus'), true);
    assert.equal(html.includes('Export SVG'), true);
    assert.equal(html.includes('Export DOT'), true);
    assert.equal(html.includes('Export Mermaid'), true);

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
    assert.equal(env.byId.get('btn-zoom-reset')?.textContent, '100%');
    const renderedSvg = env.byId.get('canvas-dependencies')?.children[0];
    assert.equal(renderedSvg?.style.width, '1800px');
    assert.ok(env.byId.get('dep-status')?.textContent.includes('3 productions'));
  });
});
