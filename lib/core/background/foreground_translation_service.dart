import 'dart:async';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Keeps the Android process in foreground while the UI isolate translates.
/// Translation progress and completed batches are persisted in SQLite.
class ForegroundTranslationService {
  ForegroundTranslationService._();

  static void initialize() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'game_translator_translation',
        channelName: 'Game translation',
        channelDescription: 'Shows progress while a game is being translated.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(15000),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  static Future<void> start() async {
    final permission = await FlutterForegroundTask.checkNotificationPermission();
    if (permission != NotificationPermission.granted) {
      final requested = await FlutterForegroundTask.requestNotificationPermission();
      if (requested != NotificationPermission.granted) {
        throw StateError('未获得通知权限，无法安全启动后台翻译服务');
      }
    }

    final result = await FlutterForegroundTask.startService(
      serviceId: 260,
      serviceTypes: [ForegroundServiceTypes.dataSync],
      notificationTitle: 'GameTranslator AI 正在翻译',
      notificationText: '翻译任务运行中，已完成批次会自动保存',
      notificationInitialRoute: '/',
      callback: startCallback,
    );
    if (result is ServiceRequestFailure) {
      throw StateError('后台服务启动失败：${result.error}');
    }
  }

  static Future<void> updateProgress(int completed, int total) async {
    await updateStatus('GameTranslator AI 正在翻译', '翻译进度：$completed / $total 条');
  }

  static Future<void> updateStatus(String title, String text) async {
    if (!await FlutterForegroundTask.isRunningService) return;
    final result = await FlutterForegroundTask.updateService(
      notificationTitle: title,
      notificationText: text,
    );
    if (result is ServiceRequestFailure) {
      throw StateError('后台通知更新失败：${result.error}');
    }
  }

  /// Opens Android's battery-optimization settings only after an explicit tap.
  /// The app never silently requests an exemption or changes system settings.
  static Future<bool> isBatteryOptimizationIgnored() async =>
      FlutterForegroundTask.isIgnoringBatteryOptimizations;

  static Future<bool> openBatteryOptimizationSettings() async =>
      FlutterForegroundTask.openIgnoreBatteryOptimizationSettings();

  static Future<void> stop() async {
    if (!await FlutterForegroundTask.isRunningService) return;
    final result = await FlutterForegroundTask.stopService();
    if (result is ServiceRequestFailure) {
      throw StateError('后台服务停止失败：${result.error}');
    }
  }
}

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(_TranslationForegroundTaskHandler());
}

class _TranslationForegroundTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await FlutterForegroundTask.updateService(
      notificationText: '翻译任务已启动，完成的批次会持续保存',
    );
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(FlutterForegroundTask.updateService(
      notificationText: '后台翻译服务运行中',
    ));
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onReceiveData(Object data) {}
}
