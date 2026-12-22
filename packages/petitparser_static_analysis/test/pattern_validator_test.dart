import 'package:checks/checks.dart';
import 'package:petitparser_static_analysis/petitparser_static_analysis.dart';
import 'package:test/test.dart';

void main() {
  group('PatternValidator.validatePattern', () {
    test('accepts valid patterns including idiomatic boundary dashes', () {
      for (final valid in [
        'a',
        'abc',
        'a-z',
        'a-zA-Z0-9_',
        'a-zA-Z0-9_-',
        '-a',
        '^-a',
        '-+0-9',
        'a-',
        'a-z-',
        '^a-z',
        '^\n\r',
        '0-9a-fA-F',
        '-',
        '^-',
        'a-a',
      ]) {
        check(
          PatternValidator.validatePattern(valid),
          because: "pattern('$valid') should be valid",
        ).isEmpty;
      }
    });

    test('detects empty and negated-empty patterns', () {
      check(PatternValidator.validatePattern(''))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.emptyPattern);
      check(PatternValidator.validatePattern('^'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.emptyPattern);
    });

    test('detects reversed ranges', () {
      check(PatternValidator.validatePattern('z-a'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.reversedRange);
      check(PatternValidator.validatePattern('9-0'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.reversedRange);
      check(PatternValidator.validatePattern('a--'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.reversedRange);
    });

    test('detects ambiguous unescaped dashes in middle of pattern', () {
      check(PatternValidator.validatePattern('a-z-9'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.ambiguousDash);
      check(PatternValidator.validatePattern('--a'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.ambiguousDash);
    });

    test('detects duplicate characters and characters covered by ranges', () {
      check(PatternValidator.validatePattern('aab'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.duplicateCharacter);
      check(PatternValidator.validatePattern('a-za'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.duplicateCharacter);
      check(PatternValidator.validatePattern('^0-95'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.duplicateCharacter);
    });

    test('supports unicode mode with surrogate pairs', () {
      check(PatternValidator.validatePattern('😀-🙏', unicode: true)).isEmpty;
      check(PatternValidator.validatePattern('🙏-😀', unicode: true))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.reversedRange);
    });
  });

  group('PatternValidator.validateRange', () {
    test('accepts valid ranges', () {
      check(PatternValidator.validateRange('a', 'z')).isEmpty;
      check(PatternValidator.validateRange('a', 'a')).isEmpty;
      check(PatternValidator.validateRange('😀', '🙏', unicode: true)).isEmpty;
    });

    test('rejects reversed and invalid-length bounds', () {
      check(PatternValidator.validateRange('z', 'a'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.reversedRange);
      check(PatternValidator.validateRange('ab', 'z'))
        ..length.equals(1)
        ..first
            .has('kind', (i) => i.kind)
            .equals(PatternIssueKind.invalidCharacterLength);
      check(PatternValidator.validateRange('', '')).length.equals(2);
      check(PatternValidator.validateRange('😀', '🙏')).length.equals(2);
    });
  });

  group('PatternValidator.validateChar', () {
    test('accepts single code unit or single rune with unicode', () {
      check(PatternValidator.validateChar('a')).isNull;
      check(PatternValidator.validateChar('😀', unicode: true)).isNull;
    });

    test('rejects empty, multi-char, and astral without unicode', () {
      check(PatternValidator.validateChar(''))
          .isNotNull()
          .has('kind', (i) => i.kind)
          .equals(PatternIssueKind.invalidCharacterLength);
      check(PatternValidator.validateChar('ab'))
          .isNotNull()
          .has('kind', (i) => i.kind)
          .equals(PatternIssueKind.invalidCharacterLength);
      check(PatternValidator.validateChar('😀'))
          .isNotNull()
          .has('message', (i) => i.message)
          .contains('unicode: true');
    });
  });
}
