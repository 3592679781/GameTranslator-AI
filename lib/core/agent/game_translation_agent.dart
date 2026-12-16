import 'dart:convert';
import 'package:dio/dio.dart';

import '../../core/models/entry.dart';
import '../../core/storage/glossary_repository.dart';
import '../translation/llm_client.dart';
import 'agent_tool_protocol.dart';

class AgentGlossaryRules {
  static bool isProtected(GlossaryTerm term) =>
      term.protect ||
      term.category.trim().toLowerCase() == 'protect' ||
      term.lang.trim().toLowerCase() == 'protect';

  static bool isSoft(GlossaryTerm term) {
    final note = (term.note ?? '').trim();
    if (note.isEmpty) return false;
    return RegExp(r'按语境|视语境|依语境|根据语境|语境决定|亦可|(?<!不)可译')
        .hasMatch(note);
  }

  static bool isEnforced(GlossaryTerm term) =>
      term.enabled && !isProtected(term) && !isSoft(term);

  static bool contains(String text, String term) {
    if (term.isEmpty) return false;
    if (RegExp(r'^[A-Za-z0-9 _+.-]+bool _sameTokenMultiset(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  final counts = <String, int>{};
  for (final token in left) {
    counts[token] = (counts[token] ?? 0) + 1;
  }
  for (final token in right) {
    final remaining = counts[token];
    if (remaining == null) return false;
    if (remaining == 1) {
      counts.remove(token);
    } else {
      counts[token] = remaining - 1;
    }
  }
  return counts.isEmpty;
}

enum AgentMode { fast, assisted, deep }

extension AgentModeLabel on AgentMode {
  String get label => switch (this) {
    AgentMode.fast => '极速',
    AgentMode.assisted => '辅助',
    AgentMode.deep => '深度',
  };
}

class AgentContextWindow {
  const AgentContextWindow({
    this.maxCharacters = 14000,
    this.recentMessageCount = 8,
    this.recentMessageCharacters = 1800,
    this.olderExcerptCharacters = 240,
  });

  final int maxCharacters;
  final int recentMessageCount;
  final int recentMessageCharacters;
  final int olderExcerptCharacters;

  /// Keeps recent turns intact while retaining short, explicitly-labelled
  /// excerpts from older turns. This is deterministic compression, not an
  /// AI-generated summary, so it never invents facts.
  List<String> compactHistory(List<String> messages) {
    if (messages.isEmpty) return const [];
    final recentStart = (messages.length - recentMessageCount).clamp(0, messages.length);
    final older = messages.take(recentStart).toList();
    final recent = messages.skip(recentStart).toList();
    final result = <String>[];
    if (older.isNotEmpty) {
      final excerpts = <String>[];
      var remaining = (maxCharacters * 0.2).floor();
      for (final message in older.reversed) {
        if (remaining <= 0) break;
        final normalized = message.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (normalized.isEmpty) continue;
        final excerpt = normalized.length > olderExcerptCharacters
            ? '${normalized.substring(0, olderExcerptCharacters)}…'
            : normalized;
        final line = '历史摘录：$excerpt';
        if (line.length > remaining) continue;
        excerpts.insert(0, line);
        remaining -= line.length;
      }
      if (excerpts.isNotEmpty) result.add(excerpts.join('\n'));
    }
    var recentBudget = maxCharacters -
        result.fold<int>(0, (sum, item) => sum + item.length) -
        (result.isEmpty ? 0 : 1);
    final retainedRecent = <String>[];
    for (final message in recent.reversed) {
      final separatorCost = retainedRecent.isEmpty ? 0 : 1;
      if (recentBudget <= separatorCost) break;
      final clipped = message.length > recentMessageCharacters
          ? '${message.substring(0, recentMessageCharacters)}…'
          : message;
      final available = recentBudget - separatorCost;
      final line = clipped.length > available
          ? '${clipped.substring(clipped.length - available)}'
          : clipped;
      retainedRecent.insert(0, line);
      recentBudget -= line.length + separatorCost;
    }
    result.addAll(retainedRecent);
    return result;
  }

  int estimateTokens(String text) => (text.length / 4).ceil();
}

class AgentProjectContext {
  const AgentProjectContext({
    this.projectName,
    this.engineName,
    this.entries = const [],
    this.glossary = const [],
  });

  final String? projectName;
  final String? engineName;
  final List<TranslationEntry> entries;
  final List<GlossaryTerm> glossary;

  String get summary {
    final translated = entries.where((e) => e.target?.trim().isNotEmpty == true).length;
    final pending = entries.length - translated;
    final files = entries.map((e) => e.file).where((e) => e.isNotEmpty).toSet().length;
    return [
      '项目：${projectName ?? '尚未导入'}',
      '引擎：${engineName ?? '未知'}',
      '文本条目：${entries.length}',
      '已有译文：$translated',
      '待翻译：$pending',
      '涉及文件：$files',
      '术语数量：${glossary.where((t) => t.enabled).length}',
    ].join('\n');
  }

  Future<List<AgentQualityFinding>> qualityCandidates({int limit = 20, int scanLimit = 5000}) async {
    final findings = <AgentQualityFinding>[];
    final tokenPattern = RegExp(r'\{[^{}]+\}|%[A-Za-z0-9_]+%|<[^>]+>|\\[A-Za-z_]+');
    final numberPattern = RegExp(r'\d+(?:[.,]\d+)?');
    var scanned = 0;
    for (final entry in entries) {
      final target = entry.target?.trim();
      // Manual edits are user-locked; automated QA must never propose overwriting them.
      if (entry.status == EntryStatus.edited) continue;
      if (target == null || target.isEmpty) continue;
      if (scanned >= scanLimit) break;
      scanned++;
      if (scanned % 250 == 0) await Future<void>.delayed(Duration.zero);
      final reasons = <String>[];
      final sourceTokens = tokenPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final targetTokens = tokenPattern.allMatches(target).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceTokens, targetTokens)) {
        reasons.add('疑似控制符/占位符缺失或变化');
      }
      final sourceNumbers = numberPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final targetNumbers = numberPattern.allMatches(target).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceNumbers, targetNumbers)) {
        reasons.add('数字或数值格式不一致');
      }
      if (entry.source.trim() == target) reasons.add('译文与原文完全相同');
      if (target.length < 2 && entry.source.trim().length >= 5) {
        reasons.add('译文异常短，可能存在漏译');
      }
      for (final term in glossary.where(AgentGlossaryRules.isEnforced)) {
        if (AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(target, term.target)) {
          reasons.add('术语「${term.source}」未使用规定译名「${term.target}」');
          break;
        }
      }
      if (reasons.isNotEmpty) {
        findings.add(AgentQualityFinding(entry: entry, reasons: reasons));
        if (findings.length >= limit) break;
      }
    }
    return findings;
  }

  String glossaryAudit() {
    final enabled = glossary.where(AgentGlossaryRules.isEnforced).toList();
    final findings = <String>[];
    for (final entry in entries) {
      final target = entry.target;
      if (target == null || target.isEmpty) continue;
      for (final term in enabled) {
        if (AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(target, term.target)) {
          findings.add('文件：${entry.file}；原文术语「${term.source}」应译为「${term.target}」，当前译文未包含该译法。');
          if (findings.length >= 80) break;
        }
      }
      if (findings.length >= 80) break;
    }
    if (findings.isEmpty) return '本地术语检查未发现明显不一致。注意：这不等于完整语言质量校对。';
    return '发现 ${findings.length} 条疑似术语不一致（最多展示 80 条）：\n${findings.join('\n')}';
  }
}

