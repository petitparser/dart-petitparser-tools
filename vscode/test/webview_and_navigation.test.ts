import * as assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, it } from 'node:test';

import { buildCodeLensSpecs } from '../src/codeLensFormat';
import { findRuleAtPosition } from '../src/cursorMatch';
import {
  buildDartDebugLaunchConfiguration,
  clampMaxDebugSteps,
  DEFAULT_MAX_DEBUG_STEPS,
  formatDebugStepAnnotation,
  MAX_ALLOWED_DEBUG_STEPS,
} from '../src/debugLaunchConfig';
import {
  canConfigureFactoryForReason,
  evaluateLiveDartAccess,
  sanitizeLiveDartFactories,
} from '../src/liveDartPolicy';
import {
  InspectGrammarResult,
  looksLikePetitParserDart,
  PlaygroundDebugStepPayload,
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

describe('findRuleAtPosition cursor synchronization', () => {
  const sampleInspect: InspectGrammarResult = {
    libraryPath: '/repo/lib/calc.dart',
    contextRoot: '/repo',
    resolvedDependencies: [],
    standaloneParsers: [],
    grammars: [
      {
        name: 'CalcGrammar',
        filePath: '/repo/lib/calc.dart',
        isMixin: false,
        isAbstract: false,
        hasExternalMixin: false,
        declarationSpan: {
          filePath: '/repo/lib/calc.dart',
          offset: 0,
          length: 500,
          line: 1,
          column: 1,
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

  it('matches exact rule span and cursor inside rule body', () => {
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
    // Content coord under anchor was (100+200)=300; at 2x it is 600 -> scrollLeft = 600-200 = 400
    assert.equal(res.scrollLeft, 400);
    // Content coord under anchor was (50+100)=150; at 2x it is 300 -> scrollTop = 300-100 = 200
    assert.equal(res.scrollTop, 200);
  });
});

describe('Webview CSP, HTML escaping, and SVG theme bindings', () => {
  it('enforces strict nonce-based CSP with no unsafe-inline or unsafe-eval', () => {
    const csp = buildWebviewCsp('https://vscode-webview.local', 'abc123');
    assert.ok(csp.includes("default-src 'none'"));
    assert.ok(csp.includes("script-src 'nonce-abc123'"));
    assert.ok(csp.includes("style-src https://vscode-webview.local 'nonce-abc123'"));
    assert.ok(!csp.includes('unsafe-inline'));
    assert.ok(!csp.includes('unsafe-eval'));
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

  it('contains zero inline HTML style attributes in Visualizer and Playground templates', () => {
    const srcDir = path.resolve(__dirname, '..', 'src');
    for (const file of ['visualizerPanel.ts', 'playgroundPanel.ts']) {
      const source = fs.readFileSync(path.join(srcDir, file), 'utf8');
      assert.equal(
        /\sstyle="[^"]*"/.test(source),
        false,
        `Found CSP-blocked inline style="..." attribute in ${file}`,
      );
    }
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

  it('routes non-terminal boxes and Dependency Graph nodes to jumpToRule even when data-origin-id is present', () => {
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

  it('routes terminal boxes inside All-Rules sections to jumpToSpan', () => {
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

describe('CodeLens formatting with incoming and outgoing references', () => {
  const dummySpan = { filePath: '/repo/calc.dart', offset: 10, length: 4 };

  it('includes incoming/outgoing reference counts and status badges for productions', () => {
    const specs = buildCodeLensSpecs('/repo/calc.dart', {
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
    const titles = specs.map((s) => s.title);
    assert.ok(titles.includes('$(sparkle) Sample'));
    assert.ok(titles.includes('$(debug-alt) Debug'));
    assert.ok(titles.includes('1 in · 0 out'));
    assert.ok(titles.includes('1 warning'));
    const refLens = specs.find((s) => s.title === '1 in · 0 out');
    assert.ok(refLens?.tooltip?.includes('2 call sites'));

    const classSpecs = buildCodeLensSpecs('/repo/calc.dart', {
      kind: 'grammarClass',
      grammarName: 'CalcGrammar',
      span: dummySpan,
    });
    assert.ok(
      classSpecs.some(
        (s) =>
          s.title === '$(debug-alt) Debug in Dart' &&
          s.command === 'petitparser.debugInDart',
      ),
    );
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
    assert.ok(
      standaloneSpecs.some(
        (s) =>
          s.title === '$(debug-alt) Debug in Dart' &&
          s.command === 'petitparser.debugInDart',
      ),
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
    assert.ok(specs[0].tooltip?.includes('3 ref1..ref9 call sites'));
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
  const sampleSteps: PlaygroundDebugStepPayload[] = [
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

  it('locates farthest failure, worst backtrack cliff, rule breakpoints, trace IDs, and progress scrub positions', () => {
    assert.equal(findFarthestFailureStepIndex(sampleSteps, null), 4);
    assert.equal(findFarthestFailureStepIndex([], null), null);

    // Worst backtrack cliff: step 4 (branchA exit @ 5) -> step 5 (branchB enter @ 0), drop = 5!
    const cliff = findWorstBacktrackCliff(sampleSteps);
    assert.ok(cliff);
    assert.equal(cliff.index, 5);
    assert.equal(cliff.fromPosition, 5);
    assert.equal(cliff.toPosition, 0);
    assert.equal(cliff.drop, 5);

    // Break on rule `word`: enters at index 2 and index 6
    const bps = new Set(['word']);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, null, bps, 'forward'), 2);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 2, bps, 'forward'), 6);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 6, bps, 'forward'), null);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 9, bps, 'backward'), 6);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 6, bps, 'backward'), 2);
    assert.equal(findNextBreakpointStepIndex(sampleSteps, 2, bps, 'backward'), null);

    // Trace ID lookup prefers exit step
    assert.equal(findStepIndexForTraceId(sampleSteps, 3), 3);
    assert.equal(findStepIndexForTraceId(sampleSteps, 999), null);

    // Progress SVG scrub math + binary search
    assert.equal(mapProgressXToStep(44, 44, 500, 10), 0);
    assert.equal(mapProgressXToStep(294, 44, 500, 10), 5);
    assert.equal(mapProgressXToStep(999, 44, 500, 10), 10);
    assert.equal(findNearestStepIndexForProgressStep(sampleSteps, 6), 5);
    assert.equal(findNearestStepIndexForProgressStep([], 3), null);
  });

  it('builds lossless synchronized input segments layering heatmap, matched/failed range, and cursor', () => {
    const input = 'hello?';
    const heatmap = [{ start: 0, end: 5, intensity: 3, redundantVisits: 2 }];

    // Exit success of word [0..5]: matched range + heatmap + cursor at offset 5
    const okView = buildSynchronizedInputSegments(input, heatmap, sampleSteps[3]);
    assert.equal(okView.segments.map((s) => s.text).join(''), input);
    assert.equal(okView.cursorOffset, 5);
    assert.equal(okView.cursorAtEnd, false);
    assert.equal(okView.segments[0].heatLevel, 3);
    assert.equal(okView.segments[0].rangeKind, 'matched');
    assert.equal(okView.segments[1].cursorBefore, true);
    assert.equal(okView.segments[1].text, '?');

    // Exit success of start [0..6]: cursor at EOF
    const eofView = buildSynchronizedInputSegments(input, heatmap, sampleSteps[9]);
    assert.equal(eofView.segments.map((s) => s.text).join(''), input);
    assert.equal(eofView.cursorAtEnd, true);

    // Empty input edge case
    const emptyView = buildSynchronizedInputSegments('', [], sampleSteps[0]);
    assert.deepEqual(emptyView.segments, []);
    assert.equal(emptyView.cursorAtEnd, true);

    // Multiline line:column helper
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
