import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/saf_game_project_service.dart';

final safGameProjectServiceProvider = Provider<SafGameProjectService>((ref) => SafGameProjectService());