class AgentQualityFinding {
  const AgentQualityFinding({required this.entry, required this.reasons});
  final TranslationEntry entry;
  final List<String> reasons;
}

class AgentQualityAssessment {
  const AgentQualityAssessment({
    required this.entry,
    required this.score,
    required this.semanticScore,
    required this.naturalnessScore,
    required this.contextScore,
    required this.terminologyScore,
    required this.expressionScore,
    this.summary = '',
  });
  final TranslationEntry entry;
  final int score;
  final int semanticScore;
  final int naturalnessScore;
  final int contextScore;
  final int terminologyScore;
  final int expressionScore;
  final String summary;
}

class AgentProofreadSuggestion {
  const AgentProofreadSuggestion({
    required this.entry,
    required this.suggestedTranslation,
    required this.issue,
    required this.explanation,
    this.severity = '一般',
    this.score = 0,
    this.category = '表达质量',
    this.semanticScore = 0,
    this.naturalnessScore = 0,
    this.contextScore = 0,
    this.terminologyScore = 0,
    this.expressionScore = 0,
  });
  final TranslationEntry entry;
  final String suggestedTranslation;
  final String issue;
  final String explanation;
  final String severity;
  final int score;
  final String category;
  final int semanticScore;
  final int naturalnessScore;
  final int contextScore;
  final int terminologyScore;
  final int expressionScore;

  int get calculatedScore => semanticScore + naturalnessScore + contextScore + terminologyScore + expressionScore;
}

class AgentRunControl {
  final CancelToken cancelToken = CancelToken();
  bool get isCancelled => cancelToken.isCancelled;
  void cancel() {
    if (!cancelToken.isCancelled) cancelToken.cancel('Agent task cancelled by user');
  }
}

class AgentToolLoopResult {
  const AgentToolLoopResult({required this.text, required this.steps, required this.toolCalls});
  final String text;
  final int steps;
  final int toolCalls;
}

typedef AgentToolExecutor = Future<Map<String, dynamic>> Function(
  String name,
  Map<String, dynamic> arguments,
);

typedef AgentToolProgress = void Function(String toolName, int step);
typedef AgentToolResultProgress = void Function(
  String toolName,
  int step,
  Map<String, dynamic>? result,
  Object? error,
);
typedef AgentToolCheckpoint = Future<void> Function(int step, List<Map<String, dynamic>> transcript);

class AgentToolLoop {
  AgentToolLoop(this.client, {
    this.maxSteps = 10,
    this.maxInvalidArgumentRetries = 3,
  });

  final LlmClient client;
  final int maxSteps;
  final int maxInvalidArgumentRetries;
  final AgentToolArgumentValidator _validator = const AgentToolArgumentValidator();

  Future<AgentToolLoopResult> run({
    required List<Map<String, dynamic>> messages,
    required AgentToolExecutor executeTool,
    required AgentRunControl control,
    AgentToolProgress? onProgress,
    AgentToolResultProgress? onToolResult,
    AgentToolCheckpoint? onCheckpoint,
    int startStep = 1,
  }) async {
    final transcript = messages.map((item) => Map<String,dynamic>.from(item)).toList();
    var totalCalls = 0;
    var invalidRetries = 0;
    for (var step = startStep.clamp(1, maxSteps + 1).toInt(); step <= maxSteps; step++) {
      if (control.isCancelled) throw StateError('Agent 任务已由用户中断。');
      final response = await client.completeWithTools(
        messages: transcript,
        tools: AgentToolProtocol.openAiTools,
        cancelToken: control.cancelToken,
      );
      transcript.add({'role':'assistant', ...response.rawMessage});
      if (!response.hasToolCalls) {
        await onCheckpoint?.call(step, transcript);
        return AgentToolLoopResult(text:response.content ?? '',steps:step,toolCalls:totalCalls);
      }
      for (final call in response.toolCalls) {
        if (control.isCancelled) throw StateError('Agent 任务已由用户中断。');
        onProgress?.call(call.name,step);
        totalCalls++;
        final definition=AgentToolProtocol.byName[call.name];
        if(definition==null) {
          final error = '未知工具：${call.name}。可用工具：${AgentToolProtocol.byName.keys.join(', ')}';
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':error})});
          onToolResult?.call(call.name, step, null, StateError(error));
          continue;
        }
        Map<String,dynamic> args;
        try {
          args=_validator.decodeAndValidate(definition,call.arguments);
        } catch(error) {
          invalidRetries++;
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':'工具参数校验失败：$error。请根据工具 schema 修正参数后重新调用。'})});
          if(invalidRetries>=maxInvalidArgumentRetries) {
            return AgentToolLoopResult(text:'工具参数连续校验失败，已达到 $maxInvalidArgumentRetries 次重试上限。最后错误：$error',steps:step,toolCalls:totalCalls);
          }
          continue;
        }
        try {
          final result=await executeTool(call.name,args);
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':true,'result':result})});
          onToolResult?.call(call.name, step, result, null);
        } catch(error) {
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':error.toString()})});
          onToolResult?.call(call.name, step, null, error);
        }
      }
      await onCheckpoint?.call(step, transcript);
    }
    return AgentToolLoopResult(text:'Agent 已达到最大循环步数 $maxSteps，为避免无限调用已停止。',steps:maxSteps,toolCalls:totalCalls);
  }
}

class GameTranslationAgent {
  GameTranslationAgent(this.client);

  final LlmClient client;

  static const systemPrompt = '''
你是 GameTranslator-AI 内置的游戏本地化 Agent。
你的工作是分析项目、协助翻译、检查术语一致性、解释错误并提出可执行修复步骤。
必须遵守：
1. 以用户提供的项目上下文和术语表为依据，不编造文件内容、引擎能力或执行结果。
2. 保留游戏变量、控制符、标签、占位符、换行和格式标记；发现风险时明确指出。
3. 成人向游戏文本按原文语义处理，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确。
4. 不声称已经修改文件、启动任务或写回游戏；当前阶段只提供分析和建议。
5. 不要求用户把 API Key、密码或其他凭据发给你。
6. 信息不足时明确说明缺少什么，不猜测。
''';

