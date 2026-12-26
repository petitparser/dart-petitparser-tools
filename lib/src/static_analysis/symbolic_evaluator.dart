import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:petitparser/petitparser.dart';
import 'package:petitparser/reflection.dart';

import 'constant_eval.dart';
import 'opaque_parser.dart';
import 'parser_origin_map.dart';
import 'type_checker.dart';

/// Hard evaluation budgets preventing pathological compile-time blowups on
/// adversarial or huge grammars.
abstract final class EvaluationBudgets {
  /// Maximum nested expansion depth for parametrized `ref1`..`ref9`
  /// parsers.
  static const int maxParametrizedDepth = 32;

  /// Maximum elements unrolled from constant lists or collection-`for` loops.
  static const int maxCollectionUnroll = 256;

  /// Maximum freshly allocated [Parser] nodes per grammar or standalone root
  /// before degrading further allocations to [OpaqueParser].
  static const int maxNodesPerGrammar = 5000;
}

/// An evaluated `GrammarDefinition` subclass or `mixin ... on GrammarDefinition`.
final class EvaluatedGrammar {
  /// Creates an [EvaluatedGrammar].
  EvaluatedGrammar({
    required this.name,
    required this.filePath,
    required this.isMixin,
    this.isAbstract = false,
    this.isImplicit = false,
    this.hasExternalMixin = false,
    required this.declarationSpan,
    required this.rules,
    required this.startRuleKey,
    this.declaredRuleKeys = const {},
    this.overriddenRuleKeys = const {},
    this.externallyReferencedRuleKeys = const {},
    this.astReachableRuleKeys = const {},
    this.parametrizedRules = const {},
    this.ruleTypes = const {},
    required this.unresolvedUserSettables,
    required this.skippedActionKinds,
    required this.origins,
  });

  /// Class or mixin name (or root parser name for implicit top-level grammars).
  final String name;

  /// Declaring file path.
  final String filePath;

  /// `true` for `mixin ... on GrammarDefinition`, `false` for concrete/abstract
  /// classes extending `GrammarDefinition` or implicit parser groups.
  final bool isMixin;

  /// `true` when this grammar class is declared `abstract`.
  final bool isAbstract;

  /// `true` when synthesized from directly-referencing top-level parser
  /// variables/getters/functions (such as `uri.dart`) or non-grammar class
  /// parser fields/getters/methods rather than an explicit `GrammarDefinition`.
  final bool isImplicit;

  /// `true` when at least one effective parser (including `start()`) comes
  /// from an external library outside the evaluated compilation units.
  final bool hasExternalMixin;

  /// Source span of the class or mixin name token.
  final AstSpan declarationSpan;

  /// Evaluated non-parametrized parsers mapped to their [LabeledParser]
  /// boundary wrappers.
  final Map<RuleKey, LabeledParser<Object?>> rules;

  /// Key of the `start` parser, or `null` if absent (e.g., mixins or
  /// abstract base classes).
  final RuleKey? startRuleKey;

  /// Non-parametrized parsers declared directly on this class or mixin
  /// (as opposed to inherited from a superclass or mixin).
  final Set<RuleKey> declaredRuleKeys;

  /// Parsers marked with `@override` or overriding a superclass/mixin
  /// member.
  final Set<RuleKey> overriddenRuleKeys;

  /// Parsers referenced from outside the grammar within the same library
  /// (for example via `build(start: grammar.rule)` or
  /// `buildFrom(ref0(grammar.rule))`).
  final Set<RuleKey> externallyReferencedRuleKeys;

  /// Parsers transitively referenced at the Dart AST level from `start()`
  /// (or any externally referenced entry point), including references inside
  /// parametrized parsers, `switch` expressions, collection-`if` elements,
  /// and
  /// other constructs that symbolically evaluate to [OpaqueParser].
  final Set<RuleKey> astReachableRuleKeys;

  /// Parametrized parsers (`ref1`..`ref9`) mapped to their required
  /// parameter count.
  final Map<RuleKey, int> parametrizedRules;

  /// Static Dart return/value types (e.g. `Parser<String>`) keyed by [RuleKey].
  final Map<RuleKey, String> ruleTypes;

  /// User-written `undefined()` [SettableParser]s that were never `.set(...)`
  /// prior to `GrammarDefinition` placeholder resolution.
  final List<SettableParser<Object?>> unresolvedUserSettables;

  /// Action/opaque kinds encountered during evaluation (`.map`, `.where`,
  /// `.callCC`, `.optionalWith`, `opaque`).
  final Set<String> skippedActionKinds;

  /// Shared origin map for this compilation unit.
  final ParserOriginMap origins;

  /// The root `start` parser wrapper, if present.
  LabeledParser<Object?>? get startParser =>
      startRuleKey == null ? null : rules[startRuleKey];
}

/// Structural declaration or instantiation site of an
/// [EvaluatedStandaloneParser].
enum StandaloneParserKind {
  /// Top-level `Parser` variable or getter.
  topLevelVariable,

  /// Top-level function returning a `Parser`.
  topLevelFunction,

  /// Class or mixin `Parser` field or getter.
  classField,

  /// Class or mixin method returning a `Parser`.
  classMethod,

  /// Local `Parser` variable inside a function or method body.
  localVariable,

  /// Inline parser constructed and invoked directly (for example `.parse()`).
  inlineInvocation,

  /// Inline `GrammarDefinition.build()` / `buildFrom()` invocation.
  grammarBuildCall,
}

/// An evaluated standalone `Parser` root outside `GrammarDefinition`.
final class EvaluatedStandaloneParser {
  /// Creates an [EvaluatedStandaloneParser].
  EvaluatedStandaloneParser({
    required this.name,
    required this.filePath,
    required this.origin,
    required this.parser,
    required this.skipUnnecessaryResolvable,
    this.ignoredUnnecessaryResolvables = const {},
    required this.unresolvedUserSettables,
    required this.skippedActionKinds,
    this.kind = StandaloneParserKind.topLevelVariable,
    this.enclosingName,
    this.isInsideLoop = false,
    this.isRebuiltPerCall = false,
  });

  /// Variable, function, or call label for reporting.
  final String name;

  /// Declaring file path.
  final String filePath;

  /// Source span of the declaration or expression root.
  final AstSpan origin;

  /// Evaluated root [Parser] instance.
  final Parser<Object?> parser;

  /// `true` when `unnecessary_resolvable` should be skipped for this root
  /// (e.g., a factory returning `SettableParser` by design or a top-level
  /// recursive function resolved via `resolve(ref0(...))` elsewhere in the
  /// library).
  final bool skipUnnecessaryResolvable;

  /// Specific [ResolvableParser]s skipped by `unnecessary_resolvable` (such as
  /// direct self-cycles where `resolve(...)` was called and threw `StateError`).
  final Set<ResolvableParser<Object?>> ignoredUnnecessaryResolvables;

  /// User-written `undefined()` [SettableParser]s observed as unset before any
  /// `resolve(...)` call stripped them.
  final List<SettableParser<Object?>> unresolvedUserSettables;

  /// Action/opaque kinds encountered during evaluation.
  final Set<String> skippedActionKinds;

  /// Kind of declaration or inline instantiation site.
  final StandaloneParserKind kind;

  /// Enclosing class, mixin, method, or function name (if any).
  final String? enclosingName;

  /// `true` when constructed or invoked inside a loop (`for`/`while`/`do`).
  final bool isInsideLoop;

  /// `true` when constructed freshly inside a non-parser-returning executable
  /// body or closure on every call instead of being cached.
  final bool isRebuiltPerCall;
}

/// Result of symbolically evaluating all PetitParser grammars and standalone
/// parsers in a Dart library/unit.
final class SymbolicEvaluationResult {
  /// Creates a [SymbolicEvaluationResult].
  SymbolicEvaluationResult({
    required this.grammars,
    required this.standaloneParsers,
    required this.origins,
  });

  /// All `GrammarDefinition` classes and mixins discovered in the evaluated
  /// units.
  final List<EvaluatedGrammar> grammars;

  /// All standalone `Parser` declarations and `.parse()` roots outside
  /// `GrammarDefinition`.
  final List<EvaluatedStandaloneParser> standaloneParsers;

  /// Shared collision-free origin map across all evaluated graphs.
  final ParserOriginMap origins;
}

/// Symbolically evaluates resolved Dart PetitParser ASTs directly into live
/// `package:petitparser` [Parser] graphs plus a collision-free
/// [ParserOriginMap].
abstract final class SymbolicParserEvaluator {
  /// Evaluates [unit] (and optional sibling [allUnits] from `RuleContext` so
  /// `part` files and same-library mixins resolve completely).
  ///
  /// Pass additional resolved [supplementaryUnits] from imported libraries
  /// (e.g., via `AnalysisSession.getResolvedLibrary` in `petitparser_ide_server`)
  /// to resolve cross-library `mixin ... on GrammarDefinition` hierarchies,
  /// base `GrammarDefinition` classes, and imported helper parsers without
  /// emitting declarations from those imported libraries as top-level results.
  static SymbolicEvaluationResult evaluate(
    CompilationUnit unit, {
    Iterable<CompilationUnit>? allUnits,
    Iterable<CompilationUnit> supplementaryUnits = const [],
    bool includeInlineCodeParsers = false,
  }) {
    final primaryUnits = allUnits == null
        ? [unit]
        : allUnits.toList(growable: false);
    final index = _LibraryAstIndex.build(
      primaryUnits,
      supplementaryUnits: supplementaryUnits.toList(growable: false),
    );
    final runner = _EvaluatorSession(
      index,
      includeInlineCodeParsers: includeInlineCodeParsers,
    );
    return runner.evaluateAll();
  }
}

/// Indexed AST declarations across all primary units of a library (defining
/// unit + `part` files) plus optional cross-library [supplementaryUnits].
final class _LibraryAstIndex {
  _LibraryAstIndex._({
    required this.primaryUnits,
    required this.units,
    required this.unitPaths,
    required this.classes,
    required this.classFilePaths,
    required this.mixins,
    required this.mixinFilePaths,
    required this.methods,
    required this.methodFilePaths,
    required this.topLevelFunctions,
    required this.topLevelFunctionPaths,
    required this.topLevelGetters,
    required this.topLevelGetterPaths,
    required this.topLevelVariables,
    required this.topLevelVariablePaths,
    required this.fields,
    required this.fieldPaths,
    required this.classGetters,
    required this.classGetterPaths,
    required this.resolvedElements,
    required this.resolvedRefFunctions,
    required this.mutatedOrEscapedSettables,
    required this.externallyReferencedMethods,
  });

  final List<CompilationUnit> primaryUnits;
  final List<CompilationUnit> units;
  final Map<CompilationUnit, String> unitPaths;
  final Map<ClassElement, ClassDeclaration> classes;
  final Map<ClassElement, String> classFilePaths;
  final Map<MixinElement, MixinDeclaration> mixins;
  final Map<MixinElement, String> mixinFilePaths;
  final Map<MethodElement, MethodDeclaration> methods;
  final Map<MethodElement, String> methodFilePaths;
  final Map<TopLevelFunctionElement, FunctionDeclaration> topLevelFunctions;
  final Map<TopLevelFunctionElement, String> topLevelFunctionPaths;
  final Map<GetterElement, FunctionDeclaration> topLevelGetters;
  final Map<GetterElement, String> topLevelGetterPaths;
  final Map<TopLevelVariableElement, VariableDeclaration> topLevelVariables;
  final Map<TopLevelVariableElement, String> topLevelVariablePaths;
  final Map<FieldElement, VariableDeclaration> fields;
  final Map<FieldElement, String> fieldPaths;
  final Map<GetterElement, MethodDeclaration> classGetters;
  final Map<GetterElement, String> classGetterPaths;

  /// Elements explicitly passed to `resolve(...)` or `buildFrom(...)` anywhere
  /// in the library (used to avoid flagging intermediate variables).
  final Set<Element> resolvedElements;

  /// Top-level functions referenced via `ref0`..`ref9` inside `resolve(...)` /
  /// `buildFrom(...)` (including transitive `refN` callees), so standalone
  /// recursive function definitions don't trigger false `unnecessary_resolvable`.
  final Set<TopLevelFunctionElement> resolvedRefFunctions;

  /// Top-level variables or class fields whose `.set(...)` is called or that
  /// escape into an un-evaluated call anywhere in the library.
  final Set<Element> mutatedOrEscapedSettables;

  /// `GrammarDefinition` parser methods referenced externally (e.g. via
  /// `build(start: d.rule)` or `ref0(d.rule)` outside the class).
  final Set<MethodElement> externallyReferencedMethods;

  static _LibraryAstIndex build(
    List<CompilationUnit> primaryUnits, {
    List<CompilationUnit> supplementaryUnits = const [],
  }) {
    final seenUnits = Set<CompilationUnit>.identity();
    final units = <CompilationUnit>[
      for (final unit in primaryUnits)
        if (seenUnits.add(unit)) unit,
      for (final unit in supplementaryUnits)
        if (seenUnits.add(unit)) unit,
    ];
    final unitPaths = <CompilationUnit, String>{};
    final classes = <ClassElement, ClassDeclaration>{};
    final classFilePaths = <ClassElement, String>{};
    final mixins = <MixinElement, MixinDeclaration>{};
    final mixinFilePaths = <MixinElement, String>{};
    final methods = <MethodElement, MethodDeclaration>{};
    final methodFilePaths = <MethodElement, String>{};
    final topLevelFunctions = <TopLevelFunctionElement, FunctionDeclaration>{};
    final topLevelFunctionPaths = <TopLevelFunctionElement, String>{};
    final topLevelGetters = <GetterElement, FunctionDeclaration>{};
    final topLevelGetterPaths = <GetterElement, String>{};
    final topLevelVariables = <TopLevelVariableElement, VariableDeclaration>{};
    final topLevelVariablePaths = <TopLevelVariableElement, String>{};
    final fields = <FieldElement, VariableDeclaration>{};
    final fieldPaths = <FieldElement, String>{};
    final classGetters = <GetterElement, MethodDeclaration>{};
    final classGetterPaths = <GetterElement, String>{};
    final resolvedElements = <Element>{};
    final resolvedRefFunctions = <TopLevelFunctionElement>{};
    final mutatedOrEscapedSettables = <Element>{};
    final externallyReferencedMethods = <MethodElement>{};

    for (final unit in units) {
      final path = unit.declaredFragment?.source.fullName ?? '';
      unitPaths[unit] = path;
      unit.accept(
        _ResolveArgCollector(
          resolvedElements: resolvedElements,
          resolvedRefFunctions: resolvedRefFunctions,
          mutatedOrEscapedSettables: mutatedOrEscapedSettables,
          externallyReferencedMethods: externallyReferencedMethods,
        ),
      );

      for (final decl in unit.declarations) {
        if (decl is ClassDeclaration) {
          final classElement = decl.declaredFragment?.element;
          if (classElement != null) {
            classes[classElement] = decl;
            classFilePaths[classElement] = path;
          }
          final body = decl.body;
          if (body is BlockClassBody) {
            _indexMembers(
              body.members,
              path,
              methods,
              methodFilePaths,
              fields,
              fieldPaths,
              classGetters,
              classGetterPaths,
            );
          }
        } else if (decl is MixinDeclaration) {
          final mixinElement = decl.declaredFragment?.element;
          if (mixinElement != null) {
            mixins[mixinElement] = decl;
            mixinFilePaths[mixinElement] = path;
          }
          _indexMembers(
            decl.body.members,
            path,
            methods,
            methodFilePaths,
            fields,
            fieldPaths,
            classGetters,
            classGetterPaths,
          );
        } else if (decl is FunctionDeclaration) {
          final fnElement = decl.declaredFragment?.element;
          if (fnElement is TopLevelFunctionElement) {
            topLevelFunctions[fnElement] = decl;
            topLevelFunctionPaths[fnElement] = path;
          } else if (fnElement is GetterElement && decl.isGetter) {
            topLevelGetters[fnElement] = decl;
            topLevelGetterPaths[fnElement] = path;
          }
        } else if (decl is TopLevelVariableDeclaration) {
          for (final variable in decl.variables.variables) {
            final varElement = variable.declaredFragment?.element;
            if (varElement is TopLevelVariableElement) {
              topLevelVariables[varElement] = variable;
              topLevelVariablePaths[varElement] = path;
            }
          }
        }
      }
    }

    // Expand `resolvedRefFunctions` transitively through `ref0`..`ref9` edges
    // between top-level functions in this library.
    final queue = <TopLevelFunctionElement>[...resolvedRefFunctions];
    for (var i = 0; i < queue.length; i++) {
      final decl = topLevelFunctions[queue[i]];
      if (decl == null) continue;
      final discovered = <TopLevelFunctionElement>{};
      decl.functionExpression.body.accept(_TopLevelRefCollector(discovered));
      for (final callee in discovered) {
        if (resolvedRefFunctions.add(callee)) {
          queue.add(callee);
        }
      }
    }

    return _LibraryAstIndex._(
      primaryUnits: primaryUnits,
      units: units,
      unitPaths: unitPaths,
      classes: classes,
      classFilePaths: classFilePaths,
      mixins: mixins,
      mixinFilePaths: mixinFilePaths,
      methods: methods,
      methodFilePaths: methodFilePaths,
      topLevelFunctions: topLevelFunctions,
      topLevelFunctionPaths: topLevelFunctionPaths,
      topLevelGetters: topLevelGetters,
      topLevelGetterPaths: topLevelGetterPaths,
      topLevelVariables: topLevelVariables,
      topLevelVariablePaths: topLevelVariablePaths,
      fields: fields,
      fieldPaths: fieldPaths,
      classGetters: classGetters,
      classGetterPaths: classGetterPaths,
      resolvedElements: resolvedElements,
      resolvedRefFunctions: resolvedRefFunctions,
      mutatedOrEscapedSettables: mutatedOrEscapedSettables,
      externallyReferencedMethods: externallyReferencedMethods,
    );
  }

  static void _indexMembers(
    NodeList<ClassMember> members,
    String path,
    Map<MethodElement, MethodDeclaration> methods,
    Map<MethodElement, String> methodFilePaths,
    Map<FieldElement, VariableDeclaration> fields,
    Map<FieldElement, String> fieldPaths,
    Map<GetterElement, MethodDeclaration> classGetters,
    Map<GetterElement, String> classGetterPaths,
  ) {
    for (final member in members) {
      if (member is MethodDeclaration) {
        final element = member.declaredFragment?.element;
        if (element is MethodElement) {
          methods[element] = member;
          methodFilePaths[element] = path;
        } else if (element is GetterElement && member.isGetter) {
          classGetters[element] = member;
          classGetterPaths[element] = path;
        }
      } else if (member is FieldDeclaration) {
        for (final variable in member.fields.variables) {
          final element = variable.declaredFragment?.element;
          if (element is FieldElement) {
            fields[element] = variable;
            fieldPaths[element] = path;
          }
        }
      }
    }
  }
}

final class _ResolveArgCollector extends RecursiveAstVisitor<void> {
  _ResolveArgCollector({
    required this.resolvedElements,
    this.resolvedRefFunctions,
    this.mutatedOrEscapedSettables,
    this.externallyReferencedMethods,
  });

  final Set<Element> resolvedElements;
  final Set<TopLevelFunctionElement>? resolvedRefFunctions;
  final Set<Element>? mutatedOrEscapedSettables;
  final Set<MethodElement>? externallyReferencedMethods;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (externallyReferencedMethods != null &&
        PetitParserTypeChecker.isPetitParserMethod(
          element,
          name: 'build',
          enclosingName: 'GrammarDefinition',
        )) {
      final startArg = PetitParserTypeChecker.namedArgument(
        node.argumentList,
        'start',
      );
      if (startArg != null) {
        _collectMethodReference(
          startArg.argumentExpression,
          externallyReferencedMethods!,
        );
      }
    }
    if (externallyReferencedMethods != null &&
        (PetitParserTypeChecker.isTopLevelFunctionIn(
              element,
              PetitParserTypeChecker.typedRefFunctions,
            ) ||
            PetitParserTypeChecker.isTopLevelFunction(element, 'ref'))) {
      final positional = PetitParserTypeChecker.positionalArguments(
        node.argumentList,
      );
      if (positional.isNotEmpty) {
        final targetExpr = PetitParserTypeChecker.unwrapParentheses(
          positional.first,
        );
        // `ref0(grammar.rule)` or `ref0(def.rule)` outside the grammar class.
        if (targetExpr is PrefixedIdentifier || targetExpr is PropertyAccess) {
          _collectMethodReference(targetExpr, externallyReferencedMethods!);
        }
      }
    }
    if (PetitParserTypeChecker.isTopLevelFunction(element, 'resolve') ||
        PetitParserTypeChecker.isPetitParserMethod(
          element,
          name: 'buildFrom',
          enclosingName: 'GrammarDefinition',
        )) {
      for (final arg in PetitParserTypeChecker.positionalArguments(
        node.argumentList,
      )) {
        _collectIdentifierElement(arg, resolvedElements);
        if (resolvedRefFunctions != null) {
          arg.accept(_TopLevelRefCollector(resolvedRefFunctions!));
        }
        if (externallyReferencedMethods != null) {
          _collectMethodReference(arg, externallyReferencedMethods!);
        }
      }
    } else if (mutatedOrEscapedSettables != null) {
      if (PetitParserTypeChecker.isPetitParserMethod(
        element,
        name: 'set',
        enclosingName: 'SettableParser',
      )) {
        final target = node.realTarget;
        if (target != null) {
          _collectIdentifierElement(target, mutatedOrEscapedSettables!);
        }
      } else {
        final isPetitParserCallee = PetitParserTypeChecker.isPetitParserLibrary(
          element?.library,
        );
        for (final arg in node.argumentList.arguments) {
          final expr = arg is NamedArgument
              ? arg.argumentExpression
              : (arg is Expression ? arg : null);
          if (expr != null &&
              PetitParserTypeChecker.isResolvableParserType(expr.staticType) &&
              (!isPetitParserCallee ||
                  PetitParserTypeChecker.isResolvableParserType(
                    arg.correspondingParameter?.type,
                  ))) {
            _collectIdentifierElement(expr, mutatedOrEscapedSettables!);
          }
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (mutatedOrEscapedSettables != null) {
      final isPetitParserCallee = PetitParserTypeChecker.isPetitParserLibrary(
        node.constructorName.element?.library,
      );
      for (final arg in node.argumentList.arguments) {
        final expr = arg is NamedArgument
            ? arg.argumentExpression
            : (arg is Expression ? arg : null);
        if (expr != null &&
            PetitParserTypeChecker.isResolvableParserType(expr.staticType) &&
            (!isPetitParserCallee ||
                PetitParserTypeChecker.isResolvableParserType(
                  arg.correspondingParameter?.type,
                ))) {
          _collectIdentifierElement(expr, mutatedOrEscapedSettables!);
        }
      }
    }
    super.visitInstanceCreationExpression(node);
  }

  static void _collectMethodReference(Expression expr, Set<MethodElement> out) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    final element = switch (unwrapped) {
      SimpleIdentifier(:final element) => element,
      PrefixedIdentifier(:final element) => element,
      PropertyAccess(:final propertyName) => propertyName.element,
      MethodInvocation(:final methodName) => methodName.element,
      _ => null,
    };
    if (element is MethodElement) {
      out.add(element);
      out.add(element.baseElement);
    }
  }

  static void _collectIdentifierElement(Expression expr, Set<Element> out) {
    var unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    while (unwrapped is CascadeExpression) {
      unwrapped = PetitParserTypeChecker.unwrapParentheses(unwrapped.target);
    }
    final element = switch (unwrapped) {
      SimpleIdentifier(:final element) => element,
      PrefixedIdentifier(:final element) => element,
      PropertyAccess(:final propertyName) => propertyName.element,
      _ => null,
    };
    if (element != null) {
      out.add(element);
      out.add(element.baseElement);
      if (element is PropertyAccessorElement) {
        out.add(element.variable);
        out.add(element.variable.baseElement);
      }
    }
  }
}

final class _TopLevelRefCollector extends RecursiveAstVisitor<void> {
  _TopLevelRefCollector(this.output);

  final Set<TopLevelFunctionElement> output;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (element is TopLevelFunctionElement &&
        PetitParserTypeChecker.isPetitParserLibrary(element.library) &&
        (element.name == 'ref' ||
            PetitParserTypeChecker.typedRefFunctions.contains(element.name))) {
      final args = PetitParserTypeChecker.positionalArguments(
        node.argumentList,
      );
      if (args.isNotEmpty) {
        final target = PetitParserTypeChecker.unwrapParentheses(args.first);
        final targetEl = switch (target) {
          SimpleIdentifier(:final element) => element,
          PrefixedIdentifier(:final element) => element,
          FunctionReference(:final function) => switch (function) {
            SimpleIdentifier(:final element) => element,
            PrefixedIdentifier(:final element) => element,
            _ => null,
          },
          _ => null,
        };
        if (targetEl is TopLevelFunctionElement) {
          output.add(targetEl);
        }
      }
    }
    super.visitMethodInvocation(node);
  }
}

/// Tagged value tracked in local evaluation scopes.
sealed class _EvalValue {
  const _EvalValue();
}

final class _ParserValue extends _EvalValue {
  const _ParserValue(this.parser);
  final Parser<dynamic> parser;
}

final class _ConstantValue extends _EvalValue {
  const _ConstantValue(this.value);
  final Object? value;
}

final class _BuilderValue extends _EvalValue {
  _BuilderValue(this.builder);
  final ExpressionBuilder<Object?> builder;
}

final class _GroupValue extends _EvalValue {
  _GroupValue(this.group);
  final ExpressionGroup<Object?> group;
}

final class _LocalFunctionValue extends _EvalValue {
  _LocalFunctionValue(this.declaration, this.closureScope, this.filePath);
  final FunctionDeclaration declaration;
  final Map<Element, _EvalValue> closureScope;
  final String filePath;
}

final class _GrammarInstanceValue extends _EvalValue {
  const _GrammarInstanceValue(this.interfaceElement);
  final InterfaceElement interfaceElement;
}

final class _RootStateSnapshot {
  _RootStateSnapshot({
    required this.nodeCount,
    required this.parametrizedDepth,
    required this.skippedActions,
    required this.userSettables,
    required this.failedResolveResolvables,
    required this.resolvedRootUnsetSettables,
    required this.rootVariableCache,
    required this.standaloneFunctionPlaceholders,
    required this.evaluatedStandaloneFunctions,
    required this.readScopeElements,
  });

  final int nodeCount;
  final int parametrizedDepth;
  final Set<String> skippedActions;
  final List<SettableParser<dynamic>> userSettables;
  final Set<ResolvableParser<dynamic>> failedResolveResolvables;
  final Map<Parser<dynamic>, List<SettableParser<dynamic>>>
  resolvedRootUnsetSettables;
  final Map<Element, Parser<dynamic>> rootVariableCache;
  final Map<Element, Parser<dynamic>> standaloneFunctionPlaceholders;
  final Set<Element> evaluatedStandaloneFunctions;
  final Set<Element>? readScopeElements;
}

/// Active `GrammarDefinition`, mixin, or implicit grammar context during
/// symbolic evaluation.
final class _GrammarContext {
  _GrammarContext({
    required this.name,
    required this.interfaceElement,
    required this.effectiveMethods,
    required this.ruleKeys,
    required this.placeholders,
    required this.internalPlaceholders,
  });

  final String name;
  final InterfaceElement? interfaceElement;
  final Map<String, MethodElement> effectiveMethods;
  final Map<MethodElement, RuleKey> ruleKeys;
  final Map<MethodElement, SettableParser<Object?>> placeholders;
  final Set<SettableParser<dynamic>> internalPlaceholders;
  final Map<MethodElement, List<_ParametrizedInstance>> parametrizedCache = {};
  final Set<MethodElement> evaluatedMethods = {};

  /// Direct variable/field/getter/zero-arg function parsers referenced
  /// within this grammar (or belonging to an implicit grammar).
  final Map<Element, RuleKey> auxiliaryRuleKeys = {};
  final Map<Element, SettableParser<Object?>> auxiliaryPlaceholders = {};
  final Map<RuleKey, LabeledParser<dynamic>> auxiliaryRules = {};
  final Map<RuleKey, String> auxiliaryRuleTypes = {};
  final Set<Element> evaluatedAuxiliary = {};
}

