export const EXPECTED_IDE_PROTOCOL_VERSION = 5;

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

export interface ParametrizedParserPayload {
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
  isImplicit?: boolean;
  hasExternalMixin: boolean;
  declarationSpan: SpanPayload;
  startRule?: string;
  skippedActionKinds: string[];
  rules: GrammarRuleSummaryPayload[];
  parametrizedParsers: ParametrizedParserPayload[];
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
  returnType?: string;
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
  errorKind: 'parametrized_parser' | 'rule_not_found' | string;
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
  targetKind: 'standalone' | 'grammar' | 'rule' | 'file';
  targetName?: string;
  grammarName?: string;
  ruleName?: string;
  allRules?: boolean;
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

export interface RunFatalErrorPayload {
  kind: string;
  message: string;
  owningRule?: string;
  span?: SpanPayload;
}

export interface RunTraceNodePayload {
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
  children?: RunTraceNodePayload[];
}

export interface RunDiagnoseEntryPayload {
  position: number;
  line: number;
  column: number;
  message: string;
  parserLabel: string;
  ruleStack: string[];
  originSpan?: SpanPayload;
}

export interface RunProfileEntryPayload {
  label: string;
  ruleName?: string;
  invocations: number;
  successes: number;
  failures: number;
  inclusiveMicros: number;
  originSpan?: SpanPayload;
}

export interface RunBacktrackHotspotPayload {
  label: string;
  ruleName?: string;
  redundantVisits: number;
  maxVisitsAtSingleOffset: number;
  worstOffset: number;
  totalInvocations: number;
  originSpan?: SpanPayload;
}

export interface RunHeatmapSegmentPayload {
  start: number;
  end: number;
  intensity: number;
  redundantVisits: number;
}

export interface RunProgressPointPayload {
  step: number;
  position: number;
  isSuccess: boolean;
  ruleLabel: string;
  depth?: number;
}

export type RunDebugStepPhase = 'enter' | 'exit';

export type RunDebugStepOutcome =
  | 'pending'
  | 'success'
  | 'failure'
  | 'aborted';

export interface RunDebugStepPayload {
  index: number;
  step: number;
  traceId?: number;
  phase: RunDebugStepPhase;
  labelId: number;
  ruleNameId?: number;
  isRule: boolean;
  startPosition: number;
  endPosition: number;
  position: number;
  outcome: RunDebugStepOutcome;
  parentIndex?: number;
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
  eligibility: LiveEligibilityResult;
}

export interface CleanupDebugHarnessResult {
  ok: boolean;
  removed: number;
}

export type RunMode = 'static' | 'live';

export interface LiveEligibilityResult {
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

export interface RunValueTreeNode {
  key?: string;
  type: string;
  summary: string;
  children?: RunValueTreeNode[];
}

export interface LiveLinterIssue {
  type: 'error' | 'warning' | 'info' | string;
  title: string;
  description: string;
}

export interface LiveReflectionPayload {
  nodeCount: number;
  isRootNullable: boolean;
  cycleCount: number;
  firstSet: string[];
  followSet: string[];
  linterIssues: LiveLinterIssue[];
}

export interface RunStaticLimitationPayload {
  kind: 'custom' | '.where' | '.callCC' | string;
  label: string;
  count: number;
  span?: SpanPayload;
}

export interface RunResult {
  mode?: RunMode;
  targetLabel: string;
  inputLength: number;
  isSuccess: boolean;
  isFullMatch: boolean;
  matchedPosition: number;
  trailingLength: number;
  valuePreview?: string;
  valueType?: string;
  valueTree?: RunValueTreeNode;
  runtimeError?: string;
  failureMessage?: string;
  failurePosition?: number;
  failureLine?: number;
  failureColumn?: number;
  abortedByStepBudget: boolean;
  totalSteps: number;
  optimized: boolean;
  labeledOnly: boolean;
  hasLabeledParsers?: boolean;
  hasOpaque: boolean;
  skippedActionKinds: string[];
  staticLimitations?: RunStaticLimitationPayload[];
  durationMicros?: number;
  fatalErrors: RunFatalErrorPayload[];
  trace: RunTraceNodePayload[];
  traceTruncated: boolean;
  farthestFailurePosition?: number;
  diagnose: RunDiagnoseEntryPayload[];
  profile: RunProfileEntryPayload[];
  backtrackHotspots: RunBacktrackHotspotPayload[];
  heatmap: RunHeatmapSegmentPayload[];
  progress: RunProgressPointPayload[];
  progressSvg: string;
  debugSteps: RunDebugStepPayload[];
  debugLabels: string[];
  debugStepsTruncated: boolean;
  debugSpans: SpanPayload[];
  warmRunnerReused?: boolean;
  hasUnsavedChanges?: boolean;
  unsavedFiles?: string[];
  printedLines?: string[];
  liveReflection?: LiveReflectionPayload;
}

export interface CodeLensItemPayload {
  kind:
    | 'grammarClass'
    | 'grammarMixin'
    | 'parser'
    | 'parametrizedParser'
    | 'standalone';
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

export interface ImportGrammarSource {
  content: string;
  name?: string;
  path?: string;
}

export interface ImportGrammarDiagnostic {
  severity: 'info' | 'warning' | 'error' | string;
  message: string;
  ruleName?: string;
  span?: {
    filePath: string;
    offset: number;
    length: number;
    line?: number;
    column?: number;
  };
}

export interface ImportGrammarParams {
  format?: 'auto' | 'antlr' | 'abnf' | 'yacc' | 'tree-sitter' | 'tree-sitter-json';
  filePaths?: string[];
  sources?: ImportGrammarSource[];
  searchPaths?: string[];
  className?: string;
  startRule?: string;
  triviaStrategy?: 'trim' | 'preserve';
  namingConvention?: 'camel' | 'preserve';
  eliminateLeftRecursion?: boolean;
  includeDartCode?: boolean;
  includeModelJson?: boolean;
  emitEndOnStart?: boolean;
  runStaticAnalysis?: boolean;
}

export interface ImportGrammarResult {
  ok: boolean;
  format: string;
  grammarName: string;
  className: string;
  startRule: string;
  ruleCount: number;
  resolvedFiles: string[];
  diagnostics: ImportGrammarDiagnostic[];
  dartCode?: string;
  modelJson?: Record<string, unknown>;
  staticAnalysis?: Array<{ code: string; severity: string; message: string }>;
}

export interface CodeLensResult {
  filePath: string;
  lenses: CodeLensItemPayload[];
}

export interface ParserTarget {
  filePath: string;
  grammarName?: string;
  ruleName?: string;
  parserName?: string;
}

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