  Future<List<AgentProofreadSuggestion>> proofread({
    required List<AgentQualityFinding> findings,
    required AgentMode mode,
    bool allowStylePolish = true,
    List<GlossaryTerm> glossary = const [],
    List<TranslationEntry> contextEntries = const [],
    List<AgentQualityAssessment>? assessments,
  }) async {
    if (findings.isEmpty) return const [];
    final allowed = {for (final finding in findings) finding.entry.id: finding.entry};
    final positions = <String, int>{};
    for (var i = 0; i < contextEntries.length; i++) {
      positions[contextEntries[i].id] = i;
    }
    final payload = findings.take(20).map((finding) {
      final entry = finding.entry;
      final position = positions[entry.id];
      final nearby = <Map<String, String?>>[];
      if (position != null) {
        for (var offset = -2; offset <= 2; offset++) {
          if (offset == 0) continue;
          final index = position + offset;
          if (index < 0 || index >= contextEntries.length) continue;
          final neighbor = contextEntries[index];
          if (neighbor.file != entry.file) continue;
          nearby.add({
            'relation': offset < 0 ? '前文' : '后文',
            'speaker': neighbor.speaker,
            'source': neighbor.source,
            'translation': neighbor.target,
            'isManualEdit': neighbor.status == EntryStatus.edited ? 'true' : 'false',
          });
        }
      }
      return {
        'id': entry.id,
        'file': entry.file,
        'locator': entry.locator,
        'speaker': entry.speaker,
        'context': entry.context,
        'source': entry.source,
        'currentTranslation': entry.target,
        'localRisks': finding.reasons,
        'nearbyDialogue': nearby,
      };
    }).toList();
    final response = await client.complete(
      systemPrompt: '''
你是资深游戏本地化主编与严谨的译文质量审校员。逐条对照原文、当前译文、说话人、场景上下文和本批次信息；只评估提供的内容，不得虚构剧情、人物关系或设定。前后文仅用于理解衔接，不得修改前后文；人工编辑的相邻译文只能作为参考，不能据此推断必须统一措辞。
按以下维度检查：
1. 语义准确：信息、逻辑、否定、条件、时态、语气强度、人物关系是否忠实；有无错译、漏译、增译。
2. 中文自然度：语序、搭配、翻译腔、口语/书面语是否符合文本场景。
3. 上下文与角色：称谓、人物口吻、前后衔接是否一致；不因单句偏好而强行统一所有角色。
4. 术语与格式：术语表、专名、数字、占位符、变量、控制标签、转义符和换行是否安全。
5. 表达与情绪：对白节奏、情绪和场景是否合适，但不得擅自增加原文没有的信息。
风格润色权限：${allowStylePolish ? '允许在完全忠实原意、人物设定和语气的前提下进行必要润色；正确且自然的译文不要为了换一种说法而修改。' : '关闭。只修复明确错误、歧义或明显生硬表达；禁止纯风格改写。'}
修改原则：宁可不改，也不要过度改写；不要把所有对白都改成同一种口吻；成人向文本按原文准确处理，不净化、不扩写；同意、拒绝、非自愿等关键语义必须准确。
严重问题优先：错译/漏译/语义反转/变量或标签损坏为严重；术语、角色关系明显错误为重要；不自然表达为一般；纯偏好性建议为可选。纯可选且原译文已经自然准确时不要返回建议。
分项评分必须分别返回：semanticScore 0-30、naturalnessScore 0-25、contextScore 0-20、terminologyScore 0-15、expressionScore 0-10；score 必须等于五项之和。评分只描述当前译文质量，不得为了低分而强行修改。每条输入都必须在 assessments 中返回评分，即使完全正确、无需修改也不能漏掉。suggestions 只放确实需要修正的条目，assessment 的 id 必须来自输入。只返回合法 JSON，不要 Markdown。
格式：{"assessments":[{"id":"原条目ID","scores":{"semantic":30,"naturalness":25,"context":20,"terminology":15,"expression":10},"summary":"简短质量评价"}],"suggestions":[{"id":"原条目ID","category":"语义/自然度/角色上下文/术语格式/表达情绪","severity":"严重/重要/一般/可选","score":0,"scores":{"semantic":0,"naturalness":0,"context":0,"terminology":0,"expression":0},"issue":"具体问题","explanation":"简短说明修改理由","suggestedTranslation":"建议译文"}]}
没有修改建议时返回 {"suggestions":[]}，但 assessments 仍必须包含全部输入条目。
''',
      userPrompt: '请逐条审校以下最多 20 条游戏文本。优先保证忠实原意，再判断是否需要润色。评分仅供参考，不得为了提高分数而强行改写。每条只返回一个最有价值的修订版本，并严格保留占位符、变量、标签、数字及其出现次数：\n${jsonEncode(payload)}',
      temperature: 0.1,
      maxTokens: mode == AgentMode.deep ? 3000 : 1800,
    );
    var normalized = response.trim();
    if (normalized.startsWith('```')) {
      final firstLineBreak = normalized.indexOf('\n');
      if (firstLineBreak >= 0) normalized = normalized.substring(firstLineBreak + 1);
      if (normalized.trimRight().endsWith('```')) {
        normalized = normalized.trimRight().substring(0, normalized.trimRight().length - 3);
      }
    }
    final decoded = jsonDecode(normalized);
    final rawSuggestions = decoded is Map ? decoded['suggestions'] : decoded;
    if (rawSuggestions is! List) {
      throw const FormatException('校对模型返回格式错误：缺少 suggestions 数组');
    }
    final rawAssessments = decoded is Map ? decoded['assessments'] : null;
    if (rawAssessments is List && assessments != null) {
      final seenAssessments = <String>{};
      for (final raw in rawAssessments) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        final entry = allowed[id];
        if (entry == null || !seenAssessments.add(id)) continue;
        final scoreMap = raw['scores'] is Map
            ? Map<String, dynamic>.from(raw['scores'] as Map)
            : <String, dynamic>{};
        int scorePart(String key, int max) =>
            ((scoreMap[key] as num?)?.toInt() ?? 0).clamp(0, max);
        final semantic = scorePart('semantic', 30);
        final naturalness = scorePart('naturalness', 25);
        final context = scorePart('context', 20);
        final terminology = scorePart('terminology', 15);
        final expression = scorePart('expression', 10);
        assessments.add(AgentQualityAssessment(
          entry: entry,
          score: semantic + naturalness + context + terminology + expression,
          semanticScore: semantic,
          naturalnessScore: naturalness,
          contextScore: context,
          terminologyScore: terminology,
          expressionScore: expression,
          summary: raw['summary']?.toString() ?? '',
        ));
      }
    }
    if (assessments != null) {
      final receivedIds = assessments.map((item) => item.entry.id).toSet();
      final missingIds = allowed.keys.where((id) => !receivedIds.contains(id)).toList();
      if (missingIds.isNotEmpty) {
        throw FormatException('质量评分不完整：本批 ${allowed.length} 条，缺少 ${missingIds.length} 条评分。');
      }
    }
    final tokenPattern = RegExp(r'\{[^{}]+\}|%[A-Za-z0-9_]+%|<[^>]+>|\\[A-Za-z_]+');
    final numberPattern = RegExp(r'\d+(?:[.,]\d+)?');
    final results = <AgentProofreadSuggestion>[];
    final seen = <String>{};
    for (final item in rawSuggestions) {
      if (item is! Map) continue;
      final id = item['id']?.toString() ?? '';
      final entry = allowed[id];
      if (entry == null || !seen.add(id)) continue;
      final suggested = item['suggestedTranslation']?.toString().trim() ?? '';
      if (suggested.isEmpty || suggested == entry.target?.trim()) continue;
      final sourceTokens = tokenPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final suggestedTokens = tokenPattern.allMatches(suggested).map((m) => m.group(0)!).toList();
      final sourceNumbers = numberPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final suggestedNumbers = numberPattern.allMatches(suggested).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceTokens, suggestedTokens) ||
          !_sameTokenMultiset(sourceNumbers, suggestedNumbers)) {
        continue;
      }
      final violatesGlossary = glossary.any((term) =>
          AgentGlossaryRules.isEnforced(term) && AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(suggested, term.target));
      if (violatesGlossary) continue;
      final scores = item['scores'] is Map ? Map<String, dynamic>.from(item['scores'] as Map) : <String, dynamic>{};
      int boundedScore(String key, int max) => ((scores[key] as num?)?.toInt() ?? 0).clamp(0, max);
      final semanticScore = boundedScore('semantic', 30);
      final naturalnessScore = boundedScore('naturalness', 25);
      final contextScore = boundedScore('context', 20);
      final terminologyScore = boundedScore('terminology', 15);
      final expressionScore = boundedScore('expression', 10);
      results.add(AgentProofreadSuggestion(
        entry: entry,
        suggestedTranslation: suggested,
        issue: item['issue']?.toString() ?? '译文质量',
        explanation: item['explanation']?.toString() ?? '',
        severity: const ['严重', '重要', '一般', '可选'].contains(item['severity']?.toString()) ? item['severity'].toString() : '一般',
        category: item['category']?.toString() ?? '表达质量',
        semanticScore: semanticScore,
        naturalnessScore: naturalnessScore,
        contextScore: contextScore,
        terminologyScore: terminologyScore,
        expressionScore: expressionScore,
        score: semanticScore + naturalnessScore + contextScore + terminologyScore + expressionScore,
      ));
    }
    return results;
  }

  Future<Set<String>> verifyProofreadSuggestions({
    required List<AgentProofreadSuggestion> suggestions,
    List<GlossaryTerm> glossary = const [],
  }) async {
    if (suggestions.isEmpty) return const {};
    final approved = <String>{};
    for (var offset = 0; offset < suggestions.length; offset += 20) {
      final batch = suggestions.skip(offset).take(20).map((item) => {
        'id': item.entry.id,
        'source': item.entry.source,
        'currentTranslation': item.entry.target,
        'proposedTranslation': item.suggestedTranslation,
        'speaker': item.entry.speaker,
        'context': item.entry.context,
        'category': item.category,
        'severity': item.severity,
        'glossary': glossary.where((term) =>
          AgentGlossaryRules.isEnforced(term) && AgentGlossaryRules.contains(item.entry.source, term.source))
          .map((term) => {'source': term.source, 'target': term.target}).toList(),
      }).toList();
      final response = await client.complete(
        systemPrompt: '''
你是独立的游戏本地化终审员。你不是润色员，不要再次改写文本，只判断候选修改是否安全、忠实且确实优于当前译文。
逐条对照原文、当前译文、建议译文及给定上下文：
- 不得改变事实、逻辑、否定、条件、人物关系、同意/拒绝含义或成人内容语义。
- 不得遗漏原文信息或添加原文没有的信息。
- 必须遵守给出的术语；必须保留变量、占位符、标签、数字和格式。
- 只有建议明显改善当前译文且没有引入新问题时才批准。
- 如果原译文正确自然、建议只是个人偏好，必须拒绝。
只返回 JSON：{"approvedIds":["id"],"rejected":[{"id":"id","reason":"简短原因"}]}。不得批准输入之外的 ID。
''',
        userPrompt: '请独立复核以下建议：\n${jsonEncode(batch)}',
        temperature: 0,
        maxTokens: 1600,
      );
      var normalized = response.trim();
      if (normalized.startsWith('```')) {
        final firstLineBreak = normalized.indexOf('\n');
        if (firstLineBreak >= 0) normalized = normalized.substring(firstLineBreak + 1);
        if (normalized.trimRight().endsWith('```')) {
          normalized = normalized.trimRight().substring(0, normalized.trimRight().length - 3);
        }
      }
      final decoded = jsonDecode(normalized);
      if (decoded is! Map || decoded['approvedIds'] is! List) {
        throw const FormatException('二次复核返回格式错误：缺少 approvedIds 数组');
      }
      final allowedIds = batch.map((item) => item['id'] as String).toSet();
      for (final id in (decoded['approvedIds'] as List).whereType<String>()) {
        if (allowedIds.contains(id)) approved.add(id);
      }
    }
    return approved;
  }

  Future<String> respond({
    required String message,
    required AgentProjectContext context,
    required AgentMode mode,
    List<String> conversationHistory = const [],
  }) {
    final modeInstruction = switch (mode) {
      AgentMode.fast => '回答简洁，优先本地规则和直接结论；避免不必要的长篇分析。',
      AgentMode.assisted => '先分析，再给出步骤清晰、可验证的建议。',
      AgentMode.deep => '进行深入分析，列出风险、证据、优先级和验证方法；不要假装执行了工具。',
    };
    final prompt = '''
当前工作模式：${mode.label}
模式要求：$modeInstruction

当前项目上下文：
${context.summary}

用户已翻译文本样例（最多 30 条）：
${context.entries.where((e) => e.target?.isNotEmpty == true).take(30).map((e) => '原文：${e.source}\n译文：${e.target}\n角色：${e.speaker ?? '未知'}\n上下文：${e.context ?? ''}').join('\n---\n')}

当前术语表（最多 150 条）：
${context.glossary.where((t) => t.enabled).take(150).map((t) => '${t.source} = ${t.target}（${t.category}）').join('\n')}

最近对话记录（按时间从旧到新，可能为空）：
${conversationHistory.take(8).join('\n---\n')}

最新用户请求：
$message
''';
    return client.complete(
      systemPrompt: systemPrompt,
      userPrompt: prompt,
      temperature: mode == AgentMode.deep ? 0.15 : 0.25,
      maxTokens: mode == AgentMode.deep ? 2600 : 1800,
    );
  }
}
).hasMatch(term)) {
      return RegExp(
        r'(?<![A-Za-z0-9_])' + RegExp.escape(term) + r'(?![A-Za-z0-9_])',
        caseSensitive: false,
      ).hasMatch(text);
    }
    return text.contains(term);
  }
}