final class _ParametrizedInstance {
  _ParametrizedInstance(this.args, this.placeholder);
  final List<_EvalValue> args;
  final SettableParser<Object?> placeholder;
}

final class _EvaluatorSession {
  _EvaluatorSession(this.index, {this.includeInlineCodeParsers = false});

  final _LibraryAstIndex index;
  final bool includeInlineCodeParsers;
  final ParserOriginMap origins = ParserOriginMap();

  // Session-level caches for built grammars and resolved `final` constants.
  static const Object _noConstant = Object();
  final Map<ClassElement, ({EvaluatedGrammar grammar, _GrammarContext context})>
  _evaluatedClassGrammars = {};
  final Map<MixinElement, ({EvaluatedGrammar grammar, _GrammarContext context})>
  _evaluatedMixinGrammars = {};
  final Set<InterfaceElement> _evaluatingBuiltGrammars = {};
  final Set<Element> _evaluatingConstants = {};
  final Map<Element, Object?> _finalConstantCache = {};

  // Per-root mutable state reset before evaluating each grammar / standalone
  // parser.
  int _nodeCount = 0;
  int _parametrizedDepth = 0;
  Set<String> _skippedActions = {};
  List<SettableParser<dynamic>> _userSettables = [];
  Set<ResolvableParser<dynamic>> _failedResolveResolvables = Set.identity();
  Map<Parser<dynamic>, List<SettableParser<dynamic>>>
  _resolvedRootUnsetSettables = Map.identity();
  final Set<Element> _evaluatingVariables = {};
  Map<Element, Parser<dynamic>> _rootVariableCache = {};
  Map<Element, Parser<dynamic>> _standaloneFunctionPlaceholders = {};
  Set<Element> _evaluatedStandaloneFunctions = {};
  Set<Element>? _readScopeElements;

  // Per-session AST-node-keyed synthetic callbacks and sentinels so distinct
  // call sites never collide even under compiler closure canonicalization,
  // while re-evaluating the exact same AST node preserves equality.
  //
  // Callbacks are created via top-level factories capturing only an integer ID
  // so evaluated `Parser` graphs retain zero AST/AnalysisSession references and
  // are 100% sendable across Dart `Isolate` boundaries.
  int _nextCallbackId = 1;
  final Map<AstNode, bool Function(dynamic)> _whereCallbacks = Map.identity();
  final Map<AstNode, Object? Function(dynamic)> _mapCallbacks = Map.identity();
  final Map<AstNode, ContinuationHandler<dynamic, Object?>> _callCcHandlers =
      Map.identity();
  final Map<AstNode, bool Function(String)> _predicateCallbacks =
      Map.identity();
  final Map<AstNode, _OpaqueConstant> _opaqueConstants = Map.identity();

  SymbolicEvaluationResult evaluateAll() {
    final grammars = <EvaluatedGrammar>[];
    final standaloneParsers = <EvaluatedStandaloneParser>[];

    // Synthesize implicit grammars for connected top-level parser variables,
    // getters, and zero-arg functions that directly reference each other
    // (for example `uri.dart`: `uri`, `_scheme`, `_authority`, `_path`,
    // `_query`, `_fragment`).
    final promotedTopLevel = <Element>{};
    _evaluateImplicitTopLevelGrammars(grammars, promotedTopLevel);

    for (final unit in index.primaryUnits) {
      final path = index.unitPaths[unit] ?? '';
      for (final decl in unit.declarations) {
        if (decl is ClassDeclaration) {
          final classElement = decl.declaredFragment?.element;
          if (classElement != null &&
              PetitParserTypeChecker.isGrammarDefinitionSubtype(classElement)) {
            grammars.add(
              _getOrEvaluateClassGrammar(decl, classElement, path).grammar,
            );
          } else {
            _evaluateNonGrammarClass(decl, path, grammars, standaloneParsers);
          }
        } else if (decl is MixinDeclaration) {
          final mixinElement = decl.declaredFragment?.element;
          if (mixinElement != null &&
              PetitParserTypeChecker.isGrammarDefinitionSubtype(mixinElement)) {
            grammars.add(
              _getOrEvaluateMixinGrammar(decl, mixinElement, path).grammar,
            );
          } else {
            _evaluateNonGrammarMixin(decl, path, grammars, standaloneParsers);
          }
        } else if (includeInlineCodeParsers && decl is ExtensionDeclaration) {
          _evaluateExtension(decl, path, standaloneParsers);
        } else if (decl is TopLevelVariableDeclaration) {
          for (final variable in decl.variables.variables) {
            final element = variable.declaredFragment?.element;
            if (element != null && promotedTopLevel.contains(element)) continue;
            _evaluateStandaloneVariable(
              variable,
              path,
              standaloneParsers,
              kind: StandaloneParserKind.topLevelVariable,
            );
          }
        } else if (decl is FunctionDeclaration) {
          final element = decl.declaredFragment?.element;
          if (element != null && promotedTopLevel.contains(element)) continue;
          _evaluateStandaloneFunction(decl, path, standaloneParsers);
        }
      }
    }

    return SymbolicEvaluationResult(
      grammars: grammars,
      standaloneParsers: standaloneParsers,
      origins: origins,
    );
  }

  void _resetRootState() {
    _nodeCount = 0;
    _parametrizedDepth = 0;
    _skippedActions = {};
    _userSettables = [];
    _failedResolveResolvables = Set.identity();
    _resolvedRootUnsetSettables = Map.identity();
    _rootVariableCache = {};
    _standaloneFunctionPlaceholders = {};
    _evaluatedStandaloneFunctions = {};
    _readScopeElements = null;
  }

  _RootStateSnapshot _saveRootState() => _RootStateSnapshot(
    nodeCount: _nodeCount,
    parametrizedDepth: _parametrizedDepth,
    skippedActions: _skippedActions,
    userSettables: _userSettables,
    failedResolveResolvables: _failedResolveResolvables,
    resolvedRootUnsetSettables: _resolvedRootUnsetSettables,
    rootVariableCache: _rootVariableCache,
    standaloneFunctionPlaceholders: _standaloneFunctionPlaceholders,
    evaluatedStandaloneFunctions: _evaluatedStandaloneFunctions,
    readScopeElements: _readScopeElements,
  );

  void _restoreRootState(_RootStateSnapshot snapshot) {
    _nodeCount = snapshot.nodeCount;
    _parametrizedDepth = snapshot.parametrizedDepth;
    _skippedActions = snapshot.skippedActions;
    _userSettables = snapshot.userSettables;
    _failedResolveResolvables = snapshot.failedResolveResolvables;
    _resolvedRootUnsetSettables = snapshot.resolvedRootUnsetSettables;
    _rootVariableCache = snapshot.rootVariableCache;
    _standaloneFunctionPlaceholders = snapshot.standaloneFunctionPlaceholders;
    _evaluatedStandaloneFunctions = snapshot.evaluatedStandaloneFunctions;
    _readScopeElements = snapshot.readScopeElements;
  }

  ({EvaluatedGrammar grammar, _GrammarContext context})
  _getOrEvaluateClassGrammar(
    ClassDeclaration decl,
    ClassElement classElement,
    String filePath, {
    bool preserveCallerState = false,
  }) {
    final cached = _evaluatedClassGrammars[classElement];
    if (cached != null) return cached;

    final snapshot = preserveCallerState ? _saveRootState() : null;
    _evaluatingBuiltGrammars.add(classElement);
    try {
      final result = _evaluateClassGrammar(decl, classElement, filePath);
      _evaluatedClassGrammars[classElement] = result;
      return result;
    } finally {
      _evaluatingBuiltGrammars.remove(classElement);
      if (snapshot != null) {
        _restoreRootState(snapshot);
      }
    }
  }

  ({EvaluatedGrammar grammar, _GrammarContext context})
  _getOrEvaluateMixinGrammar(
    MixinDeclaration decl,
    MixinElement mixinElement,
    String filePath, {
    bool preserveCallerState = false,
  }) {
    final cached = _evaluatedMixinGrammars[mixinElement];
    if (cached != null) return cached;

    final snapshot = preserveCallerState ? _saveRootState() : null;
    _evaluatingBuiltGrammars.add(mixinElement);
    try {
      final result = _evaluateMixinGrammar(decl, mixinElement, filePath);
      _evaluatedMixinGrammars[mixinElement] = result;
      return result;
    } finally {
      _evaluatingBuiltGrammars.remove(mixinElement);
      if (snapshot != null) {
        _restoreRootState(snapshot);
      }
    }
  }

  ({EvaluatedGrammar grammar, _GrammarContext context}) _evaluateClassGrammar(
    ClassDeclaration decl,
    ClassElement classElement,
    String filePath,
  ) {
    _resetRootState();
    final effective = _collectEffectiveParsers(classElement);
    final context = _createGrammarContext(
      name: decl.namePart.typeName.lexeme,
      interfaceElement: classElement,
      effective: effective,
      fallbackFilePath: filePath,
    );

    final rules = <RuleKey, LabeledParser<dynamic>>{};
    final ruleTypes = <RuleKey, String>{};
    final declaredRuleKeys = <RuleKey>{};
    final overriddenRuleKeys = <RuleKey>{};
    final externallyReferencedRuleKeys = <RuleKey>{};
    final parametrizedRules = <RuleKey, int>{};
    var hasExternalMixin = false;
    RuleKey? startRuleKey;

    for (final method in effective.values) {
      final key = context.ruleKeys[method]!;
      if (index.methods[method] == null) {
        hasExternalMixin = true;
      }
      if (_isParametrized(method)) {
        parametrizedRules[key] = method.formalParameters.length;
        final decl = index.methods[method];
        if (decl != null) {
          final methodPath =
              index.methodFilePaths[method] ?? key.filePath ?? '';
          origins.ruleDefinitions[key] = AstSpan.fromEntity(
            methodPath,
            decl.name,
            label: key.displayName,
          );
        }
        continue;
      }
      final wrapper = _evaluateGrammarParser(method, key, context);
      rules[key] = wrapper;
      ruleTypes[key] = method.returnType.getDisplayString();
      if (method.enclosingElement == classElement) {
        declaredRuleKeys.add(key);
        if (_isOverridingMethod(method, classElement)) {
          overriddenRuleKeys.add(key);
        }
      }
      if (index.externallyReferencedMethods.contains(method)) {
        externallyReferencedRuleKeys.add(key);
      }
      if (method.name == 'start') {
        startRuleKey = key;
      }
    }

    // Merge any directly-referenced fields/getters/variables/functions promoted
    // to auxiliary parsers during evaluation.
    if (context.auxiliaryRules.isNotEmpty) {
      rules.addAll(context.auxiliaryRules);
      ruleTypes.addAll(context.auxiliaryRuleTypes);
      for (final key in context.auxiliaryRules.keys) {
        if (key.filePath == filePath) {
          declaredRuleKeys.add(key);
        }
      }
    }

    // Snapshot user-written unset `undefined()` settables BEFORE resolving
    // internal `ref0`..`ref9` placeholders.
    final unresolvedUser = _collectUnresolvedUserSettables(
      context.internalPlaceholders,
    );

    // Resolve internal rule placeholders across start() first, then any
    // unreachable rules (using a shared `resolvedSet` to avoid O(R * N)).
    final resolvedSet = Set<Parser<dynamic>>.identity();
    if (startRuleKey != null) {
      final startWrapper = rules[startRuleKey]!;
      _resolveInternalPlaceholders(
        startWrapper,
        context.internalPlaceholders,
        resolvedSet,
      );
    }
    for (final wrapper in rules.values) {
      if (!resolvedSet.contains(wrapper)) {
        _resolveInternalPlaceholders(
          wrapper,
          context.internalPlaceholders,
          resolvedSet,
        );
      }
    }

    final astReachableRuleKeys = _computeAstReachableRuleKeys(
      effective: effective,
      context: context,
      enclosingElement: classElement,
    );

    final grammar = EvaluatedGrammar(
      name: decl.namePart.typeName.lexeme,
      filePath: filePath,
      isMixin: false,
      isAbstract: classElement.isAbstract,
      hasExternalMixin: hasExternalMixin,
      declarationSpan: AstSpan.fromEntity(filePath, decl.namePart.typeName),
      rules: rules,
      startRuleKey: startRuleKey,
      declaredRuleKeys: declaredRuleKeys,
      overriddenRuleKeys: overriddenRuleKeys,
      externallyReferencedRuleKeys: externallyReferencedRuleKeys,
      astReachableRuleKeys: astReachableRuleKeys,
      parametrizedRules: parametrizedRules,
      ruleTypes: ruleTypes,
      unresolvedUserSettables: unresolvedUser,
      skippedActionKinds: {..._skippedActions},
      origins: origins,
    );
    return (grammar: grammar, context: context);
  }

  /// Computes the set of [RuleKey]s transitively referenced in the Dart AST
  /// starting from `start()` and any externally referenced parser methods.
  ///
  /// This serves as a sound complement to runtime-graph reachability when a
  /// reachable rule or parametrized parser contains an [OpaqueParser] (such as
  /// a `switch` expression or collection-`if` element).
  Set<RuleKey> _computeAstReachableRuleKeys({
    required Map<String, MethodElement> effective,
    required _GrammarContext context,
    required InterfaceElement enclosingElement,
  }) {
    final seeds = <MethodElement>[];
    final startMethod = effective['start'];
    if (startMethod != null) {
      seeds.add(startMethod);
    }
    for (final method in effective.values) {
      if (index.externallyReferencedMethods.contains(method)) {
        seeds.add(method);
      }
    }
    if (seeds.isEmpty) return const {};

    // Index all same-library method declarations belonging to the grammar
    // hierarchy (including non-parser helpers) so AST traversal follows
    // helper calls too.
    final hierarchyMethods = <MethodElement, MethodDeclaration>{};
    void addMethodsOf(InterfaceElement typeEl) {
      for (final m in typeEl.methods) {
        final d = index.methods[m];
        if (d != null) hierarchyMethods[m] = d;
      }
    }

    addMethodsOf(enclosingElement);
    for (final supertype in enclosingElement.allSupertypes) {
      addMethodsOf(supertype.element);
    }

    final visited = <MethodElement>{...seeds};
    final queue = <MethodElement>[...seeds];
    final reachableKeys = <RuleKey>{};

    for (var i = 0; i < queue.length; i++) {
      final current = queue[i];
      final key = context.ruleKeys[current];
      if (key != null) {
        reachableKeys.add(key);
      }
      final decl = hierarchyMethods[current] ?? index.methods[current];
      if (decl == null) continue;
      final referenced = <MethodElement>{};
      decl.body.accept(_AstMethodRefCollector(referenced));
      for (final target in referenced) {
        if (visited.add(target)) {
          queue.add(target);
        }
        // Account for virtual dispatch (e.g. superclass method calling a rule
        // overridden in a subclass).
        final name = target.name;
        if (name != null) {
          final overridden = effective[name];
          if (overridden != null && visited.add(overridden)) {
            queue.add(overridden);
          }
        }
      }
    }
    return reachableKeys;
  }

  bool _isOverridingMethod(MethodElement method, ClassElement enclosingClass) {
    final decl = index.methods[method];
    if (decl != null) {
      for (final annotation in decl.metadata) {
        if (annotation.name.name == 'override') return true;
      }
    }
    final name = method.name;
    if (name == null) return false;
    final supertype = enclosingClass.supertype;
    if (supertype != null &&
        supertype.lookUpMethod(name, enclosingClass.library) != null) {
      return true;
    }
    for (final mixin in enclosingClass.mixins) {
      if (mixin.lookUpMethod(name, enclosingClass.library) != null) {
        return true;
      }
    }
    return false;
  }

  ({EvaluatedGrammar grammar, _GrammarContext context}) _evaluateMixinGrammar(
    MixinDeclaration decl,
    MixinElement mixinElement,
    String filePath,
  ) {
    _resetRootState();
    final effective = _collectEffectiveParsers(mixinElement);
    final context = _createGrammarContext(
      name: decl.name.lexeme,
      interfaceElement: mixinElement,
      effective: effective,
      fallbackFilePath: filePath,
    );

    final rules = <RuleKey, LabeledParser<dynamic>>{};
    final ruleTypes = <RuleKey, String>{};
    final declaredRuleKeys = <RuleKey>{};
    final parametrizedRules = <RuleKey, int>{};
    var hasExternalMixin = false;
    RuleKey? startRuleKey;

    for (final method in effective.values) {
      final key = context.ruleKeys[method]!;
      if (index.methods[method] == null) {
        hasExternalMixin = true;
      }
      if (_isParametrized(method)) {
        if (method.enclosingElement == mixinElement) {
          parametrizedRules[key] = method.formalParameters.length;
          final decl = index.methods[method];
          if (decl != null) {
            final methodPath =
                index.methodFilePaths[method] ?? key.filePath ?? '';
            origins.ruleDefinitions[key] = AstSpan.fromEntity(
              methodPath,
              decl.name,
              label: key.displayName,
            );
          }
        }
        continue;
      }
      // Only create top-level analyzed rules for methods declared on this mixin
      // (inherited constraint methods are still available in `effective` for
      // `ref0(...)` calls).
      if (method.enclosingElement != mixinElement) continue;
      final wrapper = _evaluateGrammarParser(method, key, context);
      rules[key] = wrapper;
      ruleTypes[key] = method.returnType.getDisplayString();
      declaredRuleKeys.add(key);
      if (method.name == 'start') {
        startRuleKey = key;
      }
    }

    // Ensure any referenced constraint methods also get populated.
    for (final method in effective.values) {
      if (_isParametrized(method)) continue;
      if (context.evaluatedMethods.contains(method)) continue;
      final key = context.ruleKeys[method]!;
      _evaluateGrammarParser(method, key, context);
    }

    // Merge any directly-referenced auxiliary parsers.
    if (context.auxiliaryRules.isNotEmpty) {
      rules.addAll(context.auxiliaryRules);
      ruleTypes.addAll(context.auxiliaryRuleTypes);
      for (final key in context.auxiliaryRules.keys) {
        if (key.filePath == filePath) {
          declaredRuleKeys.add(key);
        }
      }
    }

    final unresolvedUser = _collectUnresolvedUserSettables(
      context.internalPlaceholders,
    );

    final resolvedSet = Set<Parser<dynamic>>.identity();
    for (final wrapper in rules.values) {
      if (!resolvedSet.contains(wrapper)) {
        _resolveInternalPlaceholders(
          wrapper,
          context.internalPlaceholders,
          resolvedSet,
        );
      }
    }

    final grammar = EvaluatedGrammar(
      name: decl.name.lexeme,
      filePath: filePath,
      isMixin: true,
      hasExternalMixin: hasExternalMixin,
      declarationSpan: AstSpan.fromEntity(filePath, decl.name),
      rules: rules,
      startRuleKey: startRuleKey,
      declaredRuleKeys: declaredRuleKeys,
      parametrizedRules: parametrizedRules,
      ruleTypes: ruleTypes,
      unresolvedUserSettables: unresolvedUser,
      skippedActionKinds: {..._skippedActions},
      origins: origins,
    );
    return (grammar: grammar, context: context);
  }

  _GrammarContext _createGrammarContext({
    required String name,
    required InterfaceElement interfaceElement,
    required Map<String, MethodElement> effective,
    required String fallbackFilePath,
  }) {
    final ruleKeys = <MethodElement, RuleKey>{};
    final placeholders = <MethodElement, SettableParser<Object?>>{};
    final internalPlaceholders = Set<SettableParser<dynamic>>.identity();

    for (final method in effective.values) {
      final methodPath = index.methodFilePaths[method] ?? fallbackFilePath;
      final key = RuleKey(
        name: method.name ?? '<unnamed>',
        enclosingName: name,
        filePath: methodPath,
      );
      ruleKeys[method] = key;
      if (!_isParametrized(method)) {
        final placeholder = undefined<Object?>(
          message: 'Unresolved parser ${key.displayName}',
        );
        placeholders[method] = placeholder;
        internalPlaceholders.add(placeholder);
      }
    }

    return _GrammarContext(
      name: name,
      interfaceElement: interfaceElement,
      effectiveMethods: effective,
      ruleKeys: ruleKeys,
      placeholders: placeholders,
      internalPlaceholders: internalPlaceholders,
    );
  }

  LabeledParser<dynamic> _evaluateGrammarParser(
    MethodElement method,
    RuleKey key,
    _GrammarContext grammarContext,
  ) {
    final existing = origins.labeledRules[key];
    if (existing != null && grammarContext.evaluatedMethods.contains(method)) {
      return existing;
    }
    grammarContext.evaluatedMethods.add(method);

    final decl = index.methods[method];
    final methodPath = index.methodFilePaths[method] ?? key.filePath ?? '';
    final defSpan = decl != null
        ? AstSpan.fromEntity(methodPath, decl.name, label: key.displayName)
        : AstSpan(filePath: methodPath, offset: 0, length: 0, label: key.name);

    final Parser<dynamic> body;
    if (decl == null || decl.body is EmptyFunctionBody) {
      // Imported mixin/superclass parser or abstract method: degrade
      // cleanly to OpaqueParser (zero I/O, zero false positives).
      body = _makeOpaque('external:${key.displayName}', defSpan);
    } else {
      body = _evalFunctionBody(
        decl.body,
        filePath: methodPath,
        scope: {},
        grammarContext: grammarContext,
      );
    }

    final wrapper = LabelParser<dynamic>(body, key.name);
    origins.registerRuleWrapper(key, wrapper, defSpan);
    grammarContext.placeholders[method]?.set(wrapper);
    return wrapper;
  }

  Map<String, MethodElement> _collectEffectiveParsers(
    InterfaceElement element,
  ) {
    final methods = <String, MethodElement>{};

    void addFrom(InterfaceElement source) {
      if (PetitParserTypeChecker.isGrammarDefinitionClass(source)) return;
      for (final method in source.methods) {
        if (method.isStatic || method.isOperator) continue;
        final name = method.name;
        if (name == null) continue;
        if (!PetitParserTypeChecker.isParserType(method.returnType)) continue;
        methods[name] = method;
      }
    }

    // Apply in Dart linearization order (superclass chain, then mixins, then
    // the declaring class/mixin itself so overrides win cleanly).
    if (element is ClassElement) {
      final chain = <InterfaceElement>[];
      InterfaceElement? current = element.supertype?.element;
      while (current != null &&
          !PetitParserTypeChecker.isGrammarDefinitionClass(current) &&
          current.name != 'Object') {
        chain.add(current);
        current = current is ClassElement ? current.supertype?.element : null;
      }
      for (final sup in chain.reversed) {
        if (sup is ClassElement) {
          addFrom(sup);
          for (final m in sup.mixins) {
            addFrom(m.element);
          }
        }
      }
      for (final m in element.mixins) {
        addFrom(m.element);
      }
      addFrom(element);
    } else if (element is MixinElement) {
      for (final constraint in element.superclassConstraints) {
        addFrom(constraint.element);
      }
      addFrom(element);
    }

    return methods;
  }

  static bool _isParametrized(MethodElement method) =>
      method.formalParameters.isNotEmpty;

  void _evaluateNonGrammarClass(
    ClassDeclaration decl,
    String filePath,
    List<EvaluatedGrammar> grammars,
    List<EvaluatedStandaloneParser> output,
  ) {
    final body = decl.body;
    if (body is! BlockClassBody) return;
    final className = decl.namePart.typeName.lexeme;
    final promoted = <Element>{};
    _evaluateImplicitMemberGrammars(
      ownerName: className,
      filePath: filePath,
      interfaceElement: decl.declaredFragment?.element,
      ownerDeclarationSpan: AstSpan.fromEntity(
        filePath,
        decl.namePart.typeName,
      ),
      members: body.members,
      grammars: grammars,
      promotedElements: promoted,
    );
    for (final member in body.members) {
      if (member is FieldDeclaration) {
        for (final variable in member.fields.variables) {
          final element = variable.declaredFragment?.element;
          if (element != null && promoted.contains(element)) continue;
          _evaluateStandaloneVariable(
            variable,
            filePath,
            output,
            kind: StandaloneParserKind.classField,
            enclosingName: className,
          );
        }
      } else if (member is MethodDeclaration) {
        final element = member.declaredFragment?.element;
        if (element != null && promoted.contains(element)) continue;
        _evaluateStandaloneMethod(
          member,
          filePath,
          output,
          enclosingName: className,
        );
      } else if (includeInlineCodeParsers && member is ConstructorDeclaration) {
        final ctorBody = member.body;
        if (ctorBody is BlockFunctionBody) {
          final ctorName = member.name == null
              ? className
              : '$className.${member.name!.lexeme}';
          _evaluateDeepImperativeNode(
            ctorBody.block,
            enclosingName: ctorName,
            filePath: filePath,
            output: output,
          );
        }
      }
    }
  }

  void _evaluateNonGrammarMixin(
    MixinDeclaration decl,
    String filePath,
    List<EvaluatedGrammar> grammars,
    List<EvaluatedStandaloneParser> output,
  ) {
    final mixinName = decl.name.lexeme;
    final promoted = <Element>{};
    _evaluateImplicitMemberGrammars(
      ownerName: mixinName,
      filePath: filePath,
      interfaceElement: decl.declaredFragment?.element,
      ownerDeclarationSpan: AstSpan.fromEntity(filePath, decl.name),
      members: decl.body.members,
      grammars: grammars,
      promotedElements: promoted,
    );
    for (final member in decl.body.members) {
      if (member is FieldDeclaration) {
        for (final variable in member.fields.variables) {
          final element = variable.declaredFragment?.element;
          if (element != null && promoted.contains(element)) continue;
          _evaluateStandaloneVariable(
            variable,
            filePath,
            output,
            kind: StandaloneParserKind.classField,
            enclosingName: mixinName,
          );
        }
      } else if (member is MethodDeclaration) {
        final element = member.declaredFragment?.element;
        if (element != null && promoted.contains(element)) continue;
        _evaluateStandaloneMethod(
          member,
          filePath,
          output,
          enclosingName: mixinName,
        );
      }
    }
  }

  void _evaluateImplicitTopLevelGrammars(
    List<EvaluatedGrammar> grammars,
    Set<Element> promotedElements,
  ) {
    final candidates = <_ImplicitCandidate>[];
    for (final unit in index.primaryUnits) {
      final path = index.unitPaths[unit] ?? '';
      for (final decl in unit.declarations) {
        if (decl is TopLevelVariableDeclaration) {
          for (final variable in decl.variables.variables) {
            final init = variable.initializer;
            final element = variable.declaredFragment?.element;
            if (init == null || element == null) continue;
            if (!PetitParserTypeChecker.isParserType(init.staticType)) continue;
            if (index.resolvedElements.contains(element) ||
                index.mutatedOrEscapedSettables.contains(element)) {
              continue;
            }
            candidates.add(
              _ImplicitCandidate(
                element: element,
                name: variable.name.lexeme,
                filePath: path,
                nameSpan: AstSpan.fromEntity(path, variable.name),
                bodyNode: init,
                initializer: init,
              ),
            );
          }
        } else if (decl is FunctionDeclaration) {
          final body = decl.functionExpression.body;
          if (body is EmptyFunctionBody) continue;
          final element = decl.declaredFragment?.element;
          if (element is! ExecutableElement) continue;
          if (!PetitParserTypeChecker.isParserType(element.returnType)) {
            continue;
          }
          final hasParams =
              decl.functionExpression.parameters?.parameters.isNotEmpty ??
              false;
          if (hasParams) continue;
          if (element is TopLevelFunctionElement &&
              index.resolvedRefFunctions.contains(element)) {
            continue;
          }
          candidates.add(
            _ImplicitCandidate(
              element: element,
              name: decl.name.lexeme,
              filePath: path,
              nameSpan: AstSpan.fromEntity(path, decl.name),
              bodyNode: body,
              functionBody: body,
            ),
          );
        }
      }
    }

    _synthesizeImplicitGrammars(
      candidates: candidates,
      ownerName: null,
      grammars: grammars,
      promotedElements: promotedElements,
    );
  }

