import * as fs from 'node:fs';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMap, parseDocument } from 'yaml';

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const vscodeRoot = path.resolve(scriptDir, '..');
const repoRoot = path.resolve(vscodeRoot, '..');
const packagesRoot = path.join(repoRoot, 'packages');
const serverOutRoot = path.join(vscodeRoot, 'server');

const PACKAGES_TO_BUNDLE = [
  {
    name: 'petitparser_static_analysis',
    dirs: ['lib'],
    files: ['LICENSE'],
    rewriteStaticAnalysisPath: false,
  },
  {
    name: 'petitparser_ide_server',
    dirs: ['bin', 'lib'],
    files: ['LICENSE'],
    rewriteStaticAnalysisPath: true,
  },
];

function copyDirRecursive(srcDir, destDir) {
  fs.mkdirSync(destDir, { recursive: true });
  let count = 0;
  for (const entry of fs.readdirSync(srcDir, { withFileTypes: true })) {
    if (entry.isSymbolicLink()) continue;
    if (
      entry.name === '.dart_tool' ||
      entry.name === 'build' ||
      entry.name === 'test' ||
      entry.name === '.DS_Store'
    ) {
      continue;
    }
    const srcPath = path.join(srcDir, entry.name);
    const destPath = path.join(destDir, entry.name);
    if (entry.isDirectory()) {
      count += copyDirRecursive(srcPath, destPath);
    } else if (entry.isFile()) {
      fs.copyFileSync(srcPath, destPath);
      count++;
    }
  }
  return count;
}

function rewriteBundledPubspec(rawYaml, { rewriteStaticAnalysisPath }) {
  const doc = parseDocument(rawYaml);
  if (!isMap(doc.contents)) {
    throw new Error('Expected pubspec.yaml root to be a YAML mapping.');
  }
  // Remove workspace-only and test-only sections and mark as non-publishable
  // so the bundled VSIX runtime pair is completely self-contained.
  doc.delete('resolution');
  doc.delete('dev_dependencies');
  doc.set('publish_to', 'none');

  if (rewriteStaticAnalysisPath) {
    const deps = doc.get('dependencies', true);
    if (!isMap(deps)) {
      throw new Error('Expected dependencies mapping in petitparser_ide_server pubspec.yaml.');
    }
    deps.set('petitparser_static_analysis', {
      path: '../petitparser_static_analysis',
    });
  }

  return doc.toString();
}

function main() {
  fs.rmSync(serverOutRoot, { recursive: true, force: true });
  fs.mkdirSync(serverOutRoot, { recursive: true });

  const manifest = {
    bundledAt: new Date().toISOString(),
    packages: {},
  };

  for (const pkg of PACKAGES_TO_BUNDLE) {
    const srcPkgDir = path.join(packagesRoot, pkg.name);
    const destPkgDir = path.join(serverOutRoot, pkg.name);
    if (!fs.existsSync(srcPkgDir)) {
      throw new Error(`Missing source package directory: ${srcPkgDir}`);
    }
    fs.mkdirSync(destPkgDir, { recursive: true });

    let copiedFiles = 0;
    for (const dirName of pkg.dirs) {
      const srcDir = path.join(srcPkgDir, dirName);
      if (fs.existsSync(srcDir)) {
        copiedFiles += copyDirRecursive(srcDir, path.join(destPkgDir, dirName));
      }
    }

    for (const fileName of pkg.files) {
      const srcFile = path.join(srcPkgDir, fileName);
      if (fs.existsSync(srcFile)) {
        fs.copyFileSync(srcFile, path.join(destPkgDir, fileName));
        copiedFiles++;
      }
    }

    const pubspecSrc = fs.readFileSync(
      path.join(srcPkgDir, 'pubspec.yaml'),
      'utf8',
    );
    const pubspecRewritten = rewriteBundledPubspec(pubspecSrc, {
      rewriteStaticAnalysisPath: pkg.rewriteStaticAnalysisPath,
    });
    fs.writeFileSync(
      path.join(destPkgDir, 'pubspec.yaml'),
      pubspecRewritten,
      'utf8',
    );
    copiedFiles++;

    const versionMatch = pubspecSrc.match(/^version:\s*(.+)$/m);
    manifest.packages[pkg.name] = {
      version: versionMatch ? versionMatch[1].trim() : 'unknown',
      files: copiedFiles,
    };
  }

  fs.writeFileSync(
    path.join(serverOutRoot, 'BUNDLE_MANIFEST.json'),
    `${JSON.stringify(manifest, null, 2)}\n`,
    'utf8',
  );

  // Isolate staged VSIX server files from the workspace root analysis_options.yaml
  // so `dart format .` and `dart analyze .` never attempt to resolve root lints
  // against this standalone bundle (excluded from the packaged .vsix via .vscodeignore).
  fs.writeFileSync(
    path.join(serverOutRoot, 'analysis_options.yaml'),
    "# Staged VSIX bundle — isolated from workspace analysis_options.yaml.\nanalyzer:\n  exclude:\n    - '**'\n",
    'utf8',
  );

  const summary = Object.entries(manifest.packages)
    .map(([name, info]) => `${name}@${info.version} (${info.files} files)`)
    .join(', ');
  console.log(`Bundled VSIX server packages into server/: ${summary}`);
}

main();
