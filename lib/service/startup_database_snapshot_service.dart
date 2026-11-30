import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:zephyr/main.dart' as app;
import 'package:zephyr/object_box/object_box.dart';
import 'package:zephyr/object_box/objectbox.g.dart' show Store;
import 'package:zephyr/src/rust/api/simple.dart';
import 'package:zephyr/util/get_path.dart';
import 'package:zephyr/util/rust_loader.dart';

const _startupDatabaseSnapshotFileName = 'database_snapshot.br';

/// Serialize and publish the startup snapshot in the ObjectBox worker.
Future<void> saveStartupDatabaseSnapshot() async {
  try {
    final snapshotPath = p.join(
      await getFilePath(),
      _startupDatabaseSnapshotFileName,
    );

    await app.objectbox.store.runAsync(
      _saveStartupDatabaseSnapshot,
      snapshotPath,
    );
    app.logger.i('数据库启动快照已更新：$snapshotPath');
  } catch (error, stackTrace) {
    // 快照属于辅助功能，失败时不能影响应用启动。
    app.logger.e('更新数据库启动快照失败', error: error, stackTrace: stackTrace);
  }
}

Future<void> _saveStartupDatabaseSnapshot(
  Store store,
  String snapshotPath,
) async {
  await initRustLib();
  final json = ObjectBox.fromStore(store).collectAllDataJson();
  final compressed = await compressExtreme(data: utf8.encode(json));
  final target = File(snapshotPath);
  final staging = await target.parent.createTemp('.database-snapshot-');
  try {
    final candidate = File(
      p.join(staging.path, _startupDatabaseSnapshotFileName),
    );
    await candidate.writeAsBytes(compressed, flush: true);
    await candidate.rename(snapshotPath);
  } finally {
    await staging.delete(recursive: true);
  }
}
