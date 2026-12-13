import 'package:flutter/material.dart';

class GlossaryPage extends StatelessWidget {
  const GlossaryPage({super.key});
  @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('术语表', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
    const SizedBox(height: 6), const Text('统一管理角色名、技能名、专有名词和固定译法。'),
    const SizedBox(height: 22),
    Card(child: ListTile(leading: const Icon(Icons.library_add_outlined), title: const Text('还没有术语'), subtitle: const Text('后续支持手动维护、CSV / JSON 导入导出和 AI 提取。'), trailing: Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurfaceVariant))),
  ]));
}
