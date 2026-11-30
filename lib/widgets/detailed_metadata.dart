import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/video/video_interaction.dart';
import 'package:zephyr/widgets/app_interface_style.dart';

typedef DetailedMetadataField = ({String label, String value});

/// Reads locally available fields after the opened sheet has painted.
typedef DetailedMetadataPrefill =
    List<DetailedMetadataField> Function(List<DetailedMetadataField> existing);

/// Resolves the full ordered snapshot, including any surviving local fields.
typedef DetailedMetadataLoader =
    Future<List<DetailedMetadataField>> Function(
      List<DetailedMetadataField> existing,
    );

/// A separate information target keeps the row's existing open and select
/// gestures while giving abbreviated fields a readable, untruncated view.
class DetailedMetadata extends StatelessWidget {
  const DetailedMetadata({
    super.key,
    required this.title,
    required this.fields,
    required this.child,
    this.additional,
    this.prefillDetails,
    this.loadDetails,
  });

  final String title;
  final List<DetailedMetadataField> fields;
  final WidgetBuilder? additional;
  final DetailedMetadataPrefill? prefillDetails;
  final DetailedMetadataLoader? loadDetails;
  final Widget child;
  static double actionExtentOf(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.android ? 48 : 44;

  Future<void> _open(BuildContext context) {
    final root = Navigator.of(context, rootNavigator: true);
    final media = MediaQuery.of(root.context);
    final available =
        media.size.height - media.padding.vertical - media.viewInsets.bottom;
    final initialFields = List<DetailedMetadataField>.unmodifiable(fields);
    return showVideoTaskSheet<void>(
      context: context,
      // Main and plugin tab bars can sit above the row's own Navigator.
      useRootNavigator: true,
      systemStyle: AppInterfaceStyleScope.usesSystem(context),
      // Read from the host before the modal route removes its top inset.
      portraitMaxHeight: media.orientation == Orientation.portrait
          ? (available * .42).clamp(0.0, 600.0)
          : 600,
      builder: (context) => VideoSizeTransition(
        child: _DetailedMetadataSheet(
          title: title,
          fields: initialFields,
          additional: additional,
          prefillDetails: prefillDetails,
          loadDetails: loadDetails,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      fields.isEmpty &&
          additional == null &&
          prefillDetails == null &&
          loadDetails == null
      ? child
      : Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: child),
            IconButton(
              tooltip: t.download.workDetails,
              onPressed: () => _open(context),
              constraints: BoxConstraints.tightFor(
                width: actionExtentOf(context),
                height: actionExtentOf(context),
              ),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.standard,
              icon: const Icon(Icons.info_outline, size: 19),
            ),
          ],
        );
}

class _DetailedMetadataSheet extends StatefulWidget {
  const _DetailedMetadataSheet({
    required this.title,
    required this.fields,
    required this.additional,
    required this.prefillDetails,
    required this.loadDetails,
  });

  final String title;
  final List<DetailedMetadataField> fields;
  final WidgetBuilder? additional;
  final DetailedMetadataPrefill? prefillDetails;
  final DetailedMetadataLoader? loadDetails;

  @override
  State<_DetailedMetadataSheet> createState() => _DetailedMetadataSheetState();
}

class _DetailedMetadataSheetState extends State<_DetailedMetadataSheet> {
  var _supplemental = <DetailedMetadataField>[];
  bool _loading = false;
  bool _failed = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    final prefill = widget.prefillDetails;
    if (prefill == null) {
      _loadDetails();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _closed) return;
        try {
          final fields = _supplementalFields(prefill(widget.fields));
          if (fields.isNotEmpty) setState(() => _supplemental = fields);
        } catch (_) {
          // Optional local enrichment can be unavailable while the loader
          // still has another way to fill the sheet.
        }
        _loadDetails();
      });
    }
  }

  List<DetailedMetadataField> _supplementalFields(
    List<DetailedMetadataField> candidates,
  ) {
    DetailedMetadataField identity(DetailedMetadataField field) =>
        (label: field.label.trim(), value: field.value.trim());

    final seen = widget.fields.map(identity).toSet();
    return [
      for (final field in candidates)
        if (field.value.trim().isNotEmpty && seen.add(identity(field))) field,
    ];
  }

  Future<void> _loadDetails() async {
    final load = widget.loadDetails;
    if (load == null || _loading || _closed) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final details = await load(
        List.unmodifiable([...widget.fields, ..._supplemental]),
      );
      if (!mounted || _closed) return;
      setState(() {
        _supplemental = _supplementalFields([...details, ..._supplemental]);
        _loading = false;
      });
    } catch (_) {
      if (!mounted || _closed) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Widget _field(
    BuildContext context,
    DetailedMetadataField field, {
    Key? key,
  }) => Padding(
    key: key,
    padding: const EdgeInsets.only(top: 12),
    child: field.label == t.comicInfo.description
        ? _MetadataSynopsis(text: field.value)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (field.label.isNotEmpty)
                Text(
                  field.label,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              Text(field.value, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
  );

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) _closed = true;
    },
    child: SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 4, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      t.download.workDetails,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: t.common.close,
                  onPressed: Navigator.of(context).pop,
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  visualDensity: VisualDensity.standard,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              children: [
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                for (final field in widget.fields) _field(context, field),
                if (widget.additional case final builder?) builder(context),
                if (_supplemental.isNotEmpty || _loading || _failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: Text(
                      t.comicWorkMetadata.supplementary,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (final field in _supplemental)
                  _field(context, field, key: ValueKey(field)),
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        t.common.loading,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                if (_failed)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          t.common.loadingFailed,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                      TextButton(
                        onPressed: _loadDetails,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          visualDensity: VisualDensity.standard,
                        ),
                        child: Text(t.common.retry),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _MetadataSynopsis extends StatefulWidget {
  const _MetadataSynopsis({required this.text});

  final String text;

  @override
  State<_MetadataSynopsis> createState() => _MetadataSynopsisState();
}

class _MetadataSynopsisState extends State<_MetadataSynopsis> {
  static const _previewLines = 3;
  static final _actionStyle = TextButton.styleFrom(
    minimumSize: const Size(44, 44),
    visualDensity: VisualDensity.standard,
  );
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(theme.textTheme.bodyMedium);
    return LayoutBuilder(
      builder: (context, constraints) {
        final preview = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: _previewLines,
          ellipsis: '…',
        )..layout(maxWidth: constraints.maxWidth);
        final hasMore = preview.didExceedMaxLines;
        preview.dispose();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  t.comicInfo.description,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (hasMore)
                  Semantics(
                    expanded: _expanded,
                    child: TextButton.icon(
                      style: _actionStyle,
                      onPressed: () => setState(() => _expanded = !_expanded),
                      icon: VideoDisclosureIndicator(
                        expanded: _expanded,
                        size: 18,
                      ),
                      label: Text(
                        _expanded
                            ? t.videoPlayback.collapseDescription
                            : t.videoPlayback.expandDescription,
                      ),
                    ),
                  ),
              ],
            ),
            VideoSizeTransition(
              alignment: AlignmentDirectional.topStart,
              child: Text(
                widget.text,
                style: style,
                maxLines: _expanded ? null : _previewLines,
                overflow: _expanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
              ),
            ),
          ],
        );
      },
    );
  }
}
