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

All Tier 2 rules share a single cached symbolic evaluation and `Analyzer` pass per library edit via `Expando<UnitGraphCache>`, attaching clickable secondary locations (`contextMessages`) for cycles, shadowed/repeated/unreachable branches, and nullable delegates:

- `left_recursion` — Direct or indirect cycle consuming no input (guaranteed stack overflow), with clickable cycle-hop `contextMessages`.
- `nullable_repeater` — Repeating parser (`star`/`plus`/`repeat`), `SeparatedRepeatingParser` with nullable separator, or `.trim(...)` with nullable trimmer (infinite loop).
- `unresolved_settable` — `undefined()` parser whose `.set(...)` was never called (always fails).
- `unnecessary_resolvable` — `ResolvableParser` / `undefined()` left un-resolved in a standalone parser graph outside `GrammarDefinition.build()`.
- `unreachable_choice` — Dead choice branches appearing after a nullable earlier branch, with a `contextMessage` pointing to the nullable branch.
- `shadowed_choice` — Earlier branch subsuming a later branch (e.g., `string('=') | string('==')`, `letter() | char('a')`, `a | seq2(a, b)`), with a `contextMessage` pointing to the shadowing branch.
- `repeated_choice` — Duplicate identical alternatives in the same `ChoiceParser`, with a `contextMessage` pointing to the first occurrence.
- `nullable_limit` — `starLazy`/`plusLazy`/`repeatLazy`/`starGreedy`/`plusGreedy`/`repeatGreedy` whose `limit` parser can match empty input.
- `nullable_lookahead` — `.and()` over a nullable parser (always succeeds) or `.not()` over a nullable parser (always fails).
- `unreachable_optional` — `.optional()` / `.optionalWith(...)` wrapping an already-nullable parser.

### Lints (Opt-In Under `diagnostics:`)

- `character_repeater` — `<char>.star().flatten()` / `plus` / `times` / `repeat` → `.starString()` / `.plusString()` / `.timesString()` / `.repeatString()`. *(Fix + Fix-all-in-file)*
- `unoptimized_flatten` — `.flatten()` without a `message:` argument. *(Fix)*
- `prefer_typed_ref` — Deprecated untyped `ref(...)` → `ref0`..`ref9`. *(Fix + Fix-all-in-file)*
- `prefer_typed_sequence` — `[a, b].toSequenceParser()` → `seq2(a, b)`..`seq9(...)` (upgrading simple `.map((v) => v[i])` to `.mapN(...)`). *(Fix)*
- `avoid_single_char_string` — `string('a')` → `char('a')` (and `unicode: true` for astral runes). *(Fix + Fix-all-in-file)*
- `missing_end_on_start` — Concrete `GrammarDefinition.start()` missing `.end()` or `endOfInput()`. *(Fix)*
- `avoid_dynamic_parser_type` — Raw `Parser` or `Parser<dynamic>` return types on grammar productions.

## Quick Assists

- `[a, b].toSequenceParser()` ↔ `seq2(a, b)`..`seq9(...)` (upgrading `.map((v) => v[i])` to `.mapN(...)`)
- `a & b` ↔ `seq2(a, b)`..`seq9(...)` (upgrading `.map((v) => v[i])` to `.mapN(...)`)
- `a | b` ↔ `[a, b].toChoiceParser()`
- `.plus().flatten()` ↔ `.plusString()` (and `star`/`times`/`repeat` variants)
- Wrap any `Parser` expression with `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.and()`, `.not()`, or `.skip()`, and unwrap `.trim()`, `.flatten()`, `.token()`, `.optional()`, `.star()`, `.plus()`, `.end()`, `.skip(...)`, `.and()`, or `.not()`.
