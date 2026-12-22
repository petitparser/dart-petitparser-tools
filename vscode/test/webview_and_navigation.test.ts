import * as assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, it } from 'node:test';

import { buildCodeLensSpecs } from '../src/codeLensFormat';
import { findRuleAtPosition } from '../src/cursorMatch';
import {
  canConfigureFactoryForReason,
  evaluateLiveDartAccess,
  sanitizeLiveDartFactories,
} from '../src/liveDartPolicy';
import { InspectGrammarResult, looksLikePetitParserDart } from '../src/types';
import {
  clampScale,
  computeAnchoredZoom,
  computeHeatmapLevel,
  resolveSvgClickAction,
  sanitizeSvgStyleText,
  shouldStartDrag,
} from '../src/webview/canvasController';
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
    assert.ok(titles.includes('1 in · 0 out'));
    assert.ok(titles.includes('1 warning'));
    const refLens = specs.find((s) => s.title === '1 in · 0 out');
    assert.ok(refLens?.tooltip?.includes('2 call sites'));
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
