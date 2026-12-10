import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/profile_picker.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _library = Profile(
  id: 1,
  kind: 'library',
  name: '节点库',
  autoUpdate: false,
  useProxyUpdate: false,
  baseExtraJson: '{}',
  sortOrder: -1,
  isActive: false,
);
const _current = Profile(
  id: 2,
  kind: 'subscription',
  name: '良心云',
  autoUpdate: false,
  useProxyUpdate: false,
  baseExtraJson: '{}',
  sortOrder: 0,
  isActive: true,
);
const _alternative = Profile(
  id: 3,
  kind: 'subscription',
  name: '备用订阅',
  autoUpdate: false,
  useProxyUpdate: false,
  baseExtraJson: '{}',
  sortOrder: 1,
  isActive: false,
);

/// Only the data boundary is synthetic; the actual picker and route build.
class _PickerRepo implements ProfileRepo {
  final nodeReads = <int>[];

  @override
  Future<List<Node>> nodesOf(int profileId) async {
    nodeReads.add(profileId);
    return const [];
  }

  @override
  Future<List<int>> libraryPickIds() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PickerState extends ChangeNotifier implements AppState {
  _PickerState({this.busy = false});

  @override
  final _PickerRepo repo = _PickerRepo();
  @override
  bool busy;
  @override
  int dataRevision = 0;
  @override
  List<Profile> profiles = [_library, _current, _alternative];
  @override
  Profile? active = _current;
  final activations = <int>[];

  void setBusy(bool value) {
    busy = value;
    notifyListeners();
  }

  @override
  Future<void> setActive(int id) async {
    activations.add(id);
    profiles = [
      for (final profile in profiles)
        profile.copyWith(isActive: profile.id == id),
    ];
    active = profiles.firstWhere((profile) => profile.id == id);
    dataRevision++;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _picker = find.byType(ProfilePickerButton);
final _panel = find.byType(ProfilePanelFrame);
Finder _sourceText(String text) =>
    find.descendant(of: _picker, matching: find.text(text));
Finder _panelText(String text) =>
    find.descendant(of: _panel, matching: find.text(text));

Future<void> _pump(
  WidgetTester t,
  _PickerState state, {
  String? label = '良心云',
  bool showManageAction = false,
  Size size = const Size(360, 640),
  double scale = 1,
  double? slotWidth,
  bool english = false,
}) async {
  final previousLanguage = L10n.english;
  L10n.english = english;
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(t.view.reset);
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    L10n.english = previousLanguage;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: MaterialApp(
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: PrismBridge(child: child!),
        ),
        home: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  width: slotWidth,
                  child: ProfilePickerButton(
                    label: label,
                    showManageAction: showManageAction,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets('named capsule opens the real picker and returns on close', (
    t,
  ) async {
    final state = _PickerState();
    await _pump(t, state, showManageAction: true);
    final source = _sourceText('良心云');
    final sourceRect = t.getRect(_picker);
    expect(find.byType(capsule.PopupAnchor), findsOneWidget);
    expect(state.repo.nodeReads, isEmpty);

    final gesture = await t.startGesture(t.getCenter(source));
    await t.pump();
    expect(_panel, findsOneWidget);
    final route = ModalRoute.of(t.element(_panel));
    expect(route, isA<capsule.AnchoredPopupRoute<void>>());
    await gesture.up();
    await t.pumpAndSettle();
    final popup = route! as capsule.AnchoredPopupRoute<void>;
    expect(popup.sourceImage?.value, isNotNull);
    expect(popup.anchorOf(), isNotNull);
    expect(_panelText(tr('整个节点库')), findsOneWidget);
    expect(_panelText('备用订阅'), findsOneWidget);
    expect(_panelText(tr('管理配置')), findsOneWidget);
    expect(state.repo.nodeReads, [1, 2, 3]);

    await t.tap(
      find.descendant(of: _panel, matching: find.byIcon(Icons.close_rounded)),
    );
    await t.pump();
    expect(popup.animation!.status, AnimationStatus.reverse);
    await t.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(source.hitTestable(), findsOneWidget);
    expect(t.getRect(_picker), sourceRect);

    await t.tap(source);
    await t.pumpAndSettle();
    expect(_panel, findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(source.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('busy named capsule cannot open until the state is released', (
    t,
  ) async {
    final state = _PickerState(busy: true);
    await _pump(t, state);
    final source = _sourceText('良心云');
    final button = find.descendant(
      of: _picker,
      matching: find.byType(prism.TextButton),
    );
    expect(t.widget<prism.TextButton>(button).onPressed, isNull);
    final gesture = await t.startGesture(t.getCenter(source));
    await t.pump();
    expect(_panel, findsNothing);
    await gesture.up();
    await t.pumpAndSettle();
    await t.tap(source);
    await t.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(state.repo.nodeReads, isEmpty);

    state.setBusy(false);
    await t.pumpAndSettle();
    expect(t.widget<prism.TextButton>(button).onPressed, isNotNull);
    await t.tap(source);
    await t.pumpAndSettle();
    expect(_panel, findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'named picker applies a choice once after returning to its source',
    (t) async {
      final state = _PickerState();
      await _pump(t, state);
      final source = _sourceText('良心云');
      await t.tap(source);
      await t.pumpAndSettle();
      expect(_panelText(tr('管理配置')), findsNothing);
      final route = ModalRoute.of(t.element(_panel))!;

      await t.tap(_panelText('备用订阅'));
      await t.pump();
      expect(route.animation!.status, AnimationStatus.reverse);
      expect(state.activations, isEmpty);
      await t.pumpAndSettle();
      expect(_panel, findsNothing);
      expect(state.activations, [_alternative.id]);
      expect(state.active?.id, _alternative.id);
      expect(source.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets(
      'long name at 3x stays usable in a narrow header slot at $size',
      (t) async {
        const name =
            'A very long subscription profile name for the home header';
        final state = _PickerState();
        await _pump(
          t,
          state,
          label: name,
          size: size,
          scale: 3,
          slotWidth: 112,
          english: true,
        );
        final source = _sourceText(name);
        final button = t.getRect(_picker);
        expect(button.width, lessThanOrEqualTo(112));
        expect(button.height, greaterThanOrEqualTo(44));
        final paragraph = t.renderObject<RenderParagraph>(
          find.descendant(of: source, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isTrue);
        expect(source.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);

        await t.tap(source);
        await t.pumpAndSettle();
        expect(_panel, findsOneWidget);
        final panel = t.getRect(_panel);
        expect(panel.left, greaterThanOrEqualTo(16));
        expect(panel.right, lessThanOrEqualTo(size.width - 16));
        expect(panel.top, greaterThanOrEqualTo(24));
        expect(panel.bottom, lessThanOrEqualTo(size.height - 24));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        expect(source.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('long names stay compact even without a narrow header slot', (
    t,
  ) async {
    const name = 'A very long subscription profile name for the home header';
    await _pump(t, _PickerState(), label: name, size: const Size(393, 852));

    final source = _sourceText(name);
    expect(t.getSize(_picker).width, lessThanOrEqualTo(112));
    expect(t.getSize(_picker).height, greaterThanOrEqualTo(44));
    final paragraph = t.renderObject<RenderParagraph>(
      find.descendant(of: source, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isTrue);
    await t.tap(source);
    await t.pumpAndSettle();
    expect(_panel, findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('omitting the label preserves the 44 by 44 arrow entry', (
    t,
  ) async {
    await _pump(t, _PickerState(), label: null);
    final arrow = find.byType(prism.IconButton);
    expect(
      t.widget<prism.IconButton>(arrow).style!.fixedSize,
      const Size.square(44),
    );
    expect(find.byIcon(Icons.unfold_more_rounded), findsOneWidget);
    await t.tap(arrow);
    await t.pumpAndSettle();
    expect(_panel, findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
