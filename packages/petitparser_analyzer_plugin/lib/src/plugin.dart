import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

import 'assists/convert_choice_style.dart';
import 'assists/convert_sequence_style.dart';
import 'assists/convert_string_repeater.dart';
import 'assists/wrap_unwrap_combinator.dart';
import 'fixes/add_end_to_start.dart';
import 'fixes/add_flatten_message.dart';
import 'fixes/replace_ref_with_typed_ref.dart';
import 'fixes/replace_string_with_char.dart';
import 'fixes/replace_with_string_repeater.dart';
import 'fixes/replace_with_typed_sequence.dart';
import 'fixes/wrap_with_ref.dart';
import 'rules/ast/avoid_dynamic_parser_type.dart';
import 'rules/ast/avoid_single_char_string.dart';
import 'rules/ast/character_repeater.dart';
import 'rules/ast/direct_call_in_grammar.dart';
import 'rules/ast/expression_builder_misuse.dart';
import 'rules/ast/invalid_pattern.dart';
import 'rules/ast/invalid_pick_or_permute_index.dart';
import 'rules/ast/invalid_repeat_bounds.dart';
import 'rules/ast/missing_end_on_start.dart';
import 'rules/ast/prefer_typed_ref.dart';
import 'rules/ast/prefer_typed_sequence.dart';
import 'rules/ast/unoptimized_flatten.dart';

/// First-party Dart `analysis_server_plugin` for PetitParser grammars.
class PetitParserPlugin extends Plugin {
  @override
  String get name => 'petitparser_analyzer_plugin';

  @override
  void register(PluginRegistry registry) {
    // Tier 1 warning rules (enabled by default).
    registry
      ..registerWarningRule(InvalidPatternRule())
      ..registerWarningRule(InvalidRepeatBoundsRule())
      ..registerWarningRule(InvalidPickOrPermuteIndexRule())
      ..registerWarningRule(DirectCallInGrammarRule())
      ..registerWarningRule(ExpressionBuilderMisuseRule());

    // Tier 1 lint rules (opt-in under plugins.petitparser_analyzer_plugin.diagnostics).
    registry
      ..registerLintRule(PreferTypedRefRule())
      ..registerLintRule(PreferTypedSequenceRule())
      ..registerLintRule(AvoidSingleCharStringRule())
      ..registerLintRule(UnoptimizedFlattenRule())
      ..registerLintRule(MissingEndOnStartRule())
      ..registerLintRule(AvoidDynamicParserTypeRule())
      ..registerLintRule(CharacterRepeaterRule());

    // Quick fixes.
    registry
      ..registerFixForRule(
        CharacterRepeaterRule.code,
        ReplaceWithStringRepeater.new,
      )
      ..registerFixForRule(UnoptimizedFlattenRule.code, AddFlattenMessage.new)
      ..registerFixForRule(DirectCallInGrammarRule.code, WrapWithRef.new)
      ..registerFixForRule(PreferTypedRefRule.code, ReplaceRefWithTypedRef.new)
      ..registerFixForRule(
        PreferTypedSequenceRule.code,
        ReplaceWithTypedSequence.new,
      )
      ..registerFixForRule(
        AvoidSingleCharStringRule.code,
        ReplaceStringWithChar.new,
      )
      ..registerFixForRule(MissingEndOnStartRule.code, AddEndToStart.new);

    // High-frequency quick assists.
    registry
      ..registerAssist(ConvertListSequenceToTypedSequence.new)
      ..registerAssist(ConvertTypedSequenceToListSequence.new)
      ..registerAssist(ConvertAmpersandToTypedSequence.new)
      ..registerAssist(ConvertTypedSequenceToAmpersand.new)
      ..registerAssist(ConvertPipeChoiceToListChoice.new)
      ..registerAssist(ConvertListChoiceToPipeChoice.new)
      ..registerAssist(ConvertCharacterRepeaterToString.new)
      ..registerAssist(ConvertStringRepeaterToFlatten.new)
      ..registerAssist(WrapWithTrim.new)
      ..registerAssist(WrapWithFlatten.new)
      ..registerAssist(WrapWithToken.new)
      ..registerAssist(WrapWithOptional.new)
      ..registerAssist(WrapWithStar.new)
      ..registerAssist(WrapWithPlus.new)
      ..registerAssist(WrapWithEnd.new)
      ..registerAssist(WrapWithAnd.new)
      ..registerAssist(WrapWithNot.new)
      ..registerAssist(WrapWithSkip.new)
      ..registerAssist(UnwrapCombinator.new);
  }
}
