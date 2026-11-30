import 'dart:math' as math;

import 'package:zephyr/page/comments/widgets/comment_row.dart';
import 'package:zephyr/page/video/omo_network.dart';
import 'package:zephyr/page/video/video_thumbnail.dart';
import 'package:html/parser.dart' as html;
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/video/api_video_collection.dart';
import 'package:zephyr/page/video/api_video_models.dart';
import 'package:zephyr/page/video/omofun_site_client.dart';
import 'package:zephyr/page/video/omofun_account_page.dart';
import 'package:zephyr/page/video/video_interaction.dart';
import 'package:zephyr/util/json/json_value.dart';

Future<Uri?> showOmoDiscussionPanel(
  BuildContext context, {
  required OmoSiteClient client,
  required String vodId,
  required String episodeId,
  required Uri website,
  required Uri discussion,
  bool work = false,
  bool commentsOnly = true,
  Future<OmoNetworkContext?>? network,
}) => showVideoTaskSheet<Uri>(
  context: context,
  networkSource: omoNetworkSource,
  network: network,
  builder: (_) => OmoDiscussionPanel(
    client: client,
    vodId: vodId,
    episodeId: episodeId,
    website: website,
    discussion: discussion,
    work: work,
    commentsOnly: commentsOnly,
  ),
);

class OmoDiscussionPanel extends StatefulWidget {
  const OmoDiscussionPanel({
    super.key,
    required this.client,
    required this.vodId,
    required this.episodeId,
    required this.website,
    required this.discussion,
    this.work = false,
    this.commentsOnly = true,
    this.embedded = false,
    this.onWebsite,
  }) : _replyId = null,
       _replyPreviews = const [];

  const OmoDiscussionPanel._replies(
    this._replyId,
    this._replyPreviews, {
    super.key,
    required this.client,
    required this.vodId,
    required this.episodeId,
    required this.website,
    required this.discussion,
  }) : work = false,
       commentsOnly = true,
       embedded = true,
       onWebsite = null;
  final OmoSiteClient client;
  final String vodId, episodeId;
  final Uri website, discussion;
  final bool work, commentsOnly;
  final bool embedded;
  final ValueChanged<Uri>? onWebsite;
  final String? _replyId;
  final List<Map<String, dynamic>> _replyPreviews;
  @override
  State<OmoDiscussionPanel> createState() => _DiscussionPanelState();
}

class _DiscussionPanelState extends State<OmoDiscussionPanel> {
  late bool _work = !widget.commentsOnly && widget.work;
  List<Map<String, dynamic>> _items = [];
  final _expandedReplies = <String>{};
  String? _next;
  bool _loading = true, _more = false;
  int _offset = 0, _epoch = 0, _unmapped = 0;
  Object? _error;
  final _liking = <String>{}, _uncertainLikes = <String>{};
  final _likeErrors = <String, Object>{};
  final _scroll = ScrollController();
  late int _commentSession;
  bool get _inline => widget._replyId != null;
  @override
  void initState() {
    super.initState();
    _commentSession = widget.client.commentSession;
    widget.client.addListener(_onClientChanged);
    _load(useCachedReplies: true);
  }

  @override
  void didUpdateWidget(covariant OmoDiscussionPanel old) {
    super.didUpdateWidget(old);
    if (old.client != widget.client) {
      old.client.removeListener(_onClientChanged);
      _commentSession = widget.client.commentSession;
      widget.client.addListener(_onClientChanged);
    }
    if (old.client != widget.client ||
        old.vodId != widget.vodId ||
        old.episodeId != widget.episodeId ||
        old._replyId != widget._replyId) {
      _clearThreadState();
      _work = !widget.commentsOnly && widget.work;
      _load(useCachedReplies: true);
    }
  }

  void _onClientChanged() {
    if (_commentSession == widget.client.commentSession) return;
    _commentSession = widget.client.commentSession;
    _clearThreadState();
    _load();
  }

  void _clearThreadState() {
    _expandedReplies.clear();
    _uncertainLikes.addAll(_liking);
    _likeErrors.clear();
    _offset = _unmapped = 0;
    _more = false;
    _next = null;
  }

  void _open(Uri url) {
    if (widget.embedded) {
      widget.onWebsite?.call(url);
    } else {
      Navigator.pop(context, url);
    }
  }

