import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';

class CommentRow extends StatelessWidget {
  const CommentRow({
    super.key,
    required this.avatar,
    required this.author,
    required this.body,
    required this.time,
    this.isReply = false,
    this.action,
    this.thread,
  });

  static const pageInset = 16.0;
  static const avatarSize = 36.0;
  static const replyAvatarSize = 24.0;
  static const bodyIndent = avatarSize + 12;
  static const replyBodyIndent = replyAvatarSize + 8;

  final Widget avatar;
  final String author;
  final String body;
  final String time;
  final bool isReply;
  final Widget? action;
  final Widget? thread;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.colorScheme.onSurfaceVariant;
    final text = theme.textTheme;
    final diameter = isReply ? replyAvatarSize : avatarSize;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: isReply ? 4 : 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(dimension: diameter, child: avatar),
          SizedBox(width: isReply ? 8 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (author.isNotEmpty) ...[
                  Text(
                    author,
                    style: (isReply ? text.labelMedium : text.labelLarge)
                        ?.copyWith(
                          color: secondary,
                          fontWeight: FontWeight.w500,
                        ),
                  ),
                  SizedBox(height: isReply ? 2 : 4),
                ],
                SelectableText(
                  body,
                  style: (isReply ? text.bodySmall : text.bodyMedium)?.copyWith(
                    color: isReply ? secondary : theme.colorScheme.onSurface,
                    height: 1.45,
                  ),
                ),
                if (time.isNotEmpty || action != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: SizedBox(
                      width: double.infinity,
                      child: OverflowBar(
                        alignment: time.isEmpty
                            ? MainAxisAlignment.end
                            : MainAxisAlignment.spaceBetween,
                        overflowAlignment: OverflowBarAlignment.end,
                        spacing: 8,
                        children: [
                          if (time.isNotEmpty)
                            Text(
                              time,
                              style: text.bodySmall?.copyWith(color: secondary),
                            ),
                          ?action,
                        ],
                      ),
                    ),
                  ),
                ?thread,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CommentReplyToggle extends StatelessWidget {
  const CommentReplyToggle({
    super.key,
    required this.expanded,
    required this.onPressed,
    this.count,
  });

  final bool expanded;
  final VoidCallback? onPressed;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final label = expanded
        ? t.comments.collapseReplies
        : (count != null && count! > 0)
        ? t.comments.replyCount(count: count!)
        : t.videoCommunity.viewReplies;
    return Semantics(
      expanded: expanded,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: const EdgeInsetsDirectional.only(end: 8),
          visualDensity: VisualDensity.standard,
          textStyle: Theme.of(context).textTheme.labelMedium,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label)),
            const SizedBox(width: 4),
            Icon(
              expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }
}

class CommentReplyRail extends StatelessWidget {
  const CommentReplyRail({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: BorderDirectional(
        start: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
    ),
    child: Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: child,
    ),
  );
}
