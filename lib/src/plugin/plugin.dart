import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

import 'assists/convert_choice_style.dart';
import 'assists/convert_sequence_style.dart';
import 'assists/convert_string_repeater.dart';
import 'assists/extract_parser.dart';
import 'assists/inline_parser.dart';
import 'assists/move_choice_branch.dart';
import 'assists/wrap_in_grammar_definition.dart';
import 'assists/wrap_unwrap_combinator.dart';
import 'fixes/add_end_to_start.dart';
import 'fixes/add_flatten_message.dart';
import 'fixes/collapse_string_sequence.dart';
import 'fixes/delete_unused_parser.dart';
import 'fixes/flatten_nested_choice.dart';
import 'fixes/merge_character_choice_branches.dart';
import 'fixes/remove_nullable_lookahead.dart';
import 'fixes/remove_redundant_skip_or_trim.dart';
import 'fixes/remove_repeated_choice_branch.dart';
import 'fixes/remove_unnecessary_flatten.dart';
import 'fixes/remove_unreachable_choice_branches.dart';
import 'fixes/remove_unreachable_optional.dart';
import 'fixes/replace_map_with_typed_map.dart';
import 'fixes/replace_ref_with_typed_ref.dart';
import 'fixes/replace_string_with_char.dart';
import 'fixes/replace_with_choice_parser.dart';
import 'fixes/replace_with_string_repeater.dart';
import 'fixes/replace_with_typed_sequence.dart';
import 'fixes/swap_shadowed_choice_branches.dart';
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
import 'rules/ast/prefer_to_choice_parser.dart';
import 'rules/ast/prefer_typed_map.dart';
import 'rules/ast/prefer_typed_ref.dart';
import 'rules/ast/prefer_typed_sequence.dart';
import 'rules/ast/unoptimized_flatten.dart';
import 'rules/graph/duplicate_parser.dart';
import 'rules/graph/left_recursion.dart';
import 'rules/graph/merge_string_sequence.dart';
import 'rules/graph/nested_choice.dart';
import 'rules/graph/nullable_limit.dart';
import 'rules/graph/nullable_lookahead.dart';
import 'rules/graph/nullable_repeater.dart';
import 'rules/graph/overlapping_choice.dart';
import 'rules/graph/redundant_skip_or_trim.dart';
import 'rules/graph/repeated_choice.dart';
import 'rules/graph/shadowed_choice.dart';
import 'rules/graph/unmerged_character_choice.dart';
import 'rules/graph/unnecessary_flatten.dart';
import 'rules/graph/unnecessary_resolvable.dart';
import 'rules/graph/unreachable_choice.dart';
import 'rules/graph/unreachable_optional.dart';
import 'rules/graph/unresolved_settable.dart';
import 'rules/graph/unused_parser.dart';
import 'rules/graph/unused_result.dart';

/// First-party Dart `analysis_server_plugin` for PetitParser grammars.
class PetitParserPlugin extends Plugin {
  @override
  String get name => 'petitparser_tools';

