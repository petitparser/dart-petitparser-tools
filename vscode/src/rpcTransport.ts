import { ChildProcessWithoutNullStreams, spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';

export const RPC_ERROR_CANCELLED = -32800;
export const RPC_ERROR_TIMEOUT = -32001;
export const RPC_ERROR_INVALID_PARAMS = -32602;

export class JsonRpcError extends Error {
  constructor(
    public readonly code: number,
    message: string,
    public readonly data?: unknown,
  ) {
    super(message);
    this.name = 'JsonRpcError';
  }
}

interface PendingRequest {
  resolve: (value: unknown) => void;
  reject: (error: Error) => void;
}

export interface RpcRequestHandle<T> {
  readonly id: number;
  readonly promise: Promise<T>;
  cancel(): void;
}

export interface RpcProcessOptions {
  command: string;
  args: string[];
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  onStderr?: (chunk: string) => void;
}

/**
 * LSP `Content-Length`-framed JSON-RPC 2.0 stdio transport for communicating
 * with `petitparser_ide_server`.
 *
 * Uses exact UTF-8 byte lengths (`Buffer.byteLength`) for both encoding and
 * decoding so multibyte Unicode source buffers and playground inputs never
 * desync message framing.
 */
export class JsonRpcProcessClient extends EventEmitter {
  private readonly process: ChildProcessWithoutNullStreams;
  private readonly pending = new Map<number, PendingRequest>();
  private nextId = 1;
  private readBuffer: Buffer<ArrayBufferLike> = Buffer.alloc(0);
  private disposed = false;
  private shuttingDown = false;

  constructor(options: RpcProcessOptions) {
    super();
    this.process = spawn(options.command, options.args, {
      cwd: options.cwd,
      env: options.env ?? process.env,
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    this.process.stdout.on('data', (chunk: Buffer) => {
      this.handleStdoutChunk(chunk);
    });

    this.process.stderr.on('data', (chunk: Buffer) => {
      options.onStderr?.(chunk.toString('utf8'));
    });

    this.process.on('error', (err) => {
      this.failAllPending(new Error(`IDE server process error: ${err.message}`));
      this.emit('error', err);
    });

    this.process.on('exit', (code, signal) => {
      this.disposed = true;
      this.failAllPending(
        new Error(
          `IDE server exited (code=${code ?? 'null'}, signal=${signal ?? 'null'}).`,
        ),
      );
      this.emit('exit', code, signal);
    });
  }

  get isClosed(): boolean {
    return this.disposed || this.process.killed || this.process.exitCode !== null;
  }

  sendRequest<T = unknown>(
    method: string,
    params?: Record<string, unknown>,
  ): Promise<T> {
    return this.sendCancelableRequest<T>(method, params).promise;
  }

  sendCancelableRequest<T = unknown>(
    method: string,
    params?: Record<string, unknown>,
  ): RpcRequestHandle<T> {
    const id = this.nextId++;
    if (this.isClosed) {
      return {
        id,
        promise: Promise.reject(new Error('IDE server connection is closed.')),
        cancel: () => undefined,
      };
    }

    const promise = new Promise<T>((resolve, reject) => {
      this.pending.set(id, {
        resolve: (value) => resolve(value as T),
        reject,
      });
    });

    const payload: Record<string, unknown> = {
      jsonrpc: '2.0',
      id,
      method,
    };
    if (params !== undefined) {
      payload.params = params;
    }

    try {
      this.writeMessage(payload);
    } catch (err) {
      this.pending.delete(id);
      return {
        id,
        promise: Promise.reject(
          err instanceof Error ? err : new Error(String(err)),
        ),
        cancel: () => undefined,
      };
    }

    return {
      id,
      promise,
      cancel: () => {
        if (!this.isClosed && this.pending.has(id)) {
          this.sendNotification('$/cancelRequest', { id });
        }
      },
    };
  }

  sendNotification(method: string, params?: Record<string, unknown>): void {
    if (this.isClosed) return;
    const payload: Record<string, unknown> = {
      jsonrpc: '2.0',
      method,
    };
    if (params !== undefined) {
      payload.params = params;
    }
    try {
      this.writeMessage(payload);
    } catch {
      // Ignore write failures if process already closed.
    }
  }

  async shutdown(gracePeriodMs = 1500): Promise<void> {
    if (this.isClosed || this.shuttingDown) return;
    this.shuttingDown = true;

    const exitPromise = new Promise<void>((resolve) => {
      if (this.process.exitCode !== null) {
        resolve();
        return;
      }
      this.process.once('exit', () => resolve());
    });

    let timer: NodeJS.Timeout | undefined;
    try {
      await Promise.race([
        this.sendRequest('shutdown').then(() => exitPromise),
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, gracePeriodMs);
        }),
      ]);
    } catch {
      // Fall through to process termination.
    } finally {
      if (timer) clearTimeout(timer);
    }

    this.disposed = true;
    if (this.process.exitCode === null && !this.process.killed) {
      this.process.kill();
    }
  }

  kill(): void {
    this.disposed = true;
    this.failAllPending(new Error('IDE server killed.'));
    if (this.process.exitCode === null && !this.process.killed) {
      this.process.kill();
    }
  }

  private writeMessage(message: Record<string, unknown>): void {
    const body = JSON.stringify(message);
    const byteLength = Buffer.byteLength(body, 'utf8');
    const frame = `Content-Length: ${byteLength}\r\n\r\n${body}`;
    this.process.stdin.write(frame, 'utf8');
  }

  private handleStdoutChunk(chunk: Buffer): void {
    this.readBuffer =
      this.readBuffer.length === 0
        ? chunk
        : Buffer.concat([this.readBuffer, chunk]);

    while (true) {
      const headerEnd = this.readBuffer.indexOf('\r\n\r\n');
      if (headerEnd === -1) return;

      const headerText = this.readBuffer.subarray(0, headerEnd).toString('ascii');
      const lengthMatch = headerText.match(/Content-Length:\s*(\d+)/i);
      if (!lengthMatch) {
        // Discard malformed header prefix to recover cleanly.
        this.readBuffer = this.readBuffer.subarray(headerEnd + 4);
        continue;
      }

      const contentLength = Number.parseInt(lengthMatch[1], 10);
      const bodyStart = headerEnd + 4;
      const bodyEnd = bodyStart + contentLength;
      if (this.readBuffer.length < bodyEnd) {
        return;
      }

      const bodyText = this.readBuffer.subarray(bodyStart, bodyEnd).toString('utf8');
      this.readBuffer = this.readBuffer.subarray(bodyEnd);
      this.handleMessage(bodyText);
    }
  }

  private handleMessage(raw: string): void {
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(raw) as Record<string, unknown>;
    } catch {
      return;
    }

    if (typeof parsed.id === 'number') {
      const pending = this.pending.get(parsed.id);
      if (!pending) return;
      this.pending.delete(parsed.id);

      if (parsed.error && typeof parsed.error === 'object') {
        const errObj = parsed.error as {
          code?: number;
          message?: string;
          data?: unknown;
        };
        pending.reject(
          new JsonRpcError(
            typeof errObj.code === 'number' ? errObj.code : -32603,
            typeof errObj.message === 'string'
              ? errObj.message
              : 'Unknown JSON-RPC error',
            errObj.data,
          ),
        );
      } else {
        pending.resolve(parsed.result);
      }
    }
  }

  private failAllPending(error: Error): void {
    for (const req of this.pending.values()) {
      req.reject(error);
    }
    this.pending.clear();
  }
}