  void _evaluateImplicitMemberGrammars({
    required String ownerName,
    required String filePath,
    required InterfaceElement? interfaceElement,
    required AstSpan ownerDeclarationSpan,
    required NodeList<ClassMember> members,
    required List<EvaluatedGrammar> grammars,
    required Set<Element> promotedElements,
  }) {
    final candidates = <_ImplicitCandidate>[];
    final parametrizedCandidates = <MethodElement, _ImplicitCandidate>{};
    for (final member in members) {
      if (member is FieldDeclaration) {
        for (final variable in member.fields.variables) {
          final init = variable.initializer;
          final element = variable.declaredFragment?.element;
          if (init == null || element == null) continue;
          if (!PetitParserTypeChecker.isParserType(init.staticType)) continue;
          if (index.resolvedElements.contains(element) ||
              index.mutatedOrEscapedSettables.contains(element)) {
            continue;
          }
          candidates.add(
            _ImplicitCandidate(
              element: element,
              name: variable.name.lexeme,
              filePath: filePath,
              nameSpan: AstSpan.fromEntity(filePath, variable.name),
              bodyNode: init,
              initializer: init,
            ),
          );
        }
      } else if (member is MethodDeclaration) {
        final body = member.body;
        if (body is EmptyFunctionBody) continue;
        final element = member.declaredFragment?.element;
        if (element is! ExecutableElement) continue;
        if (!PetitParserTypeChecker.isParserType(element.returnType)) continue;
        final hasParams = member.parameters?.parameters.isNotEmpty ?? false;
        if (hasParams) {
          if (element is MethodElement) {
            parametrizedCandidates[element] = _ImplicitCandidate(
              element: element,
              name: member.name.lexeme,
              filePath: filePath,
              nameSpan: AstSpan.fromEntity(filePath, member.name),
              bodyNode: body,
              functionBody: body,
            );
          }
          continue;
        }
        candidates.add(
          _ImplicitCandidate(
            element: element,
            name: member.name.lexeme,
            filePath: filePath,
            nameSpan: AstSpan.fromEntity(filePath, member.name),
            bodyNode: body,
            functionBody: body,
          ),
        );
      }
    }

    _synthesizeImplicitGrammars(
      candidates: candidates,
      ownerName: ownerName,
      interfaceElement: interfaceElement,
      ownerDeclarationSpan: ownerDeclarationSpan,
      parametrizedCandidates: parametrizedCandidates,
      grammars: grammars,
      promotedElements: promotedElements,
    );
  }

  void _synthesizeImplicitGrammars({
    required List<_ImplicitCandidate> candidates,
    required String? ownerName,
    InterfaceElement? interfaceElement,
    AstSpan? ownerDeclarationSpan,
    Map<MethodElement, _ImplicitCandidate> parametrizedCandidates = const {},
    required List<EvaluatedGrammar> grammars,
    required Set<Element> promotedElements,
  }) {
    if (candidates.length < 2) return;
    final byElement = <Element, _ImplicitCandidate>{
      for (final c in candidates) c.element: c,
    };

    // Collect directed AST references among candidate parsers.
    final outgoing = <Element, Set<Element>>{
      for (final c in candidates) c.element: <Element>{},
    };
    final incomingCount = <Element, int>{
      for (final c in candidates) c.element: 0,
    };
    final undirected = <Element, Set<Element>>{
      for (final c in candidates) c.element: <Element>{},
    };
    final paramRefsByCandidate = <Element, Set<MethodElement>>{
      for (final c in candidates) c.element: <MethodElement>{},
    };

    for (final c in candidates) {
      final refs = <Element>{};
      c.bodyNode.accept(_ElementReferenceCollector(refs));
      // Also trace transitively through same-library parametrized helper
      // functions/methods so `root -> _tok(...) -> _ws` links `root` and `_ws`.
      final visitedHelpers = <Element>{};
      final pending = refs.toList();
      for (var i = 0; i < pending.length; i++) {
        final rawRef = pending[i];
        final normalized = rawRef is PropertyAccessorElement
            ? (byElement.containsKey(rawRef) ? rawRef : rawRef.variable)
            : rawRef;
        if (normalized == c.element) continue;
        if (byElement.containsKey(normalized)) {
          if (outgoing[c.element]!.add(normalized)) {
            incomingCount[normalized] = (incomingCount[normalized] ?? 0) + 1;
            undirected[c.element]!.add(normalized);
            undirected[normalized]!.add(c.element);
          }
          continue;
        }
        if (rawRef is MethodElement &&
            parametrizedCandidates.containsKey(rawRef)) {
          paramRefsByCandidate[c.element]!.add(rawRef);
        }
        if (!visitedHelpers.add(rawRef)) continue;
        AstNode? helperBody;
        if (rawRef is TopLevelFunctionElement) {
          helperBody = index.topLevelFunctions[rawRef]?.functionExpression.body;
        } else if (rawRef is MethodElement) {
          helperBody = index.methods[rawRef]?.body;
        }
        if (helperBody != null && helperBody is! EmptyFunctionBody) {
          final nested = <Element>{};
          helperBody.accept(_ElementReferenceCollector(nested));
          for (final n in nested) {
            if (refs.add(n)) {
              pending.add(n);
            }
          }
        }
      }
    }

    final effectiveMethods = interfaceElement != null
        ? _collectEffectiveParsers(interfaceElement)
        : const <String, MethodElement>{};

    // Partition into undirected connected components preserving declaration order.
    final visited = <Element>{};
    var componentIndex = 0;
    for (final seed in candidates) {
      if (!visited.add(seed.element)) continue;
      final compSet = <Element>{seed.element};
      final queue = <Element>[seed.element];
      for (var i = 0; i < queue.length; i++) {
        for (final neighbor in undirected[queue[i]] ?? const <Element>{}) {
          if (visited.add(neighbor)) {
            compSet.add(neighbor);
            queue.add(neighbor);
          }
        }
      }
      if (compSet.length < 2) continue;

      final component = [
        for (final c in candidates)
          if (compSet.contains(c.element)) c,
      ];

      // Choose the primary entry parser: prefer a public member with no
      // incoming references, then any member with no incoming references, else
      // the first declared member.
      final root =
          component
              .where(
                (c) =>
                    !c.name.startsWith('_') &&
                    (incomingCount[c.element] ?? 0) == 0,
              )
              .firstOrNull ??
          component
              .where((c) => (incomingCount[c.element] ?? 0) == 0)
              .firstOrNull ??
          component.first;

      final isFirstOwnerComponent = ownerName != null && componentIndex == 0;
      componentIndex++;
      final grammarName = ownerName == null
          ? root.name
          : (isFirstOwnerComponent ? ownerName : '$ownerName.${root.name}');
      final declarationSpan =
          (isFirstOwnerComponent ? ownerDeclarationSpan : null) ??
          root.nameSpan;
      _resetRootState();

      final internalPlaceholders = Set<SettableParser<dynamic>>.identity();
      final ruleKeys = <MethodElement, RuleKey>{};
      final parametrizedRules = <RuleKey, int>{};
      final declaredRuleKeys = <RuleKey>{};
      final ruleTypes = <RuleKey, String>{};
      final context = _GrammarContext(
        name: grammarName,
        interfaceElement: interfaceElement,
        effectiveMethods: effectiveMethods,
        ruleKeys: ruleKeys,
        placeholders: const {},
        internalPlaceholders: internalPlaceholders,
      );

      for (final c in component) {
        promotedElements.add(c.element);
        final key = RuleKey(
          name: c.name,
          enclosingName: grammarName,
          filePath: c.filePath,
        );
        final placeholder = undefined<Object?>(
          message: 'Unresolved parser ${key.displayName}',
        );
        context.auxiliaryRuleKeys[c.element] = key;
        context.auxiliaryPlaceholders[c.element] = placeholder;
        internalPlaceholders.add(placeholder);
      }

      // Register any parametrized parser methods referenced (directly or
      // transitively) by this component so `ref1`..`ref9` call sites and
      // `parametrizedParsers` metadata are tracked accurately.
      final referencedParametrized = <MethodElement>{
        for (final c in component) ...?paramRefsByCandidate[c.element],
      };
      for (final paramMethod in referencedParametrized) {
        final paramCandidate = parametrizedCandidates[paramMethod];
        if (paramCandidate == null) continue;
        final paramKey = RuleKey(
          name: paramCandidate.name,
          enclosingName: grammarName,
          filePath: paramCandidate.filePath,
        );
        ruleKeys[paramMethod] = paramKey;
        parametrizedRules[paramKey] = paramMethod.formalParameters.length;
        origins.ruleDefinitions[paramKey] = AstSpan.fromEntity(
          paramCandidate.filePath,
          index.methods[paramMethod]?.name ?? paramCandidate.bodyNode,
          label: paramKey.displayName,
        );
        declaredRuleKeys.add(paramKey);
        final paramType = _parserTypeDisplay(paramMethod);
        if (paramType != null) {
          ruleTypes[paramKey] = paramType;
        }
      }

      final rules = <RuleKey, LabeledParser<dynamic>>{};
      for (final c in component) {
        final key = context.auxiliaryRuleKeys[c.element]!;
        if (!context.evaluatedAuxiliary.add(c.element)) continue;
        final Parser<dynamic> body;
        if (c.initializer != null) {
          body = _evalParser(
            c.initializer!,
            filePath: c.filePath,
            scope: {},
            grammarContext: context,
          );
        } else {
          body = _evalFunctionBody(
            c.functionBody!,
            filePath: c.filePath,
            scope: {},
            grammarContext: context,
          );
        }
        final wrapper = LabelParser<dynamic>(body, key.name);
        origins.registerRuleWrapper(key, wrapper, c.nameSpan);
        context.auxiliaryPlaceholders[c.element]?.set(wrapper);
        context.auxiliaryRules[key] = wrapper;
        rules[key] = wrapper;
        final displayType = _parserTypeDisplay(
          c.element,
          fallbackType: c.initializer?.staticType,
        );
        if (displayType != null) {
          ruleTypes[key] = displayType;
        }
        declaredRuleKeys.add(key);
      }

      if (context.auxiliaryRules.isNotEmpty) {
        rules.addAll(context.auxiliaryRules);
        ruleTypes.addAll(context.auxiliaryRuleTypes);
      }

      final unresolvedUser = _collectUnresolvedUserSettables(
        context.internalPlaceholders,
      );

      final rootKey = context.auxiliaryRuleKeys[root.element]!;
      final resolvedSet = Set<Parser<dynamic>>.identity();
      final rootWrapper = rules[rootKey];
      if (rootWrapper != null) {
        _resolveInternalPlaceholders(
          rootWrapper,
          context.internalPlaceholders,
          resolvedSet,
        );
      }
      for (final wrapper in rules.values) {
        if (!resolvedSet.contains(wrapper)) {
          _resolveInternalPlaceholders(
            wrapper,
            context.internalPlaceholders,
            resolvedSet,
          );
        }
      }

      grammars.add(
        EvaluatedGrammar(
          name: grammarName,
          filePath: root.filePath,
          isMixin: false,
          isAbstract: false,
          isImplicit: true,
          declarationSpan: declarationSpan,
          rules: rules,
          startRuleKey: rootKey,
          declaredRuleKeys: declaredRuleKeys,
          parametrizedRules: parametrizedRules,
          ruleTypes: ruleTypes,
          unresolvedUserSettables: unresolvedUser,
          skippedActionKinds: {..._skippedActions},
          origins: origins,
        ),
      );
    }
  }

  void _evaluateExtension(
    ExtensionDeclaration decl,
    String filePath,
    List<EvaluatedStandaloneParser> output,
  ) {
    final extName = decl.name?.lexeme ?? '<extension>';
    for (final member in decl.body.members) {
      if (member is FieldDeclaration) {
        for (final variable in member.fields.variables) {
          _evaluateStandaloneVariable(
            variable,
            filePath,
            output,
            kind: StandaloneParserKind.classField,
            enclosingName: extName,
          );
        }
      } else if (member is MethodDeclaration) {
        _evaluateStandaloneMethod(
          member,
          filePath,
          output,
          enclosingName: extName,
        );
      }
    }
  }

  void _evaluateStandaloneVariable(
    VariableDeclaration variable,
    String filePath,
    List<EvaluatedStandaloneParser> output, {
    StandaloneParserKind kind = StandaloneParserKind.topLevelVariable,
    String? enclosingName,
  }) {
    final initializer = variable.initializer;
    if (initializer == null) return;
    if (!PetitParserTypeChecker.isParserType(initializer.staticType)) return;

    final element = variable.declaredFragment?.element;
    // Skip intermediate variables that are explicitly resolved elsewhere via
    // `resolve(v)` or `buildFrom(v)` (they are analyzed via the resolved root).
    if (element != null &&
        (index.resolvedElements.contains(element) ||
            index.resolvedElements.contains(element.baseElement))) {
      return;
    }

    _resetRootState();
    final span = AstSpan.fromEntity(filePath, variable.name);
    final parser = _evalParser(
      initializer,
      filePath: filePath,
      scope: {},
      grammarContext: null,
    );
    // If this top-level/field `SettableParser` is wired via `.set(...)` or
    // escaped elsewhere in the library, avoid emitting a false
    // `unresolved_settable` when analyzing its declaration in isolation.
    if (element != null &&
        (index.mutatedOrEscapedSettables.contains(element) ||
            index.mutatedOrEscapedSettables.contains(element.baseElement)) &&
        parser is SettableParser &&
        parser.delegate is FailureParser) {
      parser.set(_makeOpaque('external_set:${variable.name.lexeme}', span));
    }

    final unresolvedUser = _collectUnresolvedUserSettables(const {});
    final declaredType = element is VariableElement
        ? element.type
        : initializer.staticType;
    output.add(
      EvaluatedStandaloneParser(
        name: variable.name.lexeme,
        filePath: filePath,
        origin: span,
        parser: parser,
        skipUnnecessaryResolvable:
            PetitParserTypeChecker.isResolvableParserType(declaredType),
        ignoredUnnecessaryResolvables: Set.identity()
          ..addAll(_failedResolveResolvables),
        unresolvedUserSettables: unresolvedUser,
        skippedActionKinds: {..._skippedActions},
        kind: kind,
        enclosingName: enclosingName,
      ),
    );
  }

  void _evaluateStandaloneFunction(
    FunctionDeclaration decl,
    String filePath,
    List<EvaluatedStandaloneParser> output,
  ) {
    final fnElement = decl.declaredFragment?.element;
    final body = decl.functionExpression.body;
    if (body is EmptyFunctionBody) return;

    final returnsParser =
        fnElement is ExecutableElement &&
        PetitParserTypeChecker.isParserType(fnElement.returnType);
    final hasParams =
        (decl.functionExpression.parameters?.parameters.isNotEmpty ?? false);

    if (returnsParser && !hasParams) {
      _resetRootState();
      final parser = _evalFunctionBody(
        body,
        filePath: filePath,
        scope: {},
        grammarContext: null,
      );
      final unresolvedUser = _collectUnresolvedUserSettables(const {});
      final skipResolvable =
          PetitParserTypeChecker.isResolvableParserType(fnElement.returnType) ||
          (fnElement is TopLevelFunctionElement &&
              index.resolvedRefFunctions.contains(fnElement));
      output.add(
        EvaluatedStandaloneParser(
          name: decl.name.lexeme,
          filePath: filePath,
          origin: AstSpan.fromEntity(filePath, decl.name),
          parser: parser,
          skipUnnecessaryResolvable: skipResolvable,
          ignoredUnnecessaryResolvables: Set.identity()
            ..addAll(_failedResolveResolvables),
          unresolvedUserSettables: unresolvedUser,
          skippedActionKinds: {..._skippedActions},
          kind: StandaloneParserKind.topLevelFunction,
        ),
      );
    } else if (includeInlineCodeParsers) {
      _evaluateDeepImperativeNode(
        body,
        enclosingName: decl.name.lexeme,
        filePath: filePath,
        output: output,
        skipUnnecessaryResolvableForLocals: returnsParser,
      );
    } else if (body is BlockFunctionBody) {
      _evaluateImperativeBlock(
        body.block,
        name: decl.name.lexeme,
        filePath: filePath,
        output: output,
        skipUnnecessaryResolvableForLocals: returnsParser,
      );
    }
  }

  void _evaluateStandaloneMethod(
    MethodDeclaration decl,
    String filePath,
    List<EvaluatedStandaloneParser> output, {
    String? enclosingName,
  }) {
    final element = decl.declaredFragment?.element;
    final body = decl.body;
    if (body is EmptyFunctionBody) return;

    final returnsParser =
        element != null &&
        PetitParserTypeChecker.isParserType(element.returnType);
    final hasParams = (decl.parameters?.parameters.isNotEmpty ?? false);

    if (returnsParser && !hasParams) {
      _resetRootState();
      final parser = _evalFunctionBody(
        body,
        filePath: filePath,
        scope: {},
        grammarContext: null,
      );
      final unresolvedUser = _collectUnresolvedUserSettables(const {});
      output.add(
        EvaluatedStandaloneParser(
          name: decl.name.lexeme,
          filePath: filePath,
          origin: AstSpan.fromEntity(filePath, decl.name),
          parser: parser,
          skipUnnecessaryResolvable:
              PetitParserTypeChecker.isResolvableParserType(element.returnType),
          ignoredUnnecessaryResolvables: Set.identity()
            ..addAll(_failedResolveResolvables),
          unresolvedUserSettables: unresolvedUser,
          skippedActionKinds: {..._skippedActions},
          kind: StandaloneParserKind.classMethod,
          enclosingName: enclosingName,
        ),
      );
    } else if (includeInlineCodeParsers) {
      final fullName = enclosingName == null
          ? decl.name.lexeme
          : '$enclosingName.${decl.name.lexeme}';
      _evaluateDeepImperativeNode(
        body,
        enclosingName: fullName,
        filePath: filePath,
        output: output,
        skipUnnecessaryResolvableForLocals: returnsParser,
      );
    } else if (body is BlockFunctionBody) {
      final fullName = enclosingName == null
          ? decl.name.lexeme
          : '$enclosingName.${decl.name.lexeme}';
      _evaluateImperativeBlock(
        body.block,
        name: fullName,
        filePath: filePath,
        output: output,
        skipUnnecessaryResolvableForLocals: returnsParser,
      );
    }
  }

  /// Evaluates a non-parser-returning block (such as `void main()` or test
  /// helpers) to catch graph bugs in local `Parser` variables and `.parse(...)`
  /// invocations.
  void _evaluateImperativeBlock(
    Block block, {
    required String name,
    required String filePath,
    required List<EvaluatedStandaloneParser> output,
    bool skipUnnecessaryResolvableForLocals = false,
  }) {
    _resetRootState();
    final scope = <Element, _EvalValue>{};
    final localParsers = <(Element?, String, AstSpan, Parser<dynamic>)>[];
    final referencedAsChild = <Element>{};

    // Pre-scan which local elements are passed to `resolve(...)` or used as
    // building blocks inside other parser expressions in this block.
    final blockResolved = <Element>{};
    block.accept(_ResolveArgCollector(resolvedElements: blockResolved));

    for (final statement in block.statements) {
      if (statement is VariableDeclarationStatement) {
        for (final variable in statement.variables.variables) {
          final init = variable.initializer;
          if (init == null) continue;
          final element = variable.declaredFragment?.element;
          final prevRead = _readScopeElements;
          final reads = <Element>{};
          _readScopeElements = reads;
          final value = _evalExpressionValue(
            init,
            filePath: filePath,
            scope: scope,
            grammarContext: null,
          );
          _readScopeElements = prevRead;

          for (final readEl in reads) {
            if (readEl != element) {
              referencedAsChild.add(readEl);
            }
          }

          if (value != null && element != null) {
            scope[element] = value;
          }
          if (value is _ParserValue) {
            localParsers.add((
              element,
              variable.name.lexeme,
              AstSpan.fromEntity(filePath, variable.name),
              value.parser,
            ));
          }
        }
      } else if (statement is ExpressionStatement) {
        final expr = statement.expression;
        // Track `.parse(...)` / `.accept(...)` calls on inline parser
        // expressions (or local variables).
        if (expr is MethodInvocation &&
            expr.realTarget != null &&
            PetitParserTypeChecker.isPetitParserMethod(
              expr.methodName.element,
            ) &&
            const {
              'parse',
              'accept',
              'fastParseOn',
              'allMatches',
            }.contains(expr.methodName.name)) {
          final target = expr.realTarget!;
          final targetElement = target is SimpleIdentifier
              ? target.element
              : null;
          if (targetElement == null) {
            final prevRead = _readScopeElements;
            final reads = <Element>{};
            _readScopeElements = reads;
            final parser = _evalParser(
              target,
              filePath: filePath,
              scope: scope,
              grammarContext: null,
            );
            _readScopeElements = prevRead;
            referencedAsChild.addAll(reads);
            localParsers.add((
              null,
              name,
              AstSpan.fromEntity(filePath, target),
              parser,
            ));
          }
        } else {
          _execStatement(
            statement,
            filePath: filePath,
            scope: scope,
            grammarContext: null,
          );
        }
      } else {
        _execStatement(
          statement,
          filePath: filePath,
          scope: scope,
          grammarContext: null,
        );
      }
    }

    // Also identify any local parser variables embedded into another local
    // parser via graph reachability (e.g., mutated via `.set(...)` later).
    for (var i = 0; i < localParsers.length; i++) {
      final (elI, _, _, parserI) = localParsers[i];
      if (elI == null) continue;
      for (var j = i + 1; j < localParsers.length; j++) {
        final (_, _, _, parserJ) = localParsers[j];
        if (!identical(parserI, parserJ) &&
            allParser(parserJ).any((p) => identical(p, parserI))) {
          referencedAsChild.add(elI);
          break;
        }
      }
    }

    final unresolvedUser = _collectUnresolvedUserSettables(const {});
    for (final (element, varName, span, parser) in localParsers) {
      if (element != null && blockResolved.contains(element)) continue;
      if (element != null && referencedAsChild.contains(element)) continue;
      // Attach both currently reachable unset settables AND any unset settables
      // snapshotted before `resolve(...)` replaced them inside this root.
      final reachable = Set<Parser<dynamic>>.identity()
        ..addAll(allParser(parser));
      final rootUnresolved = <SettableParser<dynamic>>[];
      final seenUnresolved = Set<SettableParser<dynamic>>.identity();
      for (final s in unresolvedUser) {
        if ((reachable.contains(s) || identical(s, parser)) &&
            seenUnresolved.add(s)) {
          rootUnresolved.add(s);
        }
      }
      final preResolved = _resolvedRootUnsetSettables[parser];
      if (preResolved != null) {
        for (final s in preResolved) {
          if (seenUnresolved.add(s)) {
            rootUnresolved.add(s);
          }
        }
      }
      output.add(
        EvaluatedStandaloneParser(
          name: varName,
          filePath: filePath,
          origin: span,
          parser: parser,
          skipUnnecessaryResolvable:
              skipUnnecessaryResolvableForLocals && element != null,
          ignoredUnnecessaryResolvables: Set.identity()
            ..addAll(_failedResolveResolvables),
          unresolvedUserSettables: rootUnresolved,
          skippedActionKinds: {..._skippedActions},
          kind: element == null
              ? StandaloneParserKind.inlineInvocation
              : StandaloneParserKind.localVariable,
          enclosingName: name,
          isRebuiltPerCall: true,
        ),
      );
    }
  }

