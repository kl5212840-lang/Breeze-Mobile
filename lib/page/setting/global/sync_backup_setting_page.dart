import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/router/router.gr.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/setting/common/setting_page_route.dart';
import 'package:zephyr/page/setting/common/setting_ui.dart';
import 'package:zephyr/page/setting/data_backup/data_backup_page.dart';
import 'package:zephyr/page/setting/global/sync_setting_page.dart';
import 'package:zephyr/page/video/video_page_route.dart';

const syncBackupSettingRouteName = 'breeze.settings.sync-and-backup';

Future<void> openSyncBackupSettings(BuildContext context) =>
    Navigator.of(context).push<void>(
      videoPageRoute<void>(
        settings: const RouteSettings(name: syncBackupSettingRouteName),
        matchAutoRouteTransition: true,
        builder: (_) => const SyncBackupSettingPage(),
      ),
    );

class SyncBackupSettingPage extends StatelessWidget {
  const SyncBackupSettingPage({super.key});

  @override
  Widget build(BuildContext context) => SettingPageShell(
    grouped: true,
    title: t.settings.syncAndBackup,
    child: SettingListView(
      children: [
        settingCategoryTile(
          icon: Icons.sync_outlined,
          symbol: 'arrow.triangle.2.circlepath',
          title: t.settings.sync,
          subtitle: t.settings.syncAcrossDevices,
          onTap: () => openSettingPage(
            context,
            route: SyncSettingRoute(),
            builder: (_) => const SyncSettingPage(),
          ),
        ),
        settingCategoryTile(
          icon: Icons.import_export_outlined,
          symbol: 'arrow.up.arrow.down',
          title: t.settings.dataBackup,
          subtitle: t.settings.dataBackupSubtitle,
          onTap: () => openSettingPage(
            context,
            route: DataBackupRoute(),
            builder: (_) => const DataBackupPage(),
          ),
        ),
      ],
    ),
  );
}
