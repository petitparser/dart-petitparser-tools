export const EXPECTED_IDE_PROTOCOL_VERSION = 2;

export interface PingResult {
  ok: boolean;
  protocolVersion?: number;
  capabilities?: string[];
}

export interface SpanPayload {
  filePath: string;
  offset: number;
  length: number;
  line?: number;
  column?: number;
  endLine?: number;
  endColumn?: number;
  label?: string;
}

export interface DiscoveredParserPayload {
  id: string;
  name: string;
  displayName: string;
  kind: string;
  enclosingName?: string;
  filePath: string;
  span: SpanPayload;
  nodeCount: number;
  ruleCount: number;
  isInsideLoop: boolean;
  isRebuiltPerCall: boolean;
  hasOpaque: boolean;
  hasExternalMixin: boolean;
  skippedActionKinds: string[];
}

export interface DiscoveredDependencyPayload {
  fromId: string;
  toId?: string;
  kind: string;
  isExternal: boolean;
  externalTargetName?: string;
  span?: SpanPayload;
}

export interface DiscoveredClusterPayload {
  id: string;
  memberIds: string[];
  entryPointIds: string[];
  hasCycles: boolean;
  recommendationCount: number;
}

export interface RecommendationPayload {
  code: string;
  category: string;
  severity: 'error' | 'warning' | 'info' | string;
  parserId: string;
  parserName: string;
  message: string;
  suggestion: string;
  span?: SpanPayload;
  relatedSpans: SpanPayload[];
}

export interface DiscoverParsersResult {
  summary: {
    parserCount: number;
    clusterCount: number;
    dependencyCount: number;
    recommendationCount: number;
    byKind: Record<string, number>;
    recommendationsBySeverity: Record<string, number>;
  };
  parsers: DiscoveredParserPayload[];
  dependencies: DiscoveredDependencyPayload[];
  clusters: DiscoveredClusterPayload[];
  stronglyConnectedComponents: string[][];
  topologicalOrder: string[];
  recommendations: RecommendationPayload[];
}

export interface GrammarRuleSummaryPayload {
  name: string;
  displayName: string;
  isDeclaredHere: boolean;
  isOverride: boolean;
  isNullable: boolean;
  isReachableFromStart: boolean;
  isCyclic: boolean;
  isLeftRecursive: boolean;
  hasOpaque: boolean;
  callees: string[];
  callers: string[];
  definitionSpan?: SpanPayload;
}

export interface ParameterizedMacroPayload {
  name: string;
  parameterCount: number;
  callSiteCount: number;
  definitionSpan?: SpanPayload;
}

export interface GrammarPayload {
  name: string;
  filePath: string;
  isMixin: boolean;
  isAbstract: boolean;
  hasExternalMixin: boolean;
  declarationSpan: SpanPayload;
  startRule?: string;
  skippedActionKinds: string[];
  rules: GrammarRuleSummaryPayload[];
  parameterizedMacros: ParameterizedMacroPayload[];
}

export interface StandaloneParserPayload {
  name: string;
  kind: string;
  enclosingName?: string;
  filePath: string;
  span: SpanPayload;
  nodeCount: number;
  hasOpaque: boolean;
  skippedActionKinds: string[];
}

export interface InspectGrammarResult {
  libraryPath: string;
  contextRoot: string;
  resolvedDependencies: string[];
  grammars: GrammarPayload[];
  standaloneParsers: StandaloneParserPayload[];
}

export interface AttributedTerminalPayload {
  label: string;
  isEpsilon: boolean;
  owningRule?: string;
  span?: SpanPayload;
}

export interface RuleSetsFoundResult {
  ok: true;
  grammarName: string;
  ruleName: string;
  displayName: string;
  definitionSpan?: SpanPayload;
  isNullable: boolean;
  isReachableFromStart: boolean;
  isCyclic: boolean;
  isLeftRecursive: boolean;
  leftRecursionCycle: string[];
  hasOpaque: boolean;
  callees: string[];
  callers: string[];
  callSites: SpanPayload[];
  firstSet: AttributedTerminalPayload[];
  followSet: AttributedTerminalPayload[];
}

export interface RuleSetsErrorResult {
  ok: false;
  errorKind: 'parameterized_macro' | 'rule_not_found' | string;
  message: string;
  grammarName: string;
  ruleName?: string;
  requestedName?: string;
  parameterCount?: number;
  callSiteCount?: number;
  callSites?: SpanPayload[];
  availableRules?: string[];
}

export type RuleSetsResult = RuleSetsFoundResult | RuleSetsErrorResult;

export interface RailroadSvgResult {
  targetKind: 'standalone' | 'grammar' | 'rule';
  targetName?: string;
  grammarName?: string;
  ruleName?: string;
  allRules?: boolean;
  optimized: boolean;
  svg: string;
  width: number;
  height: number;
  originSpans: Record<string, SpanPayload>;
}

