import * as assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, it } from 'node:test';

import { JsonRpcProcessClient } from '../src/rpcTransport';
import {
  buildServerLaunchSpec,
  resolveDartSdk,
  resolveServerLocation,
} from '../src/sdkResolver';
import {
  CodeLensResult,
  DependencyGraphResult,
  DiscoverParsersResult,
  InspectGrammarResult,
  OptimizerDiffResult,
  PlaygroundResult,
  RailroadSvgResult,
  RuleSetsResult,
} from '../src/types';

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
    assert.ok(location.packageDir?.endsWith('petitparser_ide_server'));

    const globalStorageDir = fs.mkdtempSync(
      path.join(os.tmpdir(), 'pp-vscode-storage-'),
    );
    const staleDir = path.join(globalStorageDir, 'snapshots', 'v0.0.1-stale');
    fs.mkdirSync(staleDir, { recursive: true });
    fs.writeFileSync(path.join(staleDir, 'old.dill'), 'stale');

    const sampleFile = path.join(
      REPO_ROOT,
      'packages',
      'petitparser_static_analysis',
      'lib',
      'petitparser_static_analysis.dart',
    );
    // Create a clean virtual overlay Dart grammar file inside an existing
    // package directory so package:petitparser resolves cleanly!
    const virtualGrammarPath = path.join(
      REPO_ROOT,
      'packages',
      'petitparser_ide_server',
      'lib',
      'src',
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
        extensionVersion: '0.3.0',
        globalStorageDir,
        useCachedSnapshot: true,
        allowCompile: false,
      });
      assert.equal(coldNoCompile.usedSnapshot, false);

      // 1. Concurrent first calls deduplicate compilation and prune stale cache directory.
      const [spec1, spec1Concurrent] = await Promise.all([
        buildServerLaunchSpec({
          binaryName: 'petitparser_ide_server',
          extraArgs: ['--framing=lsp', '--idle-timeout=60'],
          dartSdk,
          serverLocation: location,
          extensionVersion: '0.3.0',
          globalStorageDir,
          useCachedSnapshot: true,
        }),
        buildServerLaunchSpec({
          binaryName: 'petitparser_ide_server',
          extraArgs: ['--framing=lsp', '--idle-timeout=60'],
          dartSdk,
          serverLocation: location,
          extensionVersion: '0.3.0',
          globalStorageDir,
          useCachedSnapshot: true,
        }),
      ]);
      assert.equal(spec1.usedSnapshot, true);
      assert.equal(spec1Concurrent.usedSnapshot, true);
      assert.equal(spec1Concurrent.snapshotPath, spec1.snapshotPath);
      assert.ok(spec1.snapshotPath && fs.existsSync(spec1.snapshotPath));
      assert.equal(fs.existsSync(staleDir), false, 'Stale snapshot should be pruned');

      // 2. Subsequent call hits cache directly even with allowCompile: false.
      const spec2 = await buildServerLaunchSpec({
        binaryName: 'petitparser_ide_server',
        extraArgs: ['--framing=lsp', '--idle-timeout=60'],
        dartSdk,
        serverLocation: location,
        extensionVersion: '0.3.0',
        globalStorageDir,
        useCachedSnapshot: true,
        allowCompile: false,
      });
      assert.equal(spec2.usedSnapshot, true);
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

      const ping = await client.sendRequest<{ ok: boolean }>('petitparser/ping');
      assert.equal(ping.ok, true);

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
      const exprLens = lenses.lenses.find((l) => l.kind === 'production' && l.ruleName === 'expr');
      assert.ok(exprLens);
      assert.equal(exprLens.incomingCount, 1);
      assert.equal(exprLens.outgoingCount, 1);
      assert.equal(exprLens.callSiteCount, 1);
      const numberLens = lenses.lenses.find((l) => l.kind === 'production' && l.ruleName === 'number');
      assert.ok(numberLens);
      assert.equal(numberLens.incomingCount, 1);
      assert.equal(numberLens.outgoingCount, 0);
      assert.equal(numberLens.callSiteCount, 2);
      const macroLens = lenses.lenses.find((l) => l.kind === 'macro' && l.ruleName === 'spaced' && l.parameterCount === 1);
      assert.ok(macroLens);
      assert.equal(macroLens.incomingCount, 0);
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

      // RuleSets: normal rule + parameterized macro structured error
      const exprSets = await client.sendRequest<RuleSetsResult>(
        'petitparser/ruleSets',
        { filePath: virtualGrammarPath, ruleName: 'expr' },
      );
      assert.equal(exprSets.ok, true);
      if (exprSets.ok) {
        assert.equal(exprSets.isNullable, false);
        assert.ok(exprSets.firstSet.length > 0);
        assert.ok(exprSets.callees.includes('number'));
      }

      const macroSets = await client.sendRequest<RuleSetsResult>(
        'petitparser/ruleSets',
        { filePath: virtualGrammarPath, ruleName: 'spaced' },
      );
      assert.equal(macroSets.ok, false);
      if (!macroSets.ok) {
        assert.equal(macroSets.errorKind, 'parameterized_macro');
        assert.equal(macroSets.parameterCount, 1);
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

      // OptimizerDiff (runs inside worker Isolate from .dill snapshot!)
      const opt = await client.sendRequest<OptimizerDiffResult>(
        'petitparser/optimizerDiff',
        { filePath: virtualGrammarPath, includeBeforeAfterSvg: true },
      );
      assert.ok(opt.beforeNodeCount > 0);
      assert.ok(opt.afterSvg?.includes('<svg'));

      // Static Mode Playground (runs inside worker Isolate from .dill snapshot!)
      const pgOk = await client.sendRequest<PlaygroundResult>(
        'petitparser/runPlayground',
        { filePath: virtualGrammarPath, input: '12+345', ruleName: 'start' },
      );
      assert.equal(pgOk.isSuccess, true);
      assert.equal(pgOk.isFullMatch, true);
      assert.ok(pgOk.skippedActionKinds.includes('.where'));
      assert.ok(pgOk.progressSvg.includes('<svg'));
      assert.ok(pgOk.trace.length > 0);
      assert.ok(pgOk.profile.length > 0);

      // Failure diagnosis on invalid input
      const pgFail = await client.sendRequest<PlaygroundResult>(
        'petitparser/runPlayground',
        { filePath: virtualGrammarPath, input: '12+abc', ruleName: 'start' },
      );
      assert.equal(pgFail.isSuccess, false);
      assert.equal(pgFail.isFullMatch, false);
      assert.ok(pgFail.diagnose.length > 0);

      // Partial match detection on non-end rule
      const pgPartial = await client.sendRequest<PlaygroundResult>(
        'petitparser/runPlayground',
        { filePath: virtualGrammarPath, input: '12+34 trailing', ruleName: 'expr' },
      );
      assert.equal(pgPartial.isSuccess, true);
      assert.equal(pgPartial.isFullMatch, false);
      assert.equal(pgPartial.trailingLength, ' trailing'.length);

      // Remove overlay cleanly
      await client.sendRequest('petitparser/removeOverlay', {
        filePath: virtualGrammarPath,
      });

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
        extensionVersion: '0.3.0',
        globalStorageDir,
        useCachedSnapshot: true,
      });
      assert.equal(spec.usedSnapshot, true);

      const proc = spawn(spec.command, spec.args, {
        cwd: spec.cwd,
        stdio: ['pipe', 'pipe', 'pipe'],
      });

      const response = await new Promise<Record<string, unknown>>(
        (resolve, reject) => {
          let buf = '';
          const timer = setTimeout(() => {
            proc.kill();
            reject(new Error('MCP initialize timed out'));
          }, 15000);

          proc.stdout.on('data', (chunk: Buffer) => {
            buf += chunk.toString('utf8');
            const nl = buf.indexOf('\n');
            if (nl !== -1) {
              clearTimeout(timer);
              try {
                resolve(JSON.parse(buf.slice(0, nl)) as Record<string, unknown>);
              } catch (err) {
                reject(err);
              }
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
              clientInfo: { name: 'vscode-test', version: '0.3.0' },
            },
          });
          proc.stdin.write(`${initReq}\n`, 'utf8');
        },
      );

      proc.kill();
      assert.equal(response.id, 1);
      assert.ok(response.result && typeof response.result === 'object');
      const serverInfo = (response.result as Record<string, unknown>)
        .serverInfo as Record<string, unknown>;
      assert.equal(serverInfo.name, 'petitparser-tools');
    } finally {
      fs.rmSync(globalStorageDir, { recursive: true, force: true });
    }
  });
});
