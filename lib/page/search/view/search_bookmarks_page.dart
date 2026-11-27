import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/search/method/search_bookmarks.dart';
import 'package:zephyr/page/search_result/bloc/search_bloc.dart';
import 'package:zephyr/page/search_result/view/search_result_page.dart';
import 'package:zephyr/page/setting/common/setting_ui.dart';
import 'package:zephyr/plugin/plugin_registry_service.dart';
import 'package:zephyr/widgets/short_alert.dart';
import 'package:zephyr/widgets/toast.dart';

class SearchBookmarksPage extends StatefulWidget {
  const SearchBookmarksPage({super.key});

  @override
  State<SearchBookmarksPage> createState() => _SearchBookmarksPageState();
}

class _SearchBookmarksPageState extends State<SearchBookmarksPage> {
  late Future<List<ComicSearchBookmark>> _bookmarks =
      ComicSearchBookmarks.load();

  Future<void> _open(ComicSearchBookmark bookmark) async {
    final source = PluginRegistryService.I.getByUuid(bookmark.query.from);
    if (source == null || source.isDeleted || !source.isEnabled) {
      showInfoToast(t.searchBookmark.sourceUnavailable, context: context);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'breeze.search-bookmark.results'),
        builder: (context) => SearchResultPage(
          searchEvent: SearchEvent(
            searchStates: bookmark.query,
            page: bookmark.page,
          ),
          bookmark: bookmark,
        ).wrappedRoute(context),
      ),
    );
    if (mounted) setState(() => _bookmarks = ComicSearchBookmarks.load());
  }

  Future<void> _remove(ComicSearchBookmark bookmark) async {
    final confirmed = await confirmShortAlert(
      context: context,
      title: Text(t.searchBookmark.deleteTitle),
      content: Text(bookmark.title),
      confirmLabel: t.common.delete,
      destructive: true,
      adaptiveRoute: true,
    );
    if (confirmed != true || !mounted) return;
    final removed = await ComicSearchBookmarks.remove(bookmark.key);
    if (!mounted) return;
    if (!removed) {
      showErrorToast(t.error.saveFailed, context: context);
      return;
    }
    setState(() => _bookmarks = ComicSearchBookmarks.load());
  }

  @override
  Widget build(BuildContext context) => SettingPageShell(
    title: t.searchBookmark.title,
    child: FutureBuilder<List<ComicSearchBookmark>>(
      future: _bookmarks,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: () =>
                  setState(() => _bookmarks = ComicSearchBookmarks.load()),
              child: Text(t.common.retry),
            ),
          );
        }
        final rows = snapshot.data;
        if (rows == null)
          return const Center(child: CircularProgressIndicator());
        if (rows.isEmpty) return Center(child: Text(t.searchBookmark.empty));
        return ListView.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) {
            final bookmark = rows[index];
            final source = PluginRegistryService.I
                .getCachedPluginInfo(bookmark.query.from)?['name']
                ?.toString();
            return ListTile(
              leading: const Icon(Icons.bookmark_outline),
              title: Text(bookmark.title),
              subtitle: Text(
                [
                  if (source?.isNotEmpty == true) source!,
                  bookmark.query.searchKeyword,
                  t.searchResult.pageOnly(page: bookmark.page),
                ].where((value) => value.isNotEmpty).join(' · '),
              ),
              trailing: IconButton(
                tooltip: t.common.delete,
                onPressed: () => _remove(bookmark),
                icon: const Icon(Icons.delete_outline),
              ),
              onTap: () => _open(bookmark),
            );
          },
        );
      },
    ),
  );
}
