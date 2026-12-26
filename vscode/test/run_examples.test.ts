import assert from 'node:assert/strict';
import path from 'node:path';
import { describe, it } from 'node:test';

import {
  buildExampleTargetKeys,
  deriveDefaultExampleLabel,
  removeExampleForTarget,
  resolveExamplesForTarget,
  sanitizeRunExamples,
  saveExampleForTarget,
} from '../src/runExamples';

describe('runExamples', () => {
  it('derives compact unique default labels from input text', () => {
    assert.equal(deriveDefaultExampleLabel('1 + 2'), '1 + 2');
    assert.equal(deriveDefaultExampleLabel('   \n  \t  '), 'Whitespace');
    assert.equal(
      deriveDefaultExampleLabel('\n   def   evenOdd(x):\n    pass'),
      'def evenOdd(x):',
    );
    const longLine = 'a'.repeat(40);
    assert.equal(
      deriveDefaultExampleLabel(longLine),
      `${'a'.repeat(27)}…`,
    );
    assert.equal(
      deriveDefaultExampleLabel('1 + 2', ['1 + 2']),
      '1 + 2 (2)',
    );
    assert.equal(
      deriveDefaultExampleLabel('1 + 2', ['1 + 2', '1 + 2 (2)']),
      '1 + 2 (3)',
    );
  });

  it('sanitizes object maps and legacy arrays without trimming parser-significant whitespace', () => {
    assert.deepEqual(sanitizeRunExamples(null), {});
    assert.deepEqual(sanitizeRunExamples([]), {});
    assert.deepEqual(sanitizeRunExamples('invalid'), {});

    const clean = sanitizeRunExamples({
      '  lib/a.dart#G  ': {
        '  Indented  ': '  indented\n  line\n',
        Indented: 'duplicate ignored',
        '   ': 'blank label ignored',
        Empty: '',
        NonStr: 42,
      },
      'lib/legacy.dart#L': ['1 + 2', '1 + 2', '', 99, '3 * 4'],
      'lib/obj_arr.dart#O': [
        { label: ' First ', input: 'a' },
        { label: '', input: 'b' },
        { label: 'Empty', input: '' },
      ],
      '   ': { Ignored: 'x' },
      'lib/empty.dart#E': {},
      'lib/not_obj.dart#N': 'oops',
    });

    assert.deepEqual(clean, {
      'lib/a.dart#G': { Indented: '  indented\n  line\n' },
      'lib/legacy.dart#L': { '1 + 2': '1 + 2', '3 * 4': '3 * 4' },
      'lib/obj_arr.dart#O': { First: 'a' },
    });
  });

  it('builds canonical and fallback lookup keys matching factory conventions', () => {
    const ws = path.join(path.sep, 'repo');
    const startKeys = buildExampleTargetKeys({
      filePath: path.join(ws, 'lib', 'json.dart'),
      grammarName: 'JsonDefinition',
      ruleName: 'start',
      startRule: 'start',
      workspaceRoot: ws,
    });
    assert.equal(startKeys.canonicalKey, 'lib/json.dart#JsonDefinition');
    assert.deepEqual(startKeys.lookupKeys, [
      'lib/json.dart#JsonDefinition.start',
      'lib/json.dart#JsonDefinition',
      'JsonDefinition.start',
      'JsonDefinition',
    ]);
    assert.deepEqual(startKeys.packageMatchSuffixes, [
      '/json.dart#JsonDefinition.start',
      '/json.dart#JsonDefinition',
    ]);

    const ruleKeys = buildExampleTargetKeys({
      filePath: path.join(ws, 'lib', 'json.dart'),
      grammarName: 'JsonDefinition',
      ruleName: 'number',
      startRule: 'start',
      workspaceRoot: ws,
    });
    assert.equal(ruleKeys.canonicalKey, 'lib/json.dart#JsonDefinition.number');
    assert.deepEqual(ruleKeys.lookupKeys, [
      'lib/json.dart#JsonDefinition.number',
      'JsonDefinition.number',
    ]);

    const standaloneKeys = buildExampleTargetKeys({
      filePath: path.join(ws, 'example', 'calc.dart'),
      parserName: 'buildParser',
      workspaceRoot: ws,
    });
    assert.equal(standaloneKeys.canonicalKey, 'example/calc.dart#buildParser');
    assert.deepEqual(standaloneKeys.lookupKeys, [
      'example/calc.dart#buildParser',
      'buildParser',
    ]);

    const outsideKeys = buildExampleTargetKeys({
      filePath: path.join(path.sep, 'other', 'dir', 'expr.dart'),
      parserName: 'exprParser',
      workspaceRoot: ws,
    });
    assert.equal(outsideKeys.canonicalKey, 'expr.dart#exprParser');
  });

  it('resolves package URIs, bare fallbacks, and isolates non-start rules', () => {
    const ws = path.join(path.sep, 'repo');
    const map = {
      'package:my_pkg/json.dart#JsonDefinition': { Object: '{"a": 1}' },
      CalcGrammar: { Sum: '1 + 2' },
    };

    const pkgResolved = resolveExamplesForTarget(map, {
      filePath: path.join(ws, 'lib', 'json.dart'),
      grammarName: 'JsonDefinition',
      ruleName: 'start',
      startRule: 'start',
      workspaceRoot: ws,
    });
    assert.deepEqual(pkgResolved, {
      key: 'package:my_pkg/json.dart#JsonDefinition',
      examples: [{ label: 'Object', input: '{"a": 1}' }],
    });

    const subRuleResolved = resolveExamplesForTarget(map, {
      filePath: path.join(ws, 'lib', 'json.dart'),
      grammarName: 'JsonDefinition',
      ruleName: 'number',
      startRule: 'start',
      workspaceRoot: ws,
    });
    assert.deepEqual(subRuleResolved, {
      key: 'lib/json.dart#JsonDefinition.number',
      examples: [],
    });

    const bareResolved = resolveExamplesForTarget(map, {
      filePath: path.join(ws, 'lib', 'calc.dart'),
      grammarName: 'CalcGrammar',
      workspaceRoot: ws,
    });
    assert.deepEqual(bareResolved, {
      key: 'CalcGrammar',
      examples: [{ label: 'Sum', input: '1 + 2' }],
    });
  });

  it('saves labelled examples, overwrites matching labels, updates matched keys in place, and prunes empty keys', () => {
    const ws = path.join(path.sep, 'repo');
    const target = {
      filePath: path.join(ws, 'lib', 'calc.dart'),
      grammarName: 'CalcGrammar',
      ruleName: 'start',
      startRule: 'start',
      workspaceRoot: ws,
    };

    const s1 = saveExampleForTarget({}, target, 'Add', '1 + 2');
    assert.deepEqual(s1.updated, {
      'lib/calc.dart#CalcGrammar': { Add: '1 + 2' },
    });
    assert.deepEqual(s1.examples, [{ label: 'Add', input: '1 + 2' }]);

    const s2 = saveExampleForTarget(s1.updated, target, 'Mul', '3 * 4');
    assert.deepEqual(s2.updated, {
      'lib/calc.dart#CalcGrammar': { Add: '1 + 2', Mul: '3 * 4' },
    });
    assert.equal(s2.examples[0].label, 'Add');

    // Overwriting an existing label updates its input in place.
    const overwritten = saveExampleForTarget(
      s2.updated,
      target,
      ' Add ',
      '10 + 20',
    );
    assert.deepEqual(overwritten.updated, {
      'lib/calc.dart#CalcGrammar': { Add: '10 + 20', Mul: '3 * 4' },
    });

    // Blank label or empty input are ignored.
    assert.deepEqual(
      saveExampleForTarget(s2.updated, target, '   ', '9').updated,
      s2.updated,
    );
    assert.deepEqual(
      saveExampleForTarget(s2.updated, target, 'Empty', '').updated,
      s2.updated,
    );

    // Updating a bare fallback key modifies it in place instead of duplicating.
    const bareSave = saveExampleForTarget(
      { CalcGrammar: { Ten: '10' } },
      target,
      'Twenty',
      '20',
    );
    assert.deepEqual(bareSave.updated, {
      CalcGrammar: { Ten: '10', Twenty: '20' },
    });

    // Removing by label and by input fallback deletes the key when empty.
    const r1 = removeExampleForTarget(s2.updated, target, { label: 'Add' });
    assert.deepEqual(r1.updated, {
      'lib/calc.dart#CalcGrammar': { Mul: '3 * 4' },
    });
    const r2 = removeExampleForTarget(r1.updated, target, { input: '3 * 4' });
    assert.deepEqual(r2.updated, {});
    assert.deepEqual(r2.examples, []);
  });
});
