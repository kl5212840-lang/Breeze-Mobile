import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/source_shell/source_return_preferences.dart';
import 'package:zephyr/page/setting/common/setting_ui.dart';
import 'package:zephyr/widgets/interface_symbol.dart';
import 'package:zephyr/widgets/toast.dart';

class SourceReturnModeTile extends StatefulWidget {
  const SourceReturnModeTile({super.key});

  @override
  State<SourceReturnModeTile> createState() => _SourceReturnModeTileState();
}

class _SourceReturnModeTileState extends State<SourceReturnModeTile> {
  @override
  void initState() {
    super.initState();
    unawaited(SourceReturnPreferences.load());
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: SourceReturnPreferences.changes,
    builder: (context, mode, _) => SettingChoiceTile<SourceReturnMode>(
      leading: const InterfaceSymbol(
        symbol: 'arrow.turn.up.left',
        fallback: Icons.keyboard_return_rounded,
      ),
      title: t.sourceShell.returnMode,
      value: mode,
      items: {
        SourceReturnMode.byFunction: t.sourceShell.returnByFunction,
        SourceReturnMode.stepByStep: t.sourceShell.returnStepByStep,
      },
      optionDetails: {
        SourceReturnMode.byFunction: t.sourceShell.returnByFunctionHint,
        SourceReturnMode.stepByStep: t.sourceShell.returnStepByStepHint,
      },
      onChanged: (value) async {
        try {
          await SourceReturnPreferences.setMode(value);
        } catch (_) {
          if (context.mounted) {
            showErrorToast(t.sourceShell.returnModeSaveFailed);
          }
        }
      },
    ),
  );
}
