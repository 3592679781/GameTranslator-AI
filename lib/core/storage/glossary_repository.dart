import 'dart:convert';
import 'package:drift/drift.dart';
import 'app_database.dart';

class GlossaryTerm {
  const GlossaryTerm({required this.id, required this.source, required this.target, this.note, this.category = '自定义'});
  final int id;
  final String source;
  final String target;
  final String? note;
  final String category;
}

class GlossaryRepository {
  GlossaryRepository(this.database);
  final AppDatabase database;
  static const _builtInTerms = <({String source, String target, String category})>[
    (source: "Save", target: "存档", category: "通用游戏"),
    (source: "Load", target: "读取存档", category: "通用游戏"),
    (source: "New Game", target: "开始游戏", category: "通用游戏"),
    (source: "Continue", target: "继续游戏", category: "通用游戏"),
    (source: "Settings", target: "设置", category: "通用游戏"),
    (source: "Inventory", target: "物品栏", category: "通用游戏"),
    (source: "Equipment", target: "装备", category: "通用游戏"),
    (source: "Quest", target: "任务", category: "通用游戏"),
    (source: "Achievement", target: "成就", category: "通用游戏"),
    (source: "Skill Tree", target: "技能树", category: "通用游戏"),
    (source: "Level Up", target: "升级", category: "通用游戏"),
    (source: "Experience Points", target: "经验值", category: "通用游戏"),
    (source: "Hit Points", target: "生命值", category: "通用游戏"),
    (source: "Mana Points", target: "魔法值", category: "通用游戏"),
    (source: "Stamina", target: "耐力", category: "通用游戏"),
    (source: "Cooldown", target: "冷却时间", category: "通用游戏"),
    (source: "Critical Hit", target: "暴击", category: "通用游戏"),
    (source: "Buff", target: "增益效果", category: "通用游戏"),
    (source: "Debuff", target: "减益效果", category: "通用游戏"),
    (source: "Drop Rate", target: "掉落率", category: "通用游戏"),
    (source: "Crafting", target: "制作", category: "通用游戏"),
    (source: "Dialogue", target: "对话", category: "视觉小说"),
    (source: "Choice", target: "选项分支", category: "视觉小说"),
    (source: "Affection", target: "好感度", category: "视觉小说"),
    (source: "Affection Level", target: "好感等级", category: "视觉小说"),
    (source: "Route", target: "角色路线", category: "视觉小说"),
    (source: "Bad Ending", target: "坏结局", category: "视觉小说"),
    (source: "Good Ending", target: "好结局", category: "视觉小说"),
    (source: "True Ending", target: "真结局", category: "视觉小说"),
    (source: "CG Gallery", target: "CG鉴赏", category: "视觉小说"),
    (source: "Event", target: "事件", category: "RPG Maker"),
    (source: "Common Event", target: "公共事件", category: "RPG Maker"),
    (source: "Switch", target: "开关", category: "RPG Maker"),
    (source: "Variable", target: "变量", category: "RPG Maker"),
    (source: "Self Switch", target: "独立开关", category: "RPG Maker"),
    (source: "Map", target: "地图", category: "RPG Maker"),
    (source: "Event Command", target: "事件指令", category: "RPG Maker"),
    (source: "Plugin", target: "插件", category: "RPG Maker"),
    (source: "Placeholder", target: "占位符", category: "引擎技术"),
    (source: "Fallback Font", target: "备用字体", category: "引擎技术"),
    (source: "H-Scene", target: "成人场景", category: "18+成人游戏"),
    (source: "Sex Scene", target: "性爱场景", category: "18+成人游戏"),
    (source: "Nude", target: "裸体", category: "18+成人游戏"),
    (source: "Nudity", target: "裸露", category: "18+成人游戏"),
    (source: "Breasts", target: "乳房", category: "18+成人游戏"),
    (source: "Nipples", target: "乳头", category: "18+成人游戏"),
    (source: "Penis", target: "阴茎", category: "18+成人游戏"),
    (source: "Vagina", target: "阴道", category: "18+成人游戏"),
    (source: "Clitoris", target: "阴蒂", category: "18+成人游戏"),
    (source: "Erection", target: "勃起", category: "18+成人游戏"),
    (source: "Ejaculation", target: "射精", category: "18+成人游戏"),
    (source: "Orgasm", target: "性高潮", category: "18+成人游戏"),
    (source: "Masturbation", target: "自慰", category: "18+成人游戏"),
    (source: "Intercourse", target: "性交", category: "18+成人游戏"),
    (source: "Oral Sex", target: "口交", category: "18+成人游戏"),
    (source: "Anal Sex", target: "肛交", category: "18+成人游戏"),
    (source: "Condom", target: "避孕套", category: "18+成人游戏"),
    (source: "Pregnancy", target: "怀孕", category: "18+成人游戏"),
    (source: "Impregnation", target: "受孕", category: "18+成人游戏"),
    (source: "Virginity", target: "处女/童贞", category: "18+成人游戏"),
    (source: "Foreplay", target: "前戏", category: "18+成人游戏"),
    (source: "Lubricant", target: "润滑剂", category: "18+成人游戏"),
    (source: "Bondage", target: "束缚", category: "18+成人游戏"),
    (source: "Restraint", target: "拘束", category: "18+成人游戏"),
    (source: "Submission", target: "服从/臣服", category: "18+成人游戏"),
    (source: "Dominance", target: "支配", category: "18+成人游戏"),
    (source: "Consent", target: "知情同意", category: "18+成人游戏"),
    (source: "Non-consensual", target: "非自愿", category: "18+成人游戏"),
    (source: "Rape", target: "强奸", category: "18+成人游戏"),
    (source: "Prostitution", target: "卖淫", category: "18+成人游戏"),
    (source: "Brothel", target: "妓院", category: "18+成人游戏"),
    (source: "Striptease", target: "脱衣舞", category: "18+成人游戏"),
    (source: "Lewd", target: "淫靡/色情", category: "18+成人游戏"),
    (source: "Arousal", target: "性兴奋", category: "18+成人游戏"),
    (source: "Wetness", target: "湿润", category: "18+成人游戏"),
    (source: "Climax", target: "高潮", category: "18+成人游戏"),
    (source: "Cum", target: "精液/射出", category: "18+成人游戏"),
    (source: "Semen", target: "精液", category: "18+成人游戏"),
    (source: "Handjob", target: "手交", category: "18+成人游戏"),
    (source: "Blowjob", target: "口交", category: "18+成人游戏"),
    (source: "セーブ", target: "存档", category: "通用游戏"),
    (source: "ロード", target: "读取存档", category: "通用游戏"),
    (source: "はじめから", target: "重新开始", category: "通用游戏"),
    (source: "つづきから", target: "继续游戏", category: "通用游戏"),
    (source: "設定", target: "设置", category: "通用游戏"),
    (source: "持ち物", target: "物品栏", category: "通用游戏"),
    (source: "装備", target: "装备", category: "通用游戏"),
    (source: "道具", target: "道具", category: "通用游戏"),
    (source: "クエスト", target: "任务", category: "通用游戏"),
    (source: "経験値", target: "经验值", category: "通用游戏"),
    (source: "体力", target: "体力", category: "通用游戏"),
    (source: "魔力", target: "魔力", category: "通用游戏"),
    (source: "好感度", target: "好感度", category: "视觉小说"),
    (source: "親密度", target: "亲密度", category: "视觉小说"),
    (source: "選択肢", target: "选项", category: "视觉小说"),
    (source: "分岐", target: "剧情分支", category: "视觉小说"),
    (source: "回想", target: "回忆/回想", category: "视觉小说"),
    (source: "エンディング", target: "结局", category: "视觉小说"),
    (source: "立ち絵", target: "角色立绘", category: "视觉小说"),
    (source: "一枚絵", target: "事件CG", category: "视觉小说"),
    (source: "イベント", target: "事件", category: "RPG Maker"),
    (source: "コモンイベント", target: "公共事件", category: "RPG Maker"),
    (source: "スイッチ", target: "开关", category: "RPG Maker"),
    (source: "変数", target: "变量", category: "RPG Maker"),
    (source: "セルフスイッチ", target: "独立开关", category: "RPG Maker"),
    (source: "マップ", target: "地图", category: "RPG Maker"),
    (source: "敵キャラ", target: "敌方角色", category: "RPG Maker"),
    (source: "主人公", target: "主人公", category: "RPG Maker"),
    (source: "全裸", target: "全裸", category: "18+成人游戏"),
    (source: "裸", target: "裸体", category: "18+成人游戏"),
    (source: "胸", target: "胸部", category: "18+成人游戏"),
    (source: "乳房", target: "乳房", category: "18+成人游戏"),
    (source: "乳首", target: "乳头", category: "18+成人游戏"),
    (source: "陰茎", target: "阴茎", category: "18+成人游戏"),
    (source: "膣", target: "阴道", category: "18+成人游戏"),
    (source: "陰核", target: "阴蒂", category: "18+成人游戏"),
    (source: "勃起", target: "勃起", category: "18+成人游戏"),
    (source: "射精", target: "射精", category: "18+成人游戏"),
    (source: "絶頂", target: "性高潮", category: "18+成人游戏"),
    (source: "自慰", target: "自慰", category: "18+成人游戏"),
    (source: "性交", target: "性交", category: "18+成人游戏"),
    (source: "妊娠", target: "怀孕", category: "18+成人游戏"),
    (source: "受胎", target: "受孕", category: "18+成人游戏"),
    (source: "処女", target: "处女", category: "18+成人游戏"),
    (source: "前戯", target: "前戏", category: "18+成人游戏"),
    (source: "拘束", target: "拘束", category: "18+成人游戏"),
    (source: "調教", target: "调教", category: "18+成人游戏"),
    (source: "同意", target: "同意", category: "18+成人游戏"),
    (source: "無理やり", target: "强迫/非自愿", category: "18+成人游戏"),
    (source: "娼婦", target: "娼妓", category: "18+成人游戏"),
    (source: "娼館", target: "妓院", category: "18+成人游戏"),
    (source: "淫乱", target: "淫乱", category: "18+成人游戏"),
    (source: "快感", target: "快感", category: "18+成人游戏"),
    (source: "濡れる", target: "湿润", category: "18+成人游戏"),
    (source: "精液", target: "精液", category: "18+成人游戏"),
    (source: "手コキ", target: "手交", category: "18+成人游戏"),
    (source: "フェラ", target: "口交", category: "18+成人游戏"),
  ];

