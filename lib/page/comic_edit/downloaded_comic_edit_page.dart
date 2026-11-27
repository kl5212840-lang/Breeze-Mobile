import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/page/bookshelf/widgets/local_comic_import_action.dart';
import 'package:zephyr/page/comic_edit/downloaded_comic_edit.dart';
import 'package:zephyr/page/source_shell/source_back_button.dart';
import 'package:zephyr/widgets/short_alert.dart';

const _imageTypes = [
  XTypeGroup(
    label: 'Images',
    extensions: localComicImageExtensions,
    uniformTypeIdentifiers: ['public.image'],
  ),
];

Future<List<File>> _pickImages() async {
  final files = await openFiles(acceptedTypeGroups: _imageTypes);
  return [for (final file in files) File(file.path)];
}

class DownloadedComicEditPage extends StatefulWidget {
  const DownloadedComicEditPage({super.key, required this.document});
  final DownloadedComicEdit document;

  @override
  State<DownloadedComicEditPage> createState() =>
      _DownloadedComicEditPageState();
}

class _DownloadedComicEditPageState extends State<DownloadedComicEditPage> {
  bool _dirty = false, _saving = false, _canExit = false, _confirming = false;
  String? _error;
  DownloadedComicEdit get _document => widget.document;

  String _text(String zh, String en) => localComicText(context, zh, en);

  void _change(VoidCallback action) => setState(() {
    action();
    _dirty = true;
    _error = null;
  });

