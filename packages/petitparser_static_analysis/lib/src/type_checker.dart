import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

/// Exact [Element] and [DartType] identity checks for `package:petitparser`.
///
/// All checks verify defining library URIs and resolved types rather than
/// matching method or class names by string alone, preventing false positives
/// on unrelated APIs (`String.trim()`, `Iterable.where()`, user classes) and
/// supporting aliased imports (`import 'package:petitparser/petitparser.dart' as pp;`).
abstract final class PetitParserTypeChecker {
  /// Top-level factory names in `package:petitparser` that construct a
  /// `CharacterParser` (`SingleCharacterParser` when `unicode` is `false`).
  static const Set<String> singleCharacterFactories = {
    'any',
    'anyOf',
    'char',
    'digit',
    'letter',
    'lowercase',
    'noneOf',
    'pattern',
    'range',
    'uppercase',
    'whitespace',
    'word',
  };

  /// Typed `ref0`..`ref9` top-level function names.
  static const Set<String> typedRefFunctions = {
    'ref0',
    'ref1',
    'ref2',
    'ref3',
    'ref4',
    'ref5',
    'ref6',
    'ref7',
    'ref8',
    'ref9',
  };

  /// Typed `seq2`..`seq9` top-level function names.
  static const Set<String> typedSequenceFunctions = {
    'seq2',
    'seq3',
    'seq4',
    'seq5',
    'seq6',
    'seq7',
    'seq8',
    'seq9',
  };

  /// Returns `true` if [library] belongs to `package:petitparser`.
  static bool isPetitParserLibrary(LibraryElement? library) {
    if (library == null) return false;
    final uri = library.uri;
    return uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'petitparser';
  }

  /// Fast early-exit check determining whether [library] directly imports,
  /// exports, or imports a barrel that re-exports `package:petitparser`.
  static bool usesPetitParser(LibraryElement? library) {
    if (library == null) return false;
    if (isPetitParserLibrary(library)) return true;

    final visited = <LibraryElement>{library};
    final queue = <LibraryElement>[];

    for (final fragment in library.fragments) {
      for (final imported in fragment.importedLibraries) {
        if (isPetitParserLibrary(imported)) return true;
        if (visited.add(imported)) {
          queue.add(imported);
        }
      }
    }
    for (final exported in library.exportedLibraries) {
      if (isPetitParserLibrary(exported)) return true;
      if (visited.add(exported)) {
        queue.add(exported);
      }
    }

    // Follow re-exports (e.g. barrel files re-exporting package:petitparser).
    for (var i = 0; i < queue.length; i++) {
      final current = queue[i];
      for (final exported in current.exportedLibraries) {
        if (isPetitParserLibrary(exported)) return true;
        if (visited.add(exported)) {
          queue.add(exported);
        }
      }
    }

    return false;
  }

  /// Returns the import prefix used for `package:petitparser` in [fragment]
  /// (walking enclosing library fragments for `part` files) when the symbol
  /// [symbolName] is imported exclusively via a prefix, or `null` if it is
  /// available unprefixed.
  static String? importPrefixFor(LibraryFragment fragment, String symbolName) {
    String? candidatePrefix;
    LibraryFragment? current = fragment;
    while (current != null) {
      for (final import in current.libraryImports) {
        final importedLibrary = import.importedLibrary;
        if (importedLibrary == null) continue;
        if (!isPetitParserLibrary(importedLibrary) &&
            !_reExportsPetitParser(importedLibrary)) {
          continue;
        }
        final prefixName = import.prefix?.element.name;
        final element = prefixName == null
            ? import.namespace.get2(symbolName)
            : import.namespace.getPrefixed2(prefixName, symbolName);
        if (element == null) continue;
        if (prefixName == null) {
          return null;
        }
        candidatePrefix ??= prefixName;
      }
      current = current.enclosingFragment;
    }
    return candidatePrefix;
  }

  static bool _reExportsPetitParser(LibraryElement library) {
    final visited = <LibraryElement>{library};
    final queue = <LibraryElement>[library];
    for (var i = 0; i < queue.length; i++) {
      for (final exported in queue[i].exportedLibraries) {
        if (isPetitParserLibrary(exported)) return true;
        if (visited.add(exported)) {
          queue.add(exported);
        }
      }
    }
    return false;
  }

  /// Returns `true` if [element] is `Parser` from `package:petitparser`.
  static bool isParserClass(InterfaceElement? element) =>
      element != null &&
      element.name == 'Parser' &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is `GrammarDefinition` from `package:petitparser`.
  static bool isGrammarDefinitionClass(InterfaceElement? element) =>
      element != null &&
      element.name == 'GrammarDefinition' &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is `ExpressionBuilder` from `package:petitparser`.
  static bool isExpressionBuilderClass(InterfaceElement? element) =>
      element != null &&
      element.name == 'ExpressionBuilder' &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is `ExpressionGroup` from `package:petitparser`.
  static bool isExpressionGroupClass(InterfaceElement? element) =>
      element != null &&
      element.name == 'ExpressionGroup' &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is `ResolvableParser` or `SettableParser`
  /// from `package:petitparser`.
  static bool isResolvableParserClass(InterfaceElement? element) =>
      element != null &&
      (element.name == 'ResolvableParser' ||
          element.name == 'SettableParser') &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [type] is `ResolvableParser<T>`, `SettableParser<T>`,
  /// or a subtype from `package:petitparser`.
  static bool isResolvableParserType(DartType? type) {
    if (type is! InterfaceType) return false;
    if (isResolvableParserClass(type.element)) return true;
    return type.allSupertypes.any((s) => isResolvableParserClass(s.element));
  }

