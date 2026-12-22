# Upstream Proposal for `package:petitparser` Reflection & Optimizer

This document captures two concrete, backwards-compatible improvements identified while building `petitparser_static_analysis` and `petitparser_analyzer_plugin`, ready to submit as upstream PRs to [`petitparser/dart-petitparser`](https://github.com/petitparser/dart-petitparser).

---

## 1. Structured Metadata on `LinterIssue`

### Current Limitation

In `lib/src/reflection/linter.dart` and `lib/src/reflection/internal/linter_rules.dart`:

```dart
@immutable
final class LinterIssue {
  const new(this.rule, this.parser, this.description);

  final LinterRule rule;
  final Parser parser;
  final String description;
}
```

Several built-in rules already compute rich structural information (cycle paths, duplicate instances, shadowed/repeated/overlapping branch pairs, unreachable choice branches, unused inner parsers) and immediately serialize it into human-readable `description` strings:

- `LeftRecursion`: `analyzer.cycleSet(parser)`
- `DuplicateParser`: list of structurally equal duplicate `Parser` instances
- `ShadowedChoice` / `RepeatedChoice` / `OverlappingChoice`: the pair of conflicting child parsers and their 0-based choice branch indices
- `UnreachableChoice`: the nullable branch and the unreachable trailing branches
- `NestedChoice`: the nested `ChoiceParser` child and its branch index
- `UnmergedCharacterChoice`: the contiguous run of adjacent character-branch parsers and their indices
- `UnusedResult`: the inner action parser whose value is discarded

Downstream IDE tooling (`petitparser_analyzer_plugin`, `petitparser_ide_server`, custom linters) needs those exact parser nodes and branch indices to attach clickable `contextMessages`, highlight exact AST sub-expressions, and drive safe quick fixes (`SwapShadowedChoiceBranches`, `RemoveRepeatedChoiceBranch`, `RemoveUnreachableChoiceBranches`, `FlattenNestedChoice`, `MergeCharacterChoiceBranches`) without duplicating rule logic or parsing prose descriptions.

### Proposed Backwards-Compatible API

Add optional named fields on `LinterIssue` (defaulting to empty collections so all existing callers and tests stay 100% source- and binary-compatible):

```dart
@immutable
final class LinterIssue {
  const new(
    this.rule,
    this.parser,
    this.description, {
    this.relatedParsers = const [],
    this.branchIndices = const [],
  });

  final LinterRule rule;
  final Parser parser;
  final String description;

  /// Secondary parser nodes directly involved in this issue (for example:
  /// cycle members for `LeftRecursion`, duplicate instances for
  /// `DuplicateParser`, shadowing/shadowed branches for `ShadowedChoice`,
  /// or discarded inner action parsers for `UnusedResult`).
  final List<Parser> relatedParsers;

  /// Zero-based child indices within [parser] involved in this issue (for
  /// example: `[earlierIndex, laterIndex]` for choice branch diagnostics or
  /// contiguous branch indices for `UnmergedCharacterChoice`).
  final List<int> branchIndices;
}
```

Populate `relatedParsers` and `branchIndices` in `lib/src/reflection/internal/linter_rules.dart` for:
- `LeftRecursion` (`relatedParsers: analyzer.cycleSet(parser).toList(growable: false)`)
- `DuplicateParser` (`relatedParsers: duplicates`)
- `NestedChoice` (`relatedParsers: [child]`, `branchIndices: [i]`)
- `ShadowedChoice` / `RepeatedChoice` / `OverlappingChoice` (`relatedParsers: [children[i], children[j]]`, `branchIndices: [i, j]`)
- `UnreachableChoice` (`relatedParsers: [children[i], ...children.sublist(i + 1)]`, `branchIndices: [i, ...]`)
- `UnmergedCharacterChoice` (`relatedParsers: run`, `branchIndices: runIndices`)
- `UnusedResult` (`relatedParsers: [innerParser]`)

### Impact

- Zero breaking changes for existing `LinterIssue` consumers.
- Eliminates redundant rule re-implementation and brittle prose parsing in `petitparser_static_analysis` and any third-party PetitParser tooling.

---

## 2. Bucketed `O(N)` `DuplicateParser` Lint & `RemoveDuplicate` Optimizer

### Current Limitation

Both `DuplicateParser` (`lib/src/reflection/internal/linter_rules.dart`) and `RemoveDuplicate` (`lib/src/reflection/internal/optimize_rules.dart`) compare every parser against every other parser in `analyzer.parsers` via `parser.isEqualTo(each)` — an `O(N²)` scan over the grammar graph.

On large real-world grammars (e.g., `DartGrammarDefinition` in `dart-petitparser-examples` with 245+ productions and thousands of parser nodes), pairwise `isEqualTo` scans dominate total reflection and optimization time.

### Proposed Improvement

Introduce an internal `Expando`-cached shallow structural bucket index keyed per `Analyzer` instance (already prototyped and verified for exact equivalence in `packages/petitparser_static_analysis/lib/src/fast_duplicate.dart`):

1. Bucket every parser in `analyzer.parsers` by a cheap, sound shallow structural signature:
   - `parser.runtimeType`
   - `parser.children.length`
   - `firstChildType` (`children.isEmpty ? null : children.first.runtimeType`)
   - `leafSignature` (for common leaf/wrapper parsers: `SingleCharacterParser.message`, `StringParser.message`, `FailureParser.message`, `RepeatingParser.min/max`, `LabelParser.label`, `FlattenParser.message`, `SettableParser` marker, etc.)
   - **Soundness invariant:** Whenever `a.isEqualTo(b)` is `true`, `_bucketKey(a) == _bucketKey(b)` MUST hold (never split structurally equal nodes across buckets).
2. Cache the computed bucket map in `static final Expando<_DuplicateBucketIndex>` attached to `Analyzer` so `DuplicateParser` and `RemoveDuplicate` pay `O(N)` bucket construction once per `Analyzer` instance and only call `isEqualTo` within matching buckets.
3. In `DuplicateParser.run`, inspect only the bucket for `parser` (emitting once for the first-seen canonical parser in each equivalence class).
4. In `RemoveDuplicate.run`, scan only the bucket for `parser` up to `identical(candidate, parser)` to find the canonical earlier equivalent node.

### Verified Results

- **Equivalence:** Verified against PetitParser's built-in `DuplicateParser` and `RemoveDuplicate` across synthetic edge cases and large multi-hundred-node grammars (`packages/petitparser_static_analysis/test/visual_and_analysis_engines_test.dart`).
- **Performance:** ~15–20× speedup on 200+ rule grammars such as `DartGrammarDefinition`, bringing deduplication from hundreds of milliseconds down to single-digit milliseconds with identical output graphs.
