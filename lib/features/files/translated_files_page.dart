import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TranslatedFilesPage extends StatefulWidget {
  const TranslatedFilesPage({super.key});
  @override
  State<TranslatedFilesPage> createState() => _TranslatedFilesPageState();
}

class _TranslatedFilesPageState extends State<TranslatedFilesPage> {
  static const MethodChannel _channel = MethodChannel('game_translator_ai/files');
  late Future<List<Map<String, dynamic>>> _filesFuture;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _filesFuture = _loadFiles();
  }

  Future<List<Map<String, dynamic>>> _loadFiles() async {
    final rows = await _channel.invokeListMethod<dynamic>('listTranslatedFiles') ?? [];
    return rows.whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<void> _refresh() async {
    if (_refreshing || !mounted) return;
    setState(() {
      _refreshing = true;
      _filesFuture = _loadFiles();
    });
    try {
      await _filesFuture;
    } catch (_) {
      // FutureBuilder displays the error and retry action. Do not let the
      // refresh button leak an unhandled asynchronous exception.
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  String _formatSize(dynamic value) {
    final bytes = (value as num?)?.toInt() ?? 0;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatDate(dynamic value) {
    final seconds = (value as num?)?.toInt() ?? 0;
    if (seconds <= 0) return '时间未知';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
  }

  Future<void> _open(Map<String, dynamic> file) async {
    try {
      await _channel.invokeMethod<bool>('openDownloadFile', {
        'uri': file['uri'],
        'mimeType': file['mimeType'] ?? 'application/octet-stream',
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开文件：$error')));
    }
  }

  Future<void> _openFolder() async {
    try {
      await _channel.invokeMethod<bool>('openDownloadsFolder');
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开 Download/GameTranslator：$error')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('已翻译文件'),
      actions: [
        IconButton(tooltip: '刷新', onPressed: _refreshing ? null : _refresh, icon: _refreshing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh)),
        IconButton(tooltip: '打开下载目录', onPressed: _openFolder, icon: const Icon(Icons.folder_open)),
      ],
    ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: _filesFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.folder_off_outlined, size: 42),
              const SizedBox(height: 12),
              Text('读取 Download 文件失败：${snapshot.error}', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _refresh, child: const Text('重试')),
            ]),
          ));
        }
        final files = snapshot.data ?? [];
        if (files.isEmpty) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.folder_open_outlined, size: 52),
              const SizedBox(height: 14),
              const Text('还没有找到已导出的翻译文件', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text('完成一次翻译后，结果会自动保存到 Download/GameTranslator。', textAlign: TextAlign.center),
              const SizedBox(height: 14),
              OutlinedButton.icon(onPressed: _openFolder, icon: const Icon(Icons.open_in_new), label: const Text('打开 Download 文件夹')),
            ]),
          ));
        }
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            itemCount: files.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final file = files[index];
              final name = file['name']?.toString() ?? '未命名文件';
              final path = file['relativePath']?.toString() ?? 'Download/GameTranslator/';
              final isJson = name.toLowerCase().endsWith('.json');
              return Card(child: ListTile(
                leading: CircleAvatar(child: Icon(isJson ? Icons.data_object : Icons.description_outlined)),
                title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${path.replaceFirst('Download/', '')}\n${_formatDate(file['dateModified'])} · ${_formatSize(file['size'])}', maxLines: 2, overflow: TextOverflow.ellipsis),
                isThreeLine: true,
                trailing: const Icon(Icons.open_in_new),
                onTap: () => _open(file),
              ));
            },
          ),
        );
      },
    ),
  );
}
