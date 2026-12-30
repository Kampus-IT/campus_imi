import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'indoor_map_screen.dart' show NavGraph;
import 'map_data.dart';
import '../utils/map_room_catalog.dart';

typedef Stop = (int, String);
typedef Leg = ({Stop from, Stop to, List<Offset> line, String instruction});

CollectionReference<Map<String, dynamic>> mapDocs(String building) =>
    FirebaseFirestore.instance.collection('buildings').doc(building).collection('rooms');

String roomDoc(int floor, String id) => 'f${floor}_$id';

class MapMark {
  final MapBuilding building;
  final int floor;
  final String room;
  const MapMark(this.building, this.floor, this.room);

  Uri get url => Uri.https('kampus-it.github.io', '/campus_imi/',
      {'map': building.id, 'floor': '$floor', 'room': room});

  static Future<MapMark?> parse(Uri uri) async {
    if (uri.scheme != 'https' || uri.host != 'kampus-it.github.io' ||
        uri.path != '/campus_imi/' || uri.hasPort || uri.userInfo.isNotEmpty) return null;
    final q = uri.queryParameters;
    final b = mapBuildingById(q['map'] ?? '');
    final f = int.tryParse(q['floor'] ?? '');
    final id = q['room'];
    if (b == null || f == null || !b.floors.contains(f) || id == null) return null;
    final catalog = await MapRoomCatalog.load(b.id, [f]);
    if (catalog.find(id, floor: f)?.number != id) return null;
    return MapMark(b, f, id);
  }
}

// A verified link is bidirectional. A horizontal link certifies the actual
// graph path, a vertical link represents one continuous ride or stairway.
class MapLink {
  final Stop a, b;
  final String kind, label;
  const MapLink(this.a, this.b, this.kind, this.label);

  Map<String, dynamic> get data => {'f': a.$1, 'a': a.$2, 'g': b.$1,
      'b': b.$2, 'kind': kind, 'label': label};

  static List<MapLink> decode(Object? raw) {
    final links = <MapLink>[];
    if (raw is List) {
      for (final item in raw) {
        if (item case {'f': int f, 'a': String a, 'g': int g, 'b': String b,
            'kind': String k, 'label': String name}) {
          if (name.trim().isEmpty || (f == g && a == b)) continue;
          if (f == g ? k != 'passage' : !['stairs', 'lift', 'ramp'].contains(k)) continue;
          if (k != 'stairs' && [a,b].any((x) => x.startsWith('stairs-'))) continue;
          links.add(MapLink((f,a), (g,b), k, name));
        }
      }
    }
    return links;
  }
}

List<Leg>? campusPath(Map<int, NavGraph> graphs, List<MapLink> links,
    Stop start, Stop end, {required bool stepFree}) {
  bool valid(Stop s) => graphs[s.$1]?.has(s.$2) == true;
  if (!valid(start) || !valid(end) || start == end) return null;
  final edges = <Stop, List<Leg>>{};
  void add(Stop a, Stop b, List<Offset> line, String instruction) {
    (edges[a] ??= []).add((from:a, to:b, line:line, instruction:instruction));
  }
  final stops = {start,end};
  for (final link in links) {
    if (!valid(link.a) || !valid(link.b) || (stepFree && link.kind == 'stairs')) continue;
    for (final (a,b) in [(link.a,link.b),(link.b,link.a)]) {
      if (a.$1 == b.$1) {
        final path = graphs[a.$1]!.route(a.$2,b.$2);
        if (path != null) add(a,b,path,link.label);
      } else {
        final type = const {'lift':'Лифт','ramp':'Пандус','stairs':'Лестница'}[link.kind];
        add(a,b,[], '$type · ${link.label} → ${b.$1} этаж');
      }
      stops.addAll([a,b]);
    }
  }
  final dist = <Stop,double>{start:0};
  final prev = <Stop,Leg>{};
  while (stops.isNotEmpty) {
    final here = stops.reduce((a,b) =>
        (dist[a] ?? double.infinity) <= (dist[b] ?? double.infinity) ? a : b);
    if (!dist.containsKey(here)) return null;
    if (here == end) break;
    stops.remove(here);
    if (!stepFree) {
      for (final next in stops.where((s) => s.$1 == here.$1)) {
        final path = graphs[here.$1]!.route(here.$2,next.$2);
        if (path != null) add(here,next,path,'');
      }
    }
    for (final edge in edges[here] ?? const <Leg>[]) {
      if (!stops.contains(edge.to)) continue;
      final p = edge.line;
      var cost = p.isEmpty ? 150.0 * (here.$1-edge.to.$1).abs() : 0.0;
      for (var i=1; i<p.length; i++) { cost += (p[i]-p[i-1]).distance; }
      final value = dist[here]! + cost;
      if (value < (dist[edge.to] ?? double.infinity)) {
        dist[edge.to] = value;
        prev[edge.to] = edge;
      }
    }
  }
  final result = <Leg>[];
  for (var at=end; at!=start; at=prev[at]!.from) {
    result.add(prev[at]!);
  }
  return result.reversed.toList();
}
