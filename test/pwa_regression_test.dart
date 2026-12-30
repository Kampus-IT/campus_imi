import 'package:campus_imi/models/lesson.dart';
import 'package:campus_imi/screens/indoor_map_screen.dart';
import 'package:campus_imi/services/cache_service.dart';
import 'package:campus_imi/widgets/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Lesson lesson(String id, String group) => Lesson(
  id: id, time: '08:30-10:00', subject: 'Математика',
  room: '101', teacher: 'Преподаватель', type: 'lecture',
  dayIndex: 0, group: group,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('map hit is correct after translate and scale', () {
    final room = RoomShape('101', Path()..addRect(const Rect.fromLTWH(20, 40, 50, 50)));
    final plan = FloorPlan(const Size(300, 300), [room], [], '');
    final transform = TransformationController(
      Matrix4.identity()..translate(100.0, 50.0)..scale(2.0),
    );
    addTearDown(transform.dispose);
    expect(plan.roomAtViewport(transform, const Offset(190, 180)), same(room));
    expect(plan.roomAtViewport(transform, const Offset(110, 60)), isNull);
    transform.value = Matrix4.identity()..translate(-15.0, 20.0)..scale(0.5);
    expect(plan.roomAtViewport(transform, const Offset(7.5, 52.5)), same(room));
  });

  test('Cyrillic group names do not share a cache key; IDs survive', () async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.saveLessons('ИВТ-26', [lesson('a', 'ИВТ-26')]);
    await CacheService.saveLessons('ПМИ-26', [lesson('b', 'ПМИ-26')]);
    expect((await CacheService.loadLessons('ИВТ-26')).single.id, 'a');
    expect((await CacheService.loadLessons('ПМИ-26')).single.id, 'b');
  });

  test('map lesson cache is isolated by building', () async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.saveMapLessons('ammosov', [lesson('a', 'A')]);
    await CacheService.saveMapLessons('guk', [lesson('b', 'B')]);
    expect((await CacheService.loadMapLessons('ammosov')).single.id, 'a');
    expect((await CacheService.loadMapLessons('guk')).single.id, 'b');
  });

  testWidgets('segmented controls respond at their actual centers', (tester) async {
    final taps = <int>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: AppSegmented(
        labels: const ['Первый', 'Второй'], index: 0, onChanged: taps.add,
      )),
    ));
    await tester.tap(find.text('Второй'));
    await tester.pump();
    await tester.tap(find.text('Первый'));
    expect(taps, [1, 0]);
  });
}
