# Upstream Proposal for `package:petitparser` Reflection, Optimizer & Resolution

This document captures concrete, backwards-compatible improvements identified while building `petitparser_tools`, ready to submit as upstream PRs to [`petitparser/dart-petitparser`](https://github.com/petitparser/dart-petitparser).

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

Downstream IDE tooling (`petitparser_tools` analyzer plugin, IDE/MCP server, custom linters) needs those exact parser nodes and branch indices to attach clickable `contextMessages`, highlight exact AST sub-expressions, and drive safe quick fixes (`SwapShadowedChoiceBranches`, `RemoveRepeatedChoiceBranch`, `RemoveUnreachableChoiceBranches`, `FlattenNestedChoice`, `MergeCharacterChoiceBranches`) without duplicating rule logic or parsing prose descriptions.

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
- Eliminates redundant rule re-implementation and brittle prose parsing in `petitparser_tools` and any third-party PetitParser tooling.

---

## 2. Bucketed `O(N)` `DuplicateParser` Lint & `RemoveDuplicate` Optimizer

### Current Limitation

Both `DuplicateParser` (`lib/src/reflection/internal/linter_rules.dart`) and `RemoveDuplicate` (`lib/src/reflection/internal/optimize_rules.dart`) compare every parser against every other parser in `analyzer.parsers` via `parser.isEqualTo(each)` — an `O(N²)` scan over the grammar graph.

On large real-world grammars (e.g., `DartGrammarDefinition` in `dart-petitparser-examples` with 245+ productions and thousands of parser nodes), pairwise `isEqualTo` scans dominate total reflection and optimization time.

### Proposed Improvement

Introduce an internal `Expando`-cached shallow structural bucket index keyed per `Analyzer` instance (already prototyped and verified for exact equivalence in `lib/src/static_analysis/fast_duplicate.dart`):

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

- **Equivalence:** Verified against PetitParser's built-in `DuplicateParser` and `RemoveDuplicate` across synthetic edge cases and large multi-hundred-node grammars (`test/static_analysis/visual_and_analysis_engines_test.dart`).
- **Performance:** ~15–20× speedup on 200+ rule grammars such as `DartGrammarDefinition`, bringing deduplication from hundreds of milliseconds down to single-digit milliseconds with identical output graphs.

---

## 3. Optional Labeling During Reference Resolution

### Current Limitation

In `lib/src/definition/resolve.dart`, `lib/src/definition/grammar.dart`, and `lib/src/definition/internal/reference.dart`:

- `resolve()` replaces every `ResolvableParser` (`ReferenceParser` created by `ref0`..`ref9`, and `SettableParser` created by `undefined()`) directly with its target parser.
- All production names and parametrized call identities are discarded at resolution time, leaving resolved graphs anonymous unless users manually wrap every rule with `.labeled(...)`.

In `petitparser_tools`, Live Mode currently works around this with `_resolveWithLabels` (`lib/src/server/live_runner.dart`), which pre-registers tear-offs for public zero-argument methods (`ref0(def.ruleName)`) and wraps matched references during dereferencing. That workaround is inherently incomplete:

- It cannot tear off private rules (e.g. `_expr`, `_token`) from outside the declaring library.
- It cannot enumerate arbitrary argument combinations for parametrized productions (`ref1`..`ref9`).
- It cannot intercept custom `build()` overrides that call `resolve(...)` directly.
- It cannot label `undefined()` / `SettableParser` boundaries created inside helper functions.

### Proposed Backwards-Compatible API

Keep default resolution unchanged (zero overhead in production) and add opt-in labeling hooks:

```dart
/// Resolves all parser references reachable through [parser] in place.
///
/// When [labeled] is `true`, wraps resolved references in a [LabeledParser]
/// using explicit labels or derived reference names. When [label] is provided,
/// it can override or suppress labels per [ResolvableParser].
@useResult
Parser<R> resolve<R>(
  Parser<R> parser, {
  bool labeled = false,
  String? Function(ResolvableParser<dynamic> parser)? label,
});
```

And mirror the optional parameters on `GrammarDefinition`:

```dart
@useResult
Parser<R> build({
  bool labeled = false,
  String? Function(ResolvableParser<dynamic> parser)? label,
}) => buildFrom<R>(ref0(start), labeled: labeled, label: label);

@useResult
Parser<T> buildFrom<T>(
  Parser<T> parser, {
  bool labeled = false,
  String? Function(ResolvableParser<dynamic> parser)? label,
}) => resolve<T>(parser, labeled: labeled, label: label);
```

Additional supporting options:

- Optional `String? label` parameter on `ref0`..`ref9` and `undefined()` so callers can attach portable explicit labels (which also work under dart2js/dart2wasm where function names are minified).
- When `labeled: true` and no explicit label is supplied, derive a default label on `ReferenceParser` (on the Dart VM, extracting the function/method name from `function` tear-offs, including private methods and top-level/local functions, and optionally appending compact argument previews for `ref1`..`ref9`, e.g. `token(",")`).
- Alternatively, expose a more general resolution hook (`Parser<T> Function<T>(ResolvableParser<T> source, Parser<T> target)? wrap`) if upstream prefers keeping labeling policy outside `resolve.dart`.

Resolution invariants to preserve:

1. **Unwind chained references in reverse order:** When `ref0(a)` resolves to `ref0(b)` which resolves to `body`, iterate the collected reference stack in reverse so each distinct reference boundary retains its own label.
2. **Cache labeled wrappers in `mapping`:** Store the wrapped `LabeledParser` in `mapping[reference]` so recursive self-references share the exact same wrapper node (preserving graph identity and avoiding infinite wrapping).
3. **Avoid duplicate labels:** If the resolved target is already a `LabeledParser` with the same `label`, reuse it instead of nesting another `LabeledParser`.

### Interaction with `optimize()`

`RemoveDelegate` in `optimize()` currently strips `LabeledParser` nodes unconditionally, which forces `petitparser_tools` to wrap optimize rules in `_KeepLabelOptimizeRule` (`lib/src/server/live_runner.dart`). Adding an optional `bool preserveLabels = false` flag to `optimize()` (and `RemoveDelegate`) keeps optimized grammars debuggable and profilable by production name without losing label boundaries.

### Impact

- Zero breaking changes and zero runtime overhead when `labeled` is left `false`.
- Removes the `_resolveWithLabels` and `_KeepLabelOptimizeRule` workarounds in `petitparser_tools` Live Mode.
- Makes `Labeled only` filtering, Trace, Profile, Diagnose, Backtrack, and the Time-Travel Debugger work accurately for private productions, parametrized productions (`ref1`..`ref9`), `undefined()` placeholders, and custom `build()` overrides.
- Equally useful outside the IDE for standalone `trace(grammar.build(labeled: true))` and `profile(grammar.build(labeled: true))` workflows.

---

## 4. `DuplicateParser` Minimum Subtree Size Threshold & Maximal-Subtree Suppression

### Current Limitation

In `lib/src/reflection/internal/linter_rules.dart`, `DuplicateParser` reports every equivalence class of structurally identical `Parser` nodes with `length >= 2`, regardless of size or containment. On real-world grammars (e.g., `DartGrammarDefinition`, `BibTeXDefinition`), this floods output with:

- Single leaf parsers (`char(',')`, `char('{')`, `any()`, `whitespace()`, `letter()`).
- Trivial single-combinator wrappers (`whitespace().star()`, `ref0(expr).optional()`, `letter().not()`).
- Cascading child diagnostics: whenever a parent subtree like `seq3(char('{'), ref0(body), char('}'))` is duplicated, `char('{')` and `char('}')` are also reported separately.

### Proposed Improvement

1. Add a named threshold constant (and optional constructor parameter) on `DuplicateParser`:

   ```dart
   class DuplicateParser extends LinterRule {
     /// Minimum local structural node count (counting each [LabeledParser]
     /// reference boundary as 1 atomic node) required to report a duplicate.
     static const int defaultMinSubtreeSize = 4;

     const DuplicateParser({
       this.minSubtreeSize = defaultMinSubtreeSize,
       super.title = 'Duplicate parser',
       ...
     });

     final int minSubtreeSize;
   }
   ```

2. Compute each candidate's **local subtree size**, counting nodes in its subtree without descending past nested `LabeledParser` rule boundaries so `ref0(rule)` counts as 1 node rather than the entire target production. Skip candidates with `size < minSubtreeSize`.
3. Apply **maximal-subtree suppression**: sort qualifying duplicate groups by descending local subtree size, maintain a `Set<Parser>.identity()` of strict local descendants of already-reported groups (again stopping at `LabeledParser` boundaries), and skip any candidate group whose instances are all already covered.

### Impact

- Eliminates leaf noise and cascading child duplicates while keeping meaningful structural duplicates (such as repeated `seq3(char('('), digit().plusString(), char(')'))` or repeated multi-step combinator chains).
- Configurable via `minSubtreeSize` for callers that prefer stricter or looser reporting.

---

## 5. `OverlappingChoice` PEG-Aware Inline Common-Prefix Detection

### Current Limitation

`OverlappingChoice` compares `analyzer.firstSet(branchI)` and `analyzer.firstSet(branchJ)` across arbitrary choice alternatives, including separate `ref0(...)` productions. In PEG grammars, ordered choice intentionally resolves overlapping `FIRST` sets via backtracking (for example, `float | integer`, `assign | call`, `keywordMessage | unaryMessage`, `multilineString | simpleString`, `uriAutolink | emailAutolink`). Factoring across named productions usually hurts readability and forces awkward AST plumbing, and branches like `uriAutolink | emailAutolink` do not even share a factorable prefix parser.

### Proposed Improvement

Restrict `OverlappingChoice` to **directly factorable inline common prefixes**:

1. Only inspect pairs `(i, j)` of reachable branches where both `children[i]` and `children[j]` are direct `SequentialParser` instances (do **not** unwrap `LabeledParser` rule boundaries) with non-empty `children`.
2. Continue skipping duplicate (`isEqualTo`) and shadowed (`_isShadowed`) pairs.
3. Report an issue when the leading children match structurally (`branchI.children.first.isEqualTo(branchJ.children.first)`), rather than comparing arbitrary transitive `FIRST` sets.

### Impact

- Eliminates cross-rule PEG false positives while preserving high-signal suggestions for directly factorable inline sequences (e.g., `seq2(char('a'), char('b')) | seq2(char('a'), char('c'))`).

---

## 6. `UnusedResult` & `UnnecessaryFlatten` Soundness & Boundary Respect

### Current Limitation

When run on resolved grammars with `LabeledParser` rule boundaries, both `UnusedResult` and `UnnecessaryFlatten` can cross production boundaries and blame callers for reusable rules:

- `UnusedResult` traverses into `ref0(...)` targets (e.g., `p.skip(before: ref0(hidden))` or `ref0(interrupt).not()`), and treats `WhereParser` as a discardable result transformation even though `.where(...)` is a filtering predicate that changes the accepted language and consumes its inner parser's result.
- `UnnecessaryFlatten` unwraps `LabeledParser` rule boundaries, flagging `ref0(ident).flatten()` whenever `ident` happens to currently return a `String` primitive.

### Proposed Improvement

- In `UnusedResult`: stop traversal at `LabeledParser` rule boundaries, `WhereParser`, `MapParser` with `hasSideEffects: true`, and `ContinuationParser`; remove `WhereParser` from the set of discardable result-producing parsers.
- In `UnnecessaryFlatten`: do **not** unwrap `LabeledParser` rule boundaries when inspecting `parser.delegate`.