  Future<void> ensureBuiltInTerms() async {
    await database.transaction(() async {
      for (final term in _builtInTerms) {
        final found = await database.customSelect(
          'SELECT id FROM glossary WHERE project_id IS NULL AND source = ? LIMIT 1',
          variables: [Variable.withString(term.source)],
        ).getSingleOrNull();
        if (found == null) {
          await database.customStatement(
            'INSERT INTO glossary(project_id, source, target, note, category) VALUES(NULL, ?, ?, NULL, ?)',
            [term.source, term.target, term.category],
          );
        }
      }
    });
  }

  Future<List<GlossaryTerm>> load() async {
    final rows = await database.customSelect(
      'SELECT id, source, target, note, category FROM glossary ORDER BY category COLLATE NOCASE, source COLLATE NOCASE',
    ).get();
    return rows.map((row) => GlossaryTerm(
      id: row.read<int>('id'),
      source: row.read<String>('source'),
      target: row.read<String>('target'),
      note: row.readNullable<String>('note'),
      category: row.read<String>('category'),
    )).toList();
  }

  Future<void> save({int? id, required String source, required String target, String? note, String category = '自定义'}) async {
    if (id == null) {
      await database.customStatement(
        'INSERT INTO glossary(project_id, source, target, note, category) VALUES(NULL, ?, ?, ?, ?)',
        [source.trim(), target.trim(), note?.trim(), category],
      );
    } else {
      await database.customStatement(
        'UPDATE glossary SET source = ?, target = ?, note = ?, category = ? WHERE id = ?',
        [source.trim(), target.trim(), note?.trim(), category, id],
      );
    }
  }