  @override
  void dispose() {
    _epoch++;
    widget.client.removeListener(_onClientChanged);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({
    bool append = false,
    bool useCachedReplies = false,
  }) async {
    if (append && (_loading || !_more)) return;
    final epoch = ++_epoch;
    setState(() {
      _loading = true;
      _error = null;
      if (!append) _items = widget._replyPreviews;
    });
    try {
      final replyId = widget._replyId;
      final Map<String, dynamic> data;
      if (_work) {
        data = await widget.client.discussions(
          widget.vodId,
          pageUrl: append ? _next : null,
        );
      } else if (!append && replyId != null) {
        final cached = useCachedReplies
            ? widget.client.cachedFirstReplies(
                widget.vodId,
                widget.episodeId,
                replyId,
              )
            : null;
        data =
            cached ??
            await widget.client.readFirstReplies(
              widget.vodId,
              widget.episodeId,
              replyId,
            );
      } else {
        data = await widget.client.comments(
          vodId: widget.vodId,
          episodeId: widget.episodeId,
          commentId: replyId,
          offset: append ? _offset : 0,
        );
      }
      if (!mounted || epoch != _epoch) return;
      final kind = _work
          ? 'discussions'
          : _inline
          ? 'replies'
          : 'comments';
      if (data['kind'] != kind) throw const OmoSiteException('unavailable');
      final rows = asJsonList(data['items'])
          .map(
            (value) => <String, dynamic>{
              ...asJsonMap(value),
              '_offset': append ? _offset : 0,
            },
          )
          .toList();
      setState(() {
        _items = {
          if (append)
            for (final r in _items) '${r['id']}': r,
          for (final r in rows) '${r['id']}': r,
        }.values.toList();
        final count = apiVideoInt(data['rawCount']);
        _offset = (append ? _offset : 0) + count;
        _more = data['hasMore'] == true && count > 0;
        _next = data['nextUrl']?.toString();
        _unmapped =
            (append ? _unmapped : 0) + apiVideoInt(data['unmappedCount']);
      });
      if (!append && _scroll.hasClients) _scroll.jumpTo(0);
    } catch (error) {
      if (mounted && epoch == _epoch) setState(() => _error = error);
    } finally {
      if (mounted && epoch == _epoch) setState(() => _loading = false);
    }
  }

  Future<void> _like(Map<String, dynamic> row) async {
    final id = row['id'].toString(), epoch = _epoch;
    if (_liking.contains(id)) return;
    final route = ModalRoute.of(context);
    bool ownsReadback() =>
        mounted && epoch == _epoch && route?.isActive != false;
    setState(() {
      _liking.add(id);
      _likeErrors.remove(id);
    });
    final wanted = row['liked'] != true;
    final refreshOnly = _uncertainLikes.contains(id) || row['liked'] is! bool;
    Object? writeError;
    try {
      if (!refreshOnly) {
        try {
          await widget.client.setCommentLike(id, wanted);
        } catch (error) {
          writeError = error;
        }
      }
      if (!ownsReadback()) return;
      // A timeout never triggers a second write. Read the current server state.
      final result = await widget.client.comments(
        vodId: widget.vodId,
        episodeId: widget.episodeId,
        commentId: widget._replyId,
        offset: apiVideoInt(row['_offset']),
      );
      if (!ownsReadback()) return;
      final current = asJsonList(result['items'])
          .map(asJsonMap)
          .where((value) => value['id'].toString() == id)
          .firstOrNull;
      if (current == null || current['liked'] is! bool) {
        throw const OmoSiteException('unconfirmed');
      }
      setState(() {
        _uncertainLikes.remove(id);
        final index = _items.indexWhere(
          (value) => value['id'].toString() == id,
        );
        if (index >= 0) {
          _items[index] = {...row, ...current, '_offset': row['_offset']};
        }
        if (!refreshOnly && current['liked'] != wanted) {
          _likeErrors[id] = writeError ?? const OmoSiteException('unconfirmed');
        }
      });
    } catch (error) {
      if (ownsReadback()) {
        setState(() {
          _uncertainLikes.add(id);
          _likeErrors[id] =
              writeError ??
              (error is OmoSiteException &&
                      const {
                        'signedOut',
                        'verification',
                        'notReady',
                        'permissionDenied',
                      }.contains(error.kind)
                  ? error
                  : const OmoSiteException('unconfirmed'));
        });
      }
    } finally {
      if (mounted && route?.isActive != false) {
        setState(() => _liking.remove(id));
      }
    }
  }

  void _section(bool work) {
    if (work == _work) return;
    setState(() {
      _clearThreadState();
      _work = work;
    });
    _load();
  }

  String _plain(Object? value) =>
      (html.parseFragment(apiVideoText(value, 10000)).text ?? '').trim();

  @override
  Widget build(BuildContext context) {
    final content = _buildList(context);
    if (_inline) return content;
    return SizedBox(
      height: widget.embedded ? null : MediaQuery.sizeOf(context).height * .78,
      child: Column(
        children: [
          if (!widget.embedded)
            ListTile(
              title: Text(
                t.videoCommunity.comments,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              trailing: IconButton(
                tooltip: t.common.close,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          if (!widget.commentsOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    enabled: widget.episodeId.isNotEmpty,
                    label: Text(t.videoSource.episodeComments),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(t.videoLibrary.workDiscussion),
                  ),
                ],
                selected: {_work},
                onSelectionChanged: (v) => _section(v.single),
              ),
            ),
          if (_items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  t.videoSource.loadedComments(count: _items.length),
                  style: _secondaryStyle(context),
                ),
              ),
            ),
          Expanded(child: content),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextButton.icon(
                key: const ValueKey('omo-discussion-website'),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onSurfaceVariant,
                  minimumSize: const Size(44, 44),
                  textStyle: Theme.of(context).textTheme.labelMedium,
                ),
                onPressed: () =>
                    _open(_work ? widget.discussion : widget.website),
                icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                label: Text(
                  widget.commentsOnly
                      ? t.videoLibrary.openWebsite
                      : t.videoSource.continueDiscussion,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    if (_items.isEmpty && _loading) {
      const progress = LinearProgressIndicator();
      return _inline
          ? progress
          : const Align(alignment: Alignment.topCenter, child: progress);
    }
    if (_items.isEmpty && _error != null) {
      final action = TextButton(onPressed: _load, child: Text(t.common.retry));
      return _inline
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(omoSiteError(_error)), action],
            )
          : ApiVideoEmpty(title: omoSiteError(_error), action: action);
    }
    if (_items.isEmpty && !_more) {
      if (_inline) {
        return widget._replyPreviews.isEmpty
            ? Text(t.comments.noReplies, style: _secondaryStyle(context))
            : const SizedBox.shrink();
      }
      return ApiVideoEmpty(title: t.videoSource.noDiscussion);
    }
    final previewId = widget._replyPreviews.firstOrNull?['id'];
    final visible = previewId == null
        ? _items
        : _items.where((row) => row['id']?.toString() != previewId).toList();
    final showFooter = _more || _unmapped > 0 || _error != null || _loading;
    return ListView.separated(
      primary: false,
      controller: _scroll,
      shrinkWrap: _inline,
      physics: _inline ? const NeverScrollableScrollPhysics() : null,
      padding: _inline
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(
              CommentRow.pageInset,
              0,
              CommentRow.pageInset,
              12,
            ),
      itemCount: visible.length + (showFooter ? 1 : 0),
      separatorBuilder: (_, _) => Padding(
        padding: EdgeInsetsDirectional.only(
          start: _inline ? CommentRow.replyBodyIndent : CommentRow.bodyIndent,
        ),
        child: const Divider(height: 1),
      ),
      itemBuilder: (context, index) {
        if (index < visible.length) return _commentRow(context, visible[index]);
        return Column(
          children: [
            if (_unmapped > 0) Text(t.videoSource.siteListFallback),
            if (_error != null) Text(omoSiteError(_error)),
            if (_loading && !_more) const LinearProgressIndicator(),
            if (_error != null && !_more)
              TextButton(onPressed: _load, child: Text(t.common.retry)),
            if (_more)
              TextButton.icon(
                onPressed: _loading ? null : () => _load(append: true),
                icon: _loading
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more_rounded, size: 18),
                label: Text(
                  _inline ? t.comments.loadMoreReplies : t.common.nextPage,
                ),
              ),
          ],
        );
      },
    );
  }