  /// Deeply discovers and symbolically evaluates all local `Parser` variables,
  /// nested blocks (`if`/`for`/`while`/`do`/`try`/`switch`), closures,
  /// inline `.parse()`/`.accept()`/`.allMatches()`/`.fastParseOn()` calls
  /// anywhere in expressions, and `GrammarDefinition.build()` instantiations.
  void _evaluateDeepImperativeNode(
    AstNode rootNode, {
    required String enclosingName,
    required String filePath,
    required List<EvaluatedStandaloneParser> output,
    bool skipUnnecessaryResolvableForLocals = false,
  }) {
    _resetRootState();
    final blockResolved = <Element>{};
    rootNode.accept(_ResolveArgCollector(resolvedElements: blockResolved));

    final discovered = <_DeepDiscoveredEntry>[];
    final referencedAsChild = <Element>{};
    final capturedSpans = <AstSpan>{};
    final skippedByElement = <Element, Set<String>>{};

    void scanInlineCalls(
      AstNode exprRoot,
      Map<Element, _EvalValue> scope, {
      required bool inLoop,
      required String ownerLabel,
    }) {
      final invocations = <(Expression, String, bool)>[];
      exprRoot.accept(_InlineParseInvocationCollector(invocations));
      for (final (rawTarget, methodName, inCollectionFor) in invocations) {
        final unwrapped = PetitParserTypeChecker.unwrapParentheses(rawTarget);
        // Skip `.parse(...)` invoked directly on a local variable identifier
        // (the local variable itself is already captured) or on a top-level /
        // field identifier (already discovered as a top-level/class parser,
        // unless it is a `GrammarDefinition.build()` call).
        if (unwrapped is SimpleIdentifier) {
          final targetEl = unwrapped.element;
          if (targetEl != null && scope.containsKey(targetEl)) {
            continue;
          }
          if (targetEl is PropertyAccessorElement ||
              targetEl is TopLevelVariableElement ||
              targetEl is FieldElement) {
            continue;
          }
        }
        final isBuildCall = _isGrammarBuildInvocation(unwrapped);
        final span = AstSpan.fromEntity(filePath, unwrapped);
        if (!capturedSpans.add(span)) continue;

        final prevRead = _readScopeElements;
        final reads = <Element>{};
        _readScopeElements = reads;
        final savedActions = {..._skippedActions};
        _skippedActions.clear();
        final parser = _evalParser(
          unwrapped,
          filePath: filePath,
          scope: scope,
          grammarContext: null,
        );
        final entryActions = {..._skippedActions};
        _skippedActions
          ..clear()
          ..addAll(savedActions);
        _readScopeElements = prevRead;
        for (final readEl in reads) {
          referencedAsChild.add(readEl);
          final depActions = skippedByElement[readEl];
          if (depActions != null) {
            entryActions.addAll(depActions);
          }
        }
        discovered.add(
          _DeepDiscoveredEntry(
            element: null,
            name: '$ownerLabel.$methodName()',
            enclosingName: ownerLabel,
            span: span,
            parser: parser,
            kind: isBuildCall
                ? StandaloneParserKind.grammarBuildCall
                : StandaloneParserKind.inlineInvocation,
            isInsideLoop: inLoop || inCollectionFor,
            skippedActionKinds: entryActions,
          ),
        );
      }
    }

    late final void Function(
      FunctionBody body,
      Map<Element, _EvalValue> scope, {
      required bool inLoop,
      required String ownerLabel,
    })
    walkBody;

    void scanClosures(
      AstNode node,
      Map<Element, _EvalValue> scope, {
      required bool inLoop,
      required String ownerLabel,
    }) {
      final closures = <FunctionExpression>[];
      node.accept(_DirectClosureCollector(closures));
      for (var i = 0; i < closures.length; i++) {
        final closure = closures[i];
        final closureScope = Map<Element, _EvalValue>.of(scope);
        walkBody(
          closure.body,
          closureScope,
          inLoop: inLoop,
          ownerLabel: '$ownerLabel.<closure>',
        );
      }
    }

    void walkStatement(
      Statement stmt,
      Map<Element, _EvalValue> scope, {
      required bool inLoop,
      required String ownerLabel,
    }) {
      if (stmt is Block) {
        final childScope = Map<Element, _EvalValue>.of(scope);
        for (final inner in stmt.statements) {
          walkStatement(
            inner,
            childScope,
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
        }
      } else if (stmt is VariableDeclarationStatement) {
        for (final variable in stmt.variables.variables) {
          final init = variable.initializer;
          if (init == null) continue;
          final element = variable.declaredFragment?.element;
          final prevRead = _readScopeElements;
          final reads = <Element>{};
          _readScopeElements = reads;
          final savedActions = {..._skippedActions};
          _skippedActions.clear();
          final value = _evalExpressionValue(
            init,
            filePath: filePath,
            scope: scope,
            grammarContext: null,
          );
          final entryActions = {..._skippedActions};
          _skippedActions
            ..clear()
            ..addAll(savedActions);
          _readScopeElements = prevRead;

          for (final readEl in reads) {
            if (readEl != element) {
              referencedAsChild.add(readEl);
              final depActions = skippedByElement[readEl];
              if (depActions != null) {
                entryActions.addAll(depActions);
              }
            }
          }

          if (value != null && element != null) {
            scope[element] = value;
            skippedByElement[element] = entryActions;
          }
          if (value is _ParserValue) {
            final span = AstSpan.fromEntity(filePath, variable.name);
            if (capturedSpans.add(span)) {
              final isBuildCall = _isGrammarBuildInvocation(
                PetitParserTypeChecker.unwrapParentheses(init),
              );
              discovered.add(
                _DeepDiscoveredEntry(
                  element: element,
                  name: variable.name.lexeme,
                  enclosingName: ownerLabel,
                  span: span,
                  parser: value.parser,
                  kind: isBuildCall
                      ? StandaloneParserKind.grammarBuildCall
                      : StandaloneParserKind.localVariable,
                  isInsideLoop: inLoop,
                  skippedActionKinds: entryActions,
                ),
              );
            }
          } else {
            // Non-parser variable initializer may contain inline `.parse(...)`
            // (e.g., `final result = digit().plus().parse(input);`) or closures.
            scanInlineCalls(
              init,
              scope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
            scanClosures(init, scope, inLoop: inLoop, ownerLabel: ownerLabel);
          }
        }
      } else if (stmt is ExpressionStatement) {
        final expr = stmt.expression;
        // Execute side effects (like `p.set(...)` or `builder.group()..left()`)
        // first so local bindings stay up to date.
        _execStatement(
          stmt,
          filePath: filePath,
          scope: scope,
          grammarContext: null,
        );
        scanInlineCalls(expr, scope, inLoop: inLoop, ownerLabel: ownerLabel);
        scanClosures(expr, scope, inLoop: inLoop, ownerLabel: ownerLabel);
      } else if (stmt is ReturnStatement) {
        final expr = stmt.expression;
        if (expr != null) {
          scanInlineCalls(expr, scope, inLoop: inLoop, ownerLabel: ownerLabel);
          scanClosures(expr, scope, inLoop: inLoop, ownerLabel: ownerLabel);
        }
      } else if (stmt is IfStatement) {
        scanInlineCalls(
          stmt.expression,
          scope,
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        scanClosures(
          stmt.expression,
          scope,
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        walkStatement(
          stmt.thenStatement,
          Map<Element, _EvalValue>.of(scope),
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        final elseStmt = stmt.elseStatement;
        if (elseStmt != null) {
          walkStatement(
            elseStmt,
            Map<Element, _EvalValue>.of(scope),
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
        }
      } else if (stmt is ForStatement) {
        final parts = stmt.forLoopParts;
        final loopScope = Map<Element, _EvalValue>.of(scope);
        if (parts is ForEachParts) {
          scanInlineCalls(
            parts.iterable,
            loopScope,
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
          scanClosures(
            parts.iterable,
            loopScope,
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
        } else if (parts is ForParts) {
          if (parts is ForPartsWithExpression && parts.initialization != null) {
            scanInlineCalls(
              parts.initialization!,
              loopScope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
            scanClosures(
              parts.initialization!,
              loopScope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
          } else if (parts is ForPartsWithDeclarations) {
            for (final v in parts.variables.variables) {
              final init = v.initializer;
              if (init != null) {
                scanInlineCalls(
                  init,
                  loopScope,
                  inLoop: inLoop,
                  ownerLabel: ownerLabel,
                );
                scanClosures(
                  init,
                  loopScope,
                  inLoop: inLoop,
                  ownerLabel: ownerLabel,
                );
              }
            }
          }
          if (parts.condition != null) {
            scanInlineCalls(
              parts.condition!,
              loopScope,
              inLoop: true,
              ownerLabel: ownerLabel,
            );
            scanClosures(
              parts.condition!,
              loopScope,
              inLoop: true,
              ownerLabel: ownerLabel,
            );
          }
          for (final updater in parts.updaters) {
            scanInlineCalls(
              updater,
              loopScope,
              inLoop: true,
              ownerLabel: ownerLabel,
            );
            scanClosures(
              updater,
              loopScope,
              inLoop: true,
              ownerLabel: ownerLabel,
            );
          }
        }
        walkStatement(
          stmt.body,
          loopScope,
          inLoop: true,
          ownerLabel: ownerLabel,
        );
      } else if (stmt is WhileStatement) {
        scanInlineCalls(
          stmt.condition,
          scope,
          inLoop: true,
          ownerLabel: ownerLabel,
        );
        scanClosures(
          stmt.condition,
          scope,
          inLoop: true,
          ownerLabel: ownerLabel,
        );
        walkStatement(
          stmt.body,
          Map<Element, _EvalValue>.of(scope),
          inLoop: true,
          ownerLabel: ownerLabel,
        );
      } else if (stmt is DoStatement) {
        walkStatement(
          stmt.body,
          Map<Element, _EvalValue>.of(scope),
          inLoop: true,
          ownerLabel: ownerLabel,
        );
        scanInlineCalls(
          stmt.condition,
          scope,
          inLoop: true,
          ownerLabel: ownerLabel,
        );
        scanClosures(
          stmt.condition,
          scope,
          inLoop: true,
          ownerLabel: ownerLabel,
        );
      } else if (stmt is TryStatement) {
        walkStatement(
          stmt.body,
          Map<Element, _EvalValue>.of(scope),
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        for (final clause in stmt.catchClauses) {
          walkStatement(
            clause.body,
            Map<Element, _EvalValue>.of(scope),
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
        }
        final fin = stmt.finallyBlock;
        if (fin != null) {
          walkStatement(
            fin,
            Map<Element, _EvalValue>.of(scope),
            inLoop: inLoop,
            ownerLabel: ownerLabel,
          );
        }
      } else if (stmt is SwitchStatement) {
        scanInlineCalls(
          stmt.expression,
          scope,
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        scanClosures(
          stmt.expression,
          scope,
          inLoop: inLoop,
          ownerLabel: ownerLabel,
        );
        for (final member in stmt.members) {
          final memberScope = Map<Element, _EvalValue>.of(scope);
          for (final inner in member.statements) {
            walkStatement(
              inner,
              memberScope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
          }
        }
      } else if (stmt is FunctionDeclarationStatement) {
        final fn = stmt.functionDeclaration;
        walkBody(
          fn.functionExpression.body,
          Map<Element, _EvalValue>.of(scope),
          inLoop: inLoop,
          ownerLabel: '$ownerLabel.${fn.name.lexeme}',
        );
      } else {
        _execStatement(
          stmt,
          filePath: filePath,
          scope: scope,
          grammarContext: null,
        );
      }
    }

    walkBody =
        (
          FunctionBody body,
          Map<Element, _EvalValue> scope, {
          required bool inLoop,
          required String ownerLabel,
        }) {
          if (body is BlockFunctionBody) {
            walkStatement(
              body.block,
              scope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
          } else if (body is ExpressionFunctionBody) {
            scanInlineCalls(
              body.expression,
              scope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
            scanClosures(
              body.expression,
              scope,
              inLoop: inLoop,
              ownerLabel: ownerLabel,
            );
          }
        };

    if (rootNode is FunctionBody) {
      walkBody(rootNode, {}, inLoop: false, ownerLabel: enclosingName);
    } else if (rootNode is Statement) {
      walkStatement(rootNode, {}, inLoop: false, ownerLabel: enclosingName);
    }

    // Identify local parser variables embedded into another local parser via
    // graph reachability (e.g., wired later with `.set(...)`).
    for (var i = 0; i < discovered.length; i++) {
      final elI = discovered[i].element;
      if (elI == null) continue;
      final parserI = discovered[i].parser;
      for (var j = i + 1; j < discovered.length; j++) {
        final parserJ = discovered[j].parser;
        if (!identical(parserI, parserJ) &&
            allParser(parserJ).any((p) => identical(p, parserI))) {
          referencedAsChild.add(elI);
          break;
        }
      }
    }

    final unresolvedUser = _collectUnresolvedUserSettables(const {});
    for (final entry in discovered) {
      final element = entry.element;
      if (element != null && blockResolved.contains(element)) continue;
      if (element != null && referencedAsChild.contains(element)) continue;

      final parser = entry.parser;
      final reachable = Set<Parser<dynamic>>.identity()
        ..addAll(allParser(parser));
      final rootUnresolved = <SettableParser<dynamic>>[];
      final seenUnresolved = Set<SettableParser<dynamic>>.identity();
      for (final s in unresolvedUser) {
        if ((reachable.contains(s) || identical(s, parser)) &&
            seenUnresolved.add(s)) {
          rootUnresolved.add(s);
        }
      }
      final preResolved = _resolvedRootUnsetSettables[parser];
      if (preResolved != null) {
        for (final s in preResolved) {
          if (seenUnresolved.add(s)) {
            rootUnresolved.add(s);
          }
        }
      }

      final entrySkipped = <String>{...entry.skippedActionKinds};
      for (final node in reachable) {
        if (node is MapParser) {
          entrySkipped.add('.map');
        } else if (node is WhereParser) {
          entrySkipped.add('.where');
        } else if (node is ContinuationParser) {
          entrySkipped.add('.callCC');
        } else if (node is OpaqueParser) {
          entrySkipped.add('opaque');
        }
      }

      output.add(
        EvaluatedStandaloneParser(
          name: entry.name,
          filePath: filePath,
          origin: entry.span,
          parser: parser,
          skipUnnecessaryResolvable:
              skipUnnecessaryResolvableForLocals && element != null,
          ignoredUnnecessaryResolvables: Set.identity()
            ..addAll(_failedResolveResolvables),
          unresolvedUserSettables: rootUnresolved,
          skippedActionKinds: entrySkipped,
          kind: entry.kind,
          enclosingName: entry.enclosingName,
          isInsideLoop: entry.isInsideLoop,
          isRebuiltPerCall: true,
        ),
      );
    }
  }

  static bool _isGrammarBuildInvocation(Expression expr) =>
      expr is MethodInvocation &&
      (PetitParserTypeChecker.isPetitParserMethod(
            expr.methodName.element,
            name: 'build',
            enclosingName: 'GrammarDefinition',
          ) ||
          PetitParserTypeChecker.isPetitParserMethod(
            expr.methodName.element,
            name: 'buildFrom',
            enclosingName: 'GrammarDefinition',
          ));

  Parser<dynamic> _evalFunctionBody(
    FunctionBody body, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (body is ExpressionFunctionBody) {
      return _evalParser(
        body.expression,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }
    if (body is BlockFunctionBody) {
      final localScope = Map<Element, _EvalValue>.of(scope);
      Parser<dynamic>? returned;
      for (final statement in body.block.statements) {
        if (statement is ReturnStatement) {
          final expr = statement.expression;
          if (expr != null) {
            returned = _evalParser(
              expr,
              filePath: filePath,
              scope: localScope,
              grammarContext: grammarContext,
            );
          }
          break;
        }
        _execStatement(
          statement,
          filePath: filePath,
          scope: localScope,
          grammarContext: grammarContext,
        );
      }
      return returned ??
          _makeOpaque('block', AstSpan.fromEntity(filePath, body));
    }
    return _makeOpaque('body', AstSpan.fromEntity(filePath, body));
  }

  void _execStatement(
    Statement statement, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (statement is Block) {
      for (final inner in statement.statements) {
        _execStatement(
          inner,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
    } else if (statement is VariableDeclarationStatement) {
      for (final variable in statement.variables.variables) {
        final init = variable.initializer;
        if (init == null) continue;
        final value = _evalExpressionValue(
          init,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        final element = variable.declaredFragment?.element;
        if (value != null && element != null) {
          scope[element] = value;
        }
      }
    } else if (statement is ExpressionStatement) {
      _evalExpressionValue(
        statement.expression,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    } else if (statement is IfStatement) {
      final cond = _evalBool(statement.expression, scope);
      if (cond == true) {
        _execStatement(
          statement.thenStatement,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      } else if (cond == false) {
        final elseStmt = statement.elseStatement;
        if (elseStmt != null) {
          _execStatement(
            elseStmt,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
      } else {
        // Dynamic condition: conservatively mark any tracked `SettableParser`
        // mutated via `.set(...)` inside either branch as opaque so we never
        // emit false `unresolved_settable` diagnostics.
        _markConditionalSettables(statement, filePath, scope);
      }
    } else if (statement is FunctionDeclarationStatement) {
      final fnDecl = statement.functionDeclaration;
      final fnEl = fnDecl.declaredFragment?.element;
      if (fnEl != null) {
        scope[fnEl] = _LocalFunctionValue(fnDecl, Map.of(scope), filePath);
      }
      _markConditionalSettables(statement, filePath, scope);
    } else if (statement is SwitchStatement ||
        statement is ForStatement ||
        statement is WhileStatement ||
        statement is DoStatement ||
        statement is TryStatement) {
      _markConditionalSettables(statement, filePath, scope);
    }
  }

  void _markConditionalSettables(
    AstNode node,
    String filePath,
    Map<Element, _EvalValue> scope,
  ) {
    node.accept(
      _ConditionalSetCollector((targetElement, callNode) {
        final bound = scope[targetElement];
        if (bound is _ParserValue &&
            bound.parser is SettableParser &&
            (bound.parser as SettableParser).delegate is FailureParser) {
          (bound.parser as SettableParser).set(
            _makeOpaque(
              'conditional_set',
              AstSpan.fromEntity(filePath, callNode),
            ),
          );
        }
      }),
    );
  }

  /// Conservatively marks any tracked unset `SettableParser` referenced inside
  /// [node] (e.g., passed as an argument to an un-evaluated helper function or
  /// stored in an external container) as opaque so we never emit false
  /// `unresolved_settable` diagnostics.
  void _markEscapingSettables(
    AstNode node,
    String filePath,
    Map<Element, _EvalValue> scope,
  ) {
    node.accept(
      _EscapingSettableCollector((element, idNode) {
        final bound = scope[element];
        if (bound is _ParserValue &&
            bound.parser is SettableParser &&
            (bound.parser as SettableParser).delegate is FailureParser) {
          (bound.parser as SettableParser).set(
            _makeOpaque(
              'escaped_settable',
              AstSpan.fromEntity(filePath, idNode),
            ),
          );
        }
      }),
    );
  }

  _EvalValue? _evalExpressionValue(
    Expression expression, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    var expr = PetitParserTypeChecker.unwrapParentheses(expression);
    while (expr is AsExpression) {
      expr = PetitParserTypeChecker.unwrapParentheses(expr.expression);
    }

    // `ExpressionBuilder()` constructor.
    if (expr is InstanceCreationExpression &&
        PetitParserTypeChecker.isExpressionBuilderType(expr.staticType)) {
      return _BuilderValue(ExpressionBuilder<Object?>());
    }

    // `GrammarDefinition` subclass constructor.
    if (expr is InstanceCreationExpression &&
        expr.staticType is InterfaceType) {
      final typeEl = (expr.staticType! as InterfaceType).element;
      if (PetitParserTypeChecker.isGrammarDefinitionSubtype(typeEl) &&
          !PetitParserTypeChecker.isGrammarDefinitionClass(typeEl)) {
        return _GrammarInstanceValue(typeEl);
      }
    }

    // Track simple local assignments (`s = ...`, `s += ...`) for scope-aware
    // string and int evaluation.
    if (expr is AssignmentExpression) {
      final lhs = PetitParserTypeChecker.unwrapParentheses(expr.leftHandSide);
      if (lhs is SimpleIdentifier &&
          lhs.element != null &&
          scope.containsKey(lhs.element)) {
        final el = lhs.element!;
        final op = expr.operator.type;
        if (op == TokenType.EQ) {
          final rhsVal = _evalExpressionValue(
            expr.rightHandSide,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          if (rhsVal != null) {
            scope[el] = rhsVal;
          } else {
            scope.remove(el);
          }
          return rhsVal;
        }
        if (op == TokenType.PLUS_EQ) {
          final prev = scope[el];
          if (prev is _ConstantValue && prev.value is String) {
            final rhsStr = _evalString(expr.rightHandSide, scope);
            if (rhsStr != null &&
                (prev.value as String).length + rhsStr.length <=
                    ConstantEval.maxStringLength) {
              final next = _ConstantValue((prev.value as String) + rhsStr);
              scope[el] = next;
              return next;
            }
          } else if (prev is _ConstantValue && prev.value is int) {
            final rhsInt = _evalInt(expr.rightHandSide, scope);
            if (rhsInt != null) {
              final next = _ConstantValue((prev.value as int) + rhsInt);
              scope[el] = next;
              return next;
            }
          }
          scope.remove(el);
          return null;
        }
        scope.remove(el);
        return null;
      }
    }

    // Cascade expression (`builder..primitive(...)`, `builder.group()..left(...)`,
    // `builder..group().prefix(...)`, `undefined()..set(...)`).
    if (expr is CascadeExpression) {
      final targetValue = _evalExpressionValue(
        expr.target,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (targetValue != null) {
        for (final section in expr.cascadeSections) {
          _evalCascadeSection(
            section,
            targetValue,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
      }
      return targetValue;
    }

    // Method calls on `ExpressionBuilder`, `ExpressionGroup`, or `SettableParser.set`.
    if (expr is MethodInvocation && expr.realTarget != null) {
      final targetExpr = expr.realTarget!;
      if (PetitParserTypeChecker.isExpressionBuilderType(
        targetExpr.staticType,
      )) {
        final targetVal = _evalExpressionValue(
          targetExpr,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        if (targetVal is _BuilderValue) {
          return _invokeBuilderMethod(
            targetVal.builder,
            expr,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
      }
      if (PetitParserTypeChecker.isExpressionGroupType(targetExpr.staticType)) {
        final targetVal = _evalExpressionValue(
          targetExpr,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        if (targetVal is _GroupValue) {
          _invokeGroupMethod(
            targetVal.group,
            expr,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          return null;
        }
      }
      if (PetitParserTypeChecker.isPetitParserMethod(
        expr.methodName.element,
        name: 'set',
        enclosingName: 'SettableParser',
      )) {
        final targetVal = _evalExpressionValue(
          targetExpr,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        final args = PetitParserTypeChecker.positionalArguments(
          expr.argumentList,
        );
        if (targetVal is _ParserValue &&
            targetVal.parser is SettableParser &&
            args.isNotEmpty) {
          final delegate = _evalParser(
            args.first,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          (targetVal.parser as SettableParser).set(delegate);
        }
        return null;
      }
    }

    // Local scope lookup for builder/group/parser/constant variables.
    if (expr is SimpleIdentifier && expr.element != null) {
      final bound = scope[expr.element];
      if (bound != null) {
        _readScopeElements?.add(expr.element!);
        return bound;
      }
    }

    if (PetitParserTypeChecker.isParserType(expr.staticType)) {
      return _ParserValue(
        _evalParser(
          expr,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        ),
      );
    }

    // Constant primitive fallback (String / int / bool / List<int>).
    final str = _evalString(expr, scope);
    if (str != null) return _ConstantValue(str);
    final intVal = _evalInt(expr, scope);
    if (intVal != null) return _ConstantValue(intVal);
    final boolVal = _evalBool(expr, scope);
    if (boolVal != null) return _ConstantValue(boolVal);
    final intList = ConstantEval.evalIntList(expr);
    if (intList != null) return _ConstantValue(intList);

    // Un-evaluated expression (e.g., `helper(p)`, `list.add(p)`, assignment):
    // conservatively mark any unset local `SettableParser` passed into it as
    // opaque so we never emit false `unresolved_settable`.
    if (expr is MethodInvocation ||
        expr is FunctionExpressionInvocation ||
        expr is InstanceCreationExpression ||
        expr is AssignmentExpression) {
      _markEscapingSettables(expr, filePath, scope);
    }

    return null;
  }

  _EvalValue? _evalCascadeSection(
    Expression section,
    _EvalValue cascadeTarget, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (section is CascadeExpression) {
      final innerTarget = _evalCascadeSection(
        section.target,
        cascadeTarget,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (innerTarget != null) {
        for (final inner in section.cascadeSections) {
          _evalCascadeSection(
            inner,
            innerTarget,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
      }
      return innerTarget;
    }

    if (section is MethodInvocation) {
      final _EvalValue? receiver;
      if (section.target == null) {
        receiver = cascadeTarget;
      } else {
        receiver = _evalCascadeSection(
          section.target!,
          cascadeTarget,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
      if (receiver == null) return null;
      return _applyCascadedCall(
        receiver,
        section,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    return null;
  }

  _EvalValue? _applyCascadedCall(
    _EvalValue target,
    MethodInvocation section, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (target is _BuilderValue) {
      return _invokeBuilderMethod(
        target.builder,
        section,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }
    if (target is _GroupValue) {
      _invokeGroupMethod(
        target.group,
        section,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      return null;
    }
    if (target is _ParserValue &&
        target.parser is SettableParser &&
        section.methodName.name == 'set') {
      final args = PetitParserTypeChecker.positionalArguments(
        section.argumentList,
      );
      if (args.isNotEmpty) {
        final delegate = _evalParser(
          args.first,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        (target.parser as SettableParser).set(delegate);
      }
    }
    return null;
  }

  _EvalValue? _invokeBuilderMethod(
    ExpressionBuilder<Object?> builder,
    MethodInvocation call, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final name = call.methodName.name;
    final args = PetitParserTypeChecker.positionalArguments(call.argumentList);
    switch (name) {
      case 'primitive':
        if (args.isNotEmpty) {
          final p = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          builder.primitive(p);
        }
        return null;
      case 'wrapper':
        if (args.length >= 2) {
          final left = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final right = _evalParser(
            args[1],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          builder.wrapper(left, right, _identityWrapper);
          if (args.length >= 3) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
        return null;
      case 'group':
        return _GroupValue(builder.group());
      case 'build':
        try {
          final built = builder.build();
          final span = AstSpan.fromEntity(filePath, call);
          origins.recordNode(built, span);
          return _ParserValue(built);
        } on Object {
          return _ParserValue(
            _makeOpaque(
              'ExpressionBuilder.build()',
              AstSpan.fromEntity(filePath, call),
            ),
          );
        }
      default:
        return null;
    }
  }

  void _invokeGroupMethod(
    ExpressionGroup<Object?> group,
    MethodInvocation call, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final name = call.methodName.name;
    final args = PetitParserTypeChecker.positionalArguments(call.argumentList);
    switch (name) {
      case 'wrapper':
        if (args.length >= 2) {
          final left = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final right = _evalParser(
            args[1],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          // ignore: deprecated_member_use
          group.wrapper(left, right, _identityWrapper);
          if (args.length >= 3) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
      case 'prefix':
        if (args.isNotEmpty) {
          final op = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          group.prefix(op, _identityPrefix);
          if (args.length >= 2) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
      case 'postfix':
        if (args.isNotEmpty) {
          final op = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          group.postfix(op, _identityPostfix);
          if (args.length >= 2) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
      case 'left':
        if (args.isNotEmpty) {
          final op = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          group.left(op, _identityBinary);
          if (args.length >= 2) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
      case 'right':
        if (args.isNotEmpty) {
          final op = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          group.right(op, _identityBinary);
          if (args.length >= 2) {
            _skippedActions.add('ExpressionBuilder');
          }
        }
      case 'optional':
        try {
          group.optional(null);
        } on AssertionError {
          // Duplicate `.optional(...)` on the same group; ignore cleanly.
        }
    }
  }

  Parser<dynamic> _evalParser(
    Expression expression, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    var expr = PetitParserTypeChecker.unwrapParentheses(expression);
    while (expr is AsExpression) {
      expr = PetitParserTypeChecker.unwrapParentheses(expr.expression);
    }
    final span = AstSpan.fromEntity(filePath, expr);

    if (++_nodeCount > EvaluationBudgets.maxNodesPerGrammar) {
      return _makeOpaque('budget_exceeded', span);
    }

    // 1. Binary operators (`a | b`, `a & b`).
    if (expr is BinaryExpression) {
      return _evalBinary(
        expr,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 1b. Conditional expression with constant condition (`kFlag ? a : b`).
    if (expr is ConditionalExpression) {
      final cond = _evalBool(expr.condition, scope);
      if (cond == true) {
        return _evalParser(
          expr.thenExpression,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
      if (cond == false) {
        return _evalParser(
          expr.elseExpression,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
      return _makeOpaque('conditional', span);
    }

    // 1c. Switch expression with statically known scrutinee (e.g.
    // `switch (input) { final Parser p => ..., final String s => ... }`).
    if (expr is SwitchExpression) {
      return _evalSwitchExpression(
        expr,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 2. Cascade (`undefined()..set(...)`).
    if (expr is CascadeExpression) {
      final result = _evalExpressionValue(
        expr,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (result is _ParserValue) return result.parser;
      return _makeOpaque('cascade', span);
    }

    // 3. Property access (`builder.loopback`, static/instance field references).
    if (expr is PropertyAccess) {
      if (expr.propertyName.name == 'loopback' &&
          PetitParserTypeChecker.isExpressionBuilderType(
            expr.realTarget.staticType,
          )) {
        final targetVal = _evalExpressionValue(
          expr.realTarget,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        if (targetVal is _BuilderValue) {
          final loopback = targetVal.builder.loopback;
          origins.recordNode(loopback, span);
          return loopback;
        }
      }
      return _evalVariableOrFieldReference(
        expr.propertyName.element,
        span: span,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    if (expr is PrefixedIdentifier) {
      if (expr.identifier.name == 'loopback' &&
          PetitParserTypeChecker.isExpressionBuilderType(
            expr.prefix.staticType,
          )) {
        final targetVal = _evalExpressionValue(
          expr.prefix,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        if (targetVal is _BuilderValue) {
          final loopback = targetVal.builder.loopback;
          origins.recordNode(loopback, span);
          return loopback;
        }
      }
      return _evalVariableOrFieldReference(
        expr.element,
        span: span,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 4. Local/field/top-level identifier.
    if (expr is SimpleIdentifier) {
      return _evalVariableOrFieldReference(
        expr.element,
        span: span,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 5. Method / top-level function invocations.
    if (expr is MethodInvocation) {
      return _evalMethodInvocation(
        expr,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    return _makeOpaqueExpression(expr, span);
  }

  Parser<dynamic> _evalSwitchExpression(
    SwitchExpression expr, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final scrutinee = _evalExpressionValue(
      expr.expression,
      filePath: filePath,
      scope: scope,
      grammarContext: grammarContext,
    );
    if (scrutinee == null) {
      return _makeOpaque('switch', span);
    }

    for (final switchCase in expr.cases) {
      final caseScope = Map<Element, _EvalValue>.of(scope);
      final matched = _matchSwitchPattern(
        switchCase.guardedPattern.pattern,
        scrutinee: scrutinee,
        filePath: filePath,
        scope: caseScope,
        grammarContext: grammarContext,
      );
      if (matched == null) {
        // Unknown pattern shape: cannot safely skip to later cases.
        return _makeOpaque('switch', span);
      }
      if (!matched) continue;

      final whenClause = switchCase.guardedPattern.whenClause;
      if (whenClause != null) {
        final guard = _evalBool(whenClause.expression, caseScope);
        if (guard == null) return _makeOpaque('switch_guard', span);
        if (!guard) continue;
      }

      return _evalParser(
        switchCase.expression,
        filePath: filePath,
        scope: caseScope,
        grammarContext: grammarContext,
      );
    }

    return _makeOpaque('switch_unmatched', span);
  }

  /// Matches a Dart 3 pattern against a statically evaluated [_EvalValue].
  /// Returns `true` if matched (populating [scope] with any bound variables),
  /// `false` if definitely not matched, or `null` if indeterminate.
  bool? _matchSwitchPattern(
    DartPattern pattern, {
    required _EvalValue scrutinee,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (pattern is ParenthesizedPattern) {
      return _matchSwitchPattern(
        pattern.pattern,
        scrutinee: scrutinee,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }
    if (pattern is WildcardPattern) {
      final type = pattern.type?.type;
      if (type == null) return true;
      return _evalValueMatchesType(scrutinee, type);
    }
    if (pattern is DeclaredVariablePattern) {
      final type = pattern.type?.type;
      if (type != null) {
        final matchesType = _evalValueMatchesType(scrutinee, type);
        if (matchesType != true) return matchesType;
      }
      final element = pattern.declaredFragment?.element;
      if (element != null) {
        scope[element] = scrutinee;
      }
      return true;
    }
    if (pattern is ConstantPattern) {
      if (scrutinee is! _ConstantValue) return false;
      final expected = _evalExpressionValue(
        pattern.expression,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (expected is! _ConstantValue) return null;
      return scrutinee.value == expected.value;
    }
    if (pattern is LogicalOrPattern) {
      final left = _matchSwitchPattern(
        pattern.leftOperand,
        scrutinee: scrutinee,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (left == true) return true;
      if (left == null) return null;
      return _matchSwitchPattern(
        pattern.rightOperand,
        scrutinee: scrutinee,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }
    return null;
  }

  bool? _evalValueMatchesType(_EvalValue value, DartType type) {
    if (type.isDartCoreObject || type is DynamicType) return true;
    if (value is _ParserValue) {
      return PetitParserTypeChecker.isParserType(type);
    }
    if (value is _ConstantValue) {
      final raw = value.value;
      if (raw == null) return type.isDartCoreNull;
      if (raw is String) return type.isDartCoreString;
      if (raw is int) return type.isDartCoreInt || type.isDartCoreNum;
      if (raw is double) return type.isDartCoreDouble || type.isDartCoreNum;
      if (raw is bool) return type.isDartCoreBool;
      if (raw is List) return type.isDartCoreList || type.isDartCoreIterable;
      return null;
    }
    return null;
  }

  Parser<dynamic> _evalVariableOrFieldReference(
    Element? element, {
    required AstSpan span,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (element == null) return _makeOpaque('unresolved_id', span);

    final direct = scope[element];
    if (direct is _ParserValue) {
      _readScopeElements?.add(element);
      if (element is FormalParameterElement ||
          element is PatternVariableElement) {
        origins.markParameterDerived(direct.parser);
      }
      return direct.parser;
    }

    final variableElement = element is PropertyAccessorElement
        ? element.variable
        : element;
    final fromVar = scope[variableElement];
    if (fromVar is _ParserValue) {
      _readScopeElements?.add(variableElement);
      if (variableElement is FormalParameterElement ||
          variableElement is PatternVariableElement) {
        origins.markParameterDerived(fromVar.parser);
      }
      return fromVar.parser;
    }

    // Check active grammar / implicit grammar auxiliary parser placeholders
    // first so direct references to variables, fields, or getters become
    // first-class labeled parsers with call-site spans.
    if (grammarContext != null) {
      final auxKey =
          grammarContext.auxiliaryRuleKeys[element] ??
          grammarContext.auxiliaryRuleKeys[variableElement];
      final auxPlaceholder =
          grammarContext.auxiliaryPlaceholders[element] ??
          grammarContext.auxiliaryPlaceholders[variableElement];
      if (auxKey != null && auxPlaceholder != null) {
        origins.recordRefCallSite(auxKey, span);
        return auxPlaceholder;
      }

      if (!index.mutatedOrEscapedSettables.contains(variableElement) &&
          !index.mutatedOrEscapedSettables.contains(
            variableElement.baseElement,
          )) {
        final promoted = _promoteAuxiliaryReference(
          element: element,
          variableElement: variableElement,
          span: span,
          grammarContext: grammarContext,
        );
        if (promoted != null) return promoted;
      }
    }

    // Reuse previously evaluated top-level/field parsers within the same root
    // so mutations like `_p.set(char('a')); return _p.end();` operate on the
    // same `SettableParser` instance.
    final cached =
        _rootVariableCache[element] ?? _rootVariableCache[variableElement];
    if (cached != null) return cached;

    // Resolve explicit top-level or class getters returning `Parser`.
    if (element is GetterElement) {
      final topGetter = index.topLevelGetters[element];
      if (topGetter != null &&
          topGetter.functionExpression.body is! EmptyFunctionBody &&
          _evaluatingVariables.add(element)) {
        try {
          final evaluated = _evalFunctionBody(
            topGetter.functionExpression.body,
            filePath: index.topLevelGetterPaths[element] ?? '',
            scope: {},
            grammarContext: null,
          );
          _rootVariableCache[element] = evaluated;
          return evaluated;
        } finally {
          _evaluatingVariables.remove(element);
        }
      }
      final clsGetter = index.classGetters[element];
      if (clsGetter != null &&
          clsGetter.body is! EmptyFunctionBody &&
          _evaluatingVariables.add(element)) {
        try {
          final evaluated = _evalFunctionBody(
            clsGetter.body,
            filePath: index.classGetterPaths[element] ?? '',
            scope: {},
            grammarContext: grammarContext,
          );
          _rootVariableCache[element] = evaluated;
          return evaluated;
        } finally {
          _evaluatingVariables.remove(element);
        }
      }
    }

    // Resolve same-library or imported top-level or class field initializers
    // (guarded against circular references).
    if (variableElement is TopLevelVariableElement) {
      final baseVar = variableElement.baseElement;
      final decl =
          index.topLevelVariables[variableElement] ??
          index.topLevelVariables[baseVar];
      final init = decl?.initializer;
      if (init != null && _evaluatingVariables.add(baseVar)) {
        try {
          final evaluated = _evalParser(
            init,
            filePath:
                index.topLevelVariablePaths[variableElement] ??
                index.topLevelVariablePaths[baseVar] ??
                '',
            scope: {},
            grammarContext: null,
          );
          if ((index.mutatedOrEscapedSettables.contains(variableElement) ||
                  index.mutatedOrEscapedSettables.contains(baseVar)) &&
              evaluated is SettableParser &&
              evaluated.delegate is FailureParser) {
            evaluated.set(
              _makeOpaque('external_set:${decl!.name.lexeme}', span),
            );
            _failedResolveResolvables.add(evaluated);
          }
          _rootVariableCache[variableElement] = evaluated;
          return evaluated;
        } finally {
          _evaluatingVariables.remove(baseVar);
        }
      }
    } else if (variableElement is FieldElement) {
      final baseField = variableElement.baseElement;
      final decl = index.fields[variableElement] ?? index.fields[baseField];
      final init = decl?.initializer;
      if (init != null && _evaluatingVariables.add(baseField)) {
        try {
          final evaluated = _evalParser(
            init,
            filePath:
                index.fieldPaths[variableElement] ??
                index.fieldPaths[baseField] ??
                '',
            scope: {},
            grammarContext: grammarContext,
          );
          if ((index.mutatedOrEscapedSettables.contains(variableElement) ||
                  index.mutatedOrEscapedSettables.contains(baseField)) &&
              evaluated is SettableParser &&
              evaluated.delegate is FailureParser) {
            evaluated.set(
              _makeOpaque('external_set:${decl!.name.lexeme}', span),
            );
            _failedResolveResolvables.add(evaluated);
          }
          _rootVariableCache[variableElement] = evaluated;
          return evaluated;
        } finally {
          _evaluatingVariables.remove(baseField);
        }
      }
    }

    return _makeOpaque(element.name ?? 'var', span);
  }

  /// Promotes a directly referenced variable, field, or getter inside a
  /// [_GrammarContext] into a labeled auxiliary parser so Railroad,
  /// Dependencies, Parser Inspector, and Run display it as a first-class
  /// parser even when not referenced via `ref0(...)`.
  Parser<dynamic>? _promoteAuxiliaryReference({
    required Element element,
    required Element variableElement,
    required AstSpan span,
    required _GrammarContext grammarContext,
  }) {
    String? name;
    String declPath = '';
    AstSpan? defSpan;
    Expression? initExpr;
    FunctionBody? fnBody;
    Element keyElement = variableElement;
    _GrammarContext? bodyGrammarContext = grammarContext;

    if (element is GetterElement &&
        index.topLevelGetters.containsKey(element)) {
      final decl = index.topLevelGetters[element]!;
      if (decl.functionExpression.body is EmptyFunctionBody) return null;
      keyElement = element;
      name = decl.name.lexeme;
      declPath = index.topLevelGetterPaths[element] ?? '';
      defSpan = AstSpan.fromEntity(declPath, decl.name);
      fnBody = decl.functionExpression.body;
      bodyGrammarContext = null;
    } else if (element is GetterElement &&
        index.classGetters.containsKey(element)) {
      final decl = index.classGetters[element]!;
      if (decl.body is EmptyFunctionBody) return null;
      keyElement = element;
      name = decl.name.lexeme;
      declPath = index.classGetterPaths[element] ?? '';
      defSpan = AstSpan.fromEntity(declPath, decl.name);
      fnBody = decl.body;
    } else if (variableElement is TopLevelVariableElement &&
        index.topLevelVariables.containsKey(variableElement)) {
      final decl = index.topLevelVariables[variableElement]!;
      final init = decl.initializer;
      if (init == null ||
          !PetitParserTypeChecker.isParserType(init.staticType)) {
        return null;
      }
      keyElement = variableElement;
      name = decl.name.lexeme;
      declPath = index.topLevelVariablePaths[variableElement] ?? '';
      defSpan = AstSpan.fromEntity(declPath, decl.name);
      initExpr = init;
      bodyGrammarContext = null;
    } else if (variableElement is FieldElement &&
        index.fields.containsKey(variableElement)) {
      final decl = index.fields[variableElement]!;
      final init = decl.initializer;
      if (init == null ||
          !PetitParserTypeChecker.isParserType(init.staticType)) {
        return null;
      }
      keyElement = variableElement;
      name = decl.name.lexeme;
      declPath = index.fieldPaths[variableElement] ?? '';
      defSpan = AstSpan.fromEntity(declPath, decl.name);
      initExpr = init;
    } else {
      return null;
    }

    final existingPlaceholder =
        grammarContext.auxiliaryPlaceholders[keyElement];
    final existingKey = grammarContext.auxiliaryRuleKeys[keyElement];
    if (existingPlaceholder != null && existingKey != null) {
      origins.recordRefCallSite(existingKey, span);
      return existingPlaceholder;
    }

    final ruleKey = RuleKey(
      name: name,
      enclosingName: grammarContext.name,
      filePath: declPath,
    );
    final placeholder = undefined<Object?>(
      message: 'Unresolved parser ${ruleKey.displayName}',
    );
    grammarContext.auxiliaryRuleKeys[keyElement] = ruleKey;
    grammarContext.auxiliaryPlaceholders[keyElement] = placeholder;
    grammarContext.internalPlaceholders.add(placeholder);
    origins.recordRefCallSite(ruleKey, span);

    if (grammarContext.evaluatedAuxiliary.add(keyElement)) {
      final Parser<dynamic> body;
      if (initExpr != null) {
        body = _evalParser(
          initExpr,
          filePath: declPath,
          scope: {},
          grammarContext: bodyGrammarContext,
        );
      } else {
        body = _evalFunctionBody(
          fnBody!,
          filePath: declPath,
          scope: {},
          grammarContext: bodyGrammarContext,
        );
      }
      final wrapper = LabelParser<dynamic>(body, ruleKey.name);
      origins.registerRuleWrapper(ruleKey, wrapper, defSpan);
      placeholder.set(wrapper);
      grammarContext.auxiliaryRules[ruleKey] = wrapper;
      final displayType = _parserTypeDisplay(
        keyElement,
        fallbackType: initExpr?.staticType,
      );
      if (displayType != null) {
        grammarContext.auxiliaryRuleTypes[ruleKey] = displayType;
      }
    }
    return placeholder;
  }

  Parser<dynamic> _evalBinary(
    BinaryExpression expr, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final opType = expr.operator.type;
    if (opType == TokenType.BAR &&
        PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '|')) {
      final left = _evalParser(
        expr.leftOperand,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      final right = _evalParser(
        expr.rightOperand,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      return _buildOrChoice(
        left: left,
        leftExpr: expr.leftOperand,
        right: right,
        rightExpr: expr.rightOperand,
        span: span,
        filePath: filePath,
      );
    }

    if (opType == TokenType.AMPERSAND &&
        PetitParserTypeChecker.isPetitParserMethod(expr.element, name: '&')) {
      final left = _evalParser(
        expr.leftOperand,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      final right = _evalParser(
        expr.rightOperand,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      return _buildSeqPair(
        left: left,
        leftExpr: expr.leftOperand,
        right: right,
        rightExpr: expr.rightOperand,
        span: span,
        filePath: filePath,
      );
    }

    return _makeOpaque('binary:${expr.operator.lexeme}', span);
  }

  ChoiceParser<dynamic> _buildOrChoice({
    required Parser<dynamic> left,
    required Expression leftExpr,
    required Parser<dynamic> right,
    required Expression rightExpr,
    required AstSpan span,
    required String filePath,
    FailureJoiner? failureJoiner,
  }) {
    // Preserve reified `ChoiceParser<String>` when both operands are
    // `Parser<String>` so upstream `MergeCharacterChoice` matches faithfully.
    final ChoiceParser<dynamic> result;
    if (left is Parser<String> && right is Parser<String>) {
      result = left.or(right, failureJoiner: failureJoiner);
    } else {
      result = left.or(right, failureJoiner: failureJoiner);
    }
    origins.recordNode(result, span);
    if (left is ChoiceParser &&
        result.children.length == left.children.length + 1 &&
        !identical(result.children.first, left)) {
      origins.copyChildren(left, result);
      origins.recordChild(
        result,
        left.children.length,
        AstSpan.fromEntity(filePath, rightExpr),
      );
    } else {
      origins.recordChild(result, 0, AstSpan.fromEntity(filePath, leftExpr));
      origins.recordChild(result, 1, AstSpan.fromEntity(filePath, rightExpr));
    }
    return result;
  }

  Parser<dynamic> _buildSeqPair({
    required Parser<dynamic> left,
    required Expression leftExpr,
    required Parser<dynamic> right,
    required Expression rightExpr,
    required AstSpan span,
    required String filePath,
  }) {
    final result = left.seq(right);
    origins.recordNode(result, span);
    if (left is SequenceParser) {
      origins.copyChildren(left, result);
      origins.recordChild(
        result,
        left.children.length,
        AstSpan.fromEntity(filePath, rightExpr),
      );
    } else {
      origins.recordChild(result, 0, AstSpan.fromEntity(filePath, leftExpr));
      origins.recordChild(result, 1, AstSpan.fromEntity(filePath, rightExpr));
    }
    return result;
  }

  Parser<dynamic> _evalMethodInvocation(
    MethodInvocation call, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final element = call.methodName.element;
    final methodName = call.methodName.name;

    // 1. Top-level PetitParser factories & functions.
    if (element is TopLevelFunctionElement &&
        PetitParserTypeChecker.isPetitParserLibrary(element.library)) {
      return _evalTopLevelPetitParserCall(
        call,
        name: methodName,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 2. `ExpressionBuilder.build()`.
    if (call.realTarget != null &&
        PetitParserTypeChecker.isExpressionBuilderType(
          call.realTarget!.staticType,
        )) {
      final targetVal = _evalExpressionValue(
        call.realTarget!,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (targetVal is _BuilderValue) {
        final result = _invokeBuilderMethod(
          targetVal.builder,
          call,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
        if (result is _ParserValue) return result.parser;
      }
      return _makeOpaque('ExpressionBuilder.$methodName', span);
    }

    // 3. `GrammarDefinition.build()` / `GrammarDefinition.buildFrom(...)`.
    if (PetitParserTypeChecker.isPetitParserMethod(
          element,
          name: 'build',
          enclosingName: 'GrammarDefinition',
        ) ||
        PetitParserTypeChecker.isPetitParserMethod(
          element,
          name: 'buildFrom',
          enclosingName: 'GrammarDefinition',
        )) {
      return _evalGrammarBuild(
        call,
        methodName: methodName,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // 4. Extension methods on `Iterable<Parser>` / `Record` / `String`.
    if (call.realTarget != null &&
        PetitParserTypeChecker.isPetitParserMethod(element)) {
      final enclosing = element?.enclosingElement?.name;
      if (methodName == 'toChoiceParser' &&
          enclosing == 'ChoiceIterableExtension') {
        return _evalIterableCombinator(
          call,
          isChoice: true,
          span: span,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
      if (methodName == 'toSequenceParser') {
        if (enclosing == 'SequenceIterableExtension') {
          return _evalIterableCombinator(
            call,
            isChoice: false,
            span: span,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
        if (enclosing != null &&
            enclosing.startsWith('RecordOfParsersExtension')) {
          return _evalRecordToSequenceParser(
            call,
            span: span,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        }
      }
      if (methodName == 'toParser') {
        return _evalStringToParser(call, span: span, scope: scope);
      }

      // 5. Combinators / actions / repeaters on `Parser`.
      if (PetitParserTypeChecker.isParserType(call.realTarget!.staticType)) {
        return _evalParserMethodCall(
          call,
          methodName: methodName,
          span: span,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        );
      }
    }

    // 6. Direct call to a same-library or imported helper method/function
    // returning Parser (outside `refN`, including parametrized helpers
    // statically resolved with positional/named/default arguments).
    if (element is MethodElement &&
        PetitParserTypeChecker.isParserType(element.returnType)) {
      final isSuperCall = call.target is SuperExpression;
      final hasExternalTarget =
          call.target != null &&
          call.target is! ThisExpression &&
          call.target is! SuperExpression;
      final matchesActiveContext =
          grammarContext != null &&
          (!hasExternalTarget ||
              _matchesGrammarContextReceiver(call.target, grammarContext));
      if (matchesActiveContext && call.argumentList.arguments.isEmpty) {
        final resolvedMethod = isSuperCall
            ? element
            : (element.name != null
                  ? (grammarContext.effectiveMethods[element.name!] ?? element)
                  : element);
        final placeholder = grammarContext.placeholders[resolvedMethod];
        if (placeholder != null) {
          final key = grammarContext.ruleKeys[resolvedMethod];
          if (key != null) {
            origins.recordRefCallSite(key, span);
          }
          return placeholder;
        }
        if (isSuperCall && index.methods.containsKey(resolvedMethod)) {
          final superPath = index.methodFilePaths[resolvedMethod] ?? filePath;
          final superKey = RuleKey(
            name: resolvedMethod.name ?? '<unnamed>',
            enclosingName:
                resolvedMethod.enclosingElement?.name ?? grammarContext.name,
            filePath: superPath,
          );
          final superPlaceholder = undefined<Object?>(
            message: 'Unresolved super parser ${superKey.displayName}',
          );
          grammarContext.ruleKeys[resolvedMethod] = superKey;
          grammarContext.placeholders[resolvedMethod] = superPlaceholder;
          grammarContext.internalPlaceholders.add(superPlaceholder);
          origins.recordRefCallSite(superKey, span);
          _evaluateGrammarParser(resolvedMethod, superKey, grammarContext);
          return superPlaceholder;
        }
      }
      final dispatchElement =
          (matchesActiveContext && !isSuperCall && element.name != null)
          ? (grammarContext.effectiveMethods[element.name!] ?? element)
          : element;
      final methodDecl = index.methods[dispatchElement];
      if (methodDecl != null && methodDecl.body is! EmptyFunctionBody) {
        final formalParams =
            methodDecl.parameters?.parameters ?? const <FormalParameter>[];
        if (formalParams.isEmpty && call.argumentList.arguments.isEmpty) {
          if (grammarContext != null) {
            final existingPlaceholder =
                grammarContext.auxiliaryPlaceholders[dispatchElement];
            final existingKey =
                grammarContext.auxiliaryRuleKeys[dispatchElement];
            if (existingPlaceholder != null && existingKey != null) {
              origins.recordRefCallSite(existingKey, span);
              return existingPlaceholder;
            }
          }
          final cached = _rootVariableCache[dispatchElement];
          if (cached != null) return cached;
          if (_evaluatingVariables.add(dispatchElement)) {
            try {
              final evaluated = _evalFunctionBody(
                methodDecl.body,
                filePath: index.methodFilePaths[dispatchElement] ?? filePath,
                scope: {},
                grammarContext: matchesActiveContext ? grammarContext : null,
              );
              _rootVariableCache[dispatchElement] = evaluated;
              return evaluated;
            } finally {
              _evaluatingVariables.remove(dispatchElement);
            }
          }
        } else {
          final ruleKey = grammarContext?.ruleKeys[dispatchElement];
          if (ruleKey != null) {
            origins.recordRefCallSite(ruleKey, span);
          }
          return _invokeParametrizedCallable(
            callableKey: dispatchElement,
            callableName: dispatchElement.name ?? methodName,
            formalParams: formalParams,
            body: methodDecl.body,
            bodyFilePath: index.methodFilePaths[dispatchElement] ?? filePath,
            argumentList: call.argumentList,
            callSpan: span,
            callFilePath: filePath,
            callerScope: scope,
            baseScope: const {},
            grammarContext: matchesActiveContext ? grammarContext : null,
          );
        }
      }
    }

    if (element is TopLevelFunctionElement &&
        PetitParserTypeChecker.isParserType(element.returnType)) {
      final fnDecl = index.topLevelFunctions[element];
      if (fnDecl != null &&
          fnDecl.functionExpression.body is! EmptyFunctionBody) {
        final formalParams =
            fnDecl.functionExpression.parameters?.parameters ??
            const <FormalParameter>[];
        if (formalParams.isEmpty && call.argumentList.arguments.isEmpty) {
          if (grammarContext != null) {
            final existingPlaceholder =
                grammarContext.auxiliaryPlaceholders[element];
            final existingKey = grammarContext.auxiliaryRuleKeys[element];
            if (existingPlaceholder != null && existingKey != null) {
              origins.recordRefCallSite(existingKey, span);
              return existingPlaceholder;
            }
            final fnPath = index.topLevelFunctionPaths[element] ?? filePath;
            final ruleKey = RuleKey(
              name: fnDecl.name.lexeme,
              enclosingName: grammarContext.name,
              filePath: fnPath,
            );
            final placeholder = undefined<Object?>(
              message: 'Unresolved parser ${ruleKey.displayName}',
            );
            grammarContext.auxiliaryRuleKeys[element] = ruleKey;
            grammarContext.auxiliaryPlaceholders[element] = placeholder;
            grammarContext.internalPlaceholders.add(placeholder);
            origins.recordRefCallSite(ruleKey, span);
            if (grammarContext.evaluatedAuxiliary.add(element)) {
              final body = _evalFunctionBody(
                fnDecl.functionExpression.body,
                filePath: fnPath,
                scope: {},
                grammarContext: grammarContext,
              );
              final wrapper = LabelParser<dynamic>(body, ruleKey.name);
              origins.registerRuleWrapper(
                ruleKey,
                wrapper,
                AstSpan.fromEntity(fnPath, fnDecl.name),
              );
              placeholder.set(wrapper);
              grammarContext.auxiliaryRules[ruleKey] = wrapper;
              final displayType = _parserTypeDisplay(element);
              if (displayType != null) {
                grammarContext.auxiliaryRuleTypes[ruleKey] = displayType;
              }
            }
            return placeholder;
          }
          final cached = _rootVariableCache[element];
          if (cached != null) return cached;
          if (_evaluatingVariables.add(element)) {
            try {
              final evaluated = _evalFunctionBody(
                fnDecl.functionExpression.body,
                filePath: index.topLevelFunctionPaths[element] ?? filePath,
                scope: {},
                grammarContext: null,
              );
              _rootVariableCache[element] = evaluated;
              return evaluated;
            } finally {
              _evaluatingVariables.remove(element);
            }
          }
        } else {
          return _invokeParametrizedCallable(
            callableKey: element,
            callableName: element.name ?? methodName,
            formalParams: formalParams,
            body: fnDecl.functionExpression.body,
            bodyFilePath: index.topLevelFunctionPaths[element] ?? filePath,
            argumentList: call.argumentList,
            callSpan: span,
            callFilePath: filePath,
            callerScope: scope,
            baseScope: const {},
            grammarContext: grammarContext,
          );
        }
      }
    }

    // 7. Direct call to a local helper function returning Parser.
    if (element != null && scope[element] is _LocalFunctionValue) {
      final localFn = scope[element]! as _LocalFunctionValue;
      final body = localFn.declaration.functionExpression.body;
      if (body is! EmptyFunctionBody) {
        final formalParams =
            localFn.declaration.functionExpression.parameters?.parameters ??
            const <FormalParameter>[];
        return _invokeParametrizedCallable(
          callableKey: element,
          callableName: localFn.declaration.name.lexeme,
          formalParams: formalParams,
          body: body,
          bodyFilePath: localFn.filePath,
          argumentList: call.argumentList,
          callSpan: span,
          callFilePath: filePath,
          callerScope: scope,
          baseScope: localFn.closureScope,
          grammarContext: grammarContext,
        );
      }
    }

    // Conservatively mark any unset local `SettableParser` passed into an
    // un-evaluated helper call as opaque so we never emit false
    // `unresolved_settable`.
    _markEscapingSettables(call.argumentList, filePath, scope);
    return _makeOpaque('call:$methodName', span);
  }

  /// Statically resolves a parametrized helper method, top-level function, or
  /// local function returning a [Parser] by binding positional, named, and
  /// default formal parameter values into a fresh scope (guarded by
  /// [EvaluationBudgets.maxParametrizedDepth]).
  Parser<dynamic> _invokeParametrizedCallable({
    required Element callableKey,
    required String callableName,
    required List<FormalParameter> formalParams,
    required FunctionBody body,
    required String bodyFilePath,
    required ArgumentList argumentList,
    required AstSpan callSpan,
    required String callFilePath,
    required Map<Element, _EvalValue> callerScope,
    required Map<Element, _EvalValue> baseScope,
    required _GrammarContext? grammarContext,
  }) {
    if (_parametrizedDepth >= EvaluationBudgets.maxParametrizedDepth) {
      return _makeOpaque('parametrized_depth:$callableName', callSpan);
    }

    final positionalArgs = <Expression>[];
    final namedArgs = <String, Expression>{};
    for (final arg in argumentList.arguments) {
      if (arg is NamedArgument) {
        namedArgs[arg.name.lexeme] = arg.argumentExpression;
      } else if (arg is Expression) {
        positionalArgs.add(arg);
      }
    }

    final callScope = <Element, _EvalValue>{...baseScope};
    var positionalIndex = 0;
    for (final formal in formalParams) {
      final paramElement = formal.declaredFragment?.element;
      if (paramElement == null) continue;
      final paramName = formal.name?.lexeme;
      Expression? argExpr;
      if (formal.isNamed) {
        if (paramName != null) {
          argExpr = namedArgs[paramName];
        }
      } else if (positionalIndex < positionalArgs.length) {
        argExpr = positionalArgs[positionalIndex++];
      }

      if (argExpr != null) {
        final value = _evalExpressionValue(
          argExpr,
          filePath: callFilePath,
          scope: callerScope,
          grammarContext: grammarContext,
        );
        if (value != null) {
          callScope[paramElement] = value;
        } else if (PetitParserTypeChecker.isParserType(argExpr.staticType)) {
          callScope[paramElement] = _ParserValue(
            _makeOpaque(
              'arg:${paramName ?? 'param'}',
              AstSpan.fromEntity(callFilePath, argExpr),
            ),
          );
        }
      } else if (formal.defaultClause?.value != null) {
        final defaultVal = _evalExpressionValue(
          formal.defaultClause!.value,
          filePath: bodyFilePath,
          scope: baseScope,
          grammarContext: grammarContext,
        );
        if (defaultVal != null) {
          callScope[paramElement] = defaultVal;
        }
      }
    }

    _parametrizedDepth++;
    try {
      return _evalFunctionBody(
        body,
        filePath: bodyFilePath,
        scope: callScope,
        grammarContext: grammarContext,
      );
    } finally {
      _parametrizedDepth--;
    }
  }

  Parser<dynamic> _evalTopLevelPetitParserCall(
    MethodInvocation call, {
    required String name,
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final args = PetitParserTypeChecker.positionalArguments(call.argumentList);

    String? namedString(String argName) {
      final named = PetitParserTypeChecker.namedArgument(
        call.argumentList,
        argName,
      );
      return named == null
          ? null
          : _evalString(named.argumentExpression, scope);
    }

    bool? namedBool(String argName, {bool defaultValue = false}) {
      final named = PetitParserTypeChecker.namedArgument(
        call.argumentList,
        argName,
      );
      if (named == null) return defaultValue;
      return _evalBool(named.argumentExpression, scope);
    }

    Parser<dynamic> record(Parser<dynamic> p) {
      origins.recordNode(p, span);
      return p;
    }

    final hasExplicitMsg = _hasExplicitMessage(call.argumentList);
    Parser<dynamic> recordChar(Parser<dynamic> p) {
      if (hasExplicitMsg) origins.markCustomMessage(p);
      return record(p);
    }

    try {
      switch (name) {
        case 'any':
          final unicode = namedBool('unicode');
          if (unicode == null) return _makeOpaque('any', span);
          final msg = namedString('message');
          return recordChar(
            msg == null
                ? any(unicode: unicode)
                : any(message: msg, unicode: unicode),
          );
        case 'digit':
          final msg = namedString('message');
          return recordChar(msg == null ? digit() : digit(message: msg));
        case 'letter':
          final msg = namedString('message');
          return recordChar(msg == null ? letter() : letter(message: msg));
        case 'lowercase':
          final msg = namedString('message');
          return recordChar(
            msg == null ? lowercase() : lowercase(message: msg),
          );
        case 'uppercase':
          final msg = namedString('message');
          return recordChar(
            msg == null ? uppercase() : uppercase(message: msg),
          );
        case 'whitespace':
          final msg = namedString('message');
          return recordChar(
            msg == null ? whitespace() : whitespace(message: msg),
          );
        case 'word':
          final msg = namedString('message');
          return recordChar(msg == null ? word() : word(message: msg));
        case 'char':
          if (args.isEmpty) return _makeOpaque('char', span);
          final value = _evalString(args[0], scope);
          final ignoreCase = namedBool('ignoreCase');
          final unicode = namedBool('unicode');
          if (value == null || ignoreCase == null || unicode == null) {
            return _makeOpaque('char', span);
          }
          return recordChar(
            char(
              value,
              message: namedString('message'),
              ignoreCase: ignoreCase,
              unicode: unicode,
            ),
          );
        case 'anyOf':
          if (args.isEmpty) return _makeOpaque('anyOf', span);
          final chars = _evalString(args[0], scope);
          final ignoreCase = namedBool('ignoreCase');
          final unicode = namedBool('unicode');
          if (chars == null || ignoreCase == null || unicode == null) {
            return _makeOpaque('anyOf', span);
          }
          return recordChar(
            anyOf(
              chars,
              message: namedString('message'),
              ignoreCase: ignoreCase,
              unicode: unicode,
            ),
          );
        case 'noneOf':
          if (args.isEmpty) return _makeOpaque('noneOf', span);
          final chars = _evalString(args[0], scope);
          final ignoreCase = namedBool('ignoreCase');
          final unicode = namedBool('unicode');
          if (chars == null || ignoreCase == null || unicode == null) {
            return _makeOpaque('noneOf', span);
          }
          return recordChar(
            noneOf(
              chars,
              message: namedString('message'),
              ignoreCase: ignoreCase,
              unicode: unicode,
            ),
          );
        case 'pattern':
          if (args.isEmpty) return _makeOpaque('pattern', span);
          final pat = _evalString(args[0], scope);
          final ignoreCase = namedBool('ignoreCase');
          final unicode = namedBool('unicode');
          if (pat == null || ignoreCase == null || unicode == null) {
            return _makeOpaque('pattern', span);
          }
          return recordChar(
            pattern(
              pat,
              message: namedString('message'),
              ignoreCase: ignoreCase,
              unicode: unicode,
            ),
          );
        case 'range':
          if (args.length < 2) return _makeOpaque('range', span);
          final start = _evalString(args[0], scope);
          final stop = _evalString(args[1], scope);
          final ignoreCase = namedBool('ignoreCase');
          final unicode = namedBool('unicode');
          if (start == null ||
              stop == null ||
              ignoreCase == null ||
              unicode == null) {
            return _makeOpaque('range', span);
          }
          return recordChar(
            range(
              start,
              stop,
              message: namedString('message'),
              ignoreCase: ignoreCase,
              unicode: unicode,
            ),
          );
        case 'string':
          if (args.isEmpty) return _makeOpaque('string', span);
          final literal = _evalString(args[0], scope);
          final ignoreCase = namedBool('ignoreCase');
          if (literal == null || ignoreCase == null) {
            return _makeOpaque('string', span);
          }
          return record(
            string(
              literal,
              message: namedString('message'),
              ignoreCase: ignoreCase,
            ),
          );
        case 'newline':
          final msg = namedString('message');
          return record(msg == null ? newline() : newline(message: msg));
        case 'endOfInput':
          final msg = namedString('message');
          return record(msg == null ? endOfInput() : endOfInput(message: msg));
        case 'epsilon':
          return record(epsilon());
        case 'epsilonWith':
          return record(epsilonWith<Object?>(null));
        case 'failure':
          return record(
            failure<Object?>(message: namedString('message') ?? 'failure'),
          );
        case 'position':
          return record(position());
        case 'predicate':
          if (args.length < 3) return _makeOpaque('predicate', span);
          final len = _evalInt(args[0], scope);
          final msg = _evalString(args[2], scope) ?? 'predicate';
          if (len == null || len <= 0) return _makeOpaque('predicate', span);
          return record(predicate(len, _predicateCallbackFor(call), msg));
        case 'undefined':
          final p = undefined<Object?>(
            message: namedString('message') ?? 'undefined parser',
          );
          _userSettables.add(p);
          origins.settableOrigins[p] = span;
          origins.resolvableOrigins[p] = span;
          origins.recordNode(p, span);
          return p;
        case 'resolve':
          if (args.isEmpty) return _makeOpaque('resolve', span);
          final inner = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          // Inside a grammar (explicit or implicit), defer resolution when
          // `inner` contains evaluator-owned internal placeholders so
          // not-yet-evaluated rules are not turned into `FailureParser` before
          // `_resolveInternalPlaceholders` runs at the end of evaluation.
          final internal = grammarContext?.internalPlaceholders;
          var hasInternalPlaceholder = false;
          final unsetInInner = <SettableParser<dynamic>>[];
          for (final node in allParser(inner)) {
            if (internal != null && internal.contains(node)) {
              hasInternalPlaceholder = true;
              continue;
            }
            if (node is SettableParser && node.delegate is FailureParser) {
              unsetInInner.add(node);
              if (!_userSettables.any((s) => identical(s, node))) {
                _userSettables.add(node);
              }
            }
          }
          if (hasInternalPlaceholder) {
            return inner;
          }
          try {
            final resolved = resolve(inner);
            if (unsetInInner.isNotEmpty) {
              _resolvedRootUnsetSettables[resolved] = unsetInInner;
            }
            return resolved;
          } on StateError {
            // Direct self-cycle `p.set(p)` — keep unresolved so `left_recursion`
            // reports cleanly without crashing evaluation, and suppress
            // redundant `unnecessary_resolvable` since `resolve(...)` WAS called.
            for (final node in allParser(inner)) {
              if (node is ResolvableParser) {
                _failedResolveResolvables.add(node);
              }
            }
            return inner;
          }
        case 'seq2':
        case 'seq3':
        case 'seq4':
        case 'seq5':
        case 'seq6':
        case 'seq7':
        case 'seq8':
        case 'seq9':
          return _evalTypedSeq(
            name,
            args,
            span: span,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        case 'ref':
        case 'ref0':
        case 'ref1':
        case 'ref2':
        case 'ref3':
        case 'ref4':
        case 'ref5':
        case 'ref6':
        case 'ref7':
        case 'ref8':
        case 'ref9':
          return _evalRefCall(
            call,
            args: args,
            span: span,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
        default:
          return _makeOpaque(name, span);
      }
    } on ArgumentError {
      // Invalid constant arguments (e.g., `pattern('z-a')`, invalid char
      // lengths) are handled by Tier 1 rules; degrade cleanly in Tier 2.
      return _makeOpaque(name, span);
    } on AssertionError {
      // PetitParser assertions (e.g., `range('z', 'a')`) are handled by Tier 1
      // rules; degrade cleanly in Tier 2 without crashing analysis.
      return _makeOpaque(name, span);
    }
  }

  Parser<dynamic> _evalTypedSeq(
    String name,
    List<Expression> args, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final expected = int.parse(name.substring(3));
    if (args.length != expected) return _makeOpaque(name, span);
    final children = [
      for (final arg in args)
        _evalParser(
          arg,
          filePath: filePath,
          scope: scope,
          grammarContext: grammarContext,
        ),
    ];
    final Parser<dynamic> result = switch (expected) {
      2 => seq2(children[0], children[1]),
      3 => seq3(children[0], children[1], children[2]),
      4 => seq4(children[0], children[1], children[2], children[3]),
      5 => seq5(
        children[0],
        children[1],
        children[2],
        children[3],
        children[4],
      ),
      6 => seq6(
        children[0],
        children[1],
        children[2],
        children[3],
        children[4],
        children[5],
      ),
      7 => seq7(
        children[0],
        children[1],
        children[2],
        children[3],
        children[4],
        children[5],
        children[6],
      ),
      8 => seq8(
        children[0],
        children[1],
        children[2],
        children[3],
        children[4],
        children[5],
        children[6],
        children[7],
      ),
      9 => seq9(
        children[0],
        children[1],
        children[2],
        children[3],
        children[4],
        children[5],
        children[6],
        children[7],
        children[8],
      ),
      _ => _makeOpaque(name, span),
    };
    origins.recordNode(result, span);
    for (var i = 0; i < args.length; i++) {
      origins.recordChild(result, i, AstSpan.fromEntity(filePath, args[i]));
    }
    return result;
  }

  Parser<dynamic> _evalRefCall(
    MethodInvocation call, {
    required List<Expression> args,
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    if (args.isEmpty) return _makeOpaque('ref', span);

    final targetExpr = PetitParserTypeChecker.unwrapParentheses(args.first);
    final baseTargetExpr = switch (targetExpr) {
      FunctionReference(:final function) =>
        PetitParserTypeChecker.unwrapParentheses(function),
      _ => targetExpr,
    };
    final bool isSuperRef =
        baseTargetExpr is PropertyAccess &&
        baseTargetExpr.target is SuperExpression;
    final bool hasExternalTarget =
        baseTargetExpr is PrefixedIdentifier ||
        (baseTargetExpr is PropertyAccess &&
            baseTargetExpr.target is! ThisExpression &&
            baseTargetExpr.target is! SuperExpression);

    final Element? targetElement = switch (baseTargetExpr) {
      SimpleIdentifier(:final element) => element,
      PrefixedIdentifier(:final element) => element,
      PropertyAccess(:final propertyName) => propertyName.element,
      _ => null,
    };

    // Inside a `GrammarDefinition`, mixin, or implicit class grammar.
    final Expression? refReceiver = switch (baseTargetExpr) {
      PrefixedIdentifier(:final prefix) => prefix,
      PropertyAccess(:final target) => target,
      _ => null,
    };
    final matchesRefContext =
        grammarContext != null &&
        (!hasExternalTarget ||
            _matchesGrammarContextReceiver(refReceiver, grammarContext));
    if (matchesRefContext && targetElement is MethodElement) {
      final methodName = targetElement.name;
      final resolvedMethod = isSuperRef
          ? targetElement
          : (methodName != null
                ? grammarContext.effectiveMethods[methodName] ?? targetElement
                : targetElement);

      final ruleKey =
          grammarContext.ruleKeys[resolvedMethod] ??
          grammarContext.auxiliaryRuleKeys[resolvedMethod];
      if (ruleKey != null) {
        origins.recordRefCallSite(ruleKey, span);
      }

      // Non-parametrized rule reference (`ref0(rule)` or `ref0(super.rule)`).
      if (args.length == 1 && !_isParametrized(resolvedMethod)) {
        final placeholder =
            grammarContext.placeholders[resolvedMethod] ??
            grammarContext.auxiliaryPlaceholders[resolvedMethod];
        if (placeholder != null) {
          return placeholder;
        }
        // Lazily evaluate an overridden superclass parser targeted via
        // `ref0(super.rule)`.
        if (isSuperRef && index.methods.containsKey(resolvedMethod)) {
          final superPath = index.methodFilePaths[resolvedMethod] ?? filePath;
          final superKey = RuleKey(
            name: resolvedMethod.name ?? '<unnamed>',
            enclosingName:
                resolvedMethod.enclosingElement?.name ?? grammarContext.name,
            filePath: superPath,
          );
          final superPlaceholder = undefined<Object?>(
            message: 'Unresolved super parser ${superKey.displayName}',
          );
          grammarContext.ruleKeys[resolvedMethod] = superKey;
          grammarContext.placeholders[resolvedMethod] = superPlaceholder;
          grammarContext.internalPlaceholders.add(superPlaceholder);
          _evaluateGrammarParser(resolvedMethod, superKey, grammarContext);
          return superPlaceholder;
        }
        final methodDecl = index.methods[resolvedMethod];
        if (methodDecl != null && methodDecl.body is! EmptyFunctionBody) {
          final methodPath = index.methodFilePaths[resolvedMethod] ?? filePath;
          final auxKey = RuleKey(
            name: methodDecl.name.lexeme,
            enclosingName: grammarContext.name,
            filePath: methodPath,
          );
          final auxPlaceholder = undefined<Object?>(
            message: 'Unresolved parser ${auxKey.displayName}',
          );
          grammarContext.auxiliaryRuleKeys[resolvedMethod] = auxKey;
          grammarContext.auxiliaryPlaceholders[resolvedMethod] = auxPlaceholder;
          grammarContext.internalPlaceholders.add(auxPlaceholder);
          origins.recordRefCallSite(auxKey, span);
          if (grammarContext.evaluatedAuxiliary.add(resolvedMethod)) {
            final body = _evalFunctionBody(
              methodDecl.body,
              filePath: methodPath,
              scope: {},
              grammarContext: grammarContext,
            );
            final wrapper = LabelParser<dynamic>(body, auxKey.name);
            origins.registerRuleWrapper(
              auxKey,
              wrapper,
              AstSpan.fromEntity(methodPath, methodDecl.name),
            );
            auxPlaceholder.set(wrapper);
            grammarContext.auxiliaryRules[auxKey] = wrapper;
            final displayType = _parserTypeDisplay(resolvedMethod);
            if (displayType != null) {
              grammarContext.auxiliaryRuleTypes[auxKey] = displayType;
            }
          }
          return auxPlaceholder;
        }
        return _makeOpaque('ref:${resolvedMethod.name}', span);
      }

      // Parametrized parser reference (`ref1`..`ref9`).
      final prodArgs = args.sublist(1);
      return _expandParametrizedParser(
        resolvedMethod,
        prodArgs,
        span: span,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
    }

    // Standalone or cross-class `ref` / `ref0`..`ref9` targeting a method.
    if (targetElement is MethodElement) {
      final methodDecl = index.methods[targetElement];
      final methodPath = index.methodFilePaths[targetElement] ?? filePath;
      if (args.length == 1 && !_isParametrized(targetElement)) {
        return _evalStandaloneExecutableRef(
          element: targetElement,
          name: targetElement.name ?? 'method',
          body: methodDecl?.body,
          bodyFilePath: methodPath,
          span: span,
          grammarContext: grammarContext,
        );
      }
      if (methodDecl != null && methodDecl.body is! EmptyFunctionBody) {
        final formalParams =
            methodDecl.parameters?.parameters ?? const <FormalParameter>[];
        return _evalParametrizedRef(
          formalParams: formalParams,
          prodArgs: args.sublist(1),
          body: methodDecl.body,
          bodyFilePath: methodPath,
          callFilePath: filePath,
          callerScope: scope,
          baseScope: const {},
          callerGrammarContext: grammarContext,
          bodyGrammarContext: hasExternalTarget ? null : grammarContext,
        );
      }
    }

    // Standalone `ref` / `ref0`..`ref9` targeting a top-level function.
    if (targetElement is TopLevelFunctionElement && args.length == 1) {
      if (grammarContext != null) {
        final auxPlaceholder =
            grammarContext.auxiliaryPlaceholders[targetElement];
        final auxKey = grammarContext.auxiliaryRuleKeys[targetElement];
        if (auxPlaceholder != null && auxKey != null) {
          origins.recordRefCallSite(auxKey, span);
          return auxPlaceholder;
        }
      }
      final fnDecl = index.topLevelFunctions[targetElement];
      return _evalStandaloneExecutableRef(
        element: targetElement,
        name: targetElement.name ?? 'function',
        body: fnDecl?.functionExpression.body,
        bodyFilePath: index.topLevelFunctionPaths[targetElement] ?? filePath,
        span: span,
        grammarContext: grammarContext,
      );
    }

    if (targetElement is TopLevelFunctionElement && args.length > 1) {
      final fnDecl = index.topLevelFunctions[targetElement];
      if (fnDecl != null &&
          fnDecl.functionExpression.body is! EmptyFunctionBody) {
        final formalParams =
            fnDecl.functionExpression.parameters?.parameters ??
            const <FormalParameter>[];
        return _evalParametrizedRef(
          formalParams: formalParams,
          prodArgs: args.sublist(1),
          body: fnDecl.functionExpression.body,
          bodyFilePath: index.topLevelFunctionPaths[targetElement] ?? filePath,
          callFilePath: filePath,
          callerScope: scope,
          baseScope: const {},
          callerGrammarContext: grammarContext,
          bodyGrammarContext: grammarContext,
        );
      }
    }

    // `ref` / `ref0`..`ref9` targeting a local function in scope.
    if (targetElement != null && scope[targetElement] is _LocalFunctionValue) {
      final localFn = scope[targetElement]! as _LocalFunctionValue;
      final body = localFn.declaration.functionExpression.body;
      if (body is! EmptyFunctionBody) {
        if (args.length == 1) {
          return _evalStandaloneExecutableRef(
            element: targetElement,
            name: localFn.declaration.name.lexeme,
            body: body,
            bodyFilePath: localFn.filePath,
            span: span,
            baseScope: localFn.closureScope,
            grammarContext: grammarContext,
          );
        }
        final formalParams =
            localFn.declaration.functionExpression.parameters?.parameters ??
            const <FormalParameter>[];
        return _evalParametrizedRef(
          formalParams: formalParams,
          prodArgs: args.sublist(1),
          body: body,
          bodyFilePath: localFn.filePath,
          callFilePath: filePath,
          callerScope: scope,
          baseScope: localFn.closureScope,
          callerGrammarContext: grammarContext,
          bodyGrammarContext: grammarContext,
        );
      }
    }

    return _makeOpaque('ref', span);
  }

  Parser<dynamic> _evalStandaloneExecutableRef({
    required Element element,
    required String name,
    required FunctionBody? body,
    required String bodyFilePath,
    required AstSpan span,
    Map<Element, _EvalValue> baseScope = const {},
    required _GrammarContext? grammarContext,
  }) {
    final existing = _standaloneFunctionPlaceholders[element];
    if (existing != null) {
      return existing;
    }
    final placeholder = undefined<Object?>(message: 'Unresolved ref $name');
    origins.resolvableOrigins[placeholder] = span;
    origins.recordNode(placeholder, span);
    _standaloneFunctionPlaceholders[element] = placeholder;
    if (grammarContext != null) {
      grammarContext.internalPlaceholders.add(placeholder);
    }

    if (body != null &&
        _evaluatedStandaloneFunctions.add(element) &&
        body is! EmptyFunctionBody) {
      final evaluated = _evalFunctionBody(
        body,
        filePath: bodyFilePath,
        scope: {...baseScope},
        grammarContext: null,
      );
      placeholder.set(evaluated);
    } else {
      placeholder.set(_makeOpaque('external:$name', span));
    }
    return placeholder;
  }

  Parser<dynamic> _evalParametrizedRef({
    required List<FormalParameter> formalParams,
    required List<Expression> prodArgs,
    required FunctionBody body,
    required String bodyFilePath,
    required String callFilePath,
    required Map<Element, _EvalValue> callerScope,
    required Map<Element, _EvalValue> baseScope,
    required _GrammarContext? callerGrammarContext,
    required _GrammarContext? bodyGrammarContext,
  }) {
    if (_parametrizedDepth >= EvaluationBudgets.maxParametrizedDepth) {
      return _makeOpaque(
        'parametrized_depth',
        AstSpan.fromEntity(callFilePath, body),
      );
    }
    final callScope = <Element, _EvalValue>{...baseScope};
    for (var i = 0; i < formalParams.length; i++) {
      final formal = formalParams[i];
      final paramEl = formal.declaredFragment?.element;
      if (paramEl == null) continue;
      if (i < prodArgs.length) {
        final val = _evalExpressionValue(
          prodArgs[i],
          filePath: callFilePath,
          scope: callerScope,
          grammarContext: callerGrammarContext,
        );
        if (val != null) {
          callScope[paramEl] = val;
        }
      } else if (formal.defaultClause?.value != null) {
        final defaultVal = _evalExpressionValue(
          formal.defaultClause!.value,
          filePath: bodyFilePath,
          scope: baseScope,
          grammarContext: bodyGrammarContext,
        );
        if (defaultVal != null) {
          callScope[paramEl] = defaultVal;
        }
      }
    }
    _parametrizedDepth++;
    try {
      return _evalFunctionBody(
        body,
        filePath: bodyFilePath,
        scope: callScope,
        grammarContext: bodyGrammarContext,
      );
    } finally {
      _parametrizedDepth--;
    }
  }

  Parser<dynamic> _expandParametrizedParser(
    MethodElement method,
    List<Expression> argExprs, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext grammarContext,
  }) {
    if (_parametrizedDepth >= EvaluationBudgets.maxParametrizedDepth) {
      return _makeOpaque('parametrized_depth:${method.name}', span);
    }

    final decl = index.methods[method];
    if (decl == null || decl.body is EmptyFunctionBody) {
      return _makeOpaque('external_parametrized:${method.name}', span);
    }

    final formalParams =
        decl.parameters?.parameters ?? const <FormalParameter>[];
    final evaluatedArgs = <_EvalValue>[];
    for (final argExpr in argExprs) {
      final value = _evalExpressionValue(
        argExpr,
        filePath: filePath,
        scope: scope,
        grammarContext: grammarContext,
      );
      if (value != null) {
        evaluatedArgs.add(value);
      } else {
        evaluatedArgs.add(
          _ParserValue(
            _makeOpaque(
              'parametrized_arg',
              AstSpan.fromEntity(filePath, argExpr),
            ),
          ),
        );
      }
    }

    final instances = grammarContext.parametrizedCache[method] ??= [];
    for (final instance in instances) {
      if (_evalArgListsEqual(instance.args, evaluatedArgs)) {
        return instance.placeholder;
      }
    }

    final placeholder = undefined<Object?>(
      message: 'Parametrized parser ${method.name}',
    );
    grammarContext.internalPlaceholders.add(placeholder);
    instances.add(_ParametrizedInstance(evaluatedArgs, placeholder));

    final parametrizedScope = <Element, _EvalValue>{};
    final methodPath = index.methodFilePaths[method] ?? filePath;
    for (var i = 0; i < formalParams.length; i++) {
      final formal = formalParams[i];
      final paramElement = formal.declaredFragment?.element;
      if (paramElement == null) continue;
      if (i < evaluatedArgs.length) {
        final arg = evaluatedArgs[i];
        if (arg is _ParserValue) {
          origins.markParameterDerived(arg.parser);
        }
        parametrizedScope[paramElement] = arg;
      } else if (formal.defaultClause?.value != null) {
        final defaultVal = _evalExpressionValue(
          formal.defaultClause!.value,
          filePath: methodPath,
          scope: const {},
          grammarContext: grammarContext,
        );
        if (defaultVal != null) {
          parametrizedScope[paramElement] = defaultVal;
        }
      }
    }

    _parametrizedDepth++;
    try {
      final expanded = _evalFunctionBody(
        decl.body,
        filePath: index.methodFilePaths[method] ?? filePath,
        scope: parametrizedScope,
        grammarContext: grammarContext,
      );
      placeholder.set(expanded);
    } finally {
      _parametrizedDepth--;
    }

    return placeholder;
  }

  static bool _hasExplicitMessage(ArgumentList argumentList) {
    final messageArg = PetitParserTypeChecker.namedArgument(
      argumentList,
      'message',
    );
    return messageArg != null &&
        !ConstantEval.isNullConstant(messageArg.argumentExpression);
  }

  static bool _evalArgListsEqual(List<_EvalValue> a, List<_EvalValue> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final va = a[i];
      final vb = b[i];
      if (va is _ParserValue && vb is _ParserValue) {
        if (!identical(va.parser, vb.parser) &&
            !va.parser.isEqualTo(vb.parser)) {
          return false;
        }
      } else if (va is _ConstantValue && vb is _ConstantValue) {
        if (va.value != vb.value) return false;
      } else {
        return false;
      }
    }
    return true;
  }

  Parser<dynamic> _evalIterableCombinator(
    MethodInvocation call, {
    required bool isChoice,
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final target = PetitParserTypeChecker.unwrapParentheses(call.realTarget!);
    final evaluated = _evalParserListExpression(
      target,
      filePath: filePath,
      scope: scope,
      grammarContext: grammarContext,
    );
    if (evaluated == null || evaluated.isEmpty) {
      return _makeOpaque(
        isChoice ? 'toChoiceParser' : 'toSequenceParser',
        span,
      );
    }

    final parsers = [for (final item in evaluated) item.$1];
    final Parser<dynamic> result;
    if (isChoice) {
      final joiner = _evalFailureJoiner(call.argumentList);
      result = parsers.every((p) => p is Parser<String>)
          ? [for (final p in parsers) p as Parser<String>]
                .toChoiceParser(failureJoiner: joiner)
          : parsers.toChoiceParser(failureJoiner: joiner);
    } else {
      result = parsers.toSequenceParser();
    }

    origins.recordNode(result, span);
    for (var i = 0; i < evaluated.length; i++) {
      final childSpan = evaluated[i].$2;
      if (childSpan != null) {
        origins.recordChild(result, i, childSpan);
      }
    }
    return result;
  }

  /// Evaluates a list of parsers from a [ListLiteral] (including constant
  /// collection-`for` / `if` up to [EvaluationBudgets.maxCollectionUnroll]) or a
  /// constant `Iterable.map(string|char)` expression. Returns `null` if the
  /// list order or membership is dynamically computed (e.g., sorted with a
  /// custom comparator).
  List<(Parser<dynamic>, AstSpan?)>? _evalParserListExpression(
    Expression expr, {
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);

    if (unwrapped is ListLiteral) {
      final items = <(Parser<dynamic>, AstSpan?)>[];
      for (final element in unwrapped.elements) {
        if (items.length >= EvaluationBudgets.maxCollectionUnroll) {
          return null;
        }
        if (element is Expression) {
          final p = _evalParser(
            element,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          items.add((p, AstSpan.fromEntity(filePath, element)));
        } else if (element is IfElement) {
          final cond = _evalBool(element.expression, scope);
          if (cond == null) return null;
          final branch = cond ? element.thenElement : element.elseElement;
          if (branch is Expression) {
            final p = _evalParser(
              branch,
              filePath: filePath,
              scope: scope,
              grammarContext: grammarContext,
            );
            items.add((p, AstSpan.fromEntity(filePath, branch)));
          } else if (branch != null) {
            return null;
          }
        } else if (element is ForElement) {
          final unrolled = _unrollForElement(
            element,
            remainingBudget:
                EvaluationBudgets.maxCollectionUnroll - items.length,
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          if (unrolled == null) return null;
          items.addAll(unrolled);
        } else {
          // Spread or non-trivial collection element: degrade soundly.
          return null;
        }
      }
      return items;
    }

    // Handle `['a', 'b'].map(string)` / `const ['a', 'b'].map(char)` (only
    // when the source list is an explicit literal with known deterministic
    // order, never after an opaque `.sort(...)`).
    if (unwrapped is MethodInvocation &&
        unwrapped.methodName.name == 'map' &&
        unwrapped.realTarget != null) {
      final target = PetitParserTypeChecker.unwrapParentheses(
        unwrapped.realTarget!,
      );
      final mapArgs = PetitParserTypeChecker.positionalArguments(
        unwrapped.argumentList,
      );
      if (mapArgs.length != 1) return null;
      final mapperExpr = PetitParserTypeChecker.unwrapParentheses(
        mapArgs.first,
      );
      final mapperElement = switch (mapperExpr) {
        SimpleIdentifier(:final element) => element,
        PrefixedIdentifier(:final element) => element,
        _ => null,
      };
      final isStringMapper = PetitParserTypeChecker.isTopLevelFunction(
        mapperElement,
        'string',
      );
      final isCharMapper = PetitParserTypeChecker.isTopLevelFunction(
        mapperElement,
        'char',
      );
      if (!isStringMapper && !isCharMapper) return null;

      final literals = _evalConstantStringList(target, filePath, scope);
      if (literals == null ||
          literals.length > EvaluationBudgets.maxCollectionUnroll) {
        return null;
      }
      final items = <(Parser<dynamic>, AstSpan?)>[];
      for (final (str, itemSpan) in literals) {
        try {
          final p = isStringMapper ? string(str) : char(str);
          if (itemSpan != null) origins.recordNode(p, itemSpan);
          items.add((p, itemSpan));
        } on ArgumentError {
          return null;
        } on AssertionError {
          return null;
        }
      }
      return items;
    }

    return null;
  }

  List<(Parser<dynamic>, AstSpan?)>? _unrollForElement(
    ForElement element, {
    required int remainingBudget,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final parts = element.forLoopParts;
    if (parts is! ForEachPartsWithDeclaration) return null;
    final body = element.body;
    if (body is! Expression) return null;
    final loopVar = parts.loopVariable.declaredFragment?.element;
    if (loopVar == null) return null;

    final strValues = _evalConstantStringList(parts.iterable, filePath, scope);
    if (strValues != null) {
      if (strValues.length > remainingBudget) return null;
      final items = <(Parser<dynamic>, AstSpan?)>[];
      for (final (str, itemSpan) in strValues) {
        final iterScope = Map<Element, _EvalValue>.of(scope)
          ..[loopVar] = _ConstantValue(str);
        final p = _evalParser(
          body,
          filePath: filePath,
          scope: iterScope,
          grammarContext: grammarContext,
        );
        items.add((p, itemSpan ?? AstSpan.fromEntity(filePath, body)));
      }
      return items;
    }

    final intValues = ConstantEval.evalIntList(parts.iterable);
    if (intValues != null) {
      if (intValues.length > remainingBudget) return null;
      final items = <(Parser<dynamic>, AstSpan?)>[];
      for (final val in intValues) {
        final iterScope = Map<Element, _EvalValue>.of(scope)
          ..[loopVar] = _ConstantValue(val);
        final p = _evalParser(
          body,
          filePath: filePath,
          scope: iterScope,
          grammarContext: grammarContext,
        );
        items.add((p, AstSpan.fromEntity(filePath, body)));
      }
      return items;
    }

    return null;
  }

  List<(String, AstSpan?)>? _evalConstantStringList(
    Expression expr,
    String filePath,
    Map<Element, _EvalValue> scope,
  ) {
    final unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    if (unwrapped is ListLiteral) {
      final result = <(String, AstSpan?)>[];
      for (final element in unwrapped.elements) {
        if (element is! Expression) return null;
        final value = _evalString(element, scope);
        if (value == null) return null;
        result.add((value, AstSpan.fromEntity(filePath, element)));
      }
      return result;
    }
    final constantStrings = ConstantEval.evalStringList(unwrapped);
    if (constantStrings != null) {
      final listSpan = AstSpan.fromEntity(filePath, unwrapped);
      return [for (final s in constantStrings) (s, listSpan)];
    }
    return null;
  }

  Parser<dynamic> _evalRecordToSequenceParser(
    MethodInvocation call, {
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final target = PetitParserTypeChecker.unwrapParentheses(call.realTarget!);
    if (target is! RecordLiteral) {
      return _makeOpaque('record.toSequenceParser', span);
    }
    final fields = <Expression>[
      for (final f in target.fields)
        if (f is Expression) f,
    ];
    if (fields.length < 2 || fields.length > 9) {
      return _makeOpaque('record.toSequenceParser', span);
    }
    return _evalTypedSeq(
      'seq${fields.length}',
      fields,
      span: span,
      filePath: filePath,
      scope: scope,
      grammarContext: grammarContext,
    );
  }

  Parser<dynamic> _evalStringToParser(
    MethodInvocation call, {
    required AstSpan span,
    required Map<Element, _EvalValue> scope,
  }) {
    final literal = _evalString(call.realTarget, scope);
    if (literal == null) return _makeOpaque('toParser', span);

    bool? namedBool(String name) {
      final arg = PetitParserTypeChecker.namedArgument(call.argumentList, name);
      if (arg == null) return false;
      return _evalBool(arg.argumentExpression, scope);
    }

    final isPattern = namedBool('isPattern');
    final ignoreCaseArg =
        PetitParserTypeChecker.namedArgument(call.argumentList, 'ignoreCase') ??
        PetitParserTypeChecker.namedArgument(
          call.argumentList,
          'caseInsensitive',
        );
    final ignoreCase = ignoreCaseArg == null
        ? false
        : _evalBool(ignoreCaseArg.argumentExpression, scope);
    final unicode = namedBool('unicode');
    if (isPattern == null || ignoreCase == null || unicode == null) {
      return _makeOpaque('toParser', span);
    }
    final msgArg = PetitParserTypeChecker.namedArgument(
      call.argumentList,
      'message',
    );
    final message = msgArg == null
        ? null
        : _evalString(msgArg.argumentExpression, scope);

    try {
      final p = literal.toParser(
        isPattern: isPattern,
        ignoreCase: ignoreCase,
        unicode: unicode,
        message: message,
      );
      origins.recordNode(p, span);
      return p;
    } on ArgumentError {
      return _makeOpaque('toParser', span);
    } on AssertionError {
      return _makeOpaque('toParser', span);
    }
  }

  Parser<dynamic> _evalParserMethodCall(
    MethodInvocation call, {
    required String methodName,
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final targetExpr = call.realTarget!;
    final target = _evalParser(
      targetExpr,
      filePath: filePath,
      scope: scope,
      grammarContext: grammarContext,
    );
    final args = PetitParserTypeChecker.positionalArguments(call.argumentList);

    String? namedString(String name) {
      final arg = PetitParserTypeChecker.namedArgument(call.argumentList, name);
      return arg == null ? null : _evalString(arg.argumentExpression, scope);
    }

    Parser<dynamic> record(Parser<dynamic> p) {
      origins.recordNode(p, span);
      return p;
    }

    try {
      switch (methodName) {
        case 'or':
          if (args.isEmpty) return _makeOpaque('or', span);
          final other = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          return _buildOrChoice(
            left: target,
            leftExpr: targetExpr,
            right: other,
            rightExpr: args[0],
            span: span,
            filePath: filePath,
            failureJoiner: _evalFailureJoiner(call.argumentList),
          );
        case 'seq':
          if (args.isEmpty) return _makeOpaque('seq', span);
          final other = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          return _buildSeqPair(
            left: target,
            leftExpr: targetExpr,
            right: other,
            rightExpr: args[0],
            span: span,
            filePath: filePath,
          );
        case 'then':
          if (args.isEmpty) return _makeOpaque('then', span);
          final other = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final result = _replayThen(target, other);
          if (result == null) return _makeOpaque('then', span);
          origins.recordNode(result, span);
          if (_flattensOnThen(target)) {
            origins.copyChildren(target, result);
            origins.recordChild(
              result,
              target.children.length,
              AstSpan.fromEntity(filePath, args[0]),
            );
          } else {
            origins.recordChild(
              result,
              0,
              AstSpan.fromEntity(filePath, targetExpr),
            );
            origins.recordChild(
              result,
              1,
              AstSpan.fromEntity(filePath, args[0]),
            );
          }
          return result;
        case 'optional':
          final p = target.optional();
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'optionalWith':
          _skippedActions.add('.optionalWith');
          final p = target.optionalWith(null);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'and':
          final p = target.and();
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'not':
          final msg = args.isNotEmpty
              ? _evalString(args[0], scope)
              : namedString('message');
          final p = target.not(message: msg ?? 'success not expected');
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'neg':
          final msg = args.isNotEmpty
              ? _evalString(args[0], scope)
              : namedString('message');
          final p = target.neg(message: msg ?? 'input not expected');
          for (final child in p.children) {
            if (child is NotParser) {
              origins.recordNode(child, span);
              origins.recordChild(
                child,
                0,
                AstSpan.fromEntity(filePath, targetExpr),
              );
              break;
            }
          }
          return record(p);
        case 'end':
          final msg = args.isNotEmpty
              ? _evalString(args[0], scope)
              : namedString('message');
          return record(target.end(message: msg ?? 'end of input expected'));
        case 'skip':
          final beforeArg = PetitParserTypeChecker.namedArgument(
            call.argumentList,
            'before',
          );
          final afterArg = PetitParserTypeChecker.namedArgument(
            call.argumentList,
            'after',
          );
          final before = beforeArg == null
              ? null
              : _evalParser(
                  beforeArg.argumentExpression,
                  filePath: filePath,
                  scope: scope,
                  grammarContext: grammarContext,
                );
          final after = afterArg == null
              ? null
              : _evalParser(
                  afterArg.argumentExpression,
                  filePath: filePath,
                  scope: scope,
                  grammarContext: grammarContext,
                );
          final p = target.skip(before: before, after: after);
          if (beforeArg != null) {
            origins.recordChild(
              p,
              0,
              AstSpan.fromEntity(filePath, beforeArg.argumentExpression),
            );
          }
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, targetExpr));
          if (afterArg != null) {
            origins.recordChild(
              p,
              2,
              AstSpan.fromEntity(filePath, afterArg.argumentExpression),
            );
          }
          return record(p);
        case 'trim':
          final left = args.isNotEmpty
              ? _evalParser(
                  args[0],
                  filePath: filePath,
                  scope: scope,
                  grammarContext: grammarContext,
                )
              : null;
          final right = args.length >= 2
              ? _evalParser(
                  args[1],
                  filePath: filePath,
                  scope: scope,
                  grammarContext: grammarContext,
                )
              : null;
          final p = target.trim(left, right);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          if (args.isNotEmpty) {
            final leftSpan = AstSpan.fromEntity(filePath, args[0]);
            origins.recordChild(p, 1, leftSpan);
            origins.recordChild(
              p,
              2,
              args.length >= 2
                  ? AstSpan.fromEntity(filePath, args[1])
                  : leftSpan,
            );
          }
          return record(p);
        case 'star':
          final p = target is Parser<String> ? target.star() : target.star();
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'plus':
          final p = target is Parser<String> ? target.plus() : target.plus();
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'times':
          if (args.isEmpty) return _makeOpaque('times', span);
          final count = _evalInt(args[0], scope);
          if (count == null) return _makeOpaque('times', span);
          final p = target is Parser<String>
              ? target.times(count)
              : target.times(count);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'repeat':
          if (args.isEmpty) return _makeOpaque('repeat', span);
          final min = _evalInt(args[0], scope);
          if (min == null) return _makeOpaque('repeat', span);
          int? max;
          if (args.length >= 2) {
            if (ConstantEval.isNullConstant(args[1])) {
              max = null;
            } else {
              max = _evalInt(args[1], scope);
              if (max == null) return _makeOpaque('repeat', span);
            }
          }
          final p = target is Parser<String>
              ? (max == null ? target.repeat(min) : target.repeat(min, max))
              : (max == null ? target.repeat(min) : target.repeat(min, max));
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          return record(p);
        case 'starString':
          final strTarget = target is Parser<String>
              ? target
              : origins.markSynthetic(target.cast<String>());
          return _recordStringRepeater(
            strTarget.starString(message: namedString('message')),
            span: span,
            targetSpan: AstSpan.fromEntity(filePath, targetExpr),
          );
        case 'plusString':
          final strTarget = target is Parser<String>
              ? target
              : origins.markSynthetic(target.cast<String>());
          return _recordStringRepeater(
            strTarget.plusString(message: namedString('message')),
            span: span,
            targetSpan: AstSpan.fromEntity(filePath, targetExpr),
          );
        case 'timesString':
          if (args.isEmpty) return _makeOpaque('timesString', span);
          final count = _evalInt(args[0], scope);
          if (count == null) return _makeOpaque('timesString', span);
          final strTarget = target is Parser<String>
              ? target
              : origins.markSynthetic(target.cast<String>());
          return _recordStringRepeater(
            strTarget.timesString(count, message: namedString('message')),
            span: span,
            targetSpan: AstSpan.fromEntity(filePath, targetExpr),
          );
        case 'repeatString':
          if (args.length < 2) return _makeOpaque('repeatString', span);
          final min = _evalInt(args[0], scope);
          final max = _evalInt(args[1], scope);
          if (min == null || max == null) {
            return _makeOpaque('repeatString', span);
          }
          final strTarget = target is Parser<String>
              ? target
              : origins.markSynthetic(target.cast<String>());
          return _recordStringRepeater(
            strTarget.repeatString(min, max, message: namedString('message')),
            span: span,
            targetSpan: AstSpan.fromEntity(filePath, targetExpr),
          );
        case 'starLazy':
          if (args.isEmpty) return _makeOpaque('starLazy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.starLazy(limit);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'plusLazy':
          if (args.isEmpty) return _makeOpaque('plusLazy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.plusLazy(limit);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'repeatLazy':
          if (args.length < 3) return _makeOpaque('repeatLazy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final min = _evalInt(args[1], scope);
          final max = _evalInt(args[2], scope);
          if (min == null || max == null) {
            return _makeOpaque('repeatLazy', span);
          }
          final p = target.repeatLazy(limit, min, max);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'starGreedy':
          if (args.isEmpty) return _makeOpaque('starGreedy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.starGreedy(limit);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'plusGreedy':
          if (args.isEmpty) return _makeOpaque('plusGreedy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.plusGreedy(limit);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'repeatGreedy':
          if (args.length < 3) return _makeOpaque('repeatGreedy', span);
          final limit = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final min = _evalInt(args[1], scope);
          final max = _evalInt(args[2], scope);
          if (min == null || max == null) {
            return _makeOpaque('repeatGreedy', span);
          }
          final p = target.repeatGreedy(limit, min, max);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'starSeparated':
          if (args.isEmpty) return _makeOpaque('starSeparated', span);
          final sep = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.starSeparated(sep);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'plusSeparated':
          if (args.isEmpty) return _makeOpaque('plusSeparated', span);
          final sep = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final p = target.plusSeparated(sep);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'timesSeparated':
          if (args.length < 2) return _makeOpaque('timesSeparated', span);
          final sep = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final count = _evalInt(args[1], scope);
          if (count == null) return _makeOpaque('timesSeparated', span);
          final p = target.timesSeparated(sep, count);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'repeatSeparated':
          if (args.length < 3) return _makeOpaque('repeatSeparated', span);
          final sep = _evalParser(
            args[0],
            filePath: filePath,
            scope: scope,
            grammarContext: grammarContext,
          );
          final min = _evalInt(args[1], scope);
          final max = _evalInt(args[2], scope);
          if (min == null || max == null) {
            return _makeOpaque('repeatSeparated', span);
          }
          final p = target.repeatSeparated(sep, min, max);
          origins.recordChild(p, 0, AstSpan.fromEntity(filePath, targetExpr));
          origins.recordChild(p, 1, AstSpan.fromEntity(filePath, args[0]));
          return record(p);
        case 'flatten':
          final flattened = target.flatten(message: namedString('message'));
          if (_hasExplicitMessage(call.argumentList)) {
            origins.markCustomMessage(flattened);
          }
          return record(flattened);
        case 'token':
          return record(target.token());
        case 'pick':
          if (args.isEmpty) return _makeOpaque('pick', span);
          final idx = _evalInt(args[0], scope);
          if (idx == null) return _makeOpaque('pick', span);
          final listTarget = target is Parser<List<dynamic>>
              ? target
              : origins.markSynthetic(target.castList<Object?>());
          return record(listTarget.pick(idx));
        case 'permute':
          if (args.isEmpty) return _makeOpaque('permute', span);
          final indices = ConstantEval.evalIntList(args[0]);
          if (indices == null) return _makeOpaque('permute', span);
          final listTarget = target is Parser<List<dynamic>>
              ? target
              : origins.markSynthetic(target.castList<Object?>());
          return record(listTarget.permute(indices));
        case 'map':
        case 'map2':
        case 'map3':
        case 'map4':
        case 'map5':
        case 'map6':
        case 'map7':
        case 'map8':
        case 'map9':
          _skippedActions.add('.map');
          final sideEffectsArg = PetitParserTypeChecker.namedArgument(
            call.argumentList,
            'hasSideEffects',
          );
          final hasSideEffects = sideEffectsArg == null
              ? false
              : (_evalBool(sideEffectsArg.argumentExpression, scope) ?? false);
          return record(
            target.map<Object?>(
              _mapCallbackFor(call),
              hasSideEffects: hasSideEffects,
            ),
          );
        case 'where':
          _skippedActions.add('.where');
          return record(target.where(_whereCallbackFor(call)));
        case 'callCC':
          _skippedActions.add('.callCC');
          return record(target.callCC(_callCcHandlerFor(call)));
        case 'cast':
          return record(target.cast<Object?>());
        case 'castList':
          return record(target.castList<Object?>());
        case 'constant':
          final constantVal = args.isEmpty
              ? null
              : _evalConstantOutput(args[0], call, scope);
          return record(target.constant<Object?>(constantVal));
        case 'labeled':
          final label = args.isNotEmpty
              ? (_evalString(args[0], scope) ?? 'labeled')
              : 'labeled';
          // Deliberately NOT registered in `origins.ruleWrappers` so user
          // `.labeled(...)` calls never hijack parser ownership.
          return record(target.labeled(label));
        case 'settable':
          final p = target.settable();
          _userSettables.add(p);
          origins.settableOrigins[p] = span;
          origins.resolvableOrigins[p] = span;
          return record(p);
        default:
          return _makeOpaque('method:$methodName', span);
      }
    } on ArgumentError {
      return _makeOpaque('method:$methodName', span);
    } on AssertionError {
      return _makeOpaque('method:$methodName', span);
    }
  }

  Parser<dynamic> _recordStringRepeater(
    Parser<dynamic> parser, {
    required AstSpan span,
    required AstSpan targetSpan,
  }) {
    origins.recordNode(parser, span);
    if (parser is FlattenParser &&
        parser.delegate is PossessiveRepeatingParser) {
      origins.recordNode(parser.delegate, span);
      origins.recordChild(parser.delegate, 0, targetSpan);
    }
    return parser;
  }

  static bool _flattensOnThen(Parser<dynamic> target) =>
      target is SequenceParser2 ||
      target is SequenceParser3 ||
      target is SequenceParser4 ||
      target is SequenceParser5 ||
      target is SequenceParser6 ||
      target is SequenceParser7 ||
      target is SequenceParser8;

  bool Function(dynamic) _whereCallbackFor(AstNode node) => _whereCallbacks
      .putIfAbsent(node, () => _makeWhereCallback(_nextCallbackId++));

  Object? Function(dynamic) _mapCallbackFor(AstNode node) => _mapCallbacks
      .putIfAbsent(node, () => _makeMapCallback(_nextCallbackId++));

  ContinuationHandler<dynamic, Object?> _callCcHandlerFor(AstNode node) =>
      _callCcHandlers.putIfAbsent(
        node,
        () => _makeCallCcHandler(_nextCallbackId++),
      );

  bool Function(String) _predicateCallbackFor(AstNode node) =>
      _predicateCallbacks.putIfAbsent(
        node,
        () => _makePredicateCallback(_nextCallbackId++),
      );

  Object? _evalConstantOutput(
    Expression expr,
    AstNode callNode,
    Map<Element, _EvalValue> scope,
  ) {
    if (ConstantEval.isNullConstant(expr)) return null;
    final s = _evalString(expr, scope);
    if (s != null) return s;
    final i = _evalInt(expr, scope);
    if (i != null) return i;
    final b = _evalBool(expr, scope);
    if (b != null) return b;
    final d = ConstantEval.evalDouble(expr);
    if (d != null) return d;
    return _opaqueConstants.putIfAbsent(callNode, _OpaqueConstant.new);
  }

  static Parser<dynamic>? _replayThen(
    Parser<dynamic> target,
    Parser<dynamic> other,
  ) {
    if (target is SequenceParser2) return target.then(other);
    if (target is SequenceParser3) return target.then(other);
    if (target is SequenceParser4) return target.then(other);
    if (target is SequenceParser5) return target.then(other);
    if (target is SequenceParser6) return target.then(other);
    if (target is SequenceParser7) return target.then(other);
    if (target is SequenceParser8) return target.then(other);
    return target.then(other);
  }

  FailureJoiner? _evalFailureJoiner(ArgumentList args) {
    final named = PetitParserTypeChecker.namedArgument(args, 'failureJoiner');
    if (named == null) return null;
    final expr = PetitParserTypeChecker.unwrapParentheses(
      named.argumentExpression,
    );
    final name = switch (expr) {
      SimpleIdentifier(:final name) => name,
      PrefixedIdentifier(:final identifier) => identifier.name,
      _ => null,
    };
    return switch (name) {
      'selectFirst' => selectFirst,
      'selectLast' => selectLast,
      'selectFarthest' => selectFarthest,
      'selectFarthestJoined' => selectFarthestJoined,
      _ => null,
    };
  }

  Object? _resolveFinalConstantValue(Element? element) {
    if (element == null) return _noConstant;
    if (_finalConstantCache.containsKey(element)) {
      return _finalConstantCache[element];
    }
    if (!_evaluatingConstants.add(element)) return _noConstant;
    try {
      Expression? expr;
      if (element is GetterElement) {
        final topGetter = index.topLevelGetters[element];
        if (topGetter != null &&
            topGetter.functionExpression.body is ExpressionFunctionBody) {
          expr = (topGetter.functionExpression.body as ExpressionFunctionBody)
              .expression;
        } else {
          final clsGetter = index.classGetters[element];
          if (clsGetter != null && clsGetter.body is ExpressionFunctionBody) {
            expr = (clsGetter.body as ExpressionFunctionBody).expression;
          } else {
            final variable = element.variable;
            if (variable.isFinal) {
              expr =
                  (index.topLevelVariables[variable] ?? index.fields[variable])
                      ?.initializer;
            }
          }
        }
      } else if (element is PropertyAccessorElement) {
        final variable = element.variable;
        if (variable.isFinal) {
          expr = (index.topLevelVariables[variable] ?? index.fields[variable])
              ?.initializer;
        }
      } else if (element is VariableElement && element.isFinal) {
        expr = (index.topLevelVariables[element] ?? index.fields[element])
            ?.initializer;
      }

      if (expr == null) {
        _finalConstantCache[element] = _noConstant;
        return _noConstant;
      }

      Object? resolved = _noConstant;
      final staticType = expr.staticType;
      if (staticType?.isDartCoreString ?? false) {
        resolved = _evalString(expr, const {}) ?? _noConstant;
      } else if (staticType?.isDartCoreInt ?? false) {
        resolved = _evalInt(expr, const {}) ?? _noConstant;
      } else if (staticType?.isDartCoreBool ?? false) {
        resolved = _evalBool(expr, const {}) ?? _noConstant;
      } else {
        final s = _evalString(expr, const {});
        if (s != null) {
          resolved = s;
        } else {
          final i = _evalInt(expr, const {});
          if (i != null) {
            resolved = i;
          } else {
            final b = _evalBool(expr, const {});
            if (b != null) resolved = b;
          }
        }
      }
      _finalConstantCache[element] = resolved;
      return resolved;
    } finally {
      _evaluatingConstants.remove(element);
    }
  }

  static Expression _unwrapExpr(Expression expr) {
    var unwrapped = PetitParserTypeChecker.unwrapParentheses(expr);
    while (unwrapped is AsExpression) {
      unwrapped = PetitParserTypeChecker.unwrapParentheses(
        unwrapped.expression,
      );
    }
    return unwrapped;
  }

  String? _evalString(Expression? expr, Map<Element, _EvalValue> scope) {
    if (expr == null) return null;
    final unwrapped = _unwrapExpr(expr);
    switch (unwrapped) {
      case SimpleStringLiteral(:final value):
        return value;
      case AdjacentStrings(:final strings):
        final buffer = StringBuffer();
        for (final part in strings) {
          final value = _evalString(part, scope);
          if (value == null) return null;
          if (buffer.length + value.length > ConstantEval.maxStringLength) {
            return null;
          }
          buffer.write(value);
        }
        return buffer.toString();
      case StringInterpolation(:final elements):
        final buffer = StringBuffer();
        for (final el in elements) {
          String? chunk;
          switch (el) {
            case InterpolationString(:final value):
              chunk = value;
            case InterpolationExpression(:final expression):
              final s = _evalString(expression, scope);
              if (s != null) {
                chunk = s;
              } else {
                final i = _evalInt(expression, scope);
                if (i != null) {
                  chunk = i.toString();
                } else {
                  final b = _evalBool(expression, scope);
                  if (b != null) {
                    chunk = b.toString();
                  } else {
                    final d = ConstantEval.evalDouble(expression);
                    if (d != null) chunk = d.toString();
                  }
                }
              }
          }
          if (chunk == null) return null;
          if (buffer.length + chunk.length > ConstantEval.maxStringLength) {
            return null;
          }
          buffer.write(chunk);
        }
        return buffer.toString();
      case BinaryExpression(
        :final operator,
        :final leftOperand,
        :final rightOperand,
      ):
        if (operator.type == TokenType.PLUS) {
          final l = _evalString(leftOperand, scope);
          final r = _evalString(rightOperand, scope);
          if (l == null || r == null) return null;
          return l.length + r.length <= ConstantEval.maxStringLength
              ? l + r
              : null;
        }
        if (operator.type == TokenType.STAR) {
          final l = _evalString(leftOperand, scope);
          final r = _evalInt(rightOperand, scope);
          if (l == null || r == null) return null;
          return ConstantEval.evalStringRepeat(l, r);
        }
        return null;
      case ConditionalExpression(
        :final condition,
        :final thenExpression,
        :final elseExpression,
      ):
        return switch (_evalBool(condition, scope)) {
          true => _evalString(thenExpression, scope),
          false => _evalString(elseExpression, scope),
          null => null,
        };
      case SimpleIdentifier(:final element):
        if (element != null) {
          final bound = scope[element];
          if (bound is _ConstantValue && bound.value is String) {
            return bound.value as String;
          }
        }
        final constant = ConstantEval.evalString(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(element);
        return resolved is String ? resolved : null;
      case PrefixedIdentifier(:final element):
        final constant = ConstantEval.evalString(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(element);
        return resolved is String ? resolved : null;
      case PropertyAccess(:final propertyName):
        final constant = ConstantEval.evalString(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(propertyName.element);
        return resolved is String ? resolved : null;
      case InstanceCreationExpression():
        final ctor = unwrapped.constructorName.element;
        if (ctor != null &&
            ctor.library.isDartCore &&
            ctor.enclosingElement.name == 'String') {
          final args = PetitParserTypeChecker.positionalArguments(
            unwrapped.argumentList,
          );
          if (ctor.name == 'fromCharCode' && args.length == 1) {
            final code = _evalInt(args[0], scope);
            return code == null
                ? null
                : ConstantEval.evalStringFromCharCode(code);
          }
          if (ctor.name == 'fromCharCodes' && args.length == 1) {
            final codes = ConstantEval.evalIntList(args[0]);
            return codes == null
                ? null
                : ConstantEval.evalStringFromCharCodes(codes);
          }
        }
        return null;
      case MethodInvocation():
        final methodEl = unwrapped.methodName.element;
        if (methodEl != null &&
            (methodEl.library?.isDartCore ?? false) &&
            unwrapped.realTarget != null) {
          final target = unwrapped.realTarget!;
          final methodName = unwrapped.methodName.name;
          final args = PetitParserTypeChecker.positionalArguments(
            unwrapped.argumentList,
          );
          if (target.staticType?.isDartCoreString ?? false) {
            final targetVal = _evalString(target, scope);
            if (targetVal == null) return null;
            return switch (methodName) {
              'replaceFirst' when args.length >= 2 && args.length <= 3 =>
                ConstantEval.evalStringMethod(
                  targetVal,
                  methodName,
                  str0: _evalString(args[0], scope),
                  str1: _evalString(args[1], scope),
                  int0: args.length == 3 ? _evalInt(args[2], scope) : null,
                ),
              'replaceAll' when args.length == 2 =>
                ConstantEval.evalStringMethod(
                  targetVal,
                  methodName,
                  str0: _evalString(args[0], scope),
                  str1: _evalString(args[1], scope),
                ),
              'substring' when args.isNotEmpty && args.length <= 2 =>
                ConstantEval.evalStringMethod(
                  targetVal,
                  methodName,
                  int0: _evalInt(args[0], scope),
                  int1: args.length == 2 ? _evalInt(args[1], scope) : null,
                ),
              'toLowerCase' ||
              'toUpperCase' ||
              'trim' ||
              'trimLeft' ||
              'trimRight' when args.isEmpty => ConstantEval.evalStringMethod(
                targetVal,
                methodName,
              ),
              _ => null,
            };
          }
          if (methodName == 'join' && args.length <= 1) {
            final list = _evalConstantStringList(target, '', scope);
            if (list == null) return null;
            final sep = args.isEmpty ? '' : _evalString(args[0], scope);
            if (sep == null) return null;
            var totalLen = list.length > 1 ? (list.length - 1) * sep.length : 0;
            for (final item in list) {
              totalLen += item.$1.length;
              if (totalLen > ConstantEval.maxStringLength) return null;
            }
            return list.map((item) => item.$1).join(sep);
          }
        }
        return null;
      default:
        return ConstantEval.evalString(unwrapped);
    }
  }

  int? _evalInt(Expression? expr, Map<Element, _EvalValue> scope) {
    if (expr == null) return null;
    final unwrapped = _unwrapExpr(expr);
    switch (unwrapped) {
      case IntegerLiteral(:final value):
        return value;
      case PrefixExpression(:final operator, :final operand):
        final inner = _evalInt(operand, scope);
        if (inner == null) return null;
        return switch (operator.type) {
          TokenType.MINUS => -inner,
          TokenType.PLUS => inner,
          _ => null,
        };
      case BinaryExpression(
        :final operator,
        :final leftOperand,
        :final rightOperand,
      ):
        final l = _evalInt(leftOperand, scope);
        final r = _evalInt(rightOperand, scope);
        if (l == null || r == null) return null;
        return switch (operator.type) {
          TokenType.PLUS => l + r,
          TokenType.MINUS => l - r,
          TokenType.STAR => l * r,
          TokenType.TILDE_SLASH when r != 0 => l ~/ r,
          TokenType.PERCENT when r != 0 => l % r,
          _ => null,
        };
      case ConditionalExpression(
        :final condition,
        :final thenExpression,
        :final elseExpression,
      ):
        return switch (_evalBool(condition, scope)) {
          true => _evalInt(thenExpression, scope),
          false => _evalInt(elseExpression, scope),
          null => null,
        };
      case SimpleIdentifier(:final element):
        if (element != null) {
          final bound = scope[element];
          if (bound is _ConstantValue && bound.value is int) {
            return bound.value as int;
          }
        }
        if (element?.name == 'unbounded' &&
            PetitParserTypeChecker.isPetitParserLibrary(element?.library)) {
          return unbounded;
        }
        final constant = ConstantEval.evalInt(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(element);
        return resolved is int ? resolved : null;
      case PrefixedIdentifier(:final prefix, :final identifier):
        if (identifier.name == 'length' &&
            (prefix.staticType?.isDartCoreString ?? false)) {
          return _evalString(prefix, scope)?.length;
        }
        final constant = ConstantEval.evalInt(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(identifier.element);
        return resolved is int ? resolved : null;
      case PropertyAccess(:final realTarget, :final propertyName):
        if (propertyName.name == 'length' &&
            (realTarget.staticType?.isDartCoreString ?? false)) {
          return _evalString(realTarget, scope)?.length;
        }
        final constant = ConstantEval.evalInt(unwrapped);
        if (constant != null) return constant;
        final resolved = _resolveFinalConstantValue(propertyName.element);
        return resolved is int ? resolved : null;
      default:
        return ConstantEval.evalInt(unwrapped);
    }
  }

  bool? _evalBool(Expression? expr, Map<Element, _EvalValue> scope) {
    if (expr == null) return null;
    final unwrapped = _unwrapExpr(expr);
    if (unwrapped is SimpleIdentifier && unwrapped.element != null) {
      final bound = scope[unwrapped.element];
      if (bound is _ConstantValue && bound.value is bool) {
        return bound.value as bool;
      }
    }
    if (unwrapped is ConditionalExpression) {
      return switch (_evalBool(unwrapped.condition, scope)) {
        true => _evalBool(unwrapped.thenExpression, scope),
        false => _evalBool(unwrapped.elseExpression, scope),
        null => null,
      };
    }
    if (unwrapped is PrefixExpression &&
        unwrapped.operator.type == TokenType.BANG) {
      final inner = _evalBool(unwrapped.operand, scope);
      return inner == null ? null : !inner;
    }
    if (unwrapped is IsExpression) {
      final target = PetitParserTypeChecker.unwrapParentheses(
        unwrapped.expression,
      );
      if (target is SimpleIdentifier && target.element != null) {
        final bound = scope[target.element];
        if (bound != null) {
          final typeName = unwrapped.type is NamedType
              ? (unwrapped.type as NamedType).name.lexeme
              : null;
          bool? matches;
          if (typeName == 'Parser') {
            matches = bound is _ParserValue;
          } else if (typeName == 'String') {
            matches = bound is _ConstantValue && bound.value is String;
          } else if (typeName == 'int') {
            matches = bound is _ConstantValue && bound.value is int;
          } else if (typeName == 'bool') {
            matches = bound is _ConstantValue && bound.value is bool;
          } else if (typeName == 'double') {
            matches = bound is _ConstantValue && bound.value is double;
          } else if (typeName == 'num') {
            matches = bound is _ConstantValue && bound.value is num;
          }
          if (matches != null) {
            return unwrapped.notOperator != null ? !matches : matches;
          }
        }
      }
    }
    if (unwrapped is BinaryExpression) {
      final op = unwrapped.operator.type;
      if (op == TokenType.AMPERSAND_AMPERSAND) {
        final l = _evalBool(unwrapped.leftOperand, scope);
        if (l == false) return false;
        final r = _evalBool(unwrapped.rightOperand, scope);
        if (l == true && r != null) return r;
        return null;
      }
      if (op == TokenType.BAR_BAR) {
        final l = _evalBool(unwrapped.leftOperand, scope);
        if (l == true) return true;
        final r = _evalBool(unwrapped.rightOperand, scope);
        if (l == false && r != null) return r;
        return null;
      }
      if (op == TokenType.EQ_EQ || op == TokenType.BANG_EQ) {
        final ls = _evalString(unwrapped.leftOperand, scope);
        final rs = _evalString(unwrapped.rightOperand, scope);
        if (ls != null && rs != null) {
          return op == TokenType.EQ_EQ ? ls == rs : ls != rs;
        }
        final li = _evalInt(unwrapped.leftOperand, scope);
        final ri = _evalInt(unwrapped.rightOperand, scope);
        if (li != null && ri != null) {
          return op == TokenType.EQ_EQ ? li == ri : li != ri;
        }
        final lb = _evalBool(unwrapped.leftOperand, scope);
        final rb = _evalBool(unwrapped.rightOperand, scope);
        if (lb != null && rb != null) {
          return op == TokenType.EQ_EQ ? lb == rb : lb != rb;
        }
      }
      if (op == TokenType.LT ||
          op == TokenType.LT_EQ ||
          op == TokenType.GT ||
          op == TokenType.GT_EQ) {
        final li = _evalInt(unwrapped.leftOperand, scope);
        final ri = _evalInt(unwrapped.rightOperand, scope);
        if (li != null && ri != null) {
          return switch (op) {
            TokenType.LT => li < ri,
            TokenType.LT_EQ => li <= ri,
            TokenType.GT => li > ri,
            TokenType.GT_EQ => li >= ri,
            _ => null,
          };
        }
      }
    }
    final constant = ConstantEval.evalBool(unwrapped);
    if (constant != null) return constant;
    final Element? finalEl = switch (unwrapped) {
      SimpleIdentifier(:final element) => element,
      PrefixedIdentifier(:final element) => element,
      PropertyAccess(:final propertyName) => propertyName.element,
      _ => null,
    };
    final resolved = _resolveFinalConstantValue(finalEl);
    return resolved is bool ? resolved : null;
  }

  static bool _matchesGrammarContextReceiver(
    Expression? receiver,
    _GrammarContext grammarContext,
  ) {
    if (receiver == null || receiver is ThisExpression) return true;
    final contextEl = grammarContext.interfaceElement;
    if (contextEl == null) return false;
    final receiverType = receiver.staticType;
    if (receiverType is! InterfaceType) return false;
    final receiverEl = receiverType.element;
    if (receiverEl == contextEl) return true;
    if (contextEl.allSupertypes.any((s) => s.element == receiverEl)) {
      return true;
    }
    if (receiverEl.allSupertypes.any((s) => s.element == contextEl)) {
      return true;
    }
    if (contextEl is MixinElement &&
        contextEl.superclassConstraints.any(
          (c) =>
              c.element == receiverEl ||
              c.allSupertypes.any((s) => s.element == receiverEl),
        )) {
      return true;
    }
    return false;
  }

  InterfaceElement? _resolveGrammarTargetElement(
    MethodInvocation call,
    Map<Element, _EvalValue> scope,
  ) {
    final rawTarget = call.realTarget;
    if (rawTarget == null ||
        rawTarget is ThisExpression ||
        rawTarget is SuperExpression) {
      final cls = call.thisOrAncestorOfType<ClassDeclaration>();
      if (cls != null) return cls.declaredFragment?.element;
      final mxn = call.thisOrAncestorOfType<MixinDeclaration>();
      if (mxn != null) return mxn.declaredFragment?.element;
      return null;
    }

    final target = _unwrapExpr(rawTarget);
    final staticType = target.staticType;
    if (staticType is InterfaceType) {
      final typeEl = staticType.element;
      if (PetitParserTypeChecker.isGrammarDefinitionSubtype(typeEl) &&
          !PetitParserTypeChecker.isGrammarDefinitionClass(typeEl) &&
          !(typeEl is ClassElement && typeEl.isAbstract)) {
        return typeEl;
      }
    }

    if (target is SimpleIdentifier && target.element != null) {
      final bound = scope[target.element];
      if (bound is _GrammarInstanceValue) {
        return bound.interfaceElement;
      }
    }

    final Element? varOrAccessor = switch (target) {
      SimpleIdentifier(:final element) => element,
      PrefixedIdentifier(:final element) => element,
      PropertyAccess(:final propertyName) => propertyName.element,
      _ => null,
    };
    final VariableElement? variable = switch (varOrAccessor) {
      VariableElement v => v,
      PropertyAccessorElement a => a.variable,
      _ => null,
    };
    if (variable != null && variable.isFinal) {
      final init = (index.topLevelVariables[variable] ?? index.fields[variable])
          ?.initializer;
      final initType = init?.staticType;
      if (initType is InterfaceType) {
        final initEl = initType.element;
        if (PetitParserTypeChecker.isGrammarDefinitionSubtype(initEl) &&
            !PetitParserTypeChecker.isGrammarDefinitionClass(initEl)) {
          return initEl;
        }
      }
    }

    if (staticType is InterfaceType) {
      final typeEl = staticType.element;
      if (PetitParserTypeChecker.isGrammarDefinitionSubtype(typeEl) &&
          !PetitParserTypeChecker.isGrammarDefinitionClass(typeEl)) {
        return typeEl;
      }
    }
    return null;
  }

  void _absorbBuiltGrammarResult(Parser<dynamic> root) {
    final visited = Set<Parser<dynamic>>.identity();
    for (final node in allParser(root)) {
      if (!visited.add(node)) continue;
      if (node is ResolvableParser &&
          !(node is SettableParser && node.delegate is FailureParser)) {
        _failedResolveResolvables.add(node);
      }
      if (node is OpaqueParser) {
        _skippedActions.add('opaque');
      } else if (node is WhereParser) {
        _skippedActions.add('.where');
      } else if (node is ContinuationParser) {
        _skippedActions.add('.callCC');
      } else if (node is MapParser) {
        _skippedActions.add('.map');
      }
    }
  }

  Parser<dynamic> _evalGrammarBuild(
    MethodInvocation call, {
    required String methodName,
    required AstSpan span,
    required String filePath,
    required Map<Element, _EvalValue> scope,
    required _GrammarContext? grammarContext,
  }) {
    final rawTarget = call.realTarget;
    final bool isImplicitSelf =
        rawTarget == null ||
        rawTarget is ThisExpression ||
        rawTarget is SuperExpression;

    InterfaceElement? targetEl;
    var isActiveContext = false;
    if (isImplicitSelf && grammarContext != null) {
      isActiveContext = true;
      targetEl = grammarContext.interfaceElement;
    } else {
      targetEl = _resolveGrammarTargetElement(call, scope);
      if (targetEl != null &&
          grammarContext != null &&
          targetEl == grammarContext.interfaceElement) {
        isActiveContext = true;
      }
    }

    if (!isActiveContext) {
      if (targetEl == null || _evaluatingBuiltGrammars.contains(targetEl)) {
        return _makeOpaque('GrammarDefinition.$methodName', span);
      }
      if (targetEl is ClassElement && !index.classes.containsKey(targetEl)) {
        return _makeOpaque('GrammarDefinition.$methodName', span);
      }
      if (targetEl is MixinElement && !index.mixins.containsKey(targetEl)) {
        return _makeOpaque('GrammarDefinition.$methodName', span);
      }
    }

    ({EvaluatedGrammar grammar, _GrammarContext context})? built;
    _GrammarContext targetContext;
    if (isActiveContext) {
      targetContext = grammarContext!;
    } else {
      if (targetEl is ClassElement) {
        built = _getOrEvaluateClassGrammar(
          index.classes[targetEl]!,
          targetEl,
          index.classFilePaths[targetEl] ?? filePath,
          preserveCallerState: true,
        );
      } else if (targetEl is MixinElement) {
        built = _getOrEvaluateMixinGrammar(
          index.mixins[targetEl]!,
          targetEl,
          index.mixinFilePaths[targetEl] ?? filePath,
          preserveCallerState: true,
        );
      } else {
        return _makeOpaque('GrammarDefinition.$methodName', span);
      }
      targetContext = built.context;
    }

    if (methodName == 'build') {
      final startArg = PetitParserTypeChecker.namedArgument(
        call.argumentList,
        'start',
      );
      var targetRuleName = 'start';
      if (startArg != null) {
        final startExpr = _unwrapExpr(startArg.argumentExpression);
        final startEl = switch (startExpr) {
          SimpleIdentifier(:final element) => element,
          PrefixedIdentifier(:final element) => element,
          PropertyAccess(:final propertyName) => propertyName.element,
          _ => null,
        };
        if (startEl is MethodElement && startEl.name != null) {
          targetRuleName = startEl.name!;
        } else {
          return _makeOpaque('GrammarDefinition.build', span);
        }
      }

      if (isActiveContext) {
        final targetMethod = targetContext.effectiveMethods[targetRuleName];
        final placeholder = targetMethod != null
            ? targetContext.placeholders[targetMethod]
            : null;
        if (placeholder == null) {
          return _makeOpaque('GrammarDefinition.build', span);
        }
        final ruleKey = targetContext.ruleKeys[targetMethod];
        if (ruleKey != null) {
          origins.recordRefCallSite(ruleKey, span);
        }
        return placeholder;
      }

      final nonNullBuilt = built!;
      final ruleKey = targetRuleName == 'start'
          ? nonNullBuilt.grammar.startRuleKey
          : nonNullBuilt.context.ruleKeys[nonNullBuilt
                .context
                .effectiveMethods[targetRuleName]];
      final wrapper = ruleKey != null
          ? nonNullBuilt.grammar.rules[ruleKey]
          : null;
      if (ruleKey == null || wrapper == null) {
        return _makeOpaque('GrammarDefinition.build', span);
      }
      origins.recordRefCallSite(ruleKey, span);
      _absorbBuiltGrammarResult(wrapper);
      return wrapper;
    }

    // `buildFrom(parser, ...)`
    final args = PetitParserTypeChecker.positionalArguments(call.argumentList);
    if (args.isEmpty) {
      return _makeOpaque('GrammarDefinition.buildFrom', span);
    }

    if (isActiveContext) {
      return _evalParser(
        args[0],
        filePath: filePath,
        scope: scope,
        grammarContext: targetContext,
      );
    }

    final nonNullBuilt = built!;
    final prevInternalCount = nonNullBuilt.context.internalPlaceholders.length;
    final inner = _evalParser(
      args[0],
      filePath: filePath,
      scope: scope,
      grammarContext: targetContext,
    );

    Parser<dynamic> result = inner;
    final seen = Set<Parser<dynamic>>.identity();
    while (result is SettableParser &&
        nonNullBuilt.context.internalPlaceholders.contains(result) &&
        seen.add(result)) {
      result = result.delegate;
    }

    final isExistingRuleWrapper = nonNullBuilt.grammar.rules.values.any(
      (w) => identical(w, result),
    );
    final addedInternal =
        nonNullBuilt.context.internalPlaceholders.length > prevInternalCount;
    if (!isExistingRuleWrapper || addedInternal) {
      _resolveInternalPlaceholders(
        result,
        nonNullBuilt.context.internalPlaceholders,
        Set<Parser<dynamic>>.identity(),
      );
    }
    _absorbBuiltGrammarResult(result);
    return result;
  }

  OpaqueParser _makeOpaque(String description, AstSpan span, {String? reason}) {
    _skippedActions.add('opaque');
    final opaque = OpaqueParser(description: description, reason: reason);
    origins.recordNode(opaque, span);
    return opaque;
  }

  OpaqueParser _makeOpaqueExpression(Expression expr, AstSpan span) {
    if (expr is InstanceCreationExpression) {
      final typeName = expr.constructorName.type.name.lexeme;
      final ctorName = expr.constructorName.name;
      final ctorSuffix = ctorName != null ? '.${ctorName.name}' : '';
      final hasArgs = expr.argumentList.arguments.isNotEmpty;
      final desc = '$typeName$ctorSuffix(${hasArgs ? '...' : ''})';
      final isPetitParser = PetitParserTypeChecker.isPetitParserLibrary(
        expr.constructorName.type.element?.library,
      );
      final kind = isPetitParser ? 'Parser constructor' : 'Custom parser';
      return _makeOpaque(
        desc,
        span,
        reason: "$kind '$desc' cannot run in Static mode; switch to Live mode",
      );
    }
    if (expr is FunctionExpressionInvocation) {
      final callee = _compactSource(expr.function, maxLength: 24);
      final desc =
          '$callee(${expr.argumentList.arguments.isNotEmpty ? '...' : ''})';
      return _makeOpaque(
        desc,
        span,
        reason:
            "Dynamic function call '$desc' cannot run in Static mode; "
            'switch to Live mode',
      );
    }
    if (expr is IndexExpression) {
      final target = _compactSource(expr.target, maxLength: 24);
      final desc = '$target[...]';
      return _makeOpaque(
        desc,
        span,
        reason:
            "Dynamic indexed expression '$desc' cannot run in Static mode; "
            'switch to Live mode',
      );
    }
    if (expr is AwaitExpression) {
      return _makeOpaque(
        'await',
        span,
        reason:
            'Async await expression cannot run in Static mode; '
            'switch to Live mode',
      );
    }
    final desc = _compactSource(expr, maxLength: 32);
    return _makeOpaque(
      desc,
      span,
      reason:
          "Dynamic expression '$desc' cannot run in Static mode; "
          'switch to Live mode',
    );
  }

  static String _compactSource(AstNode? node, {required int maxLength}) {
    final compact = (node?.toSource() ?? '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (compact.isEmpty) return 'expression';
    if (compact.length <= maxLength) return compact;
    return '${compact.substring(0, maxLength - 3)}...';
  }

  List<SettableParser<dynamic>> _collectUnresolvedUserSettables(
    Set<SettableParser<dynamic>> internalPlaceholders,
  ) => [
    for (final settable in _userSettables)
      if (!internalPlaceholders.contains(settable) &&
          settable.delegate is FailureParser)
        settable,
  ];

  /// Replaces only evaluator-created internal placeholders (from `ref0`..`ref9`
  /// inside `GrammarDefinition`) in place, tracking [resolvedSet] so analyzing
  /// unreachable rules never re-walks already-resolved subgraphs.
  static void _resolveInternalPlaceholders(
    Parser<dynamic> root,
    Set<SettableParser<dynamic>> internalPlaceholders,
    Set<Parser<dynamic>> resolvedSet,
  ) {
    if (internalPlaceholders.isEmpty) {
      resolvedSet.addAll(allParser(root));
      return;
    }

    Parser<dynamic> dereference(SettableParser<dynamic> placeholder) {
      Parser<dynamic> current = placeholder;
      final seen = Set<Parser<dynamic>>.identity();
      while (current is SettableParser &&
          internalPlaceholders.contains(current) &&
          seen.add(current)) {
        current = current.delegate;
      }
      return current;
    }

    final todo = <Parser<dynamic>>[root];
    final replacements =
        <(Parser<dynamic>, Parser<dynamic>, Parser<dynamic>)>[];
    if (!resolvedSet.add(root)) return;

    while (todo.isNotEmpty) {
      final parent = todo.removeLast();
      for (var child in parent.children) {
        if (child is SettableParser && internalPlaceholders.contains(child)) {
          final target = dereference(child);
          if (!identical(target, child)) {
            replacements.add((parent, child, target));
            child = target;
          }
        }
        if (resolvedSet.add(child)) {
          todo.add(child);
        }
      }
    }

    for (final (parent, source, target) in replacements) {
      parent.replace(source, target);
    }
  }
}

final class _ConditionalSetCollector extends RecursiveAstVisitor<void> {
  _ConditionalSetCollector(this.onSet);

  final void Function(Element targetElement, MethodInvocation callNode) onSet;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (PetitParserTypeChecker.isPetitParserMethod(
      node.methodName.element,
      name: 'set',
      enclosingName: 'SettableParser',
    )) {
      final target = node.realTarget;
      final unwrapped = target == null
          ? null
          : PetitParserTypeChecker.unwrapParentheses(target);
      if (unwrapped is SimpleIdentifier && unwrapped.element != null) {
        onSet(unwrapped.element!, node);
      }
    }
    super.visitMethodInvocation(node);
  }
}

final class _EscapingSettableCollector extends RecursiveAstVisitor<void> {
  _EscapingSettableCollector(this.onEscape);

  final void Function(Element element, SimpleIdentifier node) onEscape;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element != null) {
      onEscape(element, node);
    }
    super.visitSimpleIdentifier(node);
  }
}

/// Collects all [MethodElement] references appearing in a method body (method
/// calls, `ref0`..`ref9` tear-offs, `super.rule` tear-offs, etc.).
final class _AstMethodRefCollector extends RecursiveAstVisitor<void> {
  _AstMethodRefCollector(this.methods);

  final Set<MethodElement> methods;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element is MethodElement) {
      methods.add(element);
    }
    super.visitSimpleIdentifier(node);
  }
}

/// Unique sentinel object used for non-constant `.constant(expr)` outputs so
/// two distinct call sites never compare equal in `RepeatedChoice`.
final class _OpaqueConstant {}

Object? _identityWrapper(Object? left, Object? value, Object? right) =>
    (left, value, right);
Object? _identityPrefix(Object? operator, Object? value) => (operator, value);
Object? _identityPostfix(Object? value, Object? operator) => (value, operator);
Object? _identityBinary(Object? left, Object? operator, Object? right) =>
    (left, operator, right);

bool Function(dynamic) _makeWhereCallback(int key) =>
    (_) => key != -1;

Object? Function(dynamic) _makeMapCallback(int key) =>
    (value) => key == -1 ? null : value;

ContinuationHandler<dynamic, Object?> _makeCallCcHandler(int key) =>
    (continuation, ctx) =>
        key == -1 ? ctx.failure('unreachable') : continuation(ctx);

bool Function(String) _makePredicateCallback(int key) =>
    (_) => key == -1;

final class _DeepDiscoveredEntry {
  const _DeepDiscoveredEntry({
    required this.element,
    required this.name,
    required this.enclosingName,
    required this.span,
    required this.parser,
    required this.kind,
    required this.isInsideLoop,
    required this.skippedActionKinds,
  });

  final Element? element;
  final String name;
  final String enclosingName;
  final AstSpan span;
  final Parser<dynamic> parser;
  final StandaloneParserKind kind;
  final bool isInsideLoop;
  final Set<String> skippedActionKinds;
}

/// Collects inline `.parse(...)`, `.accept(...)`, `.fastParseOn(...)`,
/// `.allMatches(...)`, and standalone `GrammarDefinition.build()` /
/// `buildFrom()` calls inside an expression without descending into nested
/// closures (which are walked separately with their own lexical scope).
///
/// Tracks whether each invocation appears inside a collection-`for`
/// ([ForElement]) body so loop-allocation recommendations fire accurately.
final class _InlineParseInvocationCollector extends RecursiveAstVisitor<void> {
  _InlineParseInvocationCollector(this.invocations);

  final List<(Expression, String, bool)> invocations;
  int _forElementDepth = 0;

  static const Set<String> _parseMethods = {
    'parse',
    'accept',
    'fastParseOn',
    'allMatches',
  };

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // Closures are scanned separately by `_DirectClosureCollector`.
  }

  @override
  void visitForElement(ForElement node) {
    final parts = node.forLoopParts;
    if (parts is ForEachParts) {
      parts.iterable.accept(this);
    } else if (parts is ForParts) {
      if (parts is ForPartsWithExpression) {
        parts.initialization?.accept(this);
      } else if (parts is ForPartsWithDeclarations) {
        parts.variables.accept(this);
      }
      _forElementDepth++;
      try {
        parts.condition?.accept(this);
        parts.updaters.accept(this);
      } finally {
        _forElementDepth--;
      }
    }
    _forElementDepth++;
    try {
      node.body.accept(this);
    } finally {
      _forElementDepth--;
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.realTarget != null &&
        _parseMethods.contains(node.methodName.name) &&
        PetitParserTypeChecker.isPetitParserMethod(node.methodName.element)) {
      invocations.add((
        node.realTarget!,
        node.methodName.name,
        _forElementDepth > 0,
      ));
    } else if (_EvaluatorSession._isGrammarBuildInvocation(node)) {
      invocations.add((node, node.methodName.name, _forElementDepth > 0));
    }
    super.visitMethodInvocation(node);
  }
}

/// Collects direct child [FunctionExpression] closures under a node without
/// descending past the closure boundary (since the closure body itself is
/// recursively scanned by `walkBody`).
final class _DirectClosureCollector extends RecursiveAstVisitor<void> {
  _DirectClosureCollector(this.closures);

  final List<FunctionExpression> closures;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    closures.add(node);
  }
}

final class _ImplicitCandidate {
  const _ImplicitCandidate({
    required this.element,
    required this.name,
    required this.filePath,
    required this.nameSpan,
    required this.bodyNode,
    this.initializer,
    this.functionBody,
  });

  final Element element;
  final String name;
  final String filePath;
  final AstSpan nameSpan;
  final AstNode bodyNode;
  final Expression? initializer;
  final FunctionBody? functionBody;
}

final class _ElementReferenceCollector extends RecursiveAstVisitor<void> {
  _ElementReferenceCollector(this.elements);

  final Set<Element> elements;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final el = node.element;
    if (el != null) {
      elements.add(el);
    }
    super.visitSimpleIdentifier(node);
  }
}

String? _parserTypeDisplay(Element element, {DartType? fallbackType}) {
  final DartType? type = element is ExecutableElement
      ? element.returnType
      : element is VariableElement
      ? element.type
      : null;
  return type?.getDisplayString() ?? fallbackType?.getDisplayString();
}
