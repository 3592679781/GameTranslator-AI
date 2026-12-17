import 'dart:convert';

class AgentToolDefinition {
  const AgentToolDefinition({required this.name, required this.description, required this.parameters, this.requiresConfirmation = false});
  final String name;
  final String description;
  final Map<String, dynamic> parameters;
  final bool requiresConfirmation;
  Map<String, dynamic> toOpenAiTool() => {'type':'function','function':{'name':name,'description':description,'parameters':parameters}};
}

class AgentToolCall {
  const AgentToolCall({required this.id, required this.name, required this.arguments});
  final String id;
  final String name;
  final String arguments;
  factory AgentToolCall.fromJson(Map<String, dynamic> json) {
    final fn = json['function'];
    if (json['type'] != 'function' || fn is! Map) throw const FormatException('工具调用格式必须为 type=function');
    final id = json['id'], name = fn['name'], args = fn['arguments'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty || args is! String) {
      throw const FormatException('工具调用缺少 id、function.name 或 function.arguments');
    }
    return AgentToolCall(id:id,name:name,arguments:args);
  }
  Map<String,dynamic> toJson() => {'id':id,'type':'function','function':{'name':name,'arguments':arguments}};
}

class AgentToolCallResponse {
  const AgentToolCallResponse({required this.content, required this.toolCalls, required this.rawMessage});
  final String? content;
  final List<AgentToolCall> toolCalls;
  final Map<String,dynamic> rawMessage;
  bool get hasToolCalls => toolCalls.isNotEmpty;
  factory AgentToolCallResponse.fromChatCompletion(Map<String,dynamic> data) {
    final choices=data['choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map) throw const FormatException('模型响应缺少 choices[0]');
    final choice=Map<String,dynamic>.from(choices.first as Map);
    final message=choice['message'];
    if (message is! Map) throw const FormatException('模型响应缺少 message');
    final raw=Map<String,dynamic>.from(message);
    final value=raw['content'];
    final content=value is String && value.trim().isNotEmpty ? value.trim() : null;
    final callsValue=raw['tool_calls'];
    final calls=<AgentToolCall>[];
    if (callsValue != null) {
      if (callsValue is! List) throw const FormatException('tool_calls 必须是数组');
      for(final item in callsValue) {
        if(item is! Map) throw const FormatException('tool_calls 每项必须是对象');
        calls.add(AgentToolCall.fromJson(Map<String,dynamic>.from(item)));
      }
    }
    if(content==null && calls.isEmpty) throw const FormatException('模型没有返回文本或工具调用');
    return AgentToolCallResponse(content:content,toolCalls:calls,rawMessage:raw);
  }
}

class AgentToolArgumentValidator {
  const AgentToolArgumentValidator();
  Map<String,dynamic> decodeAndValidate(AgentToolDefinition definition,String rawArguments) {
    final decoded=jsonDecode(rawArguments);
    if(decoded is! Map) throw const FormatException('工具参数必须是 JSON 对象');
    final args=Map<String,dynamic>.from(decoded);
    final schema=definition.parameters;
    final required=schema['required'];
    if(required is List) for(final key in required.whereType<String>()) {
      if(!args.containsKey(key)||args[key]==null) throw FormatException('缺少必填参数：$key');
    }
    final props=schema['properties'];
    if(props is Map) for(final key in args.keys) {
      if(!props.containsKey(key)) throw FormatException('不允许的参数：$key');
      final rule=props[key];
      if(rule is! Map) continue;
      final type=rule['type'], value=args[key];
      final valid=switch(type) {
        'string'=>value is String,'integer'=>value is int,'number'=>value is num,
        'boolean'=>value is bool,'array'=>value is List,'object'=>value is Map,_=>true,
      };
      if(!valid) throw FormatException('参数 $key 类型错误，要求 $type');
      if(value is String) {
        final min=rule['minLength'],max=rule['maxLength'];
        if(min is int && value.length<min) throw FormatException('参数 $key 长度不能少于 $min');
        if(max is int && value.length>max) throw FormatException('参数 $key 长度不能超过 $max');
        final choices=rule['enum'];
        if(choices is List && !choices.contains(value)) throw FormatException('参数 $key 不在允许的选项内');
      }
      if(value is num) {
        final min=rule['minimum'],max=rule['maximum'];
        if(min is num && value<min) throw FormatException('参数 $key 不能小于 $min');
        if(max is num && value>max) throw FormatException('参数 $key 不能大于 $max');
      }
    }
    return args;
  }
}

class AgentToolProtocol {
  static const definitions=<AgentToolDefinition>[
    AgentToolDefinition(name:'read_project_info',description:'读取当前游戏项目名称、引擎、文本数量和翻译进度。',parameters:{'type':'object','properties':{},'required':[],'additionalProperties':false}),
    AgentToolDefinition(name:'read_text_entry',description:'按条目 ID 读取原文、译文、文件位置和上下文。',parameters:{'type':'object','properties':{'entry_id':{'type':'string','minLength':1,'maxLength':160}},'required':['entry_id'],'additionalProperties':false}),
    AgentToolDefinition(name:'search_glossary',description:'按关键词搜索术语表，返回固定译名和分类。',parameters:{'type':'object','properties':{'query':{'type':'string','minLength':1,'maxLength':120},'limit':{'type':'integer','minimum':1,'maximum':30}},'required':['query'],'additionalProperties':false}),
    AgentToolDefinition(name:'compare_translation',description:'比较指定条目的原文与译文并检查占位符和数字。',parameters:{'type':'object','properties':{'entry_id':{'type':'string','minLength':1,'maxLength':160}},'required':['entry_id'],'additionalProperties':false}),
    AgentToolDefinition(name:'save_translation',description:'保存译文到 App 内项目数据库，不写游戏原文件；必须先取得用户确认。',requiresConfirmation:true,parameters:{'type':'object','properties':{'entry_id':{'type':'string','minLength':1,'maxLength':160},'translation':{'type':'string','minLength':1,'maxLength':20000}},'required':['entry_id','translation'],'additionalProperties':false}),
    AgentToolDefinition(name:'supplement_untranslated',description:'补全当前项目所有原文非空且译文为空的条目；已有译文和人工编辑不会被覆盖。执行前必须向用户确认。',requiresConfirmation:true,parameters:{'type':'object','properties':{},'required':[],'additionalProperties':false}),
        AgentToolDefinition(name:'export_file',description:'导出项目译文到独立文件，不覆盖游戏原文件；必须先取得用户确认。',requiresConfirmation:true,parameters:{'type':'object','properties':{'format':{'type':'string','enum':['json']},'file_name':{'type':'string','minLength':1,'maxLength':80}},'required':['format'],'additionalProperties':false}),
  ];
  static final byName={for(final tool in definitions) tool.name:tool};
  static List<Map<String,dynamic>> get openAiTools=>definitions.map((tool)=>tool.toOpenAiTool()).toList();
}
