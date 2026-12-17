import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import '../features/glossary/glossary_page.dart';
import '../features/projects/projects_page.dart';
import '../features/settings/settings_page.dart';
import '../features/translation/translation_page.dart';
import '../features/files/translated_files_page.dart';
import '../features/agent/agent_page.dart';

class GameTranslatorApp extends StatelessWidget {
  const GameTranslatorApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'GameTranslator AI',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.system,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: const AppShell(),
      );

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF7C6CF2),
      brightness: brightness,
      surface: dark ? const Color(0xFF111318) : const Color(0xFFF8F8FA),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      cardTheme: CardThemeData(
        elevation: 0,
        color: dark ? const Color(0xFF1A1D24) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .5)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF20232B) : const Color(0xFFF0F0F4),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int index = 0;
  final _translationPageKey = GlobalKey<TranslationPageState>();
  final _agentPageKey = GlobalKey<AgentPageState>();
  late final pages = <Widget>[
    const ProjectsPage(),
    TranslationPage(key: _translationPageKey, onRunAgentPipeline: _runAgentPipelineFromTranslation),
    AgentPage(key: _agentPageKey, onStartTranslation: _startTranslationFromAgent, onWriteBackGame: _writeBackGameFromAgent),
    TranslatedFilesPage(onSupplementTranslations: _supplementTranslationsFromFiles),
    const GlossaryPage(),
    const SettingsPage(),
  ];

  Future<void> _runAgentPipelineFromTranslation() async {
    setState(() => index = 2);
    await WidgetsBinding.instance.endOfFrame;
    await _agentPageKey.currentState?.runAutoPipelineFromTranslation();
  }

  Future<void> _supplementTranslationsFromFiles() async {
    setState(() => index = 1);
    await WidgetsBinding.instance.endOfFrame;
    final completed = await _translationPageKey.currentState?.startFromAgent() ?? false;
    if (!completed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('补充翻译未全部完成。已完成批次会保留，请检查 API 限流或网络后再次补充。')),
      );
    }
  }

  Future<void> _startTranslationFromAgent(bool deferWriteBack) async {
    setState(() => index = 1);
    await WidgetsBinding.instance.endOfFrame;
    final completed = await _translationPageKey.currentState?.startFromAgent(deferWriteBack: deferWriteBack) ?? false;
    if (!completed) {
      throw StateError('翻译任务未完整完成（可能遇到 API 限流、额度不足、网络故障或用户取消）。已保存的批次会保留；流水线已停止，不会跳过失败内容进入校对和导出。');
    }
  }
  Future<bool> _writeBackGameFromAgent() async {
    setState(() => index = 1);
    await WidgetsBinding.instance.endOfFrame;
    final completed = await _translationPageKey.currentState?.writeBackFromAgent() ?? false;
    if (mounted) {
      setState(() => index = 2);
      await WidgetsBinding.instance.endOfFrame;
    }
    return completed;
  }

  static const labels = ['项目', '翻译', 'Agent', '已翻译文件', '术语表', '设置'];
  static const icons = [Icons.folder_outlined, Icons.translate, Icons.smart_toy_outlined, Icons.snippet_folder_outlined, Icons.menu_book_outlined, Icons.tune];

  @override
  Widget build(BuildContext context) => WithForegroundTask(
        child: Scaffold(
          body: SafeArea(child: IndexedStack(index: index, children: pages)),
          bottomNavigationBar: NavigationBar(
            selectedIndex: index,
            onDestinationSelected: (value) {
              setState(() => index = value);
              if (value == 2) {
                _agentPageKey.currentState?.refreshModelSettings();
              }
            },
            destinations: List.generate(pages.length, (i) => NavigationDestination(icon: Icon(icons[i]), label: labels[i])),
          ),
        ),
      );
}
