# petitparser_analyzer_plugin

First-party Dart 3.10+ `analysis_server_plugin` providing static warnings, opt-in lints, quick fixes, and quick assists for [PetitParser](https://pub.dev/packages/petitparser).

## Quick Setup

Add two lines to your project's root `analysis_options.yaml` (no `pubspec.yaml` changes required):

```yaml
plugins:
  petitparser_analyzer_plugin: ^0.1.0
```

Or run `petitparser_tools init` (add `--recommended` to also enable opt-in performance and idiomatic lint rules).

## Rules (Milestone 1 — Tier 1 Resolved AST)

### Warnings (Enabled by Default)

- `invalid_pattern` — Empty patterns, reversed ranges (`'z-a'`), ambiguous middle dashes (`'a-z-9'`), duplicate characters, and invalid `char()`/`range()` lengths.
- `invalid_repeat_bounds` — Negative, inverted (`max < min`), or zero repetition bounds on `repeat*` / `times*`.
- `invalid_pick_or_permute_index` — Out-of-bounds indices on `.pick()` / `.permute()` for fixed-length sequences and repeaters.
- `direct_call_in_grammar` — Direct calls `foo()` instead of `ref0(foo)`..`ref9(...)` inside `GrammarDefinition` subclasses and mixins. *(Fix + Fix-all-in-file)*
- `expression_builder_misuse` — Local `ExpressionBuilder` missing `.primitive(...)`, never finalized with `.build()`, or creating empty `.group()` calls.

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