  Future<void> delete(int id) async {
    await database.customStatement('DELETE FROM glossary WHERE id = ?', [id]);
  }

  Future<String> exportJson() async {
    final terms = await load();
    return const JsonEncoder.withIndent('  ').convert(terms.map((term) => {
      'source': term.source,
      'target': term.target,
      'note': term.note,
      'category': term.category,
    }).toList());
  }

  Future<String> exportCsv() async {
    final terms = await load();
    final rows = <List<String>>[
      ['source', 'target', 'note', 'category'],
      ...terms.map((term) => [term.source, term.target, term.note ?? '', term.category]),
    ];
    return rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
  }

  Future<int> importJson(String content) async {
    final decoded = jsonDecode(content);
    if (decoded is! List) throw const FormatException('JSON 必须是术语数组');
    final terms = <({String source, String target, String? note, String category})>[];
    for (final item in decoded) {
      if (item is! Map) throw const FormatException('JSON 术语项必须是对象');
      final source = item['source']?.toString().trim() ?? '';
      final target = item['target']?.toString().trim() ?? '';
      final note = item['note']?.toString();
      if (source.isEmpty || target.isEmpty) {
        throw const FormatException('每条术语都必须包含 source 和 target');
      }
      terms.add((source: source, target: target, note: note, category: item['category']?.toString() ?? '自定义'));
    }
    return _merge(terms);
  }