export interface DependencyGraphNodePayload {
  name: string;
  displayName: string;
  isStart: boolean;
  isReachable: boolean;
  isCyclic: boolean;
  isNullable: boolean;
  hasOpaque: boolean;
  definitionSpan?: SpanPayload;
}

export interface DependencyGraphEdgePayload {
  from: string;
  to: string;
  isCycleEdge: boolean;
}

export interface DependencyGraphResult {
  grammarName: string;
  layout: 'layered' | 'stress' | 'tree' | 'radial' | string;
  focusRule?: string;
  maxHops?: number;
  nodeCount: number;
  edgeCount: number;
  stronglyConnectedComponents: string[][];
  nodes: DependencyGraphNodePayload[];
  edges: DependencyGraphEdgePayload[];
  svg?: string;
  width?: number;
  height?: number;
  originSpans?: Record<string, SpanPayload>;
  dot?: string;
  mermaid?: string;
}

export interface OptimizerRewritePayload {
  kind: string;
  title: string;
  relatedLintRule?: string;
  description: string;
  owningRule?: string;
  span?: SpanPayload;
}

export interface OptimizerRuleSummaryPayload {
  ruleName: string;
  beforeNodeCount: number;
  afterNodeCount: number;
  nodesRemoved: number;
  rewriteCount: number;
}

export interface OptimizerDiffResult {
  targetName: string;
  beforeNodeCount: number;
  afterNodeCount: number;
  nodesRemoved: number;
  reductionPercent: number;
  rewrites: OptimizerRewritePayload[];
  ruleSummaries: OptimizerRuleSummaryPayload[];
  beforeSvg?: string;
  afterSvg?: string;
}

export interface PlaygroundFatalErrorPayload {
  kind: string;
  message: string;
  owningRule?: string;
  span?: SpanPayload;
}

export interface PlaygroundTraceNodePayload {
  id: number;
  label: string;
  ruleName?: string;
  isRule: boolean;
  startPosition: number;
  endPosition: number;
  isSuccess: boolean;
  durationMicros: number;
  failureMessage?: string;
  valuePreview?: string;
  aborted?: boolean;
  originSpan?: SpanPayload;
  children?: PlaygroundTraceNodePayload[];
}

export interface PlaygroundDiagnoseEntryPayload {
  position: number;
  line: number;
  column: number;
  message: string;
  parserLabel: string;
  ruleStack: string[];
  originSpan?: SpanPayload;
}

export interface PlaygroundProfileEntryPayload {
  label: string;
  ruleName?: string;
  invocations: number;
  successes: number;
  failures: number;
  inclusiveMicros: number;
  originSpan?: SpanPayload;
}

export interface PlaygroundBacktrackHotspotPayload {
  label: string;
  ruleName?: string;
  redundantVisits: number;
  maxVisitsAtSingleOffset: number;
  worstOffset: number;
  totalInvocations: number;
  originSpan?: SpanPayload;
}

export interface PlaygroundHeatmapSegmentPayload {
  start: number;
  end: number;
  intensity: number;
  redundantVisits: number;
}

export interface PlaygroundProgressPointPayload {
  step: number;
  position: number;
  isSuccess: boolean;
  ruleLabel: string;
}

export type PlaygroundDebugStepPhase = 'enter' | 'exit';

export type PlaygroundDebugStepOutcome =
  | 'pending'
  | 'success'
  | 'failure'
  | 'aborted';

export interface PlaygroundDebugStepPayload {
  index: number;
  step: number;
  traceId?: number;
  phase: PlaygroundDebugStepPhase;
  label: string;
  ruleName?: string;
  isRule: boolean;
  startPosition: number;
  endPosition: number;
  position: number;
  outcome: PlaygroundDebugStepOutcome;
  ruleStack: string[];
  visitCount: number;
  durationMicros?: number;
  valuePreview?: string;
  failureMessage?: string;
  spanId?: number;
}

export interface PrepareDebugHarnessResult {
  eligible: boolean;
  scriptPath?: string;
  workingDirectory?: string;
  packageConfigPath?: string;
  targetLabel: string;
  libraryPath?: string;
  hasUnsavedChanges: boolean;
  unsavedFiles: string[];
  eligibility: LiveDartEligibilityResult;
}

export interface CleanupDebugHarnessResult {
  ok: boolean;
  removed: number;
}

export type PlaygroundMode = 'static' | 'live';

export interface LiveDartEligibilityResult {
  eligible: boolean;
  reasonKind?: string;
  message?: string;
  targetKind: 'grammar' | 'standalone' | 'factory';
  targetLabel: string;
  libraryImportUri: string;
  factoryKey: string;
  factoryExpression?: string;
  suggestedFactories: string[];
  hasUnsavedChanges: boolean;
  unsavedFiles: string[];
  watchedFiles?: string[];
  hasFlutterImport: boolean;
  packageConfigPath?: string;
}

