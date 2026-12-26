import * as assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, it } from 'node:test';
import { pathToFileURL } from 'node:url';

import { JsonRpcProcessClient } from '../src/rpcTransport';
import {
  buildServerLaunchSpec,
  checkMinimumDartSdk,
  DartSdkVersionError,
  findExistingPackageConfigForPackage,
  resolveDartSdk,
  resolveServerLocation,
} from '../src/sdkResolver';
import {
  CleanupDebugHarnessResult,
  CodeLensResult,
  DependencyGraphResult,
  DiscoverParsersResult,
  EXPECTED_IDE_PROTOCOL_VERSION,
  InspectGrammarResult,
  LiveEligibilityResult,
  PingResult,
  PrepareDebugHarnessResult,
  RailroadSvgResult,
  RuleSetsResult,
  RunResult,
} from '../src/types';

function assertPayloadContract(
  label: string,
  payload: object,
  requiredKeys: readonly string[],
  optionalKeys: readonly string[] = [],
): void {
  const keys = Object.keys(payload);
  const allowed = new Set([...requiredKeys, ...optionalKeys]);
  for (const key of requiredKeys) {
    assert.ok(
      key in payload,
      `[${label}] Missing required key "${key}" (got: ${keys.join(', ')})`,
    );
  }
  for (const key of keys) {
    assert.ok(
      allowed.has(key),
      `[${label}] Unexpected undocumented key "${key}" — update vscode/src/types.ts and contract test`,
    );
  }
}

const REPO_ROOT = path.resolve(__dirname, '..', '..');
const VSCODE_DIR = path.resolve(REPO_ROOT, 'vscode');