  Future<void> _close() async {
    if (_saving || _confirming) return;
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    _confirming = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => ShortAlert(
        title: Text(_text('放弃修改？', 'Discard changes?')),
        actions: [
          ShortAlertAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t.common.cancel),
          ),
          ShortAlertAction(
            destructive: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_text('放弃', 'Discard')),
          ),
        ],
      ),
    );
    _confirming = false;
    if (mounted && discard == true) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _document.save();
      if (!mounted) return;
      _canExit = true;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error) {
          DownloadedComicEditError.changed => _text(
            '作品已更新，请退出后重新打开编辑。',
            'This comic changed. Reopen the editor to continue.',
          ),
          DownloadedComicEditError.transferActive => _text(
            '下载任务仍在进行，请在完成后重试。',
            'Finish the active download before saving.',
          ),
          DownloadedComicEditError.emptyChapter => _text(
            '每章都需要名称和至少一张图片。',
            'Each chapter needs a name and at least one image.',
          ),
          DownloadedComicEditError.emptyTitle => _text(
            '请输入作品标题。',
            'Enter a comic title.',
          ),
          LocalComicInputError.invalidImage => _text(
            '图片格式无效或文件已损坏。',
            'An image is invalid or damaged.',
          ),
          LocalComicInputError.tooLarge => _text(
            '图片超过大小限制。',
            'An image exceeds the size limit.',
          ),
          _ => t.error.saveFailed,
        };
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pick(
    VoidCallback failure,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } on Exception {
      if (mounted) failure();
    }
  }

  void _pickerFailed() => setState(() => _error = t.error.loadFailed);

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _canExit || !_dirty && !_saving,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _close();
    },
    child: Scaffold(
      appBar: AppBar(
        leading: SourceBackButton(onPressed: _saving ? null : _close),
        title: Text(_text('编辑漫画', 'Edit comic')),
        actions: [
          TextButton(
            onPressed: _saving || !_dirty ? null : _save,
            child: Text(t.common.save),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_saving) const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: IgnorePointer(
                ignoring: _saving,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TextFormField(
                      key: const ValueKey('comic-edit.title'),
                      initialValue: _document.title,
                      decoration: InputDecoration(
                        labelText: _text('作品标题', 'Title'),
                      ),
                      textInputAction: TextInputAction.done,
                      onChanged: (value) =>
                          _change(() => _document.title = value),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: switch (_document.replacementCover) {
                        final File cover => SizedBox.square(
                          dimension: 44,
                          child: Image.file(
                            cover,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.broken_image_outlined),
                          ),
                        ),
                        null => const Icon(Icons.image_outlined),
                      },
                      title: Text(_text('更换封面', 'Change cover')),
                      onTap: () => _pick(_pickerFailed, () async {
                        final file = await openFile(
                          acceptedTypeGroups: _imageTypes,
                        );
                        if (file != null && mounted)
                          _change(
                            () => _document.replacementCover = File(file.path),
                          );
                      }),
                    ),
                    for (final (index, chapter) in _document.chapters.indexed)
                      Column(
                        key: ObjectKey(chapter),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Divider(),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  initialValue: chapter.title,
                                  decoration: InputDecoration(
                                    labelText: _text('章节名称', 'Chapter name'),
                                  ),
                                  onChanged: (value) =>
                                      _change(() => chapter.title = value),
                                ),
                              ),
                              IconButton(
                                tooltip: _text('上移章节', 'Move chapter up'),
                                icon: const Icon(Icons.arrow_upward_rounded),
                                onPressed: index > 0
                                    ? () => _change(
                                        () => _move(
                                          _document.chapters,
                                          index,
                                          index - 1,
                                        ),
                                      )
                                    : null,
                              ),
                              IconButton(
                                tooltip: _text('下移章节', 'Move chapter down'),
                                icon: const Icon(Icons.arrow_downward_rounded),
                                onPressed: index < _document.chapters.length - 1
                                    ? () => _change(
                                        () => _move(
                                          _document.chapters,
                                          index,
                                          index + 1,
                                        ),
                                      )
                                    : null,
                              ),
                            ],
                          ),
                          TextFormField(
                            initialValue: chapter.group,
                            decoration: InputDecoration(
                              labelText: _text('分卷', 'Volume'),
                            ),
                            onChanged: (value) =>
                                _change(() => chapter.group = value),
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.photo_library_outlined),
                            label: Text(
                              _text(
                                '编辑图片（${chapter.pages.length}）',
                                'Edit images (${chapter.pages.length})',
                              ),
                            ),
                            onPressed: () async {
                              await Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => _ComicPageOrder(
                                    chapter: chapter,
                                    onChange: () {
                                      if (mounted) _change(() {});
                                    },
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    const Divider(),
                    TextButton.icon(
                      icon: const Icon(Icons.add),
                      label: Text(_text('追加章节', 'Append chapter')),
                      onPressed: () => _pick(_pickerFailed, () async {
                        final images = await _pickImages();
                        if (!mounted || images.isEmpty) return;
                        final index = _document.chapters.length + 1;
                        _change(
                          () => _document.appendChapter(
                            _text('第 $index 章', 'Chapter $index'),
                            images,
                          ),
                        );
                      }),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

void _move<T>(List<T> list, int from, int to) =>
    list.insert(to, list.removeAt(from));

class _ComicPageOrder extends StatefulWidget {
  const _ComicPageOrder({required this.chapter, required this.onChange});
  final EditableComicChapter chapter;
  final VoidCallback onChange;

  @override
  State<_ComicPageOrder> createState() => _ComicPageOrderState();
}

class _ComicPageOrderState extends State<_ComicPageOrder> {
  List<EditableComicPage> get _pages => widget.chapter.pages;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: const SourceBackButton(),
      title: Text(widget.chapter.title),
      actions: [
        IconButton(
          tooltip: localComicText(context, '追加图片', 'Append images'),
          icon: const Icon(Icons.add_photo_alternate_outlined),
          onPressed: () async {
            try {
              final images = await _pickImages();
              if (!mounted || images.isEmpty) return;
              setState(() => widget.chapter.addImages(images));
              widget.onChange();
            } on Exception {
              if (!mounted) return;
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(t.error.loadFailed)));
            }
          },
        ),
      ],
    ),
    body: SafeArea(
      child: ReorderableListView.builder(
        itemCount: _pages.length,
        onReorder: (from, to) {
          setState(() => _move(_pages, from, to > from ? to - 1 : to));
          widget.onChange();
        },
        itemBuilder: (context, index) => ListTile(
          key: ObjectKey(_pages[index].metadata),
          leading: Text('${index + 1}'),
          title: Text(
            (_pages[index].metadata['name']?.toString().trim().isNotEmpty ==
                        true
                    ? _pages[index].metadata['name']
                    : _pages[index].metadata['path'])
                .toString(),
          ),
          trailing: ReorderableDragStartListener(
            index: index,
            child: const SizedBox.square(
              dimension: 44,
              child: Icon(Icons.drag_handle),
            ),
          ),
        ),
        buildDefaultDragHandles: false,
      ),
    ),
  );
}
