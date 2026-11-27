import 'dart:async';
import 'package:zephyr/service/known_comic_metadata.dart';
import 'package:zephyr/util/text/public_search_text.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;

import 'package:bloc/bloc.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:worker_manager/worker_manager.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/widgets/comic_entry/models/models.dart';
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/object_box/object_box.dart';
import 'package:zephyr/service/reader/reader_history_service.dart';
import 'package:zephyr/page/bookshelf/cubit/search_status.dart';
import 'package:zephyr/page/search/method/keyword_search_scope.dart';
import 'package:zephyr/page/bookshelf/models/shelf_page_mode.dart';
import 'package:zephyr/page/bookshelf/models/shelf_facets.dart';
import 'package:zephyr/page/bookshelf/service/shelf_facet_adapters.dart';
import 'package:zephyr/page/bookshelf/service/comic_folder_service.dart';
import 'package:zephyr/page/bookshelf/service/comic_link_service.dart';
import 'package:zephyr/util/rust_loader.dart';
import 'package:zephyr/util/worker_isolate.dart';
import 'package:zephyr/page/bookshelf/bloc/folder_shelf_event.dart';
import 'package:zephyr/page/bookshelf/bloc/folder_shelf_state.dart';
import 'package:zephyr/widgets/comic_simplify_entry/comic_simplify_entry_info.dart';
export 'package:zephyr/page/bookshelf/bloc/folder_shelf_event.dart';
export 'package:zephyr/page/bookshelf/bloc/folder_shelf_state.dart';

/// Test-only worker database root; production keeps the normal app directory.
String? debugShelfDbRootPath;

const comicShelfPageSize = 48;

typedef _ComicShelfRow = ({int id, String key});
typedef _ShelfScope = (
  ShelfPageMode,
  String,
  SearchStatusState?,
  ShelfFacetSelection,
  KeywordSearchScope?,
);

class _ShelfLoad {
  _ShelfLoad(this.scope);
  final Object scope;
  final result = Completer<bool>();
  bool manual = false;
  void finish(bool committed) {
    if (!result.isCompleted) {
      result.complete(committed);
    }
  }
}

class FolderShelfBloc extends Bloc<FolderShelfEvent, FolderShelfState> {
  FolderShelfBloc({
    required ShelfPageMode mode,
    this.loadTask,
    bool active = true,
    KeywordSearchScope keywordScope = KeywordSearchScope.all,
  }) : _keywordScope = keywordScope,
       _active = active,
       super(FolderShelfState(mode: mode)) {
    on<FolderShelfLoadRequested>(_onLoadRequested);
    on<FolderShelfNextPage>(_onNextPage);
    on<FolderShelfSetFacets>((event, emit) {
      _advanceEpoch();
      emit(
        state.copyWith(
          facets: shelfFacetSelectionForScope(
            event.selection,
            currentFolder: state.mode == ShelfPageMode.history
                ? null
                : state.currentPath,
          ),
          selectionMode: false,
          isLoading: true,
          selectedComicKeys: {},
          selectedFolderPaths: {},
        ),
      );
      add(const FolderShelfLoadRequested());
    });
    on<FolderShelfEnterFolder>(_onEnterFolder);
    on<FolderShelfGoBack>(_onGoBack);
    on<FolderShelfGoHome>(_onGoHome);
    on<FolderShelfToggleSort>(_onToggleSort);
    on<FolderShelfCreateFolder>(_onCreateFolder);
    on<FolderShelfDeleteFolder>(_onDeleteFolder);
    on<FolderShelfRenameFolder>(_onRenameFolder);
    on<FolderShelfEnterSelectionMode>(_onEnterSelectionMode);
    on<FolderShelfExitSelectionMode>(_onExitSelectionMode);
    on<FolderShelfToggleFolderSelection>(_onToggleFolderSelection);
    on<FolderShelfToggleComicSelection>(_onToggleComicSelection);
    on<FolderShelfSelectAll>(_onSelectAll);
    on<FolderShelfClearSelection>(
      (event, emit) => emit(
        state.copyWith(
          selectedFolderPaths: const <String>{},
          selectedComicKeys: const <String>{},
          error: null,
        ),
      ),
    );
    on<FolderShelfMoveSelected>(_onMoveSelected);
    on<FolderShelfCopySelected>(_onCopySelected);
    on<FolderShelfDeleteSelected>(_onDeleteSelected);
    final watched = switch (mode) {
      ShelfPageMode.favorite => {UnifiedComicFavorite, ComicLink, ComicFolder},
      ShelfPageMode.history => {UnifiedComicHistory},
      ShelfPageMode.download => {UnifiedComicDownload, ComicLink, ComicFolder},
    };
    _storageWatch = objectbox.store.entityChanges.listen((types) {
      if (!types.any(watched.contains) &&
          !(types.contains(UnifiedComicHistory) &&
              _usesViewTime(_requestedSearch?.sort))) {
        return;
      }
      _storageRevision++;
      _storageDirty = true;
      _scheduleStorageReload();
    });
  }

  late final StreamSubscription<List<Type>> _storageWatch;
  final _quietLoads = HashSet<FolderShelfLoadRequested>.identity();
  bool _storageScheduled = false, _storageDirty = false, _closing = false;
  bool _active;
  int _storageRevision = 0;
  int _loadedStorageRevision = -1;
  List<_ComicShelfRow>? _loadedRows;
  Set<String> _loadedComicKeys = const {};
  final _loadedDepths = <_ShelfScope, int>{};
  Object? _pageRequest;
  int _activationRevision = 0;

  void setStorageActive(bool active) {
    if (_active != active) _activationRevision++;
    _active = active;
    _scheduleStorageReload();
  }

  void _scheduleStorageReload() {
    if (isClosed ||
        _closing ||
        !_active ||
        !_storageDirty ||
        _storageScheduled ||
        _activeLoads.isNotEmpty ||
        _preparedLoads.isNotEmpty) {
      return;
    }
    _storageScheduled = true;
    scheduleMicrotask(() {
      if (isClosed || _closing) return;
      if (!_active) {
        _storageScheduled = false;
        return;
      }
      final event = FolderShelfLoadRequested.new();
      if (!state.isLoading) _quietLoads.add(event);
      add(event);
    });
  }

