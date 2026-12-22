# petitparser_static_analysis

Shared pure-Dart static analysis core for PetitParser tooling.

## Milestone 1 Surface

- `PetitParserTypeChecker`: Resolved `Element` and `DartType` checks for `package:petitparser`, including fast `usesPetitParser(LibraryElement)` early-exit gating (supporting direct, aliased, and re-exported barrel imports) and `importPrefixFor(...)`.
- `ConstantEval`: Pure public-API constant evaluation over resolved analyzer AST nodes (`String`, `int`, `bool`, `null`, `List<int>`).
- `PatternValidator`: Static validator for `pattern(...)`, `range(...)`, and `char(...)` arguments (empty patterns, reversed ranges, ambiguous middle dashes, duplicate/covered characters, invalid lengths, and `unicode: true` handling).
