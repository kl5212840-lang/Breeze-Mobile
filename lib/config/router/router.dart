import 'package:auto_route/auto_route.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:zephyr/config/router/router.gr.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';

@AutoRouterConfig(replaceInRouteName: 'Screen|Page,Route')
class AppRouter extends RootStackRouter {
  @override
  RouteType get defaultRouteType =>
      const RouteType.material(enablePredictiveBackGesture: false);

  @override
  List<AutoRoute> get routes => [
    AutoRoute(page: AppBootstrapRoute.page, initial: true),
    if (kDebugMode) AutoRoute(page: CoreMLUpscaleDebugRoute.page),
    AutoRoute(page: _coverSource(NavigationBar.page)),
    AutoRoute(page: LoginRoute.page),
    AutoRoute(page: _coverSource(ComicListRoute.page)),
    AutoRoute(page: SourceShellRoute.page),
    AutoRoute(page: SourceSettingsHubRoute.page),
    AutoRoute(page: _coverSource(DiscoverRoute.page)),
    AutoRoute(page: _coverSource(SearchResultRoute.page)),
    AutoRoute(page: _coverSource(SearchAggregateResultRoute.page)),
    AutoRoute(page: ComicInfoRoute.page),
    AutoRoute(page: CommentsRoute.page),
    AutoRoute(page: PluginCommentsScaffoldRoute.page),
    AutoRoute(page: ComicReadRoute.page),
    AutoRoute(page: WebViewRoute.page),
    AutoRoute(page: GlobalSettingRoute.page),
    AutoRoute(page: AppearanceSettingRoute.page),
    AutoRoute(page: SwitchStyleSettingRoute.page),
    AutoRoute(page: ContentNetworkSettingRoute.page),
    AutoRoute(page: SyncSettingRoute.page),
    AutoRoute(page: AppBehaviorSettingRoute.page),
    AutoRoute(page: EInkSettingRoute.page),
    AutoRoute(page: StorageSettingRoute.page),
    AutoRoute(page: DebugSettingRoute.page),
    AutoRoute(page: ThemeColorRoute.page),
    AutoRoute(page: WebDavSyncRoute.page),
    if (kDebugMode) AutoRoute(page: ShowColorRoute.page),
    AutoRoute(page: AboutRoute.page),
    AutoRoute(page: FullRouteImageRoute.page),
    AutoRoute(page: ChangelogRoute.page),
    AutoRoute(page: _coverSource(SearchRoute.page)),
    AutoRoute(page: PluginStoreRoute.page),
    AutoRoute(page: PluginSettingsRoute.page),
    AutoRoute(page: PluginDetailRoute.page),
    AutoRoute(page: _coverSource(PluginFunctionRoute.page)),
    AutoRoute(page: _coverSource(OldHomeRoute.page)),
    AutoRoute(page: _coverSource(OldRankingRoute.page)),
    AutoRoute(page: MoreRoute.page),
    if (kDebugMode) AutoRoute(page: QjsRuntimeDebugRoute.page),
    AutoRoute(page: CacheSettingRoute.page),
    AutoRoute(page: RealSrSettingRoute.page),
    AutoRoute(page: BookshelfSettingRoute.page),
    AutoRoute(page: DataBackupRoute.page),
    AutoRoute(page: _coverSource(ComicFollowRoute.page)),
    AutoRoute(page: _coverSource(DownloadCenterRoute.page)),
  ];

  @override
  List<AutoRouteGuard> get guards => [];
}

PageInfo _coverSource(PageInfo page) => page.copyWith(
  builder: (data) {
    final child = page.builder(data);
    return CoverTransitionSourceHost(
      child: switch (child) {
        AutoRouteWrapper wrapper => WrappedRoute(child: wrapper),
        _ => child,
      },
    );
  },
);

void popToRoot(BuildContext context) {
  context.router.popUntil((route) => route.settings.name == 'NavigationBar');
}
