import * as vscode from 'vscode';

import { PetitParserServerClient } from './serverClient';

export const MCP_PROVIDER_ID = 'petitparser.mcpServer';

/**
 * Registers the strictly read-only Static Mode `petitparser_mcp_server` with
 * VS Code's MCP host API (`vscode.lm.registerMcpServerDefinitionProvider`).
 *
 * Enabled by default via `petitparser.mcp.enabled: true` and launched lazily
 * only when an MCP host / AI agent requests the server. Feature-detected at
 * runtime so older VS Code / fork builds without `vscode.lm` MCP APIs degrade
 * cleanly without errors.
 */
export class PetitParserMcpProvider implements vscode.Disposable {
  private readonly onDidChangeEmitter = new vscode.EventEmitter<void>();
  private registration: vscode.Disposable | null = null;
  private readonly disposables: vscode.Disposable[] = [];

  constructor(
    private readonly context: vscode.ExtensionContext,
    private readonly serverClient: PetitParserServerClient,
  ) {
    this.registerIfSupported();

    this.disposables.push(
      vscode.workspace.onDidChangeConfiguration((e) => {
        if (
          e.affectsConfiguration('petitparser.mcp') ||
          e.affectsConfiguration('petitparser.server')
        ) {
          this.onDidChangeEmitter.fire();
        }
      }),
      this.serverClient.onDidRestart(() => {
        this.onDidChangeEmitter.fire();
      }),
      vscode.workspace.onDidGrantWorkspaceTrust(() => {
        this.onDidChangeEmitter.fire();
      }),
    );
  }

  private getMcpArgs(): { args: string[]; liveDartEnabled: boolean } {
    const allowLiveDart =
      vscode.workspace.isTrusted &&
      vscode.workspace
        .getConfiguration('petitparser.mcp')
        .get<boolean>('allowLiveDart', false);
    const args = ['--idle-timeout=0'];
    if (allowLiveDart) {
      args.push('--allow-live-dart');
    }
    return { args, liveDartEnabled: allowLiveDart };
  }

  private registerIfSupported(): void {
    const lmApi = vscode.lm as unknown as {
      registerMcpServerDefinitionProvider?: (
        id: string,
        provider: vscode.McpServerDefinitionProvider<vscode.McpStdioServerDefinition>,
      ) => vscode.Disposable;
    };

    if (typeof lmApi?.registerMcpServerDefinitionProvider !== 'function') {
      this.serverClient.output.appendLine(
        '[mcp] vscode.lm.registerMcpServerDefinitionProvider unavailable in this host; skipping MCP registration.',
      );
      return;
    }

    const version = String(
      this.context.extension.packageJSON?.version ?? '0.3.0',
    );

    this.registration = lmApi.registerMcpServerDefinitionProvider(
      MCP_PROVIDER_ID,
      {
        onDidChangeMcpServerDefinitions: this.onDidChangeEmitter.event,
        provideMcpServerDefinitions: async () => {
          const enabled = vscode.workspace
            .getConfiguration('petitparser.mcp')
            .get<boolean>('enabled', true);
          if (!enabled) {
            return [];
          }

          try {
            // Do not compile a snapshot eagerly when VS Code merely lists
            // available MCP servers; reuse an existing snapshot if present and
            // defer compilation to `resolveMcpServerDefinition` when started.
            const { args, liveDartEnabled } = this.getMcpArgs();
            const spec = await this.serverClient.resolveLaunchSpec(
              'petitparser_mcp_server',
              args,
              { allowCompile: false },
            );
            const def = new vscode.McpStdioServerDefinition(
              liveDartEnabled
                ? 'PetitParser Tools (Live Dart Enabled)'
                : 'PetitParser Static Analysis',
              spec.command,
              spec.args,
              undefined,
              version,
            );
            if (spec.cwd) {
              def.cwd = vscode.Uri.file(spec.cwd);
            }
            return [def];
          } catch (err) {
            this.serverClient.output.appendLine(
              `[mcp] Failed to prepare petitparser_mcp_server launch spec: ${String(err)}`,
            );
            return [];
          }
        },
        resolveMcpServerDefinition: async (server) => {
          try {
            const { args } = this.getMcpArgs();
            const spec = await this.serverClient.resolveLaunchSpec(
              'petitparser_mcp_server',
              args,
              { allowCompile: true },
            );
            const resolved = new vscode.McpStdioServerDefinition(
              server.label,
              spec.command,
              spec.args,
              server.env,
              server.version,
            );
            if (spec.cwd) {
              resolved.cwd = vscode.Uri.file(spec.cwd);
            }
            return resolved;
          } catch (err) {
            this.serverClient.output.appendLine(
              `[mcp] Failed to resolve cached snapshot for petitparser_mcp_server: ${String(err)}`,
            );
            return server;
          }
        },
      },
    );
  }

  dispose(): void {
    this.registration?.dispose();
    this.registration = null;
    for (const d of this.disposables) {
      d.dispose();
    }
    this.disposables.length = 0;
    this.onDidChangeEmitter.dispose();
  }
}