  @override
  void register(PluginRegistry registry) {
    // Tier 1 warning rules (enabled by default).
    registry
      ..registerWarningRule(InvalidPatternRule())
      ..registerWarningRule(InvalidRepeatBoundsRule())
      ..registerWarningRule(InvalidPickOrPermuteIndexRule())
      ..registerWarningRule(DirectCallInGrammarRule())
      ..registerWarningRule(ExpressionBuilderMisuseRule())
      // Tier 2 symbolic-graph warning rules (enabled by default).
      ..registerWarningRule(LeftRecursionRule())
      ..registerWarningRule(NullableRepeaterRule())
      ..registerWarningRule(UnresolvedSettableRule())
      ..registerWarningRule(UnnecessaryResolvableRule())
      ..registerWarningRule(UnreachableChoiceRule())
      ..registerWarningRule(ShadowedChoiceRule())
      ..registerWarningRule(RepeatedChoiceRule())
      ..registerWarningRule(NullableLimitRule())
      ..registerWarningRule(NullableLookaheadRule())
      ..registerWarningRule(UnreachableOptionalRule())
      ..registerWarningRule(UnusedParserRule());

    // Tier 1 & Tier 2 lint rules (opt-in under
    // plugins.petitparser_tools.diagnostics).
    registry
      ..registerLintRule(PreferTypedRefRule())
      ..registerLintRule(PreferTypedSequenceRule())
      ..registerLintRule(PreferTypedMapRule())
      ..registerLintRule(PreferToChoiceParserRule())
      ..registerLintRule(AvoidSingleCharStringRule())
      ..registerLintRule(UnoptimizedFlattenRule())
      ..registerLintRule(MissingEndOnStartRule())
      ..registerLintRule(AvoidDynamicParserTypeRule())
      ..registerLintRule(CharacterRepeaterRule())
      ..registerLintRule(UnnecessaryFlattenRule())
      ..registerLintRule(NestedChoiceRule())
      ..registerLintRule(UnmergedCharacterChoiceRule())
      ..registerLintRule(MergeStringSequenceRule())
      ..registerLintRule(UnusedResultRule())
      ..registerLintRule(RedundantSkipOrTrimRule())
      ..registerLintRule(DuplicateParserRule())
      ..registerLintRule(OverlappingChoiceRule());

    // Quick fixes (Tier 1 & Tier 2).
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
      ..registerFixForRule(PreferTypedMapRule.code, ReplaceMapWithTypedMap.new)
      ..registerFixForRule(
        PreferToChoiceParserRule.code,
        ReplaceWithChoiceParser.new,
      )
      ..registerFixForRule(
        AvoidSingleCharStringRule.code,
        ReplaceStringWithChar.new,
      )
      ..registerFixForRule(MissingEndOnStartRule.code, AddEndToStart.new)
      ..registerFixForRule(
        UnnecessaryFlattenRule.code,
        RemoveUnnecessaryFlatten.new,
      )
      ..registerFixForRule(
        ShadowedChoiceRule.code,
        SwapShadowedChoiceBranches.new,
      )
      ..registerFixForRule(
        RepeatedChoiceRule.code,
        RemoveRepeatedChoiceBranch.new,
      )
      ..registerFixForRule(
        UnreachableChoiceRule.code,
        RemoveUnreachableChoiceBranches.new,
      )
      ..registerFixForRule(
        UnreachableOptionalRule.code,
        RemoveUnreachableOptional.new,
      )
      ..registerFixForRule(NestedChoiceRule.code, FlattenNestedChoice.new)
      ..registerFixForRule(
        UnmergedCharacterChoiceRule.code,
        MergeCharacterChoiceBranches.new,
      )
      ..registerFixForRule(UnusedParserRule.code, DeleteUnusedParser.new)
      ..registerFixForRule(
        NullableLookaheadRule.code,
        RemoveNullableLookahead.new,
      )
      ..registerFixForRule(
        MergeStringSequenceRule.code,
        CollapseStringSequence.new,
      )
      ..registerFixForRule(
        RedundantSkipOrTrimRule.code,
        RemoveRedundantSkipOrTrim.new,
      );

    // Quick assists (combinator & parser refactorings).
    registry
      ..registerAssist(ConvertListSequenceToTypedSequence.new)
      ..registerAssist(ConvertTypedSequenceToListSequence.new)
      ..registerAssist(ConvertMapToTypedMap.new)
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
      ..registerAssist(UnwrapCombinator.new)
      ..registerAssist(ExtractParserAssist.new)
      ..registerAssist(InlineParserAssist.new)
      ..registerAssist(MoveChoiceBranchUpAssist.new)
      ..registerAssist(MoveChoiceBranchDownAssist.new)
      ..registerAssist(WrapInGrammarDefinitionAssist.new);
  }
}