  ComicFolderType get _folderType => _toFolderType(state.mode);
  int _loadEpoch = 0;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? loadTask;
  final _preparedLoads =
      HashMap<FolderShelfLoadRequested, _ShelfLoad>.identity();
  final _activeLoads = <_ShelfLoad>{};
  // Committed rows keep state.search until the new snapshot is ready.
  SearchStatusState? _requestedSearch;
  KeywordSearchScope _keywordScope;
  _ShelfScope? _loadedScope;

  /// A source chip changes membership inside the current viewport.
  Object? get loadedViewportScope => switch (_loadedScope) {
    (final mode, final path, final search, final facets, final keywordScope) =>
      (mode, path, search?.copyWith(sources: const []), facets, keywordScope),
    null => null,
  };
  int get resultComicKeyCount => _loadedComicKeys.length;

  bool get hasCurrentSnapshot => _loadedScope == _scope;

  _ShelfScope get _scope => (
    state.mode,
    state.currentPath,
    _requestedSearch,
    state.facets,
    _scopeFor(_requestedSearch),
  );

  KeywordSearchScope? _scopeFor(SearchStatusState? search) =>
      search?.keyword.trim().isNotEmpty == true ? _keywordScope : null;

  void setKeywordScope(KeywordSearchScope scope) {
    if (_keywordScope == scope) return;
    _keywordScope = scope;
    if (_scopeFor(_requestedSearch) != null) _advanceEpoch();
  }

  int _advanceEpoch({_ShelfLoad? keep}) {
    for (final load in [..._preparedLoads.values, ..._activeLoads]) {
      if (!identical(load, keep)) load.finish(false);
    }
    _pageRequest = null;
    return ++_loadEpoch;
  }

  /// Completes after this local DB snapshot is committed, not after add().
  /// Concurrent pulls join the same scope; navigation invalidates its waiter.
  Future<bool> refresh() {
    if (isClosed) {
      return Future.value(false);
    }
    for (final load in [..._preparedLoads.values, ..._activeLoads]) {
      if (load.scope == _scope && !load.result.isCompleted) {
        load.manual = true;
        return load.result.future;
      }
    }
    final event = FolderShelfLoadRequested(search: _requestedSearch);
    final load = _ShelfLoad(_scope)..manual = true;
    _preparedLoads[event] = load;
    add(event);
    return load.result.future;
  }

  @override
  Future<void> close() async {
    _closing = true;
    _advanceEpoch();
    await _storageWatch.cancel();
    await super.close();
  }

  static ComicFolderType _toFolderType(ShelfPageMode mode) {
    return switch (mode) {
      ShelfPageMode.favorite => ComicFolderType.favorite,
      ShelfPageMode.history => ComicFolderType.history,
      ShelfPageMode.download => ComicFolderType.download,
    };
  }

  Future<void> _onLoadRequested(
    FolderShelfLoadRequested event,
    Emitter<FolderShelfState> emit,
  ) async {
    _storageScheduled = false;
    final quiet = _quietLoads.remove(event);
    final prepared = _preparedLoads.remove(event);
    if (prepared != null &&
        (prepared.result.isCompleted || prepared.scope != _scope)) {
      prepared.finish(false);
      return;
    }
    final previousSearch = _requestedSearch;
    final search = event.search ?? previousSearch;
    final facets =
        previousSearch != null &&
            search != null &&
            !listEquals(previousSearch.sources, search.sources)
        ? const ShelfFacetSelection()
        : state.facets;
    _requestedSearch = search;
    final currentMode = state.mode;
    final currentPath = state.currentPath;
    final keywordScope = _scopeFor(search);
    final load =
        prepared ??
        _ShelfLoad((currentMode, currentPath, search, facets, keywordScope));
    _activeLoads.add(load);
    final epoch = _advanceEpoch(keep: load);
    if (!quiet || state.isLoadingPage || state.pageFailed) {
      emit(
        state.copyWith(
          isLoading: quiet ? state.isLoading : true,
          isLoadingPage: false,
          pageFailed: false,
          error: quiet ? state.error : null,
          facets: facets,
        ),
      );
    }
    try {
      if (!quiet && !load.manual && loadTask == null) {
        await restoreKnownComicMetadata(kind: currentMode.name);
      }
      if (emit.isDone || epoch != _loadEpoch) return;
      final token = captureWorkerIsolateToken();
      final scope = (currentMode, currentPath, search, facets, keywordScope);
      final payload = {
        'limit': _loadedDepths[scope] ?? comicShelfPageSize,
        'mode': currentMode.name,
        'currentPath': currentPath,
        'dbRootPath': debugShelfDbRootPath,
        'keyword': search?.keyword ?? '',
        'keywordScope': keywordScope?.name,
        'sort': search?.sort ?? 'dd',
        'sources': search?.sources ?? const <String>[],
        'facets': facets,
      };
      final storageRevision = _storageRevision;
      _storageDirty = false;
      final result =
          await (loadTask?.call(payload) ??
              workerManager.execute<Map<String, dynamic>>(
                () => _runFolderShelfLoadTask(payload, token),
              ));
      if (emit.isDone ||
          epoch != _loadEpoch ||
          storageRevision != _storageRevision) {
        return;
      }

      final error = result['error']?.toString() ?? '';
      if (error.isNotEmpty) {
        throw Exception(error);
      }

      final comics = result['comics'] as List<ComicSimplifyEntryInfo>;
      final rows = (result['rows'] as List?)?.cast<_ComicShelfRow>();
      final visibleKeys = rows != null
          ? {for (final row in rows) row.key}
          : {for (final comic in comics) '${comic.from.trim()}:${comic.id}'};
      final folders = result['folders'] as List<ComicFolder>;
      final syncIdMap = _buildSyncIdMap(_folderType);
      final visibleFolderPaths = folders
          .map(
            (folder) =>
                ComicFolderService.folderPath(folder, syncIdMap: syncIdMap),
          )
          .toSet();

      _loadedScope = scope;
      _loadedRows = rows;
      _loadedComicKeys = visibleKeys;
      _loadedStorageRevision = storageRevision;
      emit(
        state.copyWith(
          folders: folders,
          folderCounts:
              (result['folderCounts'] as Map?)
                  ?.cast<String, ComicShelfFolderCount>() ??
              const {},
          comics: comics,
          comicTotal: rows?.length,
          selectedComicKeys: state.selectedComicKeys.intersection(visibleKeys),
          selectedFolderPaths: state.selectedFolderPaths.intersection(
            visibleFolderPaths,
          ),
          comicSearchTexts:
              (result['comicSearchTexts'] as Map?)?.cast<String, String>() ??
              const <String, String>{},
          comicFolderLabels:
              (result['comicFolderLabels'] as Map?)?.cast<String, String>() ??
              const {},
          search: search,
          sortAscending: search?.sort == 'da',
          isLoading: false,
          error: null,
        ),
      );
      load.finish(true);
    } catch (e) {
      if (emit.isDone || epoch != _loadEpoch) return;
      if (!quiet || load.manual) {
        emit(state.copyWith(isLoading: false, error: e.toString()));
      }
    } finally {
      load.finish(false);
      _activeLoads.remove(load);
      _scheduleStorageReload();
    }
  }