  TextStyle? _secondaryStyle(BuildContext context) {
    final theme = Theme.of(context);
    return theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
  }

  Widget _commentRow(BuildContext context, Map<String, dynamic> row) {
    final id = row['id'].toString();
    final date = _plain(row['createdAt']);
    final previews = asJsonList(row['previewReplies'])
        .map(asJsonMap)
        .where((reply) => _plain(reply['text']).isNotEmpty)
        .toList();
    final preview = previews.firstOrNull;
    final replies = math.max(apiVideoInt(row['replies'], -1), previews.length);
    final canExpand = !_work && !_inline && replies > 0 && id.isNotEmpty;
    final expanded = _expandedReplies.contains(id);
    return CommentRow(
      key: ValueKey(id),
      avatar: _avatar(row),
      author: _plain(row['author']),
      body: _plain(row['text']),
      time: date.length >= 16 ? date.substring(0, 16) : date,
      isReply: _inline,
      action: _rowAction(context, row),
      thread: canExpand || _likeErrors.containsKey(id)
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_likeErrors[id] case final error?)
                  Text(
                    _likeError(error),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (canExpand) ...[
                  if (preview != null)
                    CommentReplyRail(
                      child: CommentRow(
                        avatar: _avatar(preview),
                        author: _plain(preview['author']),
                        body: _plain(preview['text']),
                        time: '',
                        isReply: true,
                      ),
                    ),
                  CommentReplyToggle(
                    key: ValueKey('omo-comment.replies.$id'),
                    expanded: expanded,
                    count: apiVideoInt(row['replies'], -1),
                    onPressed: () => setState(() {
                      if (expanded) {
                        _expandedReplies.remove(id);
                      } else {
                        _expandedReplies.add(id);
                      }
                    }),
                  ),
                  if (expanded)
                    CommentReplyRail(
                      child: OmoDiscussionPanel._replies(
                        id,
                        previews,
                        key: ValueKey((widget.vodId, widget.episodeId, id)),
                        client: widget.client,
                        vodId: widget.vodId,
                        episodeId: widget.episodeId,
                        website: widget.website,
                        discussion: widget.discussion,
                      ),
                    ),
                ],
              ],
            )
          : null,
    );
  }

  Widget _avatar(Map<String, dynamic> row) {
    final avatar = _plain(row['avatar']);
    final uri = avatar.isEmpty ? null : Uri.tryParse(avatar);
    return ClipOval(
      child: VideoThumbnail(
        url: uri == null ? '' : widget.client.home.resolveUri(uri).toString(),
        referrer: widget.client.home,
        cacheWidth: 108,
        retryOnTap: false,
        placeholderIcon: Icons.person_outline_rounded,
      ),
    );
  }

  Widget? _rowAction(BuildContext context, Map<String, dynamic> row) {
    if (_work) {
      final url = apiVideoHttps(row['url'], origin: widget.client.home);
      if (url == null) return null;
      return IconButton(
        tooltip: t.common.open,
        onPressed: () => _open(url),
        icon: const Icon(Icons.forum_outlined, size: 18),
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          visualDensity: VisualDensity.standard,
        ),
      );
    }
    final likes = apiVideoInt(row['likes'], -1);
    if (likes < 0) return null;
    final colors = Theme.of(context).colorScheme;
    final id = row['id'].toString();
    final selected = row['liked'] == true;
    final uncertain = _uncertainLikes.contains(id) || row['liked'] is! bool;
    return Tooltip(
      message: uncertain
          ? t.common.retry
          : selected
          ? t.videoCommunity.liked
          : t.videoCommunity.like,
      child: TextButton.icon(
        key: ValueKey('omo-comment.like.$id'),
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          foregroundColor: selected ? colors.primary : colors.onSurfaceVariant,
          visualDensity: VisualDensity.standard,
        ),
        onPressed: _liking.contains(id) ? null : () => _like(row),
        icon: _liking.contains(id)
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                uncertain
                    ? Icons.refresh_rounded
                    : selected
                    ? Icons.thumb_up_rounded
                    : Icons.thumb_up_outlined,
                size: 18,
              ),
        label: Text('$likes'),
      ),
    );
  }

  String _likeError(Object error) {
    if (error is OmoSiteException &&
        error.sourceNotice != null &&
        error.sourceNotice!.isNotEmpty) {
      return error.sourceNotice!;
    }
    return switch (error) {
      OmoSiteException(kind: 'permissionDenied') => t.error.permissionDenied,
      OmoSiteException(kind: 'rejected') => t.videoCommunity.rejected,
      OmoSiteException(kind: 'unconfirmed') => t.videoSource.actionUnconfirmed,
      _ => omoSiteError(error),
    };
  }
}
