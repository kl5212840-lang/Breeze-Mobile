import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/widgets/task_dialog.dart';

Future<List<String>?> showBlockKeywordDialog(
  BuildContext context, {
  required String title,
  required String scope,
  required String inputHint,
  required String duplicateMessage,
  required List<String> initial,
  String Function(String)? matchKey,
}) => showDialog<List<String>>(
  context: context,
  builder: (_) => _BlockKeywordDialog(
    title: title,
    scope: scope,
    inputHint: inputHint,
    duplicateMessage: duplicateMessage,
    initial: List.of(initial),
    matchKey: matchKey,
  ),
);

class _BlockKeywordDialog extends StatefulWidget {
  const _BlockKeywordDialog({
    required this.title,
    required this.scope,
    required this.inputHint,
    required this.duplicateMessage,
    required this.initial,
    this.matchKey,
  });

  final String title;
  final String scope;
  final String inputHint;
  final String duplicateMessage;
  final List<String> initial;
  final String Function(String)? matchKey;

  @override
  State<_BlockKeywordDialog> createState() => _BlockKeywordDialogState();
}

class _BlockKeywordDialogState extends State<_BlockKeywordDialog> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final _draft = [...widget.initial];

  String _key(String word) => widget.matchKey?.call(word) ?? word;

  bool _canAdd(String word) {
    final key = _key(word);
    return key.isNotEmpty && !_draft.any((existing) => _key(existing) == key);
  }

  void _add() {
    final word = _input.text.trim();
    if (!_canAdd(word)) return;
    setState(() {
      _draft.add(word);
      _input.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final word = _input.text.trim();
    final canAdd = _canAdd(word);
    final duplicate = _key(word).isNotEmpty && !canAdd;
    final next = [..._draft, if (canAdd) word];
    final corner = BorderRadius.circular(12);
    final fieldColor = colors.surfaceContainerHighest.withValues(alpha: .58);
    final fieldBorder = OutlineInputBorder(
      borderRadius: corner,
      borderSide: BorderSide.none,
    );
    final actionSize = IconButton.styleFrom(
      minimumSize: const Size(48, 48),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
    );

    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    return TaskDialogSurface(
      insetPadding: EdgeInsets.symmetric(
        horizontal: 24,
        vertical: keyboardVisible ? 8 : 24,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 400,
          maxWidth: 400,
          maxHeight: 520,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final panelBudget =
                180 + MediaQuery.textScalerOf(context).scale(56);
            final compact = constraints.maxHeight < panelBudget;
            final heading = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  namesRoute: true,
                  child: Text(widget.title, style: theme.textTheme.titleLarge),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.scope,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            );

            final words = TextFieldTapRegion(
              child: Container(
                key: const ValueKey('block-keyword-list'),
                width: double.infinity,
                constraints: BoxConstraints(maxHeight: compact ? 144 : 248),
                decoration: BoxDecoration(
                  color: fieldColor,
                  borderRadius: corner,
                ),
                clipBehavior: Clip.antiAlias,
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.all(8),
                    child: _draft.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              t.settings.maskedKeywordsEmpty,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          )
                        : Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final (index, rule) in _draft.indexed)
                                Material(
                                  color: colors.secondaryContainer,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Padding(
                                          padding:
                                              const EdgeInsetsDirectional.only(
                                                start: 12,
                                                top: 6,
                                                bottom: 6,
                                              ),
                                          child: Text(
                                            rule,
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: colors
                                                      .onSecondaryContainer,
                                                ),
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: t.searchResult
                                            .bikaRemoveBlockRule(rule: rule),
                                        style: actionSize,
                                        onPressed: () => setState(
                                          () => _draft.removeAt(index),
                                        ),
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 17,
                                        ),
                                        color: colors.onSecondaryContainer,
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),
              ),
            );
            final input = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 8,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('block-keyword-input'),
                        controller: _input,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          hintText: widget.inputHint,
                          filled: true,
                          fillColor: fieldColor,
                          isDense: true,
                          constraints: const BoxConstraints(minHeight: 48),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          border: fieldBorder,
                          enabledBorder: fieldBorder,
                          focusedBorder: fieldBorder.copyWith(
                            borderSide: BorderSide(color: colors.primary),
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                        onEditingComplete: () {},
                        onSubmitted: (_) => _add(),
                      ),
                    ),
                    TextFieldTapRegion(
                      child: IconButton.filledTonal(
                        key: const ValueKey('block-keyword-add'),
                        tooltip: t.common.add,
                        style: actionSize,
                        onPressed: canAdd ? _add : null,
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ),
                  ],
                ),
                if (duplicate)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        widget.duplicateMessage,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.error,
                        ),
                      ),
                    ),
                  ),
              ],
            );
            final body = Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  heading,
                  const SizedBox(height: 12),
                  if (compact) words else Flexible(child: words),
                  const SizedBox(height: 12),
                  input,
                ],
              ),
            );
            final buttonSize = const Size(64, 44);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: compact ? SingleChildScrollView(child: body) : body,
                ),
                Divider(height: 1, color: colors.outlineVariant),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: 8,
                    overflowSpacing: 4,
                    children: [
                      TextButton(
                        style: TextButton.styleFrom(minimumSize: buttonSize),
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(t.common.cancel),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(minimumSize: buttonSize),
                        onPressed: listEquals(widget.initial, next)
                            ? null
                            : () => Navigator.of(context).pop(next),
                        child: Text(t.common.save),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
