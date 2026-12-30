import 'package:campus_imi/screens/indoor_map_screen.dart';
import 'package:campus_imi/screens/map_data.dart';
import 'package:campus_imi/utils/map_room_catalog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all 22 bundled plans match their offline room catalogs', () async {
    var total = 0;
    for (final building in kMapBuildings) {
      final catalog = await MapRoomCatalog.load(building.id, building.floors);
      for (final floor in building.floors) {
        final plan = await loadFloorPlan('assets/maps/${building.id}_f$floor.svg');
        final ids = catalog.entries.where((r) => r.floor == floor)
            .map((r) => r.number).toSet();
        expect(ids, plan.rooms.map((r) => r.number).toSet(),
            reason: '${building.id}, floor $floor');
        expect(ids, isNotEmpty);
        total++;
      }
    }
    expect(total, 22);
  });

  test('search finds rooms on unloaded floors, suffixes and services', () async {
    final catalog = await MapRoomCatalog.load('ammosov', [1, 2, 3, 4, 5, 6, 7]);
    expect(catalog.entries.length, 346);
    expect(catalog.search('752', currentFloor: 1).first.floor, 7);
    expect(catalog.find('439А', floor: 4)?.number, '439a');
    expect(catalog.find('556-2')?.number, '556-2');
    expect(catalog.search('гардероб').map((r) => r.number),
        contains('mal-cloakroom'));
    expect(catalog.search('туалет', currentFloor: 5).first.floor, 5);
    expect(catalog.search(' '), isEmpty);
  });

  test('same-floor graph returns known route with no invented coordinates', () async {
    final graph = await NavGraph.load('assets/maps/ammosov_f1_nav.json');
    expect(graph, isNotNull);
    final path = graph!.route('152', '150');
    expect(path, isNotNull);
    expect(path!.first, graph.nodes['152']);
    expect(path.last, graph.nodes['150']);
    expect(graph.route('152', 'not-a-room'), isNull);
  });

  testWidgets('floor controls stay ordered and search selects a different floor',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    // Asset decoding can run outside the fake clock. Wait for the observable
    // UI state without waiting for an indeterminate animation to stop.
    Future<void> waitFor(Finder target) async {
      for (var frame = 0; frame < 100 && target.evaluate().isEmpty; frame++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(target, findsWidgets);
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.pumpWidget(const MaterialApp(home: IndoorMapScreen()));
    await waitFor(find.text('1 этаж · 2D'));
    final first = find.byKey(const ValueKey('map-floor-1'));
    final second = find.byKey(const ValueKey('map-floor-2'));
    expect(tester.getRect(first).right, lessThan(tester.getRect(second).left));
    await tester.tap(second);
    await waitFor(find.text('2 этаж · 2D'));
    expect(find.text('2 этаж · 2D'), findsOneWidget);
    expect(tester.getRect(first).right, lessThan(tester.getRect(second).left));

    await tester.enterText(find.byKey(const ValueKey('map-search')), '752');
    await waitFor(find.widgetWithText(ListTile, '752'));
    await tester.tap(find.widgetWithText(ListTile, '752').first);
    await waitFor(find.byKey(const ValueKey('map-room-752')));
    expect(find.text('7 этаж · 2D'), findsOneWidget);
    expect(find.byKey(const ValueKey('map-room-752')), findsOneWidget);
    expect(tester.takeException(), isNull);

    Future<void> mode(String label) async {
      await tester.tap(find.byKey(const ValueKey('map-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('map-room-752')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    const view = ValueKey('volume-viewport');
    await mode('2.5D · Изометрия');
    expect(find.text('7 этаж · 2.5D'), findsOneWidget);
    await tester.tap(find.byKey(view));
    await tester.pump();
    expect(find.byKey(const ValueKey('map-room-752')), findsOneWidget);
    await mode('3D · Вращение');
    await tester.drag(find.byKey(view),const Offset(48,16));
    await tester.pump();
    await tester.tap(find.byTooltip('Приблизить'));
    await tester.pump();
    await tester.tap(find.byKey(view));
    await tester.pump();
    expect(find.byKey(const ValueKey('map-room-752')), findsOneWidget);
    await tester.tap(find.byTooltip('Все этажи'));
    await waitFor(find.byTooltip('Один этаж'));
    await tester.tap(find.byTooltip('Один этаж'));
    await tester.pumpAndSettle();
    await mode('2D · План');
    expect(find.text('7 этаж · 2D'), findsOneWidget);
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('map-room-752')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