  bool _usesViewTime(String? sort) =>
      !_isHistoryMode && (sort == 'vd' || sort == 'va');

  Future<void> _onNextPage(
    FolderShelfNextPage event,
    Emitter<FolderShelfState> emit,
  ) async {
    final scope = _loadedScope;
    final rows = _loadedRows;
    if (!_active ||
        _closing ||
        _pageRequest != null ||
        _activeLoads.isNotEmpty ||
        _loadedStorageRevision != _storageRevision ||
        scope == null ||
        !hasCurrentSnapshot ||
        rows == null ||
        !state.hasMoreComics ||
        state.isLoading ||
        state.pageFailed && !event.retry) {
      return;
    }

    final request = _pageRequest = Object();
    final activation = _activationRevision;
    final epoch = _loadEpoch;
    final revision = _storageRevision;
    final offset = state.comics.length;
    final page = rows.skip(offset).take(comicShelfPageSize).toList();
    final type = _folderType;
    final token = captureWorkerIsolateToken();
    final dbRootPath = debugShelfDbRootPath;
    emit(state.copyWith(isLoadingPage: true, pageFailed: false));
    bool isCurrent() =>
        !emit.isDone &&
        _active &&
        activation == _activationRevision &&
        identical(_pageRequest, request) &&
        epoch == _loadEpoch &&
        revision == _storageRevision;
    try {
      final result = await _executeComicShelfPage(
        page,
        type,
        dbRootPath,
        token,
      );
      if (!isCurrent()) return;
      final comics = result['comics'] as List<ComicSimplifyEntryInfo>;
      _loadedDepths[scope] = offset + comics.length;
      emit(
        state.copyWith(
          comics: [...state.comics, ...comics],
          comicSearchTexts: {
            ...state.comicSearchTexts,
            ...(result['comicSearchTexts'] as Map<String, String>),
          },
          isLoadingPage: false,
        ),
      );
    } catch (_) {
      if (isCurrent()) {
        emit(state.copyWith(isLoadingPage: false, pageFailed: true));
      }
    } finally {
      if (identical(_pageRequest, request)) {
        _pageRequest = null;
        if (!emit.isDone && state.isLoadingPage) {
          emit(state.copyWith(isLoadingPage: false));
        }
      }
    }
  }

  /// Downloads export uses the exact ordered rows represented by selection,
  /// including works whose cards have never been on screen.
  Future<List<ComicSimplifyEntryInfo>> selectedComicsForExport(
    FolderShelfState snapshot,
  ) async {
    if (!_active ||
        _closing ||
        !hasCurrentSnapshot ||
        state.isLoading ||
        state.currentPath != snapshot.currentPath ||
        state.search != snapshot.search ||
        state.facets != snapshot.facets ||
        !setEquals(state.selectedComicKeys, snapshot.selectedComicKeys)) {
      return [];
    }
    final rows = _loadedRows;
    if (rows == null) {
      return [
        for (final comic in snapshot.comics)
          if (snapshot.selectedComicKeys.contains(
            '${comic.from.trim()}:${comic.id}',
          ))
            comic,
      ];
    }
    final selection = snapshot.selectedComicKeys;
    if (selection.isEmpty) return [];
    final selected = [
      for (final row in rows)
        if (selection.contains(row.key)) row,
    ];
    final epoch = _loadEpoch;
    final revision = _storageRevision;
    final activation = _activationRevision;
    final type = _folderType;
    final token = captureWorkerIsolateToken();
    final dbRootPath = debugShelfDbRootPath;
    final result = await _executeComicShelfPage(
      selected,
      type,
      dbRootPath,
      token,
    );
    if (!(hasCurrentSnapshot &&
        _active &&
        activation == _activationRevision &&
        epoch == _loadEpoch &&
        revision == _storageRevision &&
        setEquals(state.selectedComicKeys, selection))) {
      return [];
    }
    return result['comics'] as List<ComicSimplifyEntryInfo>;
  }

  /// 历史无文件夹：导航/文件夹变更事件直接忽略（历史恒为根目录）。
  bool get _isHistoryMode => state.mode == ShelfPageMode.history;

  bool get _showsWorkResults =>
      state.facets.isActive ||
      (state.search?.keyword.trim().isNotEmpty ?? false);

  ShelfFacetSelection get _resultScope => state.facets.isActive
      ? state.facets
      : const ShelfFacetSelection(scope: ShelfFacetScope.all);

  Set<String> get _selectedVisibleComics => hasCurrentSnapshot
      ? state.selectedComicKeys.intersection(_loadedComicKeys)
      : <String>{};