export interface LiveDartValueTreeNode {
  key?: string;
  type: string;
  summary: string;
  children?: LiveDartValueTreeNode[];
}

export interface LiveDartLinterIssue {
  type: 'error' | 'warning' | 'info' | string;
  title: string;
  description: string;
}

export interface LiveDartReflectionPayload {
  nodeCount: number;
  isRootNullable: boolean;
  cycleCount: number;
  firstSet: string[];
  followSet: string[];
  linterIssues: LiveDartLinterIssue[];
}

export interface PlaygroundResult {
  mode?: PlaygroundMode;
  targetLabel: string;
  inputLength: number;
  isSuccess: boolean;
  isFullMatch: boolean;
  matchedPosition: number;
  trailingLength: number;
  valuePreview?: string;
  valueType?: string;
  valueTree?: LiveDartValueTreeNode;
  runtimeError?: string;
  failureMessage?: string;
  failurePosition?: number;
  failureLine?: number;
  failureColumn?: number;
  abortedByStepBudget: boolean;
  totalSteps: number;
  optimized: boolean;
  labeledOnly: boolean;
  hasOpaque: boolean;
  skippedActionKinds: string[];
  durationMicros?: number;
  fatalErrors: PlaygroundFatalErrorPayload[];
  trace: PlaygroundTraceNodePayload[];
  traceTruncated: boolean;
  farthestFailurePosition?: number;
  diagnose: PlaygroundDiagnoseEntryPayload[];
  profile: PlaygroundProfileEntryPayload[];
  backtrackHotspots: PlaygroundBacktrackHotspotPayload[];
  heatmap: PlaygroundHeatmapSegmentPayload[];
  progress: PlaygroundProgressPointPayload[];
  progressSvg: string;
  debugSteps: PlaygroundDebugStepPayload[];
  debugStepsTruncated: boolean;
  debugSpans: SpanPayload[];
  warmRunnerReused?: boolean;
  hasUnsavedChanges?: boolean;
  unsavedFiles?: string[];
  printedLines?: string[];
  liveReflection?: LiveDartReflectionPayload;
}

export interface CodeLensItemPayload {
  kind: 'grammarClass' | 'grammarMixin' | 'production' | 'macro' | 'standalone';
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  standaloneKind?: string;
  span: SpanPayload;
  ruleCount?: number;
  hasExternalMixin?: boolean;
  isNullable?: boolean;
  isCyclic?: boolean;
  isLeftRecursive?: boolean;
  warningCount?: number;
  parameterCount?: number;
  incomingCount?: number;
  outgoingCount?: number;
  callSiteCount?: number;
}

export interface CodeLensResult {
  filePath: string;
  lenses: CodeLensItemPayload[];
}

export interface GeneratedSamplePayload {
  text: string;
  verified: boolean;
  seed: number;
  attempts: number;
  length: number;
}

export interface GenerateSamplesResult {
  targetKind: 'grammar' | 'rule' | 'standalone';
  targetLabel: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
  hasOpaque: boolean;
  skippedActionKinds: string[];
  uninhabited: boolean;
  reason?: string;
  samples: GeneratedSamplePayload[];
}

export interface SurgicalEditPayload {
  offset: number;
  length: number;
  newText: string;
  line?: number;
  column?: number;
}

export interface EmitSampleTestResult {
  assertionStyle: 'checks' | 'test';
  suggestedTestFilePath: string;
  targetTestFilePath: string;
  targetFileExists: boolean;
  importUri: string;
  groupName: string;
  testName: string;
  testCode: string;
  fullFileContent: string;
  missingImports: string[];
  appendEdits: SurgicalEditPayload[];
}

export interface VisualizerTarget {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
}

export type VisualizerTab = 'railroad' | 'dependency' | 'optimizer';

/**
 * Fast syntactic check to avoid spawning `petitparser_ide_server` on ordinary
 * Dart files that do not reference PetitParser.
 *
 * For `part of` files (where imports live in the parent library), require at
 * least one PetitParser-specific identifier so generated `.g.dart` /
 * `.freezed.dart` or unrelated library parts never wake the IDE server.
 */
export function looksLikePetitParserDart(text: string): boolean {
  if (
    text.includes('package:petitparser/') ||
    /\bGrammarDefinition\b/.test(text) ||
    /\bExpressionBuilder\b/.test(text)
  ) {
    return true;
  }
  if (/\bpart\s+of\b/.test(text)) {
    return (
      /\bParser\b/.test(text) ||
      /\bref[0-9]\s*\(/.test(text) ||
      /\bseq[2-9]\s*\(/.test(text) ||
      /\.to(?:Choice|Sequence)Parser\s*\(/.test(text)
    );
  }
  return false;
}
