import 'package:flutter/services.dart';

import '../../../core/database/database_helper.dart';
import '../../../models/app_file.dart';
import '../data/file_lock_manager.dart';
import '../domain/trash_exceptions.dart';

class TrashService {
  TrashService(this._helper, this._locks, {MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('stock_flow/trash');

  final DatabaseHelper _helper;
  final FileLockManager _locks;
  final MethodChannel _channel;

  /// Просит macOS положить файл в Корзину. При отказе файл и каталог не меняются.
  Future<void> trash(AppFile file) async {
    final decision = await _locks.canOperateOnFile(file.path);
    if (!decision.allowed) throw FileOperationBlocked(decision.message);
    try {
      await _channel.invokeMethod<void>('trashItem', {'path': file.path});
    } on PlatformException catch (error) {
      throw TrashUnavailableException(
        error.message ?? const TrashUnavailableException().message,
      );
    } on MissingPluginException {
      throw const TrashUnavailableException();
    }
    await _helper.deleteFile(file.id);
  }
}