  Set<String> get _visibleFolderPaths {
    final syncIdMap = _buildSyncIdMap(_folderType);
    return {
      for (final folder in state.folders)
        ComicFolderService.folderPath(folder, syncIdMap: syncIdMap),
    };
  }

  Set<String> get _selectedVisibleFolders =>
      state.selectedFolderPaths.intersection(_visibleFolderPaths);

  Future<void> _onEnterFolder(
    FolderShelfEnterFolder event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode) return;
    _advanceEpoch();
    emit(
      state.copyWith(
        currentPath: event.path,
        isLoading: true,
        error: null,
        facets: const ShelfFacetSelection(),
      ),
    );
    add(const FolderShelfLoadRequested());
  }

  Future<void> _onGoBack(
    FolderShelfGoBack event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (state.isRoot) return;
    final lastIndex = state.currentPath.lastIndexOf('/');
    final parentPath = lastIndex <= 0
        ? kFolderShelfRootPath
        : state.currentPath.substring(0, lastIndex);
    _advanceEpoch();
    emit(
      state.copyWith(
        currentPath: parentPath,
        isLoading: true,
        error: null,
        facets: const ShelfFacetSelection(),
      ),
    );
    add(const FolderShelfLoadRequested());
  }

  Future<void> _onGoHome(
    FolderShelfGoHome event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (state.isRoot) return;
    _advanceEpoch();
    emit(
      state.copyWith(
        currentPath: kFolderShelfRootPath,
        isLoading: true,
        error: null,
        facets: const ShelfFacetSelection(),
      ),
    );
    add(const FolderShelfLoadRequested());
  }

  Future<void> _onToggleSort(
    FolderShelfToggleSort event,
    Emitter<FolderShelfState> emit,
  ) async {
    emit(state.copyWith(sortAscending: !state.sortAscending, error: null));
    add(const FolderShelfLoadRequested());
  }

  Future<void> _onCreateFolder(
    FolderShelfCreateFolder event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode) return;
    try {
      ComicFolderService.createFolder(
        state.currentPath,
        event.name,
        _folderType,
      );
      _completed(emit, t.bookshelf.folderCreated);
      add(const FolderShelfLoadRequested());
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> _onDeleteFolder(
    FolderShelfDeleteFolder event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode) return;
    try {
      ComicFolderService.deleteFolder(event.path, _folderType);
      ComicLinkService.removeLinksInFolderTree(event.path, _folderType);
      _completed(emit, t.bookshelf.actionRemoved);
      add(const FolderShelfLoadRequested());
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> _onRenameFolder(
    FolderShelfRenameFolder event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode) return;
    try {
      ComicFolderService.renameFolder(event.path, event.newName, _folderType);
      _completed(emit, t.bookshelf.actionRenamed);
      add(const FolderShelfLoadRequested());
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> _onEnterSelectionMode(
    FolderShelfEnterSelectionMode event,
    Emitter<FolderShelfState> emit,
  ) async {
    emit(state.copyWith(selectionMode: true, error: null));
  }

  Future<void> _onExitSelectionMode(
    FolderShelfExitSelectionMode event,
    Emitter<FolderShelfState> emit,
  ) async {
    emit(
      state.copyWith(
        selectionMode: false,
        selectedFolderPaths: const <String>{},
        selectedComicKeys: const <String>{},
        error: null,
      ),
    );
  }

  Future<void> _onToggleFolderSelection(
    FolderShelfToggleFolderSelection event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode ||
        state.isLoading ||
        !_visibleFolderPaths.contains(event.path)) {
      return;
    }
    final selected = Set<String>.from(state.selectedFolderPaths);
    if (selected.contains(event.path)) {
      selected.remove(event.path);
    } else {
      selected.add(event.path);
    }
    emit(
      state.copyWith(
        selectionMode: true,
        selectedFolderPaths: selected,
        error: null,
      ),
    );
  }

  Future<void> _onToggleComicSelection(
    FolderShelfToggleComicSelection event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (state.isLoading ||
        !state.comics.any(
          (comic) => '${comic.from.trim()}:${comic.id}' == event.comicUniqueKey,
        )) {
      return;
    }
    final selected = Set<String>.from(state.selectedComicKeys);
    if (selected.contains(event.comicUniqueKey)) {
      selected.remove(event.comicUniqueKey);
    } else {
      selected.add(event.comicUniqueKey);
    }
    emit(
      state.copyWith(
        selectionMode: true,
        selectedComicKeys: selected,
        error: null,
      ),
    );
  }

  Future<void> _onSelectAll(
    FolderShelfSelectAll event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (state.isLoading || !hasCurrentSnapshot) return;
    final allComics = _loadedComicKeys;
    // 历史无文件夹，全选只选中漫画。
    final allFolders = _isHistoryMode
        ? <String>{}
        : state.folders
              .map(
                (f) => ComicFolderService.folderPath(
                  f,
                  syncIdMap: _buildSyncIdMap(_folderType),
                ),
              )
              .toSet();
    emit(
      state.copyWith(
        selectionMode: true,
        selectedFolderPaths: allFolders,
        selectedComicKeys: allComics,
        error: null,
      ),
    );
  }

  Map<String, ComicFolder> _buildSyncIdMap(ComicFolderType type) {
    final all = ComicFolderService.listAllFolders(type);
    return {for (final folder in all) folder.syncId: folder};
  }

  Future<void> _onMoveSelected(
    FolderShelfMoveSelected event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode || state.isLoading) return;
    try {
      final comicKeys = _selectedVisibleComics;
      final targetPaths = event.targetPaths;
      final sourceFolderPaths =
          (event.sourceFolderPaths ?? _selectedVisibleFolders).intersection(
            _visibleFolderPaths,
          );
      if (sourceFolderPaths.isNotEmpty && targetPaths.length > 1) {
        throw StateError(t.bookshelf.moveFoldersOnlyOneTarget);
      }
      for (final targetPath in targetPaths) {
        if (sourceFolderPaths.isNotEmpty) {
          ComicFolderService.batchMoveFolders(
            sourceFolderPaths,
            targetPath,
            _folderType,
          );
        }
      }
      if (comicKeys.isNotEmpty && targetPaths.isNotEmpty) {
        final index = loadComicShelfFacetIndex(type: _folderType);
        for (final key in comicKeys) {
          moveComicFromFacetScope(
            key,
            _showsWorkResults ? _resultScope : const ShelfFacetSelection(),
            targetPaths,
            currentFolder: state.currentPath,
            snapshot: index,
            type: _folderType,
          );
        }
      }
      _completed(emit, t.bookshelf.actionMoved);
      _exitSelectionAndRefresh();
    } catch (e) {
      emit(state.copyWith(error: e is StateError ? e.message : e.toString()));
    }
  }

  Future<void> _onCopySelected(
    FolderShelfCopySelected event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (_isHistoryMode || state.isLoading) return;
    try {
      final comicKeys = _selectedVisibleComics;
      final folderPaths = _selectedVisibleFolders;
      final index = loadComicShelfFacetIndex(type: _folderType);
      objectbox.store.runInTransaction(TxMode.write, () {
        for (final targetPath in event.targetPaths) {
          ComicFolderService.batchCopyFolders(
            folderPaths,
            targetPath,
            _folderType,
          );
        }
        for (final key in comicKeys) {
          copyComicFromFacetIndex(
            key,
            event.targetPaths,
            snapshot: index,
            type: _folderType,
          );
        }
      });
      _completed(emit, t.bookshelf.actionCopied);
      _exitSelectionAndRefresh();
    } catch (e) {
      emit(state.copyWith(error: e is StateError ? e.message : e.toString()));
    }
  }

  Future<void> _onDeleteSelected(
    FolderShelfDeleteSelected event,
    Emitter<FolderShelfState> emit,
  ) async {
    if (!state.hasSelection || state.isLoading) return;
    try {
      final comicKeys = _selectedVisibleComics;
      final folderPaths = _selectedVisibleFolders;
      // 历史无 ComicLink：直接软删除历史本体（与旧 LocalShelfPage 一致）。
      if (_isHistoryMode) {
        await _deleteHistoryComics(comicKeys);
        _completed(emit, t.bookshelf.actionRemoved);
        _exitSelectionAndRefresh();
        return;
      }
      ComicFolderService.batchDeleteFolders(folderPaths, _folderType);
      for (final folderPath in folderPaths) {
        ComicLinkService.removeLinksInFolderTree(folderPath, _folderType);
      }
      final snapshot = loadComicShelfFacetIndex(type: _folderType);
      final selection = _showsWorkResults
          ? _resultScope
          : const ShelfFacetSelection();
      if (_folderType == ComicFolderType.favorite) {
        batchRemoveFavoritesFromFacetScope(
          comicKeys,
          selection,
          currentFolder: state.currentPath,
          snapshot: snapshot,
        );
      } else {
        for (final key in comicKeys) {
          removeComicFromFacetScope(
            key,
            selection,
            currentFolder: state.currentPath,
            snapshot: snapshot,
            type: _folderType,
          );
        }
      }
      _completed(emit, t.bookshelf.actionRemoved);
      _exitSelectionAndRefresh();
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// 批量软删除历史记录。调用方保证只传历史 uniqueKey。
  Future<void> _deleteHistoryComics(Set<String> comicUniqueKeys) async {
    if (comicUniqueKeys.isEmpty) return;
    final snapshot = loadComicShelfFacetIndex(type: ComicFolderType.history);
    for (final uniqueKey in {
      for (final key in comicUniqueKeys) ...comicFacetRecordKeys(snapshot, key),
    }) {
      final query = objectbox.unifiedHistoryBox
          .query(UnifiedComicHistory_.uniqueKey.equals(uniqueKey))
          .build();
      try {
        final history = query.findFirst();
        if (history != null) {
          await ReaderHistoryService.instance.deleteHistoryRecord(history);
        }
      } finally {
        query.close();
      }
    }
  }

  void _completed(Emitter<FolderShelfState> emit, String message) {
    emit(
      state.copyWith(
        actionMessage: message,
        actionRevision: state.actionRevision + 1,
        error: null,
      ),
    );
  }

  void _exitSelectionAndRefresh() {
    add(const FolderShelfExitSelectionMode());
    add(const FolderShelfLoadRequested());
  }
}

Future<Map<String, dynamic>> _runFolderShelfLoadTask(
  Map<String, dynamic> payload,
  RootIsolateToken? token,
) async {
  try {
    ensureWorkerIsolateInitialized(token);
    await initRustLib(silent: true);
    objectbox = await ObjectBox.create(
      dbRootPath: payload['dbRootPath'] as String?,
    );

    final mode = ShelfPageMode.values.byName(payload['mode'] as String);
    final folderType = FolderShelfBloc._toFolderType(mode);
    final currentPath = payload['currentPath'] as String;
    final keyword = payload['keyword']?.toString() ?? '';
    final titleOnly =
        parseKeywordSearchScope(payload['keywordScope']) ==
        KeywordSearchScope.title;
    final sort = payload['sort']?.toString() ?? 'dd';
    final sources =
        (payload['sources'] as List?)?.cast<String>() ?? const <String>[];
    final search = SearchStatusState(
      keyword: keyword,
      sort: sort,
      sources: sources,
    );

    final sortAscending = sort == 'da';
    final sortByViewTime =
        (mode == ShelfPageMode.favorite || mode == ShelfPageMode.download) &&
        (sort == 'vd' || sort == 'va');
    final facets =
        payload['facets'] as ShelfFacetSelection? ??
        const ShelfFacetSelection();
    final sourceFilter = _sourceFilterFromSearch(search);
    if (!sortByViewTime && !facets.isActive && keyword.trim().isEmpty) {
      return _loadOrdinaryComicShelf(
        type: folderType,
        currentPath: currentPath,
        ascending: sortAscending,
        sources: sourceFilter,
        limit: payload['limit'] as int,
      );
    }

    final viewTimes = <String, DateTime>{
      if (sortByViewTime)
        for (final history in objectbox.unifiedHistoryBox.getAll().where(
          (history) => !history.deleted,
        ))
          history.uniqueKey: history.lastReadAt,
    };
    final itemTimes = <String, DateTime>{};
    if (sortByViewTime) {
      if (mode == ShelfPageMode.favorite) {
        for (final favorite in objectbox.unifiedFavoriteBox.getAll().where(
          (favorite) => !favorite.deleted,
        )) {
          itemTimes[favorite.uniqueKey] = favorite.createdAt;
        }
      } else {
        for (final download in objectbox.unifiedDownloadBox.getAll().where(
          (download) => !download.deleted,
        )) {
          itemTimes[download.uniqueKey] = download.downloadedAt;
        }
      }
    }
    if (facets.isActive || keyword.trim().isNotEmpty) {
      // Keyword-only lookup has always spanned all folders. Use the same
      // public-metadata snapshot and scope for its display and management.
      final resultScope = facets.isActive
          ? facets
          : const ShelfFacetSelection(scope: ShelfFacetScope.all);
      final index = loadComicShelfFacetIndex(type: folderType);
      final query = _normalizeSearchText(keyword);
      final matching = index.entries
          .where(
            (entry) =>
                (sourceFilter == null || sourceFilter.contains(entry.source)) &&
                (query.isEmpty ||
                    (titleOnly
                            ? _normalizeSearchText(
                                index.comics[entry.key]?.title ?? '',
                              )
                            : entry.searchText)
                        .contains(query)) &&
                shelfFacetMatches(
                  entry,
                  resultScope,
                  currentFolder: mode == ShelfPageMode.history
                      ? null
                      : currentPath,
                ),
          )
          .toList();
      final keys = matching.map((entry) => entry.key).toSet();
      final comics = index.comics.entries
          .where((entry) => keys.contains(entry.key))
          .map((entry) => entry.value)
          .toList();
      if (sortByViewTime) {
        _sortShelfItemsByViewTime(
          comics,
          viewTimes: viewTimes,
          itemTimes: itemTimes,
          ascending: sort == 'va',
        );
      } else {
        final times = index.sortTimes;
        comics.sort((a, b) {
          final first =
              times['${a.from.trim()}:${a.id}'] ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final second =
              times['${b.from.trim()}:${b.id}'] ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final compared = first.compareTo(second);
          return compared == 0
              ? '${a.from}:${a.id}'.compareTo('${b.from}:${b.id}')
              : sortAscending
              ? compared
              : -compared;
        });
      }
      return {
        'folders': <ComicFolder>[],
        'comics': comics,
        'comicSearchTexts': {
          for (final entry in matching) entry.key: entry.searchText,
        },
        'comicFolderLabels': {
          for (final entry in matching)
            entry.key:
                (entry.folders
                        .map((path) => index.folderLabels[path] ?? path)
                        .toList()
                      ..sort())
                    .join(' · '),
        },
      };
    }

    return objectbox.store.runInTransaction<Map<String, dynamic>>(
      TxMode.read,
      () {
        final folders = ComicFolderService.listChildFolders(
          currentPath,
          folderType,
          sortAscending: sortAscending,
        );
        final links = ComicLinkService.listLinks(
          currentPath.isEmpty ? null : currentPath,
          folderType,
          sortAscending: sortAscending,
        );

        final comics = <ComicSimplifyEntryInfo>[];
        final comicSearchTexts = <String, String>{};
        final seenKeys = <String>{};
        for (final link in links) {
          final resolved = _resolveComic(link.comicUniqueKey, folderType);
          if (resolved == null) continue;
          if (sourceFilter != null &&
              !sourceFilter.contains(resolved.info.source.trim())) {
            continue;
          }
          final key = '${resolved.info.from.trim()}:${resolved.info.id}';
          if (!seenKeys.add(key)) continue;
          comics.add(resolved.info);
          comicSearchTexts[key] = resolved.searchText;
        }
        if (sortByViewTime) {
          _sortShelfItemsByViewTime(
            comics,
            viewTimes: viewTimes,
            itemTimes: itemTimes,
            ascending: sort == 'va',
          );
        }

        return {
          'folders': folders,
          if (mode == ShelfPageMode.favorite)
            'folderCounts': _favoriteFolderCounts(folders, sourceFilter),
          'comics': comics,
          'comicSearchTexts': comicSearchTexts,
        };
      },
    );
  } catch (e) {
    return {
      'error': e.toString(),
      'folders': <ComicFolder>[],
      'comics': <ComicSimplifyEntryInfo>[],
      'comicSearchTexts': <String, String>{},
    };
  }
}

// Build the ordered identity snapshot once. Full ObjectBox records are read
// in batches for legacy keys/source aliases, but only the requested prefix is
// mapped to cards or parsed for public metadata.
Map<String, dynamic> _loadOrdinaryComicShelf({
  required ComicFolderType type,
  required String currentPath,
  required bool ascending,
  required Set<String>? sources,
  required int limit,
}) => objectbox.store.runInTransaction(TxMode.read, () {
  final folders = type == ComicFolderType.history
      ? <ComicFolder>[]
      : ComicFolderService.listChildFolders(
          currentPath,
          type,
          sortAscending: ascending,
        );
  final rows = switch (type) {
    ComicFolderType.history => _historyShelfRows(ascending, sources),
    ComicFolderType.favorite => _linkedShelfRows(
      type,
      currentPath,
      ascending,
      sources,
      objectbox.unifiedFavoriteBox,
      UnifiedComicFavorite_.deleted.equals(false),
      UnifiedComicFavorite_.uniqueKey,
      (row) => (row.id, row.uniqueKey, row.source, row.comicId),
    ),
    ComicFolderType.download => _linkedShelfRows(
      type,
      currentPath,
      ascending,
      sources,
      objectbox.unifiedDownloadBox,
      UnifiedComicDownload_.deleted.equals(false),
      UnifiedComicDownload_.uniqueKey,
      (row) => (row.id, row.uniqueKey, row.source, row.comicId),
    ),
  };
  return {
    'folders': folders,
    if (type == ComicFolderType.favorite)
      'folderCounts': _favoriteFolderCounts(folders, sources),
    'rows': rows,
    ..._projectComicShelfCards(rows.take(limit).toList(), type),
  };
});

const _shelfScanBatchSize = 256;

List<_ComicShelfRow> _historyShelfRows(bool ascending, Set<String>? sources) {
  final box = objectbox.unifiedHistoryBox;
  final query = box
      .query(UnifiedComicHistory_.deleted.equals(false))
      .order(
        UnifiedComicHistory_.updatedAt,
        flags: ascending ? 0 : Order.descending,
      )
      .order(UnifiedComicHistory_.id)
      .build();
  final List<int> ids;
  try {
    ids = query.findIds();
  } finally {
    query.close();
  }
  return [
    for (var start = 0; start < ids.length; start += _shelfScanBatchSize)
      for (final row in Timeline.timeSync(
        'Comic shelf history identities',
        () => box.getMany(ids.skip(start).take(_shelfScanBatchSize).toList()),
      ))
        if (row != null &&
            (sources == null || sources.contains(row.source.trim())))
          (id: row.id, key: '${row.source.trim()}:${row.comicId}'),
  ];
}

List<_ComicShelfRow> _linkedShelfRows<T>(
  ComicFolderType type,
  String currentPath,
  bool ascending,
  Set<String>? sources,
  Box<T> box,
  Condition<T> live,
  QueryStringProperty<T> keyProperty,
  (int, String, String, String) Function(T) identity,
) {
  final links = ComicLinkService.listLinks(
    currentPath.isEmpty ? null : currentPath,
    type,
    sortAscending: ascending,
  );
  final refsByStoredKey = <String, _ComicShelfRow>{};
  final uniqueKeys = {for (final link in links) link.comicUniqueKey}.toList();
  for (var start = 0; start < uniqueKeys.length; start += _shelfScanBatchSize) {
    final keys = uniqueKeys.skip(start).take(_shelfScanBatchSize).toList();
    final query = box.query(live.and(keyProperty.oneOf(keys))).build();
    try {
      final records = Timeline.timeSync(
        'Comic shelf linked identities',
        query.find,
        arguments: {'keys': keys.length},
      );
      for (final row in records) {
        final (id, storedKey, rawSource, comicId) = identity(row);
        final source = rawSource.trim();
        if (sources == null || sources.contains(source)) {
          refsByStoredKey[storedKey] = (id: id, key: '$source:$comicId');
        }
      }
    } finally {
      query.close();
    }
  }
  final seen = <String>{};
  return [
    for (final link in links)
      if (refsByStoredKey[link.comicUniqueKey] case final row?)
        if (seen.add(row.key)) row,
  ];
}

Future<Map<String, dynamic>> _executeComicShelfPage(
  List<_ComicShelfRow> rows,
  ComicFolderType type,
  String? dbRootPath,
  RootIsolateToken? token,
) => workerManager.execute(
  () => _runComicShelfPageTask(rows, type, dbRootPath, token),
);

Future<Map<String, dynamic>> _runComicShelfPageTask(
  List<_ComicShelfRow> rows,
  ComicFolderType type,
  String? dbRootPath,
  RootIsolateToken? token,
) async {
  ensureWorkerIsolateInitialized(token);
  await initRustLib(silent: true);
  objectbox = await ObjectBox.create(dbRootPath: dbRootPath);
  return objectbox.store.runInTransaction(
    TxMode.read,
    () => _projectComicShelfCards(rows, type),
  );
}

Map<String, dynamic> _projectComicShelfCards(
  List<_ComicShelfRow> rows,
  ComicFolderType type,
) => Timeline.timeSync(
  'Comic shelf card projection',
  () => _readComicShelfCards(rows, type),
  arguments: {'count': rows.length, 'kind': type.name},
);

Map<String, dynamic> _readComicShelfCards(
  List<_ComicShelfRow> rows,
  ComicFolderType type,
) {
  final ids = [for (final row in rows) row.id];
  final comics = <ComicSimplifyEntryInfo>[];
  final searchTexts = <String, String>{};
  void read<T>(
    List<T?> records,
    UnifiedComicListItem Function(T) map,
    bool Function(T) isDeleted,
  ) {
    for (final (index, row) in records.indexed) {
      if (row == null || isDeleted(row)) {
        throw StateError('Comic shelf snapshot changed');
      }
      final comic = map(row).toSimplifyEntryInfo();
      final key = '${comic.from.trim()}:${comic.id}';
      if (rows[index].key != key) {
        throw StateError('Comic shelf snapshot changed');
      }
      comics.add(comic);
      searchTexts[key] = _buildComicSearchText(row);
    }
  }

  switch (type) {
    case ComicFolderType.favorite:
      read(
        objectbox.unifiedFavoriteBox.getMany(ids),
        unifiedComicFromUnifiedFavorite,
        (row) => row.deleted,
      );
    case ComicFolderType.history:
      read(
        objectbox.unifiedHistoryBox.getMany(ids),
        unifiedComicFromUnifiedHistory,
        (row) => row.deleted,
      );
    case ComicFolderType.download:
      read(
        objectbox.unifiedDownloadBox.getMany(ids),
        unifiedComicFromUnifiedDownload,
        (row) => row.deleted,
      );
  }
  return {'comics': comics, 'comicSearchTexts': searchTexts};
}

/// Direct memberships only, from the same database snapshot as the visible
/// folders. Batch by stable folder ID so opening a large shelf adds no per-row
/// database reads or public metadata parsing.
Map<String, ComicShelfFolderCount> _favoriteFolderCounts(
  List<ComicFolder> folders,
  Set<String>? sources,
) {
  if (folders.isEmpty) return const {};
  final ids = folders.map((folder) => folder.syncId).toList();
  const type = ComicFolderType.favorite;
  final childrenQuery = objectbox.comicFolderBox
      .query(
        ComicFolder_.typeData
            .equals(type.name)
            .and(ComicFolder_.deletedAt.isNull())
            .and(ComicFolder_.parentSyncId.oneOf(ids)),
      )
      .build();
  final childCounts = <String, int>{};
  try {
    for (final child in childrenQuery.find()) {
      childCounts.update(child.parentSyncId!, (n) => n + 1, ifAbsent: () => 1);
    }
  } finally {
    childrenQuery.close();
  }

  final linksQuery = objectbox.comicLinkBox
      .query(
        ComicLink_.typeData
            .equals(type.name)
            .and(ComicLink_.deletedAt.isNull())
            .and(ComicLink_.folderSyncId.oneOf(ids)),
      )
      .build();
  final List<ComicLink> links;
  try {
    links = linksQuery.find();
  } finally {
    linksQuery.close();
  }
  final keys = links.map((link) => link.comicUniqueKey).toSet();
  final liveWorks = <String, (String, String)>{};
  if (keys.isNotEmpty) {
    final query = objectbox.unifiedFavoriteBox
        .query(
          UnifiedComicFavorite_.deleted
              .equals(false)
              .and(UnifiedComicFavorite_.uniqueKey.oneOf(keys.toList())),
        )
        .build();
    try {
      for (final row in query.find()) {
        final source = row.source.trim();
        if (sources == null || sources.contains(source)) {
          liveWorks[row.uniqueKey] = (source, row.comicId);
        }
      }
    } finally {
      query.close();
    }
  }
  final worksByFolder = <String, Set<(String, String)>>{};
  for (final link in links) {
    final work = liveWorks[link.comicUniqueKey];
    if (work != null) {
      worksByFolder.putIfAbsent(link.folderSyncId!, () => {}).add(work);
    }
  }
  return {
    for (final id in ids)
      id: (
        works: worksByFolder[id]?.length ?? 0,
        subfolders: childCounts[id] ?? 0,
      ),
  };
}

void _sortShelfItemsByViewTime(
  List<ComicSimplifyEntryInfo> items, {
  required Map<String, DateTime> viewTimes,
  required Map<String, DateTime> itemTimes,
  required bool ascending,
}) {
  items.sort((left, right) {
    final leftKey = '${left.from.trim()}:${left.id}';
    final rightKey = '${right.from.trim()}:${right.id}';
    final leftViewTime = viewTimes[leftKey];
    final rightViewTime = viewTimes[rightKey];

    // 未观看的条目没有可比较的观看时间，始终放在已观看项目之后。
    if (leftViewTime == null && rightViewTime != null) return 1;
    if (leftViewTime != null && rightViewTime == null) return -1;
    if (leftViewTime != null && rightViewTime != null) {
      final result = leftViewTime.compareTo(rightViewTime);
      if (result != 0) return ascending ? result : -result;
    }

    final leftItemTime = itemTimes[leftKey];
    final rightItemTime = itemTimes[rightKey];
    if (leftItemTime != null && rightItemTime != null) {
      final result = leftItemTime.compareTo(rightItemTime);
      if (result != 0) return ascending ? result : -result;
    }
    return leftKey.compareTo(rightKey);
  });
}

Set<String>? _sourceFilterFromSearch(SearchStatusState? search) {
  if (search == null) return null;
  final cleaned = search.sources
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toSet();
  if (cleaned.isEmpty) return null;
  return cleaned;
}

({ComicSimplifyEntryInfo info, String searchText})? _resolveComic(
  String uniqueKey,
  ComicFolderType folderType,
) {
  switch (folderType) {
    case ComicFolderType.favorite:
      final comic = _findFirstAndClose(
        objectbox.unifiedFavoriteBox
            .query(
              UnifiedComicFavorite_.uniqueKey
                  .equals(uniqueKey)
                  .and(UnifiedComicFavorite_.deleted.equals(false)),
            )
            .build(),
      );
      if (comic == null) return null;
      return (
        info: unifiedComicFromUnifiedFavorite(comic).toSimplifyEntryInfo(),
        searchText: _buildComicSearchText(comic),
      );
    case ComicFolderType.download:
      final comic = _findFirstAndClose(
        objectbox.unifiedDownloadBox
            .query(
              UnifiedComicDownload_.uniqueKey
                  .equals(uniqueKey)
                  .and(UnifiedComicDownload_.deleted.equals(false)),
            )
            .build(),
      );
      if (comic == null) return null;
      return (
        info: unifiedComicFromUnifiedDownload(comic).toSimplifyEntryInfo(),
        searchText: _buildComicSearchText(comic),
      );
    case ComicFolderType.history:
      final comic = _findFirstAndClose(
        objectbox.unifiedHistoryBox
            .query(
              UnifiedComicHistory_.uniqueKey
                  .equals(uniqueKey)
                  .and(UnifiedComicHistory_.deleted.equals(false)),
            )
            .build(),
      );
      if (comic == null) return null;
      return (
        info: unifiedComicFromUnifiedHistory(comic).toSimplifyEntryInfo(),
        searchText: _buildComicSearchText(comic),
      );
  }
}

T? _findFirstAndClose<T>(Query<T> query) {
  try {
    return query.findFirst();
  } finally {
    query.close();
  }
}

String _buildComicSearchText(dynamic comic) {
  final text = [
    comic.comicId?.toString() ?? '',
    comic.title?.toString() ?? '',
    comic.description?.toString() ?? '',
    _creatorName(comic.creator?.toString() ?? ''),
    comic.titleMeta?.toString() ?? '',
    ...shelfFacetFieldsFromMetadata(
      comic.metadata?.toString() ?? '',
    ).values.expand((values) => values),
    comic.source?.toString() ?? '',
  ].join();
  return _normalizeSearchText(text);
}

String _creatorName(String raw) {
  if (raw.trim().isEmpty) return '';
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) return decoded['name']?.toString() ?? '';
  } catch (_) {}
  return '';
}

String _normalizeSearchText(String text) => normalizePublicSearchText(text);