bool _sameTokenMultiset(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  final counts = <String, int>{};
  for (final token in left) {
    counts[token] = (counts[token] ?? 0) + 1;
  }
  for (final token in right) {
    final remaining = counts[token];
    if (remaining == null) return false;
    if (remaining == 1) {
      counts.remove(token);
    } else {
      counts[token] = remaining - 1;
    }
  }
  return counts.isEmpty;
}

enum AgentMode { fast, assisted, deep }

extension AgentModeLabel on AgentMode {
  String get label => switch (this) {
    AgentMode.fast => '极速',
    AgentMode.assisted => '辅助',
    AgentMode.deep => '深度',
  };
}

class AgentContextWindow {
  const AgentContextWindow({
    this.maxCharacters = 14000,
    this.recentMessageCount = 8,
    this.recentMessageCharacters = 1800,
    this.olderExcerptCharacters = 240,
  });

  final int maxCharacters;
  final int recentMessageCount;
  final int recentMessageCharacters;
  final int olderExcerptCharacters;

  /// Keeps recent turns intact while retaining short, explicitly-labelled
  /// excerpts from older turns. This is deterministic compression, not an
  /// AI-generated summary, so it never invents facts.
  List<String> compactHistory(List<String> messages) {
    if (messages.isEmpty) return const [];
    final recentStart = (messages.length - recentMessageCount).clamp(0, messages.length);
    final older = messages.take(recentStart).toList();
    final recent = messages.skip(recentStart).toList();
    final result = <String>[];
    if (older.isNotEmpty) {
      final excerpts = <String>[];
      var remaining = (maxCharacters * 0.2).floor();
      for (final message in older.reversed) {
        if (remaining <= 0) break;
        final normalized = message.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (normalized.isEmpty) continue;
        final excerpt = normalized.length > olderExcerptCharacters
            ? '${normalized.substring(0, olderExcerptCharacters)}…'
            : normalized;
        final line = '历史摘录：$excerpt';
        if (line.length > remaining) continue;
        excerpts.insert(0, line);
        remaining -= line.length;
      }
      if (excerpts.isNotEmpty) result.add(excerpts.join('\n'));
    }
    var recentBudget = maxCharacters -
        result.fold<int>(0, (sum, item) => sum + item.length) -
        (result.isEmpty ? 0 : 1);
    final retainedRecent = <String>[];
    for (final message in recent.reversed) {
      final separatorCost = retainedRecent.isEmpty ? 0 : 1;
      if (recentBudget <= separatorCost) break;
      final clipped = message.length > recentMessageCharacters
          ? '${message.substring(0, recentMessageCharacters)}…'
          : message;
      final available = recentBudget - separatorCost;
      final line = clipped.length > available
          ? '${clipped.substring(clipped.length - available)}'
          : clipped;
      retainedRecent.insert(0, line);
      recentBudget -= line.length + separatorCost;
    }
    result.addAll(retainedRecent);
    return result;
  }

