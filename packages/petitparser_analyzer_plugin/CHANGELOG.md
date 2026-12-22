## 0.1.0

* Initial release of the Dart `analysis_server_plugin` for PetitParser grammars.
* 16 default-on Tier 1 AST and Tier 2 symbolic-graph warning rules (left recursion, nullable repeaters, invalid patterns/repeat bounds/pick indices, direct calls, `ExpressionBuilder` misuse, shadowed/repeated/unreachable choices, unused productions, and more) with clickable `contextMessages`.
* 15 opt-in performance and idiomatic lint rules configurable under `plugins.petitparser_analyzer_plugin.diagnostics`.
* 18 quick fixes (with "Fix all in file" support) and 24 combinator/production refactoring assists.