  Future<int> importCsv(String content) async {
    final rows = _parseCsv(content);
    if (rows.isEmpty) return 0;
    final header = rows.first.map((value) => value.trim().toLowerCase()).toList();
    final sourceIndex = header.indexOf('source');
    final targetIndex = header.indexOf('target');
    final noteIndex = header.indexOf('note');
    final categoryIndex = header.indexOf('category');
    if (sourceIndex < 0 || targetIndex < 0) {
      throw const FormatException('CSV 第一行必须包含 source,target，可选 note');
    }
    final terms = <({String source, String target, String? note, String category})>[];
    for (final row in rows.skip(1)) {
      if (row.every((value) => value.trim().isEmpty)) continue;
      final source = sourceIndex < row.length ? row[sourceIndex].trim() : '';
      final target = targetIndex < row.length ? row[targetIndex].trim() : '';
      final note = noteIndex >= 0 && noteIndex < row.length ? row[noteIndex] : null;
      final category = categoryIndex >= 0 && categoryIndex < row.length ? row[categoryIndex] : '自定义';
      if (source.isEmpty || target.isEmpty) {
        throw const FormatException('CSV 中存在空原文或空译文');
      }
      terms.add((source: source, target: target, note: note, category: category));
    }
    return _merge(terms);
  }

  Future<int> _merge(List<({String source, String target, String? note, String category})> terms) async {
    var inserted = 0;
    await database.transaction(() async {
      for (final term in terms) {
        final existing = await database.customSelect(
          'SELECT id FROM glossary WHERE source = ? LIMIT 1',
          variables: [Variable.withString(term.source)],
        ).getSingleOrNull();
        if (existing == null) {
          await database.customStatement(
            'INSERT INTO glossary(project_id, source, target, note, category) VALUES(NULL, ?, ?, ?, ?)',
            [term.source, term.target, term.note, term.category],
          );
          inserted++;
        } else {
          await database.customStatement(
            'UPDATE glossary SET target = ?, note = ?, category = ? WHERE id = ?',
            [term.target, term.note, term.category, existing.read<int>('id')],
          );
        }
      }
    });
    return inserted;
  }

  String _csvCell(String value) {
    if (!value.contains(',') && !value.contains('"') && !value.contains('\n') && !value.contains('\r')) {
      return value;
    }
    return '"${value.replaceAll('"', '""')}"';
  }

  List<List<String>> _parseCsv(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < input.length; i++) {
      final char = input[i];
      if (quoted) {
        if (char == '"' && i + 1 < input.length && input[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.isEmpty) {
        quoted = true;
      } else if (char == ',') {
        row.add(cell.toString());
        cell.clear();
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        rows.add(row);
        row = <String>[];
      } else {
        cell.write(char);
      }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows;
  }
}