  int estimateTokens(String text) => (text.length / 4).ceil();
}

class AgentProjectContext {
  const AgentProjectContext({
    this.projectName,
    this.engineName,
    this.entries = const [],
    this.glossary = const [],
  });

  final String? projectName;
  final String? engineName;
  final List<TranslationEntry> entries;
  final List<GlossaryTerm> glossary;

  String get summary {
    final translated = entries.where((e) => e.target?.trim().isNotEmpty == true).length;
    final pending = entries.length - translated;
    final files = entries.map((e) => e.file).where((e) => e.isNotEmpty).toSet().length;
    return [
      '项目：${projectName ?? '尚未导入'}',
      '引擎：${engineName ?? '未知'}',
      '文本条目：${entries.length}',
      '已有译文：$translated',
      '待翻译：$pending',
      '涉及文件：$files',
      '术语数量：${glossary.where((t) => t.enabled).length}',
    ].join('\n');
  }

  Future<List<AgentQualityFinding>> qualityCandidates({int limit = 20, int scanLimit = 5000}) async {
    final findings = <AgentQualityFinding>[];
    final tokenPattern = RegExp(r'\{[^{}]+\}|%[A-Za-z0-9_]+%|<[^>]+>|\\[A-Za-z_]+');
    final numberPattern = RegExp(r'\d+(?:[.,]\d+)?');
    var scanned = 0;
    for (final entry in entries) {
      final target = entry.target?.trim();
      // Manual edits are user-locked; automated QA must never propose overwriting them.
      if (entry.status == EntryStatus.edited) continue;
      if (target == null || target.isEmpty) continue;
      if (scanned >= scanLimit) break;
      scanned++;
      if (scanned % 250 == 0) await Future<void>.delayed(Duration.zero);
      final reasons = <String>[];
      final sourceTokens = tokenPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final targetTokens = tokenPattern.allMatches(target).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceTokens, targetTokens)) {
        reasons.add('疑似控制符/占位符缺失或变化');
      }
      final sourceNumbers = numberPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final targetNumbers = numberPattern.allMatches(target).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceNumbers, targetNumbers)) {
        reasons.add('数字或数值格式不一致');
      }
      if (entry.source.trim() == target) reasons.add('译文与原文完全相同');
      if (target.length < 2 && entry.source.trim().length >= 5) {
        reasons.add('译文异常短，可能存在漏译');
      }
      for (final term in glossary.where(AgentGlossaryRules.isEnforced)) {
        if (AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(target, term.target)) {
          reasons.add('术语「${term.source}」未使用规定译名「${term.target}」');
          break;
        }
      }
      if (reasons.isNotEmpty) {
        findings.add(AgentQualityFinding(entry: entry, reasons: reasons));
        if (findings.length >= limit) break;
      }
    }
    return findings;
  }

  String glossaryAudit() {
    final enabled = glossary.where(AgentGlossaryRules.isEnforced).toList();
    final findings = <String>[];
    for (final entry in entries) {
      final target = entry.target;
      if (target == null || target.isEmpty) continue;
      for (final term in enabled) {
        if (AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(target, term.target)) {
          findings.add('文件：${entry.file}；原文术语「${term.source}」应译为「${term.target}」，当前译文未包含该译法。');
          if (findings.length >= 80) break;
        }
      }
      if (findings.length >= 80) break;
    }
    if (findings.isEmpty) return '本地术语检查未发现明显不一致。注意：这不等于完整语言质量校对。';
    return '发现 ${findings.length} 条疑似术语不一致（最多展示 80 条）：\n${findings.join('\n')}';
  }
}

