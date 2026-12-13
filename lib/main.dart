import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'core/background/foreground_translation_service.dart';
import 'app/game_translator_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  ForegroundTranslationService.initialize();
  runApp(const ProviderScope(child: GameTranslatorApp()));
}
