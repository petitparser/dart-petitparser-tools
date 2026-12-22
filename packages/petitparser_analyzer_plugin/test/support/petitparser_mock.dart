import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';

/// Adds a faithful stub `package:petitparser` library to an analyzer test
/// package builder so rules, fixes, and assists resolve real PetitParser types,
/// extension names, and top-level function elements without loading the full
/// package from disk on every test.
void addPetitParserPackage(PackageBuilder Function(String) newPackage) {
  newPackage('petitparser')
      .addFile('lib/petitparser.dart', petitParserStubSource);
}

const String petitParserStubSource = r'''
const int unbounded = 9007199254740991;

abstract class Parser<R> {
  const Parser();
  Object parse(String input) => throw UnimplementedError();
  bool accept(String input) => throw UnimplementedError();
}

abstract interface class ResolvableParser<R> implements Parser<R> {
  Parser<R> resolve();
}

class SettableParser<R> extends Parser<R> implements ResolvableParser<R> {
  SettableParser(Parser<R> delegate);
  void set(Parser<R> parser) {}
  @override
  Parser<R> resolve() => throw UnimplementedError();
}

SettableParser<R> undefined<R>({String message = 'undefined parser'}) =>
    throw UnimplementedError();

Parser<R> resolve<R>(Parser<R> parser) => throw UnimplementedError();

abstract class GrammarDefinition<R> {
  const GrammarDefinition();
  Parser<R> start();
  Parser<R> build({Function? start}) => throw UnimplementedError();
  Parser<T> buildFrom<T>(Parser<T> parser) => throw UnimplementedError();
}

class ExpressionBuilder<T> {
  ExpressionBuilder();
  Parser<T> get loopback => throw UnimplementedError();
  void primitive(Parser<T> parser) {}
  void wrapper<L, R>(
    Parser<L> left,
    Parser<R> right,
    T Function(L left, T value, R right) callback,
  ) {}
  ExpressionGroup<T> group() => ExpressionGroup<T>();
  Parser<T> build() => throw UnimplementedError();
}

class ExpressionGroup<T> {
  void prefix<O>(Parser<O> parser, T Function(O op, T value) callback) {}
  void postfix<O>(Parser<O> parser, T Function(T value, O op) callback) {}
  void left<O>(Parser<O> parser, T Function(T left, O op, T right) callback) {}
  void right<O>(Parser<O> parser, T Function(T left, O op, T right) callback) {}
  void optional(T value) {}
  void wrapper<L, R>(
    Parser<L> left,
    Parser<R> right,
    T Function(L left, T value, R right) callback,
  ) {}
}

class SeparatedList<R, S> {
  const SeparatedList(this.elements, this.separators);
  final List<R> elements;
  final List<S> separators;
}

class Token<R> {
  const Token(this.value);
  final R value;
}

typedef FailureJoiner = Object Function(Object first, Object second);
Object selectFirst(Object a, Object b) => a;
Object selectLast(Object a, Object b) => b;
Object selectFarthest(Object a, Object b) => b;
Object selectFarthestJoined(Object a, Object b) => b;

// Character & string primitives
Parser<String> any({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> anyOf(
  String chars, {
  String? message,
  bool ignoreCase = false,
  bool unicode = false,
}) => throw UnimplementedError();
Parser<String> noneOf(
  String chars, {
  String? message,
  bool ignoreCase = false,
  bool unicode = false,
}) => throw UnimplementedError();
Parser<String> char(
  String value, {
  String? message,
  bool ignoreCase = false,
  bool unicode = false,
}) => throw UnimplementedError();
Parser<String> digit({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> letter({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> lowercase({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> uppercase({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> whitespace({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> word({String? message, bool unicode = false}) =>
    throw UnimplementedError();
Parser<String> pattern(
  String pattern, {
  String? message,
  bool ignoreCase = false,
  bool unicode = false,
}) => throw UnimplementedError();
Parser<String> range(
  String start,
  String stop, {
  String? message,
  bool ignoreCase = false,
  bool unicode = false,
}) => throw UnimplementedError();
Parser<String> string(
  String string, {
  String? message,
  bool ignoreCase = false,
}) => throw UnimplementedError();

Parser<void> endOfInput({String? message}) => throw UnimplementedError();
Parser<void> epsilon() => throw UnimplementedError();
Parser<R> epsilonWith<R>(R result) => throw UnimplementedError();
Parser<R> failure<R>({String message = 'failure'}) => throw UnimplementedError();
Parser<String> newline({String? message}) => throw UnimplementedError();
Parser<int> position() => throw UnimplementedError();

extension StringParserExtension on String {
  Parser<String> toParser({
    bool isPattern = false,
    bool ignoreCase = false,
    bool unicode = false,
    String? message,
  }) => throw UnimplementedError();
}

// References
@Deprecated('Use ref0, ref1, ... instead.')
Parser<R> ref<R>(
  Function function, [
  dynamic arg1,
  dynamic arg2,
  dynamic arg3,
  dynamic arg4,
  dynamic arg5,
  dynamic arg6,
  dynamic arg7,
  dynamic arg8,
  dynamic arg9,
]) => throw UnimplementedError();

Parser<R> ref0<R>(Parser<R> Function() function) => throw UnimplementedError();
Parser<R> ref1<R, A1>(Parser<R> Function(A1) function, A1 a1) =>
    throw UnimplementedError();
Parser<R> ref2<R, A1, A2>(Parser<R> Function(A1, A2) function, A1 a1, A2 a2) =>
    throw UnimplementedError();
Parser<R> ref3<R, A1, A2, A3>(
  Parser<R> Function(A1, A2, A3) function,
  A1 a1,
  A2 a2,
  A3 a3,
) => throw UnimplementedError();

// Typed sequences
class SequenceParser2<R1, R2> extends Parser<(R1, R2)> {
  SequenceParser2();
  Parser<(R1, R2, R3)> then<R3>(Parser<R3> other) => throw UnimplementedError();
}

SequenceParser2<R1, R2> seq2<R1, R2>(Parser<R1> p1, Parser<R2> p2) =>
    throw UnimplementedError();
Parser<(R1, R2, R3)> seq3<R1, R2, R3>(
  Parser<R1> p1,
  Parser<R2> p2,
  Parser<R3> p3,
) => throw UnimplementedError();
Parser<(R1, R2, R3, R4)> seq4<R1, R2, R3, R4>(
  Parser<R1> p1,
  Parser<R2> p2,
  Parser<R3> p3,
  Parser<R4> p4,
) => throw UnimplementedError();

extension RecordOfParsersExtension2<R1, R2> on (Parser<R1>, Parser<R2>) {
  Parser<(R1, R2)> toSequenceParser() => throw UnimplementedError();
}

extension RecordParserExtension2<T1, T2> on Parser<(T1, T2)> {
  Parser<R> map2<R>(
    R Function(T1, T2) callback, {
    bool hasSideEffects = false,
  }) => throw UnimplementedError();
}

extension RecordParserExtension3<T1, T2, T3> on Parser<(T1, T2, T3)> {
  Parser<R> map3<R>(
    R Function(T1, T2, T3) callback, {
    bool hasSideEffects = false,
  }) => throw UnimplementedError();
}

extension RecordParserExtension4<T1, T2, T3, T4> on Parser<(T1, T2, T3, T4)> {
  Parser<R> map4<R>(
    R Function(T1, T2, T3, T4) callback, {
    bool hasSideEffects = false,
  }) => throw UnimplementedError();
}

extension SequenceParserExtension<R1> on Parser<R1> {
  Parser<List<dynamic>> seq(Parser<dynamic> other) =>
      throw UnimplementedError();
  Parser<List<dynamic>> operator &(Parser<dynamic> other) =>
      throw UnimplementedError();
  SequenceParser2<R1, R2> then<R2>(Parser<R2> other) =>
      throw UnimplementedError();
}

extension SequenceIterableExtension<R> on Iterable<Parser<R>> {
  Parser<List<R>> toSequenceParser() => throw UnimplementedError();
}

extension ChoiceParserExtension on Parser<dynamic> {
  Parser<dynamic> or(Parser<dynamic> other, {FailureJoiner? failureJoiner}) =>
      throw UnimplementedError();
  Parser<dynamic> operator |(Parser<dynamic> other) =>
      throw UnimplementedError();
}

extension ChoiceIterableExtension<R> on Iterable<Parser<R>> {
  Parser<R> toChoiceParser({FailureJoiner? failureJoiner}) =>
      throw UnimplementedError();
}

extension FlattenParserExtension on Parser<dynamic> {
  Parser<String> flatten({String? message}) => throw UnimplementedError();
}

extension PickParserExtension<R> on Parser<List<R>> {
  Parser<R> pick(int index) => throw UnimplementedError();
}

extension PermuteParserExtension<R> on Parser<List<R>> {
  Parser<List<R>> permute(List<int> indexes) => throw UnimplementedError();
}

extension PossessiveRepeatingParserExtension<R> on Parser<R> {
  Parser<List<R>> star() => throw UnimplementedError();
  Parser<List<R>> plus() => throw UnimplementedError();
  Parser<List<R>> times(int count) => throw UnimplementedError();
  Parser<List<R>> repeat(int min, [int? max]) => throw UnimplementedError();
}

extension RepeatingCharacterParserExtension on Parser<String> {
  Parser<String> starString({String? message}) => throw UnimplementedError();
  Parser<String> plusString({String? message}) => throw UnimplementedError();
  Parser<String> timesString(int count, {String? message}) =>
      throw UnimplementedError();
  Parser<String> repeatString(int min, int max, {String? message}) =>
      throw UnimplementedError();
}

extension LazyRepeatingParserExtension<R> on Parser<R> {
  Parser<List<R>> starLazy(Parser<void> limit) => throw UnimplementedError();
  Parser<List<R>> plusLazy(Parser<void> limit) => throw UnimplementedError();
  Parser<List<R>> repeatLazy(Parser<void> limit, int min, int max) =>
      throw UnimplementedError();
}

extension GreedyRepeatingParserExtension<R> on Parser<R> {
  Parser<List<R>> starGreedy(Parser<void> limit) => throw UnimplementedError();
  Parser<List<R>> plusGreedy(Parser<void> limit) => throw UnimplementedError();
  Parser<List<R>> repeatGreedy(Parser<void> limit, int min, int max) =>
      throw UnimplementedError();
}

extension SeparatedRepeatingParserExtension<R> on Parser<R> {
  Parser<SeparatedList<R, S>> starSeparated<S>(Parser<S> separator) =>
      throw UnimplementedError();
  Parser<SeparatedList<R, S>> plusSeparated<S>(Parser<S> separator) =>
      throw UnimplementedError();
  Parser<SeparatedList<R, S>> timesSeparated<S>(
    Parser<S> separator,
    int count,
  ) => throw UnimplementedError();
  Parser<SeparatedList<R, S>> repeatSeparated<S>(
    Parser<S> separator,
    int min,
    int max,
  ) => throw UnimplementedError();
}

extension ActionParserExtension<R> on Parser<R> {
  Parser<R> end({String? message}) => throw UnimplementedError();
  Parser<R> trim([Parser<void>? left, Parser<void>? right]) =>
      throw UnimplementedError();
  Parser<Token<R>> token() => throw UnimplementedError();
  Parser<R?> optional() => throw UnimplementedError();
  Parser<R> optionalWith(R value) => throw UnimplementedError();
  Parser<R> skip({Parser<void>? before, Parser<void>? after}) =>
      throw UnimplementedError();
  Parser<R> and() => throw UnimplementedError();
  Parser<void> not([String? message]) => throw UnimplementedError();
  Parser<String> neg([String? message]) => throw UnimplementedError();
  SettableParser<R> settable() => throw UnimplementedError();
  Parser<S> map<S>(S Function(R value) callback, {bool hasSideEffects = false}) =>
      throw UnimplementedError();
  Parser<R> where(bool Function(R value) predicate, {String? message}) =>
      throw UnimplementedError();
  Parser<R> callCC(Function callback) => throw UnimplementedError();
  Parser<R> labeled(String label) => throw UnimplementedError();
  Parser<S> cast<S>() => throw UnimplementedError();
  Parser<List<S>> castList<S>() => throw UnimplementedError();
  Parser<S> constant<S>(S value) => throw UnimplementedError();
}
''';
