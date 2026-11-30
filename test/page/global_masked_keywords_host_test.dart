import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/setting/global/widgets.dart';

import '../test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TestObjectBoxHelper.setUpTestObjectBox);
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);

  testWidgets(
    'keyword drafts cancel cleanly and merge with newer saved settings',
    (tester) async {
      final cubit = GlobalSettingCubit()
        ..updateALl(const GlobalSettingState(maskedKeywords: ['one', 'two']));
      addTearDown(cubit.close);
      await tester.pumpWidget(
        BlocProvider.value(
          value: cubit,
          child: MaterialApp(
            home: Scaffold(body: Builder(builder: editMaskedKeywords)),
          ),
        ),
      );
      await tester.tap(find.text(t.settings.maskedKeywords));
      await tester.pumpAndSettle();

      Finder remove(String word) =>
          find.byTooltip(t.searchResult.bikaRemoveBlockRule(rule: word));

      await tester.tap(remove('one'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'discard');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(remove('discard'), findsOneWidget);
      expect(cubit.state.maskedKeywords, ['one', 'two']);
      await tester.tap(find.text(t.common.cancel));
      await tester.pumpAndSettle();

      await tester.tap(find.text(t.settings.maskedKeywords));
      await tester.pumpAndSettle();
      expect(remove('one'), findsOneWidget);
      expect(remove('discard'), findsNothing);
      await tester.tap(remove('one'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'draft');
      cubit.updateState(
        (current) => current.copyWith(
          maskedKeywords: ['one', 'restored'],
          readSetting: current.readSetting.copyWith(readMode: 2),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('block-keyword-add')));
      await tester.pumpAndSettle();
      expect(cubit.state.maskedKeywords, ['one', 'restored']);
      await tester.tap(find.text(t.common.save));
      await tester.pumpAndSettle();

      final reloaded = GlobalSettingCubit();
      addTearDown(reloaded.close);
      await reloaded.initBox();
      expect(reloaded.state.maskedKeywords, ['restored', 'draft']);
      expect(reloaded.state.readSetting.readMode, 2);
    },
  );
}
