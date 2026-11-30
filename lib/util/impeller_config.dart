import 'dart:io';

import 'package:flutter/services.dart';
import 'package:zephyr/main.dart';

class ImpellerConfig {
  static const MethodChannel _channel = MethodChannel('impeller_config');

  static Future<bool?> getUseCompatibilityRenderer() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<bool>('getUseCompatibilityRenderer');
    } catch (e) {
      logger.e('读取兼容渲染设置失败: $e');
      return null;
    }
  }

  static Future<bool> setUseCompatibilityRenderer(bool enabled) async {
    if (!Platform.isAndroid) return false;
    try {
      await _channel.invokeMethod<void>('setUseCompatibilityRenderer', {
        'enabled': enabled,
      });
      return true;
    } catch (e) {
      logger.e('保存兼容渲染设置失败: $e');
      return false;
    }
  }
}
