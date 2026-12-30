import 'package:flutter_test/flutter_test.dart';
import 'package:campus_imi/screens/indoor_map_screen.dart';
import 'package:campus_imi/screens/map_paths.dart';
import 'package:campus_imi/screens/map_data.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('QR uses exact catalog entry and floor', () async {
    final mark = MapMark(kMapBuildings.first,1,'152');
    expect((await MapMark.parse(mark.url))?.room,'152');
    expect(await MapMark.parse(mark.url.replace(host:'example.org')),isNull);
    expect(await MapMark.parse(MapMark(mark.building,7,'152').url),isNull);
    expect(await MapMark.parse(MapMark(mark.building,1,'_paths').url),isNull);
  });
  test('same stair IDs alone do not connect floors', () async {
    final graphs = {for (final f in [1,2,7])
      f:(await NavGraph.load('assets/maps/ammosov_f${f}_nav.json'))!};
    const start = (1,'152'), end = (7,'752');
    const links = [
      MapLink((1,'stairs-2'),(2,'stairs-2'),'stairs','A'),
      MapLink((2,'stairs-2'),(7,'stairs-2'),'stairs','B'),
    ];
    expect(campusPath(graphs,[],start,end,stepFree:false),isNull);
    expect(campusPath(graphs,links,start,end,stepFree:true),isNull);
    final legs = campusPath(graphs,links,end,start,stepFree:false)!;
    expect(legs.first.from,end);
    expect(legs.last.to,start);
    expect(legs.where((l)=>l.line.isEmpty).length,2);
    expect(MapLink.decode([{'f':1,'g':7,'a':'stairs-2','b':'stairs-2',
      'kind':'lift','label':'invalid'}]),isEmpty);
    const fixture = [
      MapLink(start,(1,'150'),'passage','A'),
      MapLink((1,'150'),end,'lift','B'),
    ];
    expect(campusPath(graphs,[fixture.last],start,end,stepFree:true),isNull);
    expect(campusPath(graphs,fixture,start,end,stepFree:true),hasLength(2));
  });
}
