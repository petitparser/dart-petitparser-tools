## 0.1.0

* Initial release of the shared pure-Dart static analysis core for PetitParser grammars.
* Symbolic parser evaluation (`SymbolicParserEvaluator`) supporting `GrammarDefinition`, mixins, `ExpressionBuilder`, parameterized `refN` helpers, `switch`-expression rules, and top-level parser variables.
* Tier 2 graph correctness linter (`GraphCorrectnessLinter`), bucketed `O(N)` duplicate detection (`DuplicateParserBucketIndex`), lazy `RuleAnalysis` (nullability, `FIRST`/`FOLLOW` sets, SCC cycles), and `UnitGraphCache`.
* Direct-from-`Parser` theme-aware Railroad SVG renderer (`RailroadSvgRenderer`), layered production dependency graph (`DependencyGraphModel` + `FastLayeredLayout`), fused single-pass Static Mode Play runner (`StaticPlayRunner`), min-depth DP sample generator (`SampleGenerator`), and workspace parser discovery (`ParserDiscovery`).
