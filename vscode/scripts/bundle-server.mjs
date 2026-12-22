import * as fs from 'node:fs';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMap, parseDocument } from 'yaml';

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const vscodeRoot = path.resolve(scriptDir, '..');
const repoRoot = path.resolve(vscodeRoot, '..');
const serverOutRoot = path.join(vscodeRoot, 'server');

const PACKAGE_NAME = 'petitparser_tools';
const DIRS_TO_COPY = ['bin', 'lib'];
const FILES_TO_COPY = ['LICENSE'];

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

function rewriteBundledPubspec(rawYaml) {
  const doc = parseDocument(rawYaml);
  if (!isMap(doc.contents)) {
    throw new Error('Expected pubspec.yaml root to be a YAML mapping.');
  }
  // Remove test-only sections and mark as non-publishable so the bundled VSIX
  // runtime package is completely self-contained.
  doc.delete('dev_dependencies');
  doc.set('publish_to', 'none');
  return doc.toString();
}

function main() {
  fs.rmSync(serverOutRoot, { recursive: true, force: true });
  const destPkgDir = path.join(serverOutRoot, PACKAGE_NAME);
  fs.mkdirSync(destPkgDir, { recursive: true });

  const pubspecPath = path.join(repoRoot, 'pubspec.yaml');
  if (!fs.existsSync(pubspecPath)) {
    throw new Error(`Missing root pubspec.yaml at ${pubspecPath}`);
  }

  let copiedFiles = 0;
  for (const dirName of DIRS_TO_COPY) {
    const srcDir = path.join(repoRoot, dirName);
    if (fs.existsSync(srcDir)) {
      copiedFiles += copyDirRecursive(srcDir, path.join(destPkgDir, dirName));
    }
  }

  for (const fileName of FILES_TO_COPY) {
    const srcFile = path.join(repoRoot, fileName);
    if (fs.existsSync(srcFile)) {
      fs.copyFileSync(srcFile, path.join(destPkgDir, fileName));
      copiedFiles++;
    }
  }

  const pubspecSrc = fs.readFileSync(pubspecPath, 'utf8');
  const pubspecRewritten = rewriteBundledPubspec(pubspecSrc);
  fs.writeFileSync(
    path.join(destPkgDir, 'pubspec.yaml'),
    pubspecRewritten,
    'utf8',
  );
  copiedFiles++;

  const versionMatch = pubspecSrc.match(/^version:\s*(.+)$/m);
  const version = versionMatch ? versionMatch[1].trim() : 'unknown';
  const manifest = {
    bundledAt: new Date().toISOString(),
    packages: {
      [PACKAGE_NAME]: {
        version,
        files: copiedFiles,
      },
    },
  };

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

  console.log(
    `Bundled VSIX server package into server/${PACKAGE_NAME}: ${PACKAGE_NAME}@${version} (${copiedFiles} files)`,
  );
}

main();