describe('Live integration with petitparser_ide_server and cached kernel snapshot', () => {
  it('compiles cached .dill snapshot, prunes stale snapshots, and runs full RPC + worker isolate flow', async () => {
    const dartSdk = await resolveDartSdk({});
    assert.ok(dartSdk.version, 'Expected Dart SDK version to be detected');

    const location = resolveServerLocation({
      extensionPath: VSCODE_DIR,
      workspaceFolders: [REPO_ROOT],
    });
    assert.equal(location.kind, 'package');
    assert.equal(location.packageDir, REPO_ROOT);

    const globalStorageDir = fs.mkdtempSync(
      path.join(os.tmpdir(), 'pp-vscode-storage-'),
    );
    const staleDir = path.join(globalStorageDir, 'snapshots', 'v0.0.1-stale');
    fs.mkdirSync(staleDir, { recursive: true });
    fs.writeFileSync(path.join(staleDir, 'old.dill'), 'stale');

    const sampleFile = path.join(REPO_ROOT, 'lib', 'petitparser_tools.dart');
    // Create a clean virtual overlay Dart grammar file inside the root package
    // directory so package:petitparser resolves cleanly!
    const virtualGrammarPath = path.join(
      REPO_ROOT,
      'lib',
      'src',
      'server',
      '_vscode_test_virtual_grammar.dart',
    );

    const grammarSource = `
// Unicode overlay test: café 🚀 日本語
import 'package:petitparser/petitparser.dart';

class CalcGrammar extends GrammarDefinition<Object?> {
  @override
  Parser start() => ref0(expr).end();

  Parser expr() => ref0(number) & (char('+') & ref0(number)).star();

  Parser number() => digit().plus().flatten().where((s) => s.length < 10);

  Parser<T> spaced<T>(Parser<T> p) => p.trim();
}

final Parser<String> standaloneWord = letter().plus().flatten();

class Holder {
  static final Parser<String> memberWord = digit().plus().flatten();
}
`;

    let client: JsonRpcProcessClient | null = null;
    try {
      // 0. Non-compiling check (used by MCP provider listing) skips compilation when cold.
      const coldNoCompile = await buildServerLaunchSpec({
        binaryName: 'petitparser_ide_server',
        extraArgs: ['--framing=lsp', '--idle-timeout=60'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0',
        globalStorageDir,
        useCachedSnapshot: true,
        allowCompile: false,
      });
      assert.equal(coldNoCompile.usedSnapshot, false);

      // 1. Concurrent first calls deduplicate compilation, report progress once, and prune stale cache directory.
      const compileProgress: string[] = [];
      const [spec1, spec1Concurrent] = await Promise.all([
        buildServerLaunchSpec({
          binaryName: 'petitparser_ide_server',
          extraArgs: ['--framing=lsp', '--idle-timeout=60'],
          dartSdk,
          serverLocation: location,
          extensionVersion: '0.1.0',
          globalStorageDir,
          useCachedSnapshot: true,
          onProgress: (m) => compileProgress.push(m),
        }),
        buildServerLaunchSpec({
          binaryName: 'petitparser_ide_server',
          extraArgs: ['--framing=lsp', '--idle-timeout=60'],
          dartSdk,
          serverLocation: location,
          extensionVersion: '0.1.0',
          globalStorageDir,
          useCachedSnapshot: true,
        }),
      ]);
      assert.equal(spec1.usedSnapshot, true);
      assert.equal(spec1Concurrent.usedSnapshot, true);
      assert.equal(spec1Concurrent.snapshotPath, spec1.snapshotPath);
      assert.ok(spec1.snapshotPath && fs.existsSync(spec1.snapshotPath));
      assert.ok(
        compileProgress.some((m) => m.includes('Compiling')),
        `Expected cold snapshot compile to report progress, got: ${compileProgress.join(', ')}`,
      );
      assert.equal(fs.existsSync(staleDir), false, 'Stale snapshot should be pruned');

      // 2. Subsequent call hits cache directly even with allowCompile: false and emits no progress.
      const warmProgress: string[] = [];
      const spec2 = await buildServerLaunchSpec({
        binaryName: 'petitparser_ide_server',
        extraArgs: ['--framing=lsp', '--idle-timeout=60'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0',
        globalStorageDir,
        useCachedSnapshot: true,
        allowCompile: false,
        onProgress: (m) => warmProgress.push(m),
      });
      assert.equal(spec2.usedSnapshot, true);
      assert.deepEqual(warmProgress, []);
      assert.equal(spec2.snapshotPath, spec1.snapshotPath);
      assert.ok(spec2.description.startsWith('cached snapshot'));

      // 3. Spawn real server from compiled .dill snapshot and test all endpoints!
      const stderrChunks: string[] = [];
      let exitInfo: { code: number | null; signal: NodeJS.Signals | null } | null = null;
      client = new JsonRpcProcessClient({
        command: spec1.command,
        args: spec1.args,
        cwd: spec1.cwd,
        onStderr: (c) => stderrChunks.push(c),
      });
      client.on('exit', (code: number | null, signal: NodeJS.Signals | null) => {
        exitInfo = { code, signal };
      });

      const ping = await client.sendRequest<PingResult>('petitparser/ping');
      assert.equal(ping.ok, true);
      assert.equal(ping.protocolVersion, EXPECTED_IDE_PROTOCOL_VERSION);
      assert.ok(ping.capabilities?.includes('run'));
      assert.ok(!ping.capabilities?.includes('generateSamples'));
      assert.ok(!ping.capabilities?.includes('emitSampleTest'));
      assert.ok(!ping.capabilities?.includes('optimizerDiff'));
      assert.ok(ping.capabilities?.includes('checkLiveEligibility'));
      assert.ok(ping.capabilities?.includes('liveMode'));
      assert.ok(ping.capabilities?.includes('timeTravelDebugger'));
      assert.ok(ping.capabilities?.includes('prepareDebugHarness'));
      assert.ok(ping.capabilities?.includes('importGrammar'));
      assertPayloadContract('ping', ping, ['ok', 'protocolVersion', 'capabilities']);

      const importRes = await client.sendRequest<Record<string, unknown>>(
        'petitparser/importGrammar',
        {
          sources: [
            {
              content: 'grammar Contract;\nroot : \'ok\' EOF ;\n',
              name: 'Contract',
            },
          ],
          includeModelJson: true,
        },
      );
      assert.equal(importRes.ok, true);
      assert.equal(importRes.format, 'antlr');
      assert.equal(importRes.grammarName, 'Contract');
      assertPayloadContract('importGrammar', importRes, [
        'ok',
        'format',
        'grammarName',
        'className',
        'startRule',
        'ruleCount',
        'resolvedFiles',
        'diagnostics',
        'dartCode',
        'modelJson',
      ]);

      const stateRes = await client.sendRequest<{
        ok: boolean;
        activeViews: number;
        hasActiveEditor: boolean;
      }>('petitparser/setActiveClientState', {
        activeViews: 1,
        hasActiveEditor: true,
      });
      assert.equal(stateRes.ok, true);
      assert.equal(stateRes.activeViews, 1);
      assert.equal(stateRes.hasActiveEditor, true);

      // Push multibyte UTF-8 overlay (verifies Content-Length UTF-8 byte framing!)
      await client.sendRequest('petitparser/setOverlay', {
        filePath: virtualGrammarPath,
        content: grammarSource,
      });

      // CodeLens
      const lenses = await client.sendRequest<CodeLensResult>(
        'petitparser/codeLens',
        { filePath: virtualGrammarPath },
      );
      assert.ok(lenses.lenses.some((l) => l.kind === 'grammarClass' && l.grammarName === 'CalcGrammar'));
      const exprLens = lenses.lenses.find((l) => l.kind === 'parser' && l.ruleName === 'expr');
      assert.ok(exprLens);
      assert.equal(exprLens.incomingCount, 1);
      assert.equal(exprLens.outgoingCount, 1);
      assert.equal(exprLens.callSiteCount, 1);
      const numberLens = lenses.lenses.find((l) => l.kind === 'parser' && l.ruleName === 'number');
      assert.ok(numberLens);
      assert.equal(numberLens.incomingCount, 1);
      assert.equal(numberLens.outgoingCount, 0);
      assert.equal(numberLens.callSiteCount, 2);
      const paramLens = lenses.lenses.find((l) => l.kind === 'parametrizedParser' && l.ruleName === 'spaced' && l.parameterCount === 1);
      assert.ok(paramLens);
      assert.equal(paramLens.incomingCount, 0);
      assert.ok(lenses.lenses.some((l) => l.kind === 'standalone' && l.parserName === 'standaloneWord'));
      assert.ok(lenses.lenses.some((l) => l.kind === 'standalone' && l.parserName === 'Holder.memberWord'));

      // InspectGrammar
      const inspect = await client.sendRequest<InspectGrammarResult>(
        'petitparser/inspectGrammar',
        { filePath: virtualGrammarPath },
      );
      assert.equal(inspect.grammars.length, 1);
      assert.equal(inspect.grammars[0].name, 'CalcGrammar');
      assert.equal(inspect.standaloneParsers.length, 2);

      // RuleSets: normal rule + parametrized parser structured error
      const exprSets = await client.sendRequest<RuleSetsResult>(
        'petitparser/ruleSets',
        { filePath: virtualGrammarPath, ruleName: 'expr' },
      );
      assert.equal(exprSets.ok, true);
      if (exprSets.ok) {
        assert.equal(exprSets.returnType, 'Parser<dynamic>');
        assert.equal(exprSets.isNullable, false);
        assert.ok(exprSets.firstSet.length > 0);
        assert.ok(exprSets.callees.includes('number'));
      }

      const paramSets = await client.sendRequest<RuleSetsResult>(
        'petitparser/ruleSets',
        { filePath: virtualGrammarPath, ruleName: 'spaced' },
      );
      assert.equal(paramSets.ok, false);
      if (!paramSets.ok) {
        assert.equal(paramSets.errorKind, 'parametrized_parser');
        assert.equal(paramSets.parameterCount, 1);
      }

      // DiscoverParsers
      const discovered = await client.sendRequest<DiscoverParsersResult>(
        'petitparser/discoverParsers',
        { filePath: virtualGrammarPath },
      );
      assert.ok(discovered.summary.parserCount >= 2);
      assert.ok(discovered.recommendations.length > 0);

      // Railroad SVG
      const rr = await client.sendRequest<RailroadSvgResult>(
        'petitparser/railroadSvg',
        { filePath: virtualGrammarPath, ruleName: 'expr' },
      );
      assert.ok(rr.svg.includes('<svg'));
      assert.ok(rr.svg.includes('data-rule="number"'));

      // Dependency Graph SVG + DOT + Mermaid
      const dg = await client.sendRequest<DependencyGraphResult>(
        'petitparser/dependencyGraph',
        { filePath: virtualGrammarPath, format: 'all' },
      );
      assert.ok(dg.svg?.includes('<svg'));
      assert.ok(dg.dot?.includes('digraph'));
      assert.ok(dg.mermaid?.includes('flowchart'));

      // Static Mode Run (runs inside worker Isolate from .dill snapshot!)
      const pgOk = await client.sendRequest<RunResult>(
        'petitparser/run',
        { filePath: virtualGrammarPath, input: '12+345', ruleName: 'start' },
      );
      assert.equal(pgOk.isSuccess, true);
      assert.equal(pgOk.isFullMatch, true);
      assert.ok(pgOk.valueTree, 'Static mode must emit structured valueTree');
      assert.ok(pgOk.valueType, 'Static mode must emit valueType');
      assert.ok(pgOk.skippedActionKinds.includes('.where'));
      assert.ok(pgOk.staticLimitations?.some((l) => l.kind === '.where'));
      assert.ok(pgOk.progressSvg.includes('<svg'));
      assert.ok(pgOk.trace.length > 0);
      assert.ok(pgOk.profile.length > 0);

      // Failure diagnosis on invalid input
      const pgFail = await client.sendRequest<RunResult>(
        'petitparser/run',
        { filePath: virtualGrammarPath, input: '12+abc', ruleName: 'start' },
      );
      assert.equal(pgFail.isSuccess, false);
      assert.equal(pgFail.isFullMatch, false);
      assert.ok(pgFail.diagnose.length > 0);

      // Partial match detection on non-end rule
      const pgPartial = await client.sendRequest<RunResult>(
        'petitparser/run',
        { filePath: virtualGrammarPath, input: '12+34 trailing', ruleName: 'expr' },
      );
      assert.equal(pgPartial.isSuccess, true);
      assert.equal(pgPartial.isFullMatch, false);
      assert.equal(pgPartial.trailingLength, ' trailing'.length);

      // Strict Dart <-> TypeScript payload contract verification
      assertPayloadContract('codeLens', lenses, ['filePath', 'lenses']);
      const grammarLens = lenses.lenses.find(
        (l) => l.kind === 'grammarClass' && l.grammarName === 'CalcGrammar',
      )!;
      assertPayloadContract('codeLens.grammarClass', grammarLens, [
        'kind',
        'grammarName',
        'span',
        'ruleCount',
        'hasExternalMixin',
      ]);
      assertPayloadContract(
        'codeLens.parser',
        exprLens,
        [
          'kind',
          'grammarName',
          'ruleName',
          'span',
          'isNullable',
          'isCyclic',
          'isLeftRecursive',
          'warningCount',
          'incomingCount',
          'outgoingCount',
          'callSiteCount',
        ],
      );
      assertPayloadContract('codeLens.parametrizedParser', paramLens, [
        'kind',
        'grammarName',
        'ruleName',
        'parameterCount',
        'incomingCount',
        'callSiteCount',
        'span',
      ]);
      const standaloneLens = lenses.lenses.find(
        (l) => l.kind === 'standalone' && l.parserName === 'standaloneWord',
      )!;
      assertPayloadContract('codeLens.standalone', standaloneLens, [
        'kind',
        'parserName',
        'standaloneKind',
        'span',
      ]);
      assertPayloadContract('inspectGrammar', inspect, [
        'libraryPath',
        'contextRoot',
        'resolvedDependencies',
        'grammars',
        'standaloneParsers',
      ]);
      assertPayloadContract(
        'ruleSets.found',
        exprSets,
        [
          'ok',
          'grammarName',
          'ruleName',
          'displayName',
          'isNullable',
          'isReachableFromStart',
          'isCyclic',
          'isLeftRecursive',
          'leftRecursionCycle',
          'hasOpaque',
          'callees',
          'callers',
          'callSites',
          'firstSet',
          'followSet',
        ],
        ['definitionSpan', 'returnType'],
      );
      assertPayloadContract(
        'ruleSets.parametrizedError',
        paramSets,
        [
          'ok',
          'errorKind',
          'message',
          'grammarName',
          'ruleName',
          'parameterCount',
          'callSiteCount',
          'callSites',
        ],
        ['requestedName', 'availableRules'],
      );
      assertPayloadContract('discoverParsers', discovered, [
        'summary',
        'parsers',
        'dependencies',
        'clusters',
        'stronglyConnectedComponents',
        'topologicalOrder',
        'recommendations',
      ]);
      assertPayloadContract(
        'railroadSvg',
        rr,
        ['targetKind', 'svg', 'width', 'height', 'originSpans'],
        ['targetName', 'grammarName', 'ruleName', 'allRules'],
      );
      assertPayloadContract(
        'dependencyGraph',
        dg,
        [
          'grammarName',
          'layout',
          'nodeCount',
          'edgeCount',
          'stronglyConnectedComponents',
          'nodes',
          'edges',
        ],
        ['focusRule', 'maxHops', 'svg', 'width', 'height', 'originSpans', 'dot', 'mermaid'],
      );
      assertPayloadContract(
        'runPlay',
        pgOk,
        [
          'mode',
          'targetLabel',
          'inputLength',
          'isSuccess',
          'isFullMatch',
          'matchedPosition',
          'trailingLength',
          'abortedByStepBudget',
          'totalSteps',
          'optimized',
          'labeledOnly',
          'hasLabeledParsers',
          'hasOpaque',
          'skippedActionKinds',
          'fatalErrors',
          'trace',
          'traceTruncated',
          'diagnose',
          'profile',
          'backtrackHotspots',
          'heatmap',
          'progress',
          'progressSvg',
          'debugSteps',
          'debugLabels',
          'debugStepsTruncated',
          'debugSpans',
        ],
        [
          'valuePreview',
          'valueType',
          'valueTree',
          'runtimeError',
          'failureMessage',
          'failurePosition',
          'failureLine',
          'failureColumn',
          'durationMicros',
          'farthestFailurePosition',
          'staticLimitations',
          'warmRunnerReused',
          'hasUnsavedChanges',
          'unsavedFiles',
          'printedLines',
          'liveReflection',
        ],
      );
      assert.equal(pgOk.mode, 'static');
      assert.equal(pgOk.hasLabeledParsers, true);
      assert.ok(pgOk.debugSteps.length > 0);
      assert.ok(pgOk.debugLabels.length > 0);
      assert.ok(pgOk.debugSpans.length > 0);
      assert.equal(pgOk.debugStepsTruncated, false);
      assertPayloadContract(
        'run.debugStep',
        pgOk.debugSteps[0],
        [
          'index',
          'step',
          'phase',
          'labelId',
          'isRule',
          'startPosition',
          'endPosition',
          'position',
          'outcome',
          'visitCount',
        ],
        [
          'traceId',
          'ruleNameId',
          'parentIndex',
          'durationMicros',
          'valuePreview',
          'failureMessage',
          'spanId',
        ],
      );

      // Remove overlay cleanly
      await client.sendRequest('petitparser/removeOverlay', {
        filePath: virtualGrammarPath,
      });

      // Live Mode end-to-end against a real on-disk Dart package!
      const livePkgDir = createTempLivePackage();
      const liveGrammarFile = path.join(livePkgDir, 'lib', 'live_calc.dart');
      try {
        const elig = await client.sendRequest<LiveEligibilityResult>(
          'petitparser/checkLiveEligibility',
          { filePath: liveGrammarFile, grammarName: 'LiveCalcGrammar' },
        );
        assertPayloadContract(
          'checkLiveEligibility',
          elig,
          [
            'eligible',
            'targetKind',
            'targetLabel',
            'libraryImportUri',
            'factoryKey',
            'suggestedFactories',
            'hasUnsavedChanges',
            'unsavedFiles',
            'watchedFiles',
            'hasFlutterImport',
          ],
          ['reasonKind', 'message', 'factoryExpression', 'packageConfigPath'],
        );
        assert.equal(elig.eligible, true);
        assert.equal(elig.hasFlutterImport, false);
        assert.ok(Array.isArray(elig.watchedFiles) && elig.watchedFiles.length > 0);

        // Private class rejected statically
        const privElig = await client.sendRequest<LiveEligibilityResult>(
          'petitparser/checkLiveEligibility',
          { filePath: liveGrammarFile, grammarName: '_PrivateLiveGrammar' },
        );
        assert.equal(privElig.eligible, false);
        assert.equal(privElig.reasonKind, 'private_class');

        // Security gate: mode: 'live' without allowLive: true MUST fail!
        await assert.rejects(
          client.sendRequest('petitparser/run', {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            mode: 'live',
          }),
        );

        // First Live run (cold boot) enforces real .where() and constructs real AST!
        const liveCold = await client.sendRequest<RunResult>(
          'petitparser/run',
          {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            mode: 'live',
            allowLive: true,
          },
        );
        assertPayloadContract(
          'runPlay.live',
          liveCold,
          [
            'mode',
            'targetLabel',
            'inputLength',
            'isSuccess',
            'isFullMatch',
            'matchedPosition',
            'trailingLength',
            'abortedByStepBudget',
            'totalSteps',
            'optimized',
            'labeledOnly',
            'hasLabeledParsers',
            'hasOpaque',
            'skippedActionKinds',
            'fatalErrors',
            'trace',
            'traceTruncated',
            'diagnose',
            'profile',
            'backtrackHotspots',
            'heatmap',
            'progress',
            'progressSvg',
            'debugSteps',
            'debugLabels',
            'debugStepsTruncated',
            'debugSpans',
            'warmRunnerReused',
            'hasUnsavedChanges',
            'unsavedFiles',
            'printedLines',
            'liveReflection',
          ],
          [
            'valuePreview',
            'valueType',
            'valueTree',
            'runtimeError',
            'failureMessage',
            'failurePosition',
            'failureLine',
            'failureColumn',
            'durationMicros',
            'farthestFailurePosition',
          ],
        );
        assert.equal(liveCold.mode, 'live');
        assert.equal(liveCold.hasLabeledParsers, true);
        assert.equal(liveCold.labeledOnly, false);
        assert.equal(liveCold.warmRunnerReused, false);
        assert.equal(liveCold.isSuccess, true);
        assert.equal(liveCold.valueType, 'EvenSum');
        assert.equal(liveCold.valuePreview, 'EvenSum(6)');
        assert.ok(liveCold.valueTree);
        assertPayloadContract(
          'runPlay.live.valueTree',
          liveCold.valueTree,
          ['type', 'summary'],
          ['key', 'children'],
        );
        assert.ok(liveCold.liveReflection);
        assertPayloadContract(
          'runPlay.live.liveReflection',
          liveCold.liveReflection,
          [
            'nodeCount',
            'isRootNullable',
            'cycleCount',
            'firstSet',
            'followSet',
            'linterIssues',
          ],
        );
        assert.ok(liveCold.liveReflection.nodeCount > 0);
        // Verify nested typed rule labels are preserved in live profile/trace!
        const liveProfileRules = new Set(
          liveCold.profile.map((p) => p.ruleName).filter(Boolean),
        );
        assert.ok(liveProfileRules.has('start'));
        assert.ok(liveProfileRules.has('expr'));
        assert.ok(liveProfileRules.has('even'));

        // Second Live run reuses warm runner and enforces real .where() rejection on odd number!
        const liveWarm = await client.sendRequest<RunResult>(
          'petitparser/run',
          {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '3',
            mode: 'live',
            allowLive: true,
          },
        );
        assert.equal(liveWarm.warmRunnerReused, true);
        assert.equal(liveWarm.isSuccess, false);
        assert.ok(liveWarm.failureMessage?.includes('even required'));

        // Custom factory setting works on non-zero-arg grammar!
        const factoryLive = await client.sendRequest<RunResult>(
          'petitparser/run',
          {
            filePath: liveGrammarFile,
            grammarName: 'PrefixedGrammar',
            input: 'OK:42',
            mode: 'live',
            allowLive: true,
            factories: { PrefixedGrammar: "PrefixedGrammar('OK:')" },
          },
        );
        assert.equal(factoryLive.isSuccess, true);
        assert.equal(factoryLive.valuePreview, 'OK:42');
        assert.ok(factoryLive.debugSteps.length > 0);
        assert.ok(factoryLive.debugLabels.length > 0);
        assert.ok(factoryLive.debugSpans.length > 0);

        // Level 2 Debug in Dart harness: gate, generate, execute, and cleanup!
        await assert.rejects(
          client.sendRequest('petitparser/prepareDebugHarness', {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            allowLive: false,
          }),
        );
        const debugPrepared = await client.sendRequest<PrepareDebugHarnessResult>(
          'petitparser/prepareDebugHarness',
          {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            allowLive: true,
          },
        );
        assertPayloadContract(
          'prepareDebugHarness',
          debugPrepared,
          [
            'eligible',
            'targetLabel',
            'hasUnsavedChanges',
            'unsavedFiles',
            'eligibility',
          ],
          ['scriptPath', 'workingDirectory', 'packageConfigPath', 'libraryPath'],
        );
        assert.equal(debugPrepared.eligible, true);
        assert.ok(debugPrepared.scriptPath && fs.existsSync(debugPrepared.scriptPath));
        const cleaned = await client.sendRequest<CleanupDebugHarnessResult>(
          'petitparser/cleanupDebugHarness',
          { scriptPath: debugPrepared.scriptPath },
        );
        assert.equal(cleaned.ok, true);
        assert.equal(cleaned.removed, 1);
        assert.equal(fs.existsSync(debugPrepared.scriptPath), false);

        const disposedRunners = await client.sendRequest<{ ok: boolean }>(
          'petitparser/disposeLiveRunners',
        );
        assert.equal(disposedRunners.ok, true);
      } finally {
        fs.rmSync(livePkgDir, { recursive: true, force: true });
      }

      // Clean graceful shutdown via JSON-RPC `shutdown` (exits 0 without SIGTERM)
      await client.shutdown();
      assert.deepEqual(exitInfo, { code: 0, signal: null });
      assert.equal(stderrChunks.join(''), '');
      void sampleFile;
    } finally {
      client?.kill();
      fs.rmSync(globalStorageDir, { recursive: true, force: true });
    }
  });

  it('launches petitparser_mcp_server and responds to MCP initialize handshake', async () => {
    const dartSdk = await resolveDartSdk({});
    const location = resolveServerLocation({
      extensionPath: VSCODE_DIR,
      workspaceFolders: [REPO_ROOT],
    });
    const globalStorageDir = fs.mkdtempSync(
      path.join(os.tmpdir(), 'pp-vscode-mcp-'),
    );

    try {
      const spec = await buildServerLaunchSpec({
        binaryName: 'petitparser_mcp_server',
        extraArgs: ['--idle-timeout=0'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0',
        globalStorageDir,
        useCachedSnapshot: true,
      });
      assert.equal(spec.usedSnapshot, true);

      const proc = spawn(spec.command, spec.args, {
        cwd: spec.cwd,
        stdio: ['pipe', 'pipe', 'pipe'],
      });

      const { initResp, toolsResp } = await new Promise<{
        initResp: Record<string, unknown>;
        toolsResp: Record<string, unknown>;
      }>((resolve, reject) => {
        let buf = '';
        let initResult: Record<string, unknown> | null = null;
        const timer = setTimeout(() => {
          proc.kill();
          reject(new Error('MCP initialize / tools/list timed out'));
        }, 15000);

        proc.stdout.on('data', (chunk: Buffer) => {
          buf += chunk.toString('utf8');
          let nl = buf.indexOf('\n');
          while (nl !== -1) {
            const line = buf.slice(0, nl).trim();
            buf = buf.slice(nl + 1);
            if (line) {
              try {
                const msg = JSON.parse(line) as Record<string, unknown>;
                if (msg.id === 1 && !initResult) {
                  initResult = msg;
                  const initializedNote = JSON.stringify({
                    jsonrpc: '2.0',
                    method: 'notifications/initialized',
                  });
                  const listToolsReq = JSON.stringify({
                    jsonrpc: '2.0',
                    id: 2,
                    method: 'tools/list',
                    params: {},
                  });
                  proc.stdin.write(`${initializedNote}\n${listToolsReq}\n`, 'utf8');
                } else if (msg.id === 2 && initResult) {
                  clearTimeout(timer);
                  resolve({ initResp: initResult, toolsResp: msg });
                  return;
                }
              } catch (err) {
                clearTimeout(timer);
                reject(err);
                return;
              }
            }
            nl = buf.indexOf('\n');
          }
        });
        proc.on('error', (err) => {
          clearTimeout(timer);
          reject(err);
        });

        const initReq = JSON.stringify({
          jsonrpc: '2.0',
          id: 1,
          method: 'initialize',
          params: {
            protocolVersion: '2024-11-05',
            capabilities: {},
            clientInfo: { name: 'vscode-test', version: '0.1.0' },
          },
        });
        proc.stdin.write(`${initReq}\n`, 'utf8');
      });

      proc.kill();
      assert.equal(initResp.id, 1);
      assert.ok(initResp.result && typeof initResp.result === 'object');
      const serverInfo = (initResp.result as Record<string, unknown>)
        .serverInfo as Record<string, unknown>;
      assert.equal(serverInfo.name, 'petitparser-tools');

      const toolsList = (
        (toolsResp.result as Record<string, unknown>).tools as Array<{
          name: string;
        }>
      ).map((t) => t.name);
      for (const expectedTool of [
        'petitparser_discover_parsers',
        'petitparser_inspect_grammar',
        'petitparser_rule_sets',
        'petitparser_dependency_graph',
        'petitparser_run',
      ]) {
        assert.ok(
          toolsList.includes(expectedTool),
          `Missing expected MCP tool "${expectedTool}" (got: ${toolsList.join(', ')})`,
        );
      }
      assert.equal(toolsList.includes('petitparser_optimizer_diff'), false);
      assert.equal(toolsList.includes('petitparser_generate_samples'), false);

      // Verify --allow-live CLI gating on petitparser_mcp_server end-to-end!
      const livePkgDir = createTempLivePackage();
      const liveGrammarFile = path.join(livePkgDir, 'lib', 'live_calc.dart');
      try {
        // Without --allow-live: mode='live' MUST return isError: true.
        const blockedCall = await invokeMcpToolOverStdio(
          spec.command,
          spec.args,
          spec.cwd,
          'petitparser_run',
          {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            mode: 'live',
          },
        );
        assert.equal(blockedCall.isError, true);
        assert.ok(blockedCall.text.includes('--allow-live'));

        // With --allow-live: mode='live' executes real Dart AST!
        const liveSpec = await buildServerLaunchSpec({
          binaryName: 'petitparser_mcp_server',
          extraArgs: ['--idle-timeout=0', '--allow-live'],
          dartSdk,
          serverLocation: location,
          extensionVersion: '0.1.0',
          globalStorageDir,
          useCachedSnapshot: true,
        });
        const allowedCall = await invokeMcpToolOverStdio(
          liveSpec.command,
          liveSpec.args,
          liveSpec.cwd,
          'petitparser_run',
          {
            filePath: liveGrammarFile,
            grammarName: 'LiveCalcGrammar',
            input: '2+4',
            mode: 'live',
          },
        );
        assert.notEqual(allowedCall.isError, true);
        const parsed = JSON.parse(allowedCall.text) as RunResult;
        assert.equal(parsed.mode, 'live');
        assert.equal(parsed.isSuccess, true);
        assert.equal(parsed.valueType, 'EvenSum');
        assert.equal(parsed.valuePreview, 'EvenSum(6)');
      } finally {
        fs.rmSync(livePkgDir, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(globalStorageDir, { recursive: true, force: true });
    }
  });

  it('universal VSIX bundled server works from strictly read-only extensionPath with spaces (snapshot, dart run, MCP, pruning, and error handling)', async () => {
    const vscodeDir = path.join(REPO_ROOT, 'vscode');
    execFileSync(process.execPath, [path.join(vscodeDir, 'scripts', 'bundle-server.mjs')], {
      cwd: vscodeDir,
      stdio: 'pipe',
    });

    const baseTmp = fs.mkdtempSync(
      path.join(os.tmpdir(), 'pp isolated vsix '),
    );
    const isolatedExtDir = path.join(baseTmp, 'ext dir');
    const isolatedStorageDir = path.join(baseTmp, 'storage dir');
    fs.mkdirSync(isolatedExtDir, { recursive: true });
    fs.mkdirSync(isolatedStorageDir, { recursive: true });

    const chmodRecursive = (dir: string, mode: number): void => {
      if (process.platform === 'win32') return;
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) {
          chmodRecursive(full, mode);
        } else {
          fs.chmodSync(full, mode);
        }
      }
      fs.chmodSync(dir, mode);
    };

    try {
      const destServerDir = path.join(isolatedExtDir, 'server');
      // Copy matching .vscodeignore so any IDE-created .dart_tool or
      // staging analysis_options.yaml never leaks into the simulated VSIX.
      fs.cpSync(path.join(vscodeDir, 'server'), destServerDir, {
        recursive: true,
        filter: (src) => {
          const base = path.basename(src);
          return (
            base !== '.dart_tool' &&
            base !== 'pubspec.lock' &&
            base !== 'analysis_options.yaml'
          );
        },
      });
      chmodRecursive(isolatedExtDir, 0o555);

      const location = resolveServerLocation({
        extensionPath: isolatedExtDir,
      });
      assert.equal(location.kind, 'package');
      assert.equal(
        location.packageDir,
        path.join(destServerDir, 'petitparser_tools'),
      );
      assert.equal(
        findExistingPackageConfigForPackage(
          location.packageDir!,
          'petitparser_tools',
        ),
        null,
      );

      const staleEnvDir = path.join(
        isolatedStorageDir,
        'server-env',
        'v0.0.1-stale',
      );
      fs.mkdirSync(staleEnvDir, { recursive: true });

      const dartSdk = await resolveDartSdk({});

      // 1. Non-snapshot mode (`useCachedSnapshot: false`) resolves into
      //    writable globalStorageDir/server-env, prunes stale server-env,
      //    and boots `dart run --packages=...` with spaces in paths!
      const runSpec = await buildServerLaunchSpec({
        binaryName: 'petitparser_ide_server',
        extraArgs: ['--framing=lsp', '--idle-timeout=0'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0-vsix-test',
        globalStorageDir: isolatedStorageDir,
        useCachedSnapshot: false,
      });
      assert.equal(runSpec.usedSnapshot, false);
      assert.ok(
        runSpec.args.some((a) => a.startsWith('--packages=')),
        `Expected --packages= in dart run args: ${runSpec.args.join(' ')}`,
      );
      assert.equal(
        fs.existsSync(staleEnvDir),
        false,
        'Stale server-env directory should be pruned even without snapshots',
      );
      const runClient = new JsonRpcProcessClient({
        command: runSpec.command,
        args: runSpec.args,
        cwd: runSpec.cwd,
      });
      try {
        const runPing = await runClient.sendRequest<PingResult>('petitparser/ping');
        assert.equal(runPing.ok, true);
      } finally {
        await runClient.shutdown();
      }

      // 2. Lazy MCP definition listing (`allowCompile: false`) reuses the
      //    materialized server-env package_config.json instead of pointing at
      //    the read-only extension directory.
      const mcpLazySpec = await buildServerLaunchSpec({
        binaryName: 'petitparser_mcp_server',
        extraArgs: ['--idle-timeout=0'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0-vsix-test',
        globalStorageDir: isolatedStorageDir,
        useCachedSnapshot: true,
        allowCompile: false,
      });
      assert.equal(mcpLazySpec.usedSnapshot, false);
      assert.ok(
        mcpLazySpec.args.some((a) => a.startsWith('--packages=')),
        'Expected allowCompile: false to reuse existing server-env package_config.json',
      );
      assert.ok(
        mcpLazySpec.cwd?.startsWith(path.join(isolatedStorageDir, 'server-env')),
      );

      // 3. Cached .dill snapshot compilation & boot for IDE server.
      const spec = await buildServerLaunchSpec({
        binaryName: 'petitparser_ide_server',
        extraArgs: ['--framing=lsp', '--idle-timeout=0'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0-vsix-test',
        globalStorageDir: isolatedStorageDir,
        useCachedSnapshot: true,
      });
      assert.equal(spec.usedSnapshot, true);
      assert.ok(spec.snapshotPath && fs.existsSync(spec.snapshotPath));
      // Extension directory must remain clean (never polluted with .dart_tool).
      assert.equal(
        fs.existsSync(
          path.join(destServerDir, 'petitparser_tools', '.dart_tool'),
        ),
        false,
      );

      const client = new JsonRpcProcessClient({
        command: spec.command,
        args: spec.args,
        cwd: isolatedStorageDir,
      });
      try {
        const ping = await client.sendRequest<PingResult>('petitparser/ping');
        assert.equal(ping.ok, true);
        assert.equal(ping.protocolVersion, EXPECTED_IDE_PROTOCOL_VERSION);
      } finally {
        await client.shutdown();
      }

      // 4. Cached .dill snapshot compilation & MCP tool call from read-only VSIX.
      const mcpSnapSpec = await buildServerLaunchSpec({
        binaryName: 'petitparser_mcp_server',
        extraArgs: ['--idle-timeout=0'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.1.0-vsix-test',
        globalStorageDir: isolatedStorageDir,
        useCachedSnapshot: true,
      });
      assert.equal(mcpSnapSpec.usedSnapshot, true);
      assert.ok(mcpSnapSpec.snapshotPath && fs.existsSync(mcpSnapSpec.snapshotPath));

      // 5. Failed bundled server dependency resolution (e.g. offline/bad SDK)
      //    attempts `dart pub get` only ONCE and throws a clear actionable error.
      const failStorageDir = path.join(baseTmp, 'fail storage');
      const failLogs: string[] = [];
      const badExecutable =
        process.platform === 'win32' ? 'cmd.exe' : '/usr/bin/false';
      await assert.rejects(
        buildServerLaunchSpec({
          binaryName: 'petitparser_ide_server',
          extraArgs: [],
          dartSdk: { ...dartSdk, executable: badExecutable },
          serverLocation: location,
          extensionVersion: '0.1.0-vsix-test',
          globalStorageDir: failStorageDir,
          useCachedSnapshot: true,
          allowCompile: true,
          log: (m) => failLogs.push(m),
        }),
        /Failed to resolve bundled petitparser_tools dependencies/,
      );
      const pubGetLogs = failLogs.filter((l) =>
        l.includes('Resolving bundled petitparser_tools dependencies'),
      );
      assert.equal(
        pubGetLogs.length,
        1,
        `Expected pub get to run only once on failure, got ${pubGetLogs.length}`,
      );
    } finally {
      chmodRecursive(isolatedExtDir, 0o755);
      fs.rmSync(baseTmp, { recursive: true, force: true });
    }
  });
});

function createTempLivePackage(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pp-vscode-live-pkg-'));
  fs.writeFileSync(
    path.join(dir, 'pubspec.yaml'),
    'name: vscode_live_pkg\nenvironment:\n  sdk: ^3.10.0\ndependencies:\n  petitparser: ^7.3.0\n',
    'utf8',
  );
  const rootDartToolDir = path.join(REPO_ROOT, '.dart_tool');
  const rootBaseUrl = pathToFileURL(rootDartToolDir + path.sep);
  const rootPkgConfig = JSON.parse(
    fs.readFileSync(path.join(rootDartToolDir, 'package_config.json'), 'utf8'),
  ) as { packages: Array<Record<string, unknown>> };
  const packages = [
    ...rootPkgConfig.packages
      .filter(
        (pkg) =>
          typeof pkg.rootUri === 'string' && pkg.name !== 'vscode_live_pkg',
      )
      .map((pkg) => {
        const raw = pkg.rootUri as string;
        const resolved = raw.includes('://')
          ? raw
          : new URL(raw, rootBaseUrl).toString();
        return { ...pkg, rootUri: resolved };
      }),
    {
      name: 'vscode_live_pkg',
      rootUri: '..',
      packageUri: 'lib/',
      languageVersion: '3.10',
    },
  ];
  fs.mkdirSync(path.join(dir, '.dart_tool'), { recursive: true });
  fs.writeFileSync(
    path.join(dir, '.dart_tool', 'package_config.json'),
    JSON.stringify({ configVersion: 2, packages }, null, 2),
    'utf8',
  );
  fs.mkdirSync(path.join(dir, 'lib'), { recursive: true });
  fs.writeFileSync(
    path.join(dir, 'lib', 'live_calc.dart'),
    `
import 'package:petitparser/petitparser.dart';

class EvenSum {
  const EvenSum(this.total);
  final int total;
  @override
  String toString() => 'EvenSum($total)';
}

class LiveCalcGrammar extends GrammarDefinition<EvenSum> {
  @override
  Parser<EvenSum> start() => ref0(expr).end();

  Parser<EvenSum> expr() => ref0(even)
      .plusSeparated(char('+'))
      .map((s) => EvenSum(s.elements.fold(0, (a, b) => a + b)));

  Parser<int> even() => digit()
      .plus()
      .flatten()
      .map(int.parse)
      .where((n) => n.isEven, message: 'even required');
}

class _PrivateLiveGrammar extends GrammarDefinition<String> {
  @override
  Parser<String> start() => char('x').end();
}

class PrefixedGrammar extends GrammarDefinition<String> {
  PrefixedGrammar(this.prefix);
  final String prefix;
  @override
  Parser<String> start() => (string(prefix) & digit().plus()).flatten().end();
}
`,
    'utf8',
  );
  return dir;
}

async function invokeMcpToolOverStdio(
  command: string,
  args: string[],
  cwd: string | undefined,
  toolName: string,
  toolArgs: Record<string, unknown>,
): Promise<{ isError: boolean; text: string }> {
  const proc = spawn(command, args, { cwd, stdio: ['pipe', 'pipe', 'pipe'] });
  try {
    return await new Promise<{ isError: boolean; text: string }>(
      (resolve, reject) => {
        let buf = '';
        let initialized = false;
        const timer = setTimeout(() => {
          proc.kill();
          reject(new Error(`MCP tool call ${toolName} timed out`));
        }, 20000);

        proc.stdout.on('data', (chunk: Buffer) => {
          buf += chunk.toString('utf8');
          let nl = buf.indexOf('\n');
          while (nl !== -1) {
            const line = buf.slice(0, nl).trim();
            buf = buf.slice(nl + 1);
            if (line) {
              try {
                const msg = JSON.parse(line) as Record<string, unknown>;
                if (msg.id === 1 && !initialized) {
                  initialized = true;
                  proc.stdin.write(
                    `${JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' })}\n` +
                      `${JSON.stringify({
                        jsonrpc: '2.0',
                        id: 2,
                        method: 'tools/call',
                        params: { name: toolName, arguments: toolArgs },
                      })}\n`,
                    'utf8',
                  );
                } else if (msg.id === 2) {
                  clearTimeout(timer);
                  const res = msg.result as {
                    isError?: boolean;
                    content?: Array<{ text?: string }>;
                  };
                  resolve({
                    isError: Boolean(res?.isError),
                    text: res?.content?.[0]?.text ?? '',
                  });
                  return;
                }
              } catch (err) {
                clearTimeout(timer);
                reject(err);
                return;
              }
            }
            nl = buf.indexOf('\n');
          }
        });
        proc.on('error', (err) => {
          clearTimeout(timer);
          reject(err);
        });
        proc.stdin.write(
          `${JSON.stringify({
            jsonrpc: '2.0',
            id: 1,
            method: 'initialize',
            params: {
              protocolVersion: '2024-11-05',
              capabilities: {},
              clientInfo: { name: 'vscode-test', version: '0.1.0' },
            },
          })}\n`,
          'utf8',
        );
      },
    );
  } finally {
    proc.kill();
  }
}

describe('Dart SDK minimum version check', () => {
  it('accepts >= 3.14.0 or unknown versions and rejects older Dart SDKs', () => {
    checkMinimumDartSdk({
      executable: 'dart',
      versionRaw: '3.14.0',
      version: [3, 14, 0],
      source: 'path',
    });
    checkMinimumDartSdk({
      executable: 'dart',
      versionRaw: '3.14.4',
      version: [3, 14, 4],
      source: 'path',
    });
    checkMinimumDartSdk({
      executable: 'dart',
      versionRaw: 'unknown',
      version: null,
      source: 'path',
    });

    assert.throws(
      () =>
        checkMinimumDartSdk({
          executable: '/opt/dart/bin/dart',
          versionRaw: '3.13.9',
          version: [3, 13, 9],
          source: 'path',
        }),
      (err: unknown) =>
        err instanceof DartSdkVersionError &&
        err.message.includes('3.14.0') &&
        err.message.includes('3.13.9'),
    );
    assert.throws(
      () =>
        checkMinimumDartSdk({
          executable: 'dart',
          versionRaw: '3.10.0',
          version: [3, 10, 0],
          source: 'path',
        }),
      DartSdkVersionError,
    );
  });
});