class AgentQualityFinding {
  const AgentQualityFinding({required this.entry, required this.reasons});
  final TranslationEntry entry;
  final List<String> reasons;
}

class AgentQualityAssessment {
  const AgentQualityAssessment({
    required this.entry,
    required this.score,
    required this.semanticScore,
    required this.naturalnessScore,
    required this.contextScore,
    required this.terminologyScore,
    required this.expressionScore,
    this.summary = '',
  });
  final TranslationEntry entry;
  final int score;
  final int semanticScore;
  final int naturalnessScore;
  final int contextScore;
  final int terminologyScore;
  final int expressionScore;
  final String summary;
}

class AgentProofreadSuggestion {
  const AgentProofreadSuggestion({
    required this.entry,
    required this.suggestedTranslation,
    required this.issue,
    required this.explanation,
    this.severity = '一般',
    this.score = 0,
    this.category = '表达质量',
    this.semanticScore = 0,
    this.naturalnessScore = 0,
    this.contextScore = 0,
    this.terminologyScore = 0,
    this.expressionScore = 0,
  });
  final TranslationEntry entry;
  final String suggestedTranslation;
  final String issue;
  final String explanation;
  final String severity;
  final int score;
  final String category;
  final int semanticScore;
  final int naturalnessScore;
  final int contextScore;
  final int terminologyScore;
  final int expressionScore;

  int get calculatedScore => semanticScore + naturalnessScore + contextScore + terminologyScore + expressionScore;
}

class AgentRunControl {
  final CancelToken cancelToken = CancelToken();
  bool get isCancelled => cancelToken.isCancelled;
  void cancel() {
    if (!cancelToken.isCancelled) cancelToken.cancel('Agent task cancelled by user');
  }
}

class AgentToolLoopResult {
  const AgentToolLoopResult({required this.text, required this.steps, required this.toolCalls});
  final String text;
  final int steps;
  final int toolCalls;
}

typedef AgentToolExecutor = Future<Map<String, dynamic>> Function(
  String name,
  Map<String, dynamic> arguments,
);

typedef AgentToolProgress = void Function(String toolName, int step);
typedef AgentToolResultProgress = void Function(
  String toolName,
  int step,
  Map<String, dynamic>? result,
  Object? error,
);
typedef AgentToolCheckpoint = Future<void> Function(int step, List<Map<String, dynamic>> transcript);

class AgentToolLoop {
  AgentToolLoop(this.client, {
    this.maxSteps = 10,
    this.maxInvalidArgumentRetries = 3,
  });

  final LlmClient client;
  final int maxSteps;
  final int maxInvalidArgumentRetries;
  final AgentToolArgumentValidator _validator = const AgentToolArgumentValidator();

  Future<AgentToolLoopResult> run({
    required List<Map<String, dynamic>> messages,
    required AgentToolExecutor executeTool,
    required AgentRunControl control,
    AgentToolProgress? onProgress,
    AgentToolResultProgress? onToolResult,
    AgentToolCheckpoint? onCheckpoint,
    int startStep = 1,
  }) async {
    final transcript = messages.map((item) => Map<String,dynamic>.from(item)).toList();
    var totalCalls = 0;
    var invalidRetries = 0;
    for (var step = startStep.clamp(1, maxSteps + 1).toInt(); step <= maxSteps; step++) {
      if (control.isCancelled) throw StateError('Agent 任务已由用户中断。');
      final response = await client.completeWithTools(
        messages: transcript,
        tools: AgentToolProtocol.openAiTools,
        cancelToken: control.cancelToken,
      );
      transcript.add({'role':'assistant', ...response.rawMessage});
      if (!response.hasToolCalls) {
        await onCheckpoint?.call(step, transcript);
        return AgentToolLoopResult(text:response.content ?? '',steps:step,toolCalls:totalCalls);
      }
      for (final call in response.toolCalls) {
        if (control.isCancelled) throw StateError('Agent 任务已由用户中断。');
        onProgress?.call(call.name,step);
        totalCalls++;
        final definition=AgentToolProtocol.byName[call.name];
        if(definition==null) {
          final error = '未知工具：${call.name}。可用工具：${AgentToolProtocol.byName.keys.join(', ')}';
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':error})});
          onToolResult?.call(call.name, step, null, StateError(error));
          continue;
        }
        Map<String,dynamic> args;
        try {
          args=_validator.decodeAndValidate(definition,call.arguments);
        } catch(error) {
          invalidRetries++;
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':'工具参数校验失败：$error。请根据工具 schema 修正参数后重新调用。'})});
          if(invalidRetries>=maxInvalidArgumentRetries) {
            return AgentToolLoopResult(text:'工具参数连续校验失败，已达到 $maxInvalidArgumentRetries 次重试上限。最后错误：$error',steps:step,toolCalls:totalCalls);
          }
          continue;
        }
        try {
          final result=await executeTool(call.name,args);
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':true,'result':result})});
          onToolResult?.call(call.name, step, result, null);
        } catch(error) {
          transcript.add({'role':'tool','tool_call_id':call.id,'content':jsonEncode({'ok':false,'error':error.toString()})});
          onToolResult?.call(call.name, step, null, error);
        }
      }
      await onCheckpoint?.call(step, transcript);
    }
    return AgentToolLoopResult(text:'Agent 已达到最大循环步数 $maxSteps，为避免无限调用已停止。',steps:maxSteps,toolCalls:totalCalls);
  }
}

class GameTranslationAgent {
  GameTranslationAgent(this.client);

  final LlmClient client;

  static const systemPrompt = '''
你是 GameTranslator-AI 内置的游戏本地化 Agent。
你的工作是分析项目、协助翻译、检查术语一致性、解释错误并提出可执行修复步骤。
必须遵守：
1. 以用户提供的项目上下文和术语表为依据，不编造文件内容、引擎能力或执行结果。
2. 保留游戏变量、控制符、标签、占位符、换行和格式标记；发现风险时明确指出。
3. 成人向游戏文本按原文语义处理，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确。
4. 不声称已经修改文件、启动任务或写回游戏；当前阶段只提供分析和建议。
5. 不要求用户把 API Key、密码或其他凭据发给你。
6. 信息不足时明确说明缺少什么，不猜测。
''';

