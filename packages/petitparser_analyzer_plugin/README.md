# petitparser_analyzer_plugin

First-party Dart 3.14+ `analysis_server_plugin` providing static warnings, opt-in lints, quick fixes, and quick assists for [PetitParser](https://pub.dev/packages/petitparser).

## Quick Setup

Add two lines to your project's root `analysis_options.yaml` (no `pubspec.yaml` changes required):

```yaml
plugins:
  petitparser_analyzer_plugin: ^0.1.0
```

Or run `petitparser_tools init` (add `--recommended` to also enable opt-in performance and idiomatic lint rules).

## Rules

Rule codes omit any redundant `petitparser_` prefix because Dart's `analysis_server_plugin` already namespaces them under `plugins: petitparser_analyzer_plugin: diagnostics:` and `// ignore: petitparser_analyzer_plugin/<rule>`.

### Tier 1 Warnings — Resolved AST (Enabled by Default)

- `invalid_pattern` — Empty patterns, reversed ranges (`'z-a'`), ambiguous middle dashes (`'a-z-9'`), duplicate characters, and invalid `char()`/`range()` lengths.
- `invalid_repeat_bounds` — Negative, inverted (`max < min`), or zero repetition bounds on `repeat*` / `times*`.
- `invalid_pick_or_permute_index` — Out-of-bounds indices on `.pick()` / `.permute()` for fixed-length sequences and repeaters.
- `direct_call_in_grammar` — Direct calls `foo()` instead of `ref0(foo)`..`ref9(...)` inside `GrammarDefinition` subclasses and mixins. *(Fix + Fix-all-in-file)*
- `expression_builder_misuse` — Local `ExpressionBuilder` missing `.primitive(...)`, never finalized with `.build()`, or creating empty `.group()` calls.

### Tier 2 Warnings — Symbolic Graph via `Analyzer` (Enabled by Default)

All Tier 2 rules share a single cached symbolic evaluation and `Analyzer` pass per library edit via `Expando<UnitGraphCache>`, attaching clickable secondary locations (`contextMessages`) for cycles, shadowed/repeated/unreachable branches, and nullable delegates. Cross-library mixins outside the defining library conservatively degrade to `OpaqueParser` inside the synchronous Dart Analysis Server (completing in `1–5 ms` on 245-production grammars like `DartGrammarDefinition` with zero false positives, since `session.getParsedUnit` returns unresolved ASTs and full async `getResolvedLibrary` exceeds the `< 250 ms` analyzer-plugin budget); full cross-library resolution is handled asynchronously by `petitparser_ide_server`.

- `left_recursion` — Direct or indirect cycle consuming no input (guaranteed stack overflow), with clickable cycle-hop `contextMessages`.
- `nullable_repeater` — Repeating parser (`star`/`plus`/`repeat`), `SeparatedRepeatingParser` with nullable separator, or `.trim(...)` with nullable trimmer (infinite loop).
- `unresolved_settable` — `undefined()` parser whose `.set(...)` was never called (always fails).
- `unnecessary_resolvable` — `ResolvableParser` / `undefined()` left un-resolved in a standalone parser graph outside `GrammarDefinition.build()`.
- `unreachable_choice` — Dead choice branches appearing after a nullable earlier branch, with a `contextMessage` pointing to the nullable branch. *(Fix)*
- `shadowed_choice` — Earlier branch subsuming a later branch (e.g., `string('=') | string('==')`, `letter() | char('a')`, `a | seq2(a, b)`), with a `contextMessage` pointing to the shadowing branch. *(Fix)*
- `repeated_choice` — Duplicate identical alternatives in the same `ChoiceParser`, with a `contextMessage` pointing to the first occurrence. *(Fix + Fix-all-in-file)*
- `nullable_limit` — `starLazy`/`plusLazy`/`repeatLazy`/`starGreedy`/`plusGreedy`/`repeatGreedy` whose `limit` parser can match empty input.
- `nullable_lookahead` — `.and()` over a nullable parser (always succeeds) or `.not()` over a nullable parser (always fails). *(Fix for `.and()`)*
- `unreachable_optional` — `.optional()` / `.optionalWith(...)` wrapping an already-nullable parser. *(Fix + Fix-all-in-file for `.optional()`)*
- `unused_production` — Non-private, non-`@override` production method in a concrete `GrammarDefinition` never reachable from `start()` (skipped on mixins, abstract classes, and external `build(start: ...)` targets). *(Fix)*

### Lints (Opt-In Under `diagnostics:`)

#### Tier 1 AST Lints
- `character_repeater` — `<char>.star().flatten()` / `plus` / `times` / `repeat` → `.starString()` / `.plusString()` / `.timesString()` / `.repeatString()`. *(Fix + Fix-all-in-file)*
- `unoptimized_flatten` — `.flatten()` without a `message:` argument. *(Fix)*
- `prefer_typed_ref` — Deprecated untyped `ref(...)` → `ref0`..`ref9`. *(Fix + Fix-all-in-file)*
- `prefer_typed_sequence` — `[a, b].toSequenceParser()` → `seq2(a, b)`..`seq9(...)` (upgrading simple `.map((v) => v[i])` to `.mapN(...)`). *(Fix)*
- `avoid_single_char_string` — `string('a')` → `char('a')` (and `unicode: true` for astral runes). *(Fix + Fix-all-in-file)*
- `missing_end_on_start` — Concrete `GrammarDefinition.start()` missing `.end()` or `endOfInput()`. *(Fix)*
- `avoid_dynamic_parser_type` — Raw `Parser` or `Parser<dynamic>` return types on grammar productions.

#### Tier 2 Symbolic-Graph Lints (Lazily Computed When Enabled)
- `unnecessary_flatten` — `.flatten()` without a custom `message:` wrapping a parser that already returns the matched `String`. *(Fix + Fix-all-in-file)*
- `nested_choice` — `ChoiceParser` directly containing another `ChoiceParser` with a compatible `failureJoiner`. *(Fix + Fix-all-in-file)*
- `unmerged_character_choice` — Two or more adjacent `SingleCharacterParser` alternatives in a choice that can merge into `anyOf(...)` / `pattern(...)`. *(Fix)*
- `merge_string_sequence` — `seqN(char('a'), string('bc'), ...).flatten(message: '...')` collapsible into a single `string('abc', message: '...')`. *(Fix)*
- `unused_result` — `.flatten()`, `.trim()`, `.skip()`, `.not()`, or `.constant()` discarding inner result-producing parsers (`.map`, `.where`, `.pick`, `.permute`, `.token`, `.cast`, `.flatten`) where `!hasSideEffects`, with clickable `contextMessages`.
- `redundant_skip_or_trim` — No-op `.skip()` with both `before` and `after` omitted/epsilon, or doubly-nested `.trim()` with identical trimmers. *(Fix + Fix-all-in-file)*
- `duplicate_parser` — Structurally identical parser instances built multiple times in the same grammar (bucketed `O(N)` grouping), with clickable `contextMessages`.
- `overlapping_choice` — Choice branches sharing identical `FIRST` sets (common-prefix factoring opportunity), with clickable `contextMessages`.

## Quick Assists

- `[a, b].toSequenceParser()` ↔ `seq2(a, b)`..`seq9(...)` (upgrading `.map((v) => v[i])` to `.mapN(...)`)
- `a & b` ↔ `seq2(a, b)`..`seq9(...)` (upgrading `.map((v) => v[i])` to `.mapN(...)`)
- `a | b` ↔ `[a, b].toChoiceParser()`
- `.plus().flatten()` ↔ `.plusString()` (and `star`/`times`/`repeat` variants)
- Wrap any `Parser` expression with `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.and()`, `.not()`, or `.skip()`, and unwrap `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.skip(...)`, `.and()`, or `.not()`.
- Extract any selected `Parser<T>` expression in a `GrammarDefinition` or grammar mixin into a sibling production method with automatic `ref0`..`ref9` parameter capture.
- Inline a non-recursive `ref0(helper)` call site with the target production body (adding precedence parentheses when needed).
- Move a choice branch up or down inside `[...].toChoiceParser()`, `a | b`, or `a.or(b)` while preserving formatting and comments.
- Wrap a standalone top-level `Parser<T> myParser()` function in a `class MyParserGrammarDefinition extends GrammarDefinition<T>` scaffold.
