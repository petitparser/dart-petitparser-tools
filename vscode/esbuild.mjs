import * as esbuild from 'esbuild';
import * as fs from 'node:fs';
import * as path from 'node:path';

const isWatch = process.argv.includes('--watch');
const isTests = process.argv.includes('--tests');
const isProduction = process.argv.includes('--production');

/** @type {esbuild.BuildOptions} */
const extensionConfig = {
  entryPoints: ['src/extension.ts'],
  bundle: true,
  platform: 'node',
  format: 'cjs',
  target: 'node20',
  outfile: 'dist/extension.js',
  external: ['vscode'],
  sourcemap: !isProduction,
  minify: isProduction,
  logLevel: 'info',
};

/** @type {esbuild.BuildOptions} */
const webviewConfig = {
  entryPoints: {
    railroad: 'src/webview/railroad.ts',
    dependencies: 'src/webview/dependencies.ts',
    play: 'src/webview/play.ts',
  },
  bundle: true,
  platform: 'browser',
  format: 'iife',
  target: 'es2022',
  outdir: 'dist/webview',
  sourcemap: !isProduction,
  minify: isProduction,
  logLevel: 'info',
};

function discoverTestEntryPoints() {
  const testDir = path.resolve('test');
  if (!fs.existsSync(testDir)) return [];
  return fs
    .readdirSync(testDir)
    .filter((file) => file.endsWith('.test.ts'))
    .map((file) => path.join('test', file));
}

async function main() {
  if (isTests) {
    const testEntries = discoverTestEntryPoints();
    if (testEntries.length === 0) {
      console.log('No test files found.');
      return;
    }
    await esbuild.build({
      entryPoints: testEntries,
      bundle: true,
      platform: 'node',
      format: 'cjs',
      target: 'node20',
      outdir: 'dist-test',
      outExtension: { '.js': '.cjs' },
      external: ['vscode'],
      sourcemap: true,
      logLevel: 'info',
    });
    return;
  }

  if (isWatch) {
    const extCtx = await esbuild.context(extensionConfig);
    const webCtx = await esbuild.context(webviewConfig);
    await Promise.all([extCtx.watch(), webCtx.watch()]);
    console.log('Watching extension and webview bundles...');
    return;
  }

  fs.rmSync(path.resolve('dist'), { recursive: true, force: true });
  await Promise.all([
    esbuild.build(extensionConfig),
    esbuild.build(webviewConfig),
  ]);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