  Future<List<AgentProofreadSuggestion>> proofread({
    required List<AgentQualityFinding> findings,
    required AgentMode mode,
    bool allowStylePolish = true,
    List<GlossaryTerm> glossary = const [],
    List<TranslationEntry> contextEntries = const [],
    List<AgentQualityAssessment>? assessments,
  }) async {
    if (findings.isEmpty) return const [];
    final allowed = {for (final finding in findings) finding.entry.id: finding.entry};
    final positions = <String, int>{};
    for (var i = 0; i < contextEntries.length; i++) {
      positions[contextEntries[i].id] = i;
    }
    final payload = findings.take(20).map((finding) {
      final entry = finding.entry;
      final position = positions[entry.id];
      final nearby = <Map<String, String?>>[];
      if (position != null) {
        for (var offset = -2; offset <= 2; offset++) {
          if (offset == 0) continue;
          final index = position + offset;
          if (index < 0 || index >= contextEntries.length) continue;
          final neighbor = contextEntries[index];
          if (neighbor.file != entry.file) continue;
          nearby.add({
            'relation': offset < 0 ? '前文' : '后文',
            'speaker': neighbor.speaker,
            'source': neighbor.source,
            'translation': neighbor.target,
            'isManualEdit': neighbor.status == EntryStatus.edited ? 'true' : 'false',
          });
        }
      }
      return {
        'id': entry.id,
        'file': entry.file,
        'locator': entry.locator,
        'speaker': entry.speaker,
        'context': entry.context,
        'source': entry.source,
        'currentTranslation': entry.target,
        'localRisks': finding.reasons,
        'nearbyDialogue': nearby,
      };
    }).toList();
    final response = await client.complete(
      systemPrompt: '''
你是资深游戏本地化主编与严谨的译文质量审校员。逐条对照原文、当前译文、说话人、场景上下文和本批次信息；只评估提供的内容，不得虚构剧情、人物关系或设定。前后文仅用于理解衔接，不得修改前后文；人工编辑的相邻译文只能作为参考，不能据此推断必须统一措辞。
按以下维度检查：
1. 语义准确：信息、逻辑、否定、条件、时态、语气强度、人物关系是否忠实；有无错译、漏译、增译。
2. 中文自然度：语序、搭配、翻译腔、口语/书面语是否符合文本场景。
3. 上下文与角色：称谓、人物口吻、前后衔接是否一致；不因单句偏好而强行统一所有角色。
4. 术语与格式：术语表、专名、数字、占位符、变量、控制标签、转义符和换行是否安全。
5. 表达与情绪：对白节奏、情绪和场景是否合适，但不得擅自增加原文没有的信息。
风格润色权限：${allowStylePolish ? '允许在完全忠实原意、人物设定和语气的前提下进行必要润色；正确且自然的译文不要为了换一种说法而修改。' : '关闭。只修复明确错误、歧义或明显生硬表达；禁止纯风格改写。'}
修改原则：宁可不改，也不要过度改写；不要把所有对白都改成同一种口吻；成人向文本按原文准确处理，不净化、不扩写；同意、拒绝、非自愿等关键语义必须准确。
严重问题优先：错译/漏译/语义反转/变量或标签损坏为严重；术语、角色关系明显错误为重要；不自然表达为一般；纯偏好性建议为可选。纯可选且原译文已经自然准确时不要返回建议。
分项评分必须分别返回：semanticScore 0-30、naturalnessScore 0-25、contextScore 0-20、terminologyScore 0-15、expressionScore 0-10；score 必须等于五项之和。评分只描述当前译文质量，不得为了低分而强行修改。每条输入都必须在 assessments 中返回评分，即使完全正确、无需修改也不能漏掉。suggestions 只放确实需要修正的条目，assessment 的 id 必须来自输入。只返回合法 JSON，不要 Markdown。
格式：{"assessments":[{"id":"原条目ID","scores":{"semantic":30,"naturalness":25,"context":20,"terminology":15,"expression":10},"summary":"简短质量评价"}],"suggestions":[{"id":"原条目ID","category":"语义/自然度/角色上下文/术语格式/表达情绪","severity":"严重/重要/一般/可选","score":0,"scores":{"semantic":0,"naturalness":0,"context":0,"terminology":0,"expression":0},"issue":"具体问题","explanation":"简短说明修改理由","suggestedTranslation":"建议译文"}]}
没有修改建议时返回 {"suggestions":[]}，但 assessments 仍必须包含全部输入条目。
''',
      userPrompt: '请逐条审校以下最多 20 条游戏文本。优先保证忠实原意，再判断是否需要润色。评分仅供参考，不得为了提高分数而强行改写。每条只返回一个最有价值的修订版本，并严格保留占位符、变量、标签、数字及其出现次数：\n${jsonEncode(payload)}',
      temperature: 0.1,
      maxTokens: mode == AgentMode.deep ? 3000 : 1800,
    );
    var normalized = response.trim();
    if (normalized.startsWith('```')) {
      final firstLineBreak = normalized.indexOf('\n');
      if (firstLineBreak >= 0) normalized = normalized.substring(firstLineBreak + 1);
      if (normalized.trimRight().endsWith('```')) {
        normalized = normalized.trimRight().substring(0, normalized.trimRight().length - 3);
      }
    }
    final decoded = jsonDecode(normalized);
    final rawSuggestions = decoded is Map ? decoded['suggestions'] : decoded;
    if (rawSuggestions is! List) {
      throw const FormatException('校对模型返回格式错误：缺少 suggestions 数组');
    }
    final rawAssessments = decoded is Map ? decoded['assessments'] : null;
    if (rawAssessments is List && assessments != null) {
      final seenAssessments = <String>{};
      for (final raw in rawAssessments) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        final entry = allowed[id];
        if (entry == null || !seenAssessments.add(id)) continue;
        final scoreMap = raw['scores'] is Map
            ? Map<String, dynamic>.from(raw['scores'] as Map)
            : <String, dynamic>{};
        int scorePart(String key, int max) =>
            ((scoreMap[key] as num?)?.toInt() ?? 0).clamp(0, max);
        final semantic = scorePart('semantic', 30);
        final naturalness = scorePart('naturalness', 25);
        final context = scorePart('context', 20);
        final terminology = scorePart('terminology', 15);
        final expression = scorePart('expression', 10);
        assessments.add(AgentQualityAssessment(
          entry: entry,
          score: semantic + naturalness + context + terminology + expression,
          semanticScore: semantic,
          naturalnessScore: naturalness,
          contextScore: context,
          terminologyScore: terminology,
          expressionScore: expression,
          summary: raw['summary']?.toString() ?? '',
        ));
      }
    }
    if (assessments != null) {
      final receivedIds = assessments.map((item) => item.entry.id).toSet();
      final missingIds = allowed.keys.where((id) => !receivedIds.contains(id)).toList();
      if (missingIds.isNotEmpty) {
        throw FormatException('质量评分不完整：本批 ${allowed.length} 条，缺少 ${missingIds.length} 条评分。');
      }
    }
    final tokenPattern = RegExp(r'\{[^{}]+\}|%[A-Za-z0-9_]+%|<[^>]+>|\\[A-Za-z_]+');
    final numberPattern = RegExp(r'\d+(?:[.,]\d+)?');
    final results = <AgentProofreadSuggestion>[];
    final seen = <String>{};
    for (final item in rawSuggestions) {
      if (item is! Map) continue;
      final id = item['id']?.toString() ?? '';
      final entry = allowed[id];
      if (entry == null || !seen.add(id)) continue;
      final suggested = item['suggestedTranslation']?.toString().trim() ?? '';
      if (suggested.isEmpty || suggested == entry.target?.trim()) continue;
      final sourceTokens = tokenPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final suggestedTokens = tokenPattern.allMatches(suggested).map((m) => m.group(0)!).toList();
      final sourceNumbers = numberPattern.allMatches(entry.source).map((m) => m.group(0)!).toList();
      final suggestedNumbers = numberPattern.allMatches(suggested).map((m) => m.group(0)!).toList();
      if (!_sameTokenMultiset(sourceTokens, suggestedTokens) ||
          !_sameTokenMultiset(sourceNumbers, suggestedNumbers)) {
        continue;
      }
      final violatesGlossary = glossary.any((term) =>
          AgentGlossaryRules.isEnforced(term) && AgentGlossaryRules.contains(entry.source, term.source) && !AgentGlossaryRules.contains(suggested, term.target));
      if (violatesGlossary) continue;
      final scores = item['scores'] is Map ? Map<String, dynamic>.from(item['scores'] as Map) : <String, dynamic>{};
      int boundedScore(String key, int max) => ((scores[key] as num?)?.toInt() ?? 0).clamp(0, max);
      final semanticScore = boundedScore('semantic', 30);
      final naturalnessScore = boundedScore('naturalness', 25);
      final contextScore = boundedScore('context', 20);
      final terminologyScore = boundedScore('terminology', 15);
      final expressionScore = boundedScore('expression', 10);
      results.add(AgentProofreadSuggestion(
        entry: entry,
        suggestedTranslation: suggested,
        issue: item['issue']?.toString() ?? '译文质量',
        explanation: item['explanation']?.toString() ?? '',
        severity: const ['严重', '重要', '一般', '可选'].contains(item['severity']?.toString()) ? item['severity'].toString() : '一般',
        category: item['category']?.toString() ?? '表达质量',
        semanticScore: semanticScore,
        naturalnessScore: naturalnessScore,
        contextScore: contextScore,
        terminologyScore: terminologyScore,
        expressionScore: expressionScore,
        score: semanticScore + naturalnessScore + contextScore + terminologyScore + expressionScore,
      ));
    }
    return results;
  }

  Future<Set<String>> verifyProofreadSuggestions({
    required List<AgentProofreadSuggestion> suggestions,
    List<GlossaryTerm> glossary = const [],
  }) async {
    if (suggestions.isEmpty) return const {};
    final approved = <String>{};
    for (var offset = 0; offset < suggestions.length; offset += 20) {
      final batch = suggestions.skip(offset).take(20).map((item) => {
        'id': item.entry.id,
        'source': item.entry.source,
        'currentTranslation': item.entry.target,
        'proposedTranslation': item.suggestedTranslation,
        'speaker': item.entry.speaker,
        'context': item.entry.context,
        'category': item.category,
        'severity': item.severity,
        'glossary': glossary.where((term) =>
          AgentGlossaryRules.isEnforced(term) && AgentGlossaryRules.contains(item.entry.source, term.source))
          .map((term) => {'source': term.source, 'target': term.target}).toList(),
      }).toList();
      final response = await client.complete(
        systemPrompt: '''
你是独立的游戏本地化终审员。你不是润色员，不要再次改写文本，只判断候选修改是否安全、忠实且确实优于当前译文。
逐条对照原文、当前译文、建议译文及给定上下文：
- 不得改变事实、逻辑、否定、条件、人物关系、同意/拒绝含义或成人内容语义。
- 不得遗漏原文信息或添加原文没有的信息。
- 必须遵守给出的术语；必须保留变量、占位符、标签、数字和格式。
- 只有建议明显改善当前译文且没有引入新问题时才批准。
- 如果原译文正确自然、建议只是个人偏好，必须拒绝。
只返回 JSON：{"approvedIds":["id"],"rejected":[{"id":"id","reason":"简短原因"}]}。不得批准输入之外的 ID。
''',
        userPrompt: '请独立复核以下建议：\n${jsonEncode(batch)}',
        temperature: 0,
        maxTokens: 1600,
      );
      var normalized = response.trim();
      if (normalized.startsWith('```')) {
        final firstLineBreak = normalized.indexOf('\n');
        if (firstLineBreak >= 0) normalized = normalized.substring(firstLineBreak + 1);
        if (normalized.trimRight().endsWith('```')) {
          normalized = normalized.trimRight().substring(0, normalized.trimRight().length - 3);
        }
      }
      final decoded = jsonDecode(normalized);
      if (decoded is! Map || decoded['approvedIds'] is! List) {
        throw const FormatException('二次复核返回格式错误：缺少 approvedIds 数组');
      }
      final allowedIds = batch.map((item) => item['id'] as String).toSet();
      for (final id in (decoded['approvedIds'] as List).whereType<String>()) {
        if (allowedIds.contains(id)) approved.add(id);
      }
    }
    return approved;
  }

  Future<String> respond({
    required String message,
    required AgentProjectContext context,
    required AgentMode mode,
    List<String> conversationHistory = const [],
  }) {
    final modeInstruction = switch (mode) {
      AgentMode.fast => '回答简洁，优先本地规则和直接结论；避免不必要的长篇分析。',
      AgentMode.assisted => '先分析，再给出步骤清晰、可验证的建议。',
      AgentMode.deep => '进行深入分析，列出风险、证据、优先级和验证方法；不要假装执行了工具。',
    };
    final prompt = '''
当前工作模式：${mode.label}
模式要求：$modeInstruction

当前项目上下文：
${context.summary}

用户已翻译文本样例（最多 30 条）：
${context.entries.where((e) => e.target?.isNotEmpty == true).take(30).map((e) => '原文：${e.source}\n译文：${e.target}\n角色：${e.speaker ?? '未知'}\n上下文：${e.context ?? ''}').join('\n---\n')}

当前术语表（最多 150 条）：
${context.glossary.where((t) => t.enabled).take(150).map((t) => '${t.source} = ${t.target}（${t.category}）').join('\n')}

最近对话记录（按时间从旧到新，可能为空）：
${conversationHistory.take(8).join('\n---\n')}

最新用户请求：
$message
''';
    return client.complete(
      systemPrompt: systemPrompt,
      userPrompt: prompt,
      temperature: mode == AgentMode.deep ? 0.15 : 0.25,
      maxTokens: mode == AgentMode.deep ? 2600 : 1800,
    );
  }
}
