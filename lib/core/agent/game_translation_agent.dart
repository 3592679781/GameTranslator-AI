import '../../core/models/entry.dart';
import '../../core/storage/glossary_repository.dart';
import '../translation/llm_client.dart';

enum AgentMode { fast, assisted, deep }

extension AgentModeLabel on AgentMode {
  String get label => switch (this) {
    AgentMode.fast => '极速',
    AgentMode.assisted => '辅助',
    AgentMode.deep => '深度',
  };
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

  String glossaryAudit() {
    final enabled = glossary.where((t) => t.enabled && !t.protect).toList();
    final findings = <String>[];
    for (final entry in entries) {
      final target = entry.target;
      if (target == null || target.isEmpty) continue;
      for (final term in enabled) {
        if (entry.source.contains(term.source) && !target.contains(term.target)) {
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