  /// Returns `true` if [type] is `Parser<T>` or a subtype of `Parser<T>` from
  /// `package:petitparser`.
  static bool isParserType(DartType? type) => asParserType(type) != null;

  /// Returns [type] viewed as `Parser<T>`, or `null` if [type] is not a
  /// `package:petitparser` `Parser` subtype.
  static InterfaceType? asParserType(DartType? type) {
    if (type is! InterfaceType) return null;
    if (isParserClass(type.element)) return type;
    for (final supertype in type.allSupertypes) {
      if (isParserClass(supertype.element)) return supertype;
    }
    return null;
  }

  /// Returns the result type argument `T` of a `Parser<T>` type, or `null` if
  /// [type] is not a `Parser`.
  static DartType? parserResultType(DartType? type) {
    final parserType = asParserType(type);
    if (parserType == null || parserType.typeArguments.isEmpty) return null;
    return parserType.typeArguments.first;
  }

  /// Returns `true` if [element] is a subclass of `GrammarDefinition` or a
  /// `mixin ... on GrammarDefinition`.
  static bool isGrammarDefinitionSubtype(InterfaceElement? element) {
    if (element == null) return false;
    if (isGrammarDefinitionClass(element)) return true;
    for (final supertype in element.allSupertypes) {
      if (isGrammarDefinitionClass(supertype.element)) return true;
    }
    if (element is MixinElement) {
      for (final constraint in element.superclassConstraints) {
        if (isGrammarDefinitionClass(constraint.element)) return true;
        for (final supertype in constraint.allSupertypes) {
          if (isGrammarDefinitionClass(supertype.element)) return true;
        }
      }
    }
    return false;
  }

  /// Returns `true` if [type] is `ExpressionBuilder<T>` or a subtype.
  static bool isExpressionBuilderType(DartType? type) {
    if (type is! InterfaceType) return false;
    if (isExpressionBuilderClass(type.element)) return true;
    return type.allSupertypes.any((s) => isExpressionBuilderClass(s.element));
  }

  /// Returns `true` if [type] is `ExpressionGroup<T>` or a subtype.
  static bool isExpressionGroupType(DartType? type) {
    if (type is! InterfaceType) return false;
    if (isExpressionGroupClass(type.element)) return true;
    return type.allSupertypes.any((s) => isExpressionGroupClass(s.element));
  }

  /// Returns `true` if [element] is a top-level function named [name] declared
  /// in `package:petitparser`.
  static bool isTopLevelFunction(Element? element, String name) =>
      element is TopLevelFunctionElement &&
      element.name == name &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is any top-level function in [names] declared
  /// in `package:petitparser`.
  static bool isTopLevelFunctionIn(Element? element, Set<String> names) =>
      element is TopLevelFunctionElement &&
      names.contains(element.name) &&
      isPetitParserLibrary(element.library);

  /// Returns `true` if [element] is a method (including extension methods)
  /// declared in `package:petitparser`, optionally matching [name] and
  /// [enclosingName].
  static bool isPetitParserMethod(
    Element? element, {
    String? name,
    String? enclosingName,
  }) {
    if (element is! MethodElement) return false;
    if (!isPetitParserLibrary(element.library)) return false;
    if (name != null && element.name != name) return false;
    if (enclosingName != null &&
        element.enclosingElement?.name != enclosingName) {
      return false;
    }
    return true;
  }

  /// Returns `true` if [invocation] calls a top-level function [name] from
  /// `package:petitparser`.
  static bool isTopLevelCall(MethodInvocation invocation, String name) {
    final target = invocation.realTarget;
    if (target != null && target is! SimpleIdentifier) return false;
    return isTopLevelFunction(invocation.methodName.element, name);
  }

  /// Returns `true` if [invocation] calls one of [names] from
  /// `package:petitparser`.
  static bool isTopLevelCallIn(MethodInvocation invocation, Set<String> names) {
    final target = invocation.realTarget;
    if (target != null && target is! SimpleIdentifier) return false;
    return isTopLevelFunctionIn(invocation.methodName.element, names);
  }

  /// Returns `true` if [expression] is a syntactic call to a single-character
  /// `package:petitparser` factory without `unicode: true`.
  static bool isSingleCharacterFactoryCall(
    Expression expression, {
    bool Function(Expression)? evalBool,
  }) {
    final unwrapped = unwrapParentheses(expression);
    if (unwrapped is! MethodInvocation) return false;
    if (!isTopLevelCallIn(unwrapped, singleCharacterFactories)) return false;

    for (final arg in unwrapped.argumentList.arguments) {
      if (arg is NamedArgument && arg.name.lexeme == 'unicode') {
        final unicodeValue = evalBool?.call(arg.argumentExpression);
        // Only allow when statically known to be false.
        if (unicodeValue != false) return false;
      }
    }
    return true;
  }

  /// Unwraps any enclosing [ParenthesizedExpression] nodes around [expression].
  static Expression unwrapParentheses(Expression expression) {
    var current = expression;
    while (current is ParenthesizedExpression) {
      current = current.expression;
    }
    return current;
  }

  /// Returns the named argument with [name] from [argumentList], or `null` if
  /// absent.
  static NamedArgument? namedArgument(ArgumentList argumentList, String name) {
    for (final arg in argumentList.arguments) {
      if (arg is NamedArgument && arg.name.lexeme == name) {
        return arg;
      }
    }
    return null;
  }

  /// Returns the positional arguments in [argumentList] in declaration order.
  static List<Expression> positionalArguments(ArgumentList argumentList) => [
    for (final arg in argumentList.arguments)
      if (arg is Expression) arg,
  ];
}
