import 'dart:io' show File;
import 'dart:typed_data' show Uint8List;

import 'package:PiliPlus/utils/platform_utils.dart' show PlatformUtils;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

enum StorageSaveResult { saved, cancelled }

abstract final class StorageUtils {
  /// Reports completion without showing UI; picker and write errors propagate.
  static Future<StorageSaveResult> saveBytes({
    required String name,
    required Uint8List bytes,
  }) async {
    final path = await FilePicker.saveFile(
      fileName: name,
      bytes: PlatformUtils.isDesktop ? Uint8List(0) : bytes,
    );
    if (path == null) return StorageSaveResult.cancelled;
    if (PlatformUtils.isDesktop) {
      await File(path.toFilePath()).writeAsBytes(bytes);
    }
    return StorageSaveResult.saved;
  }

  static Future<void> saveBytes2File({
    required String name,
    required Uint8List bytes,
  }) async {
    try {
      final result = await saveBytes(name: name, bytes: bytes);
      SmartDialog.showToast(result == StorageSaveResult.saved ? "已保存" : "取消保存");
    } catch (e) {
      SmartDialog.showToast("保存失败: $e");
    }
  }
}
