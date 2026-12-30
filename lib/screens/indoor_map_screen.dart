// lib/screens/indoor_map_screen.dart
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'dart:ui' show FontFeature, FrameTiming;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path_drawing/path_drawing.dart';
import 'package:xml/xml.dart';

import '../models/lesson.dart';
import '../services/cache_service.dart';
import '../utils/room_index.dart';
import '../utils/map_room_catalog.dart';
import '../theme/app_theme.dart';
import 'map_data.dart';
import 'map_paths.dart';
import 'map_style.dart';

part 'map_volume.dart';

// ───────────────────────── Модели ─────────────────────────
class RoomShape {
  final String number;
  final Path path;
  RoomShape(this.number, this.path);
  late final Rect bounds = path.getBounds();
  Offset get center => bounds.center;
}

class MapLabel {
  final String text;
  final Offset pos;
  final double rotation;
  MapLabel(this.text, this.pos, this.rotation);
}

class FloorPlan {
  final Size size;
  final List<RoomShape> rooms;
  final List<MapLabel> labels;
  final String svg;
  FloorPlan(this.size, this.rooms, this.labels, this.svg);

  RoomShape? roomAt(Offset p) {
    for (final r in rooms) {
      if (r.bounds.contains(p) && r.path.contains(p)) return r;
    }
    return null;
  }

  RoomShape? roomAtViewport(TransformationController controller, Offset viewportPoint) {
    return roomAt(controller.toScene(viewportPoint));
  }

  RoomShape? byNumber(String n) {
    for (final r in rooms) {
      if (r.number == n) return r;
    }
    return null;
  }
}

class RoomInfo {
  final String title;
  final String description;
  final String department;
  final bool closed;
  RoomInfo({required this.title, this.closed = false, this.description = '', this.department = ''});
}

class Suggestion {
  final String label;
  final String subtitle;
  final String room;
  final bool isTeacher;
  final int? floor;
  Suggestion(this.label, this.subtitle, this.room, {this.isTeacher = false, this.floor});
}

// ───────────────────────── Загрузка SVG ─────────────────────────
Future<FloorPlan> loadFloorPlan(String asset) async {
  final raw = await rootBundle.loadString(asset);
  final doc = XmlDocument.parse(raw);
  final svg = doc.rootElement;

  double minX = 0, minY = 0, w = 1000, h = 1000;
  final vb = svg.getAttribute('viewBox');
  if (vb != null) {
    final v = vb.trim().split(RegExp(r'[ ,]+')).map(double.parse).toList();
    if (v.length == 4) {
      minX = v[0];
      minY = v[1];
      w = v[2];
      h = v[3];
    }
  } else {
    w = double.tryParse(svg.getAttribute('width') ?? '') ?? w;
    h = double.tryParse(svg.getAttribute('height') ?? '') ?? h;
  }

  final rooms = <RoomShape>[];
  for (final el in doc.descendants.whereType<XmlElement>()) {
    final id = el.getAttribute('id');
    if (id == null || !id.startsWith('room-')) continue;

    Path? p;
    switch (el.name.local) {
      case 'path':
        p = parseSvgPathData(el.getAttribute('d') ?? '');
        break;
      case 'rect':
        final x = double.tryParse(el.getAttribute('x') ?? '0') ?? 0;
        final y = double.tryParse(el.getAttribute('y') ?? '0') ?? 0;
        final rw = double.tryParse(el.getAttribute('width') ?? '0') ?? 0;
        final rh = double.tryParse(el.getAttribute('height') ?? '0') ?? 0;
        p = Path()..addRect(Rect.fromLTWH(x, y, rw, rh));
        break;
      case 'polygon':
        final pts = (el.getAttribute('points') ?? '')
            .trim()
            .split(RegExp(r'[ ,]+'))
            .map(double.parse)
            .toList();
        p = Path();
        for (var i = 0; i + 1 < pts.length; i += 2) {
          i == 0 ? p.moveTo(pts[i], pts[i + 1]) : p.lineTo(pts[i], pts[i + 1]);
        }
        p.close();
        break;
    }
    if (p != null) {
      rooms.add(RoomShape(id.substring(5), p.shift(Offset(-minX, -minY))));
    }
  }

  final labels = <MapLabel>[];
  final lg = doc.descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == 'g' && e.getAttribute('id') == 'labels')
      .toList();
  for (final g in lg) {
    for (final t in g.findElements('text')) {
      final x = double.tryParse(t.getAttribute('x') ?? '') ?? 0;
      final y = double.tryParse(t.getAttribute('y') ?? '') ?? 0;
      var rot = 0.0;
      final tr = t.getAttribute('transform');
      if (tr != null) {
        final m = RegExp(r'rotate\(\s*(-?[\d.]+)').firstMatch(tr);
        if (m != null) rot = double.parse(m.group(1)!) * 3.1415926535 / 180;
      }
      labels.add(MapLabel(t.innerText.trim(), Offset(x - minX, y - minY), rot));
    }
    g.parent!.children.remove(g);
  }
  return FloorPlan(Size(w, h), rooms, labels, doc.toXmlString());
}

// ───────────────────────── Граф навигации ─────────────────────────
class NavGraph {
  final Map<String, Offset> nodes = {};
  final Map<String, List<MapEntry<String, double>>> _adj = {};

  NavGraph._();

  static Future<NavGraph?> load(String asset) async {
    try {
      final j = jsonDecode(await rootBundle.loadString(asset));
      final g = NavGraph._();
      (j['nodes'] as Map<String, dynamic>).forEach((k, v) {
        g.nodes[k] = Offset((v[0] as num).toDouble(), (v[1] as num).toDouble());
      });
      for (final e in j['edges'] as List) {
        final a = e[0] as String, b = e[1] as String;
        final d = (g.nodes[a]! - g.nodes[b]!).distance;
        g._adj.putIfAbsent(a, () => []).add(MapEntry(b, d));
        g._adj.putIfAbsent(b, () => []).add(MapEntry(a, d));
      }
      return g;
    } catch (_) {
      return null;
    }
  }

  bool has(String id) => nodes.containsKey(id);

  (Map<String, double>, Map<String, String>) _dijkstra(String src) {
    final dist = <String, double>{for (final k in nodes.keys) k: double.infinity};
    final prev = <String, String>{};
    final todo = nodes.keys.toSet();
    dist[src] = 0;
    while (todo.isNotEmpty) {
      String? u;
      for (final k in todo) {
        if (u == null || dist[k]! < dist[u]!) u = k;
      }
      if (u == null || dist[u]! == double.infinity) break;
      todo.remove(u);
      for (final e in _adj[u] ?? const <MapEntry<String, double>>[]) {
        final nd = dist[u]! + e.value;
        if (nd < dist[e.key]!) {
          dist[e.key] = nd;
          prev[e.key] = u;
        }
      }
    }
    return (dist, prev);
  }

  List<Offset>? route(String from, String to) {
    if (!has(from) || !has(to)) return null;
    final (dist, prev) = _dijkstra(from);
    if (dist[to]! == double.infinity) return null;
    return _build(prev, from, to);
  }

  List<Offset>? routeFromNearestStairs(String to) {
    if (!has(to)) return null;
    final (dist, prev) = _dijkstra(to);
    String? best;
    for (final k in nodes.keys) {
      if ((k.startsWith('stairs-') || k.startsWith('exit-')) && dist[k]! < double.infinity) {
        if (best == null || dist[k]! < dist[best]!) best = k;
      }
    }
    if (best == null) return null;
    return _build(prev, to, best).reversed.toList();
  }

  List<Offset> _build(Map<String, String> prev, String from, String to) {
    final out = <Offset>[];
    String? cur = to;
    while (cur != null) {
      out.add(nodes[cur]!);
      if (cur == from) break;
      cur = prev[cur];
    }
    return out.reversed.toList();
  }
}

// ───────────────────────── Помощники ─────────────────────────
String? normRoom(String raw) {
  final m = RegExp(r'(\d{1,4})\s*[-]?\s*([а-яА-Яa-zA-Z]?)').firstMatch(raw);
  if (m == null) return null;
  var suffix = (m.group(2) ?? '').toLowerCase();
  if (suffix == 'а') suffix = 'a';
  return '${m.group(1)}$suffix';
}

int? floorOfRoom(String room) {
  final m = RegExp(r'^(\d+)').firstMatch(room);
  if (m == null) return null;
  final digits = m.group(1)!;

  if (digits.length <= 2) return int.tryParse(digits);

  if (digits.length == 4) {
    return int.tryParse(digits.substring(0, 2));
  }
  return int.tryParse(digits[0]);
}

const _dayNames = ['Понедельник', 'Вторник', 'Среда', 'Четверг', 'Пятница', 'Суббота'];

// ───────────────────────── Экран ─────────────────────────
class IndoorMapScreen extends StatefulWidget {
  final String buildingId;
  final String buildingName;
  final List<int> floors;
  final String? initialRoom;
  final int? initialFloor;
  final bool fromMark;

  final VoidCallback? onBack;
  final void Function(MapBuilding)? onBuildingSelected;

  const IndoorMapScreen({
    super.key,
    this.buildingId = 'ammosov',
    this.buildingName = 'Учебный корпус СВФУ',
    this.floors = const [1, 2, 3, 4, 5, 6, 7],
    this.initialRoom,
    this.initialFloor,
    this.fromMark = false,
    this.onBack,
    this.onBuildingSelected,
  });

  static Future<void> openForRoom(BuildContext context, String rawRoom, {String? building}) async {
    final room = normRoom(rawRoom) ?? rawRoom.trim();
    if (room.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не удалось определить номер кабинета')));
      return;
    }
    final idx = await RoomIndex.load();
    final blocks = idx.blocksFor(room, building: building, text: rawRoom);
    if (!context.mounted) return;
    if (blocks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Кабинета $room нет на картах')));
      return;
    }
    MapBuilding? pick = blocks.length == 1 ? blocks.first : null;
    pick ??= await showModalBottomSheet<MapBuilding>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Align(alignment: Alignment.centerLeft, child: Text('В каком корпусе кабинет?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
            ),
            for (final b in blocks)
              ListTile(title: Text(b.name), subtitle: Text(b.address), onTap: () => Navigator.pop(ctx, b)),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (pick == null || !context.mounted) return;
    final chosen = pick;
    final catalog = await MapRoomCatalog.load(chosen.id,chosen.floors);
    if (!context.mounted) return;
    final matches = catalog.entries.where((r)=>mapRoomKey(r.number)==mapRoomKey(room)).toList();
    int? floor;
    if (matches.length > 1) {
      floor = await showModalBottomSheet<int>(context:context,builder:(ctx)=>SafeArea(
        child:ListView(shrinkWrap:true,children:[
          for (final r in matches) ListTile(title:Text('${r.number} · ${r.floor} этаж'),
            subtitle:Text(r.displayTitle),onTap:()=>Navigator.pop(ctx,r.floor)),
        ])));
      if (floor == null || !context.mounted) return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => IndoorMapScreen(
      buildingId:chosen.id,buildingName:chosen.name,floors:chosen.floors,
      initialRoom:room,initialFloor:floor)));
  }

  @override
  State<IndoorMapScreen> createState() => _IndoorMapScreenState();
}

class _IndoorMapScreenState extends State<IndoorMapScreen> {
  final _transform = TransformationController();
  final Map<int, FloorPlan> _plans = {};
  final Map<int, NavGraph?> _graphs = {};
  List<Lesson> _lessons = [];

  late int _floor;
  late int _requestedFloor;
  late final Future<MapRoomCatalog> _catalogFuture;
  MapRoomCatalog? _catalog;
  final Map<String, RoomInfo> _roomInfo = {};
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _floorScroll = ScrollController();
  int _searchGeneration = 0;
  int _selectionGeneration = 0;
  int _routeGeneration = 0;
  String? _routeOrigin;
  FloorPlan? _plan;
  RoomShape? _selected;
  RoomInfo? _info;
  List<Offset>? _route;
  String? _routeStart;
  int _startFloor = 0;
  bool _stepFree = false;
  int _step = 0;
  String _destination = '';
  List<({int floor,List<Offset> line,String hint})> _steps = [];
  Size _viewport = Size.zero;
  double _fitScale = 0.5;
  bool _loading = true;
  int _floorGeneration = 0;
  String? _error;

  String _asset(int f) => 'assets/maps/${widget.buildingId}_f$f.svg';
  String _navAsset(int f) => 'assets/maps/${widget.buildingId}_f${f}_nav.json';

  @override
  void initState() {
    super.initState();
    _floor = widget.initialFloor ?? widget.floors.first;
    _requestedFloor = _floor;
    _catalogFuture = MapRoomCatalog.load(widget.buildingId, widget.floors);
    _catalogFuture.then((catalog) {
      if (mounted) setState(() => _catalog = catalog);
    });
    _init();
  }

  Future<void> _init() async {
    _loadLessons();
    final searchGeneration = _searchGeneration;
    final floorGeneration = _floorGeneration + 1;
    await _setFloor(_floor, cancelSearch: false);
    if (mounted && _searchGeneration == searchGeneration &&
        _floorGeneration == floorGeneration && widget.initialRoom != null) {
      await _findRoom(widget.initialRoom!,floor:widget.initialFloor);
      if (mounted && widget.fromMark && _selected?.number == widget.initialRoom &&
          _floor == widget.initialFloor && _searchGeneration == searchGeneration + 1) {
        _startRoute(_selected!);
        _toast('Старт у метки ${widget.initialRoom} · $_floor этаж');
      }
    }
  }

  // The three GUK blocks share the same Firestore building value.
  Future<void> _loadLessons() async {
    final building = mapBuildingById(widget.buildingId)?.group ?? widget.buildingId;
    try {
      final cached = await CacheService.loadMapLessons(building);
      if (!mounted) return;
      if (cached.isNotEmpty) setState(() => _lessons = cached);
      if (FirebaseAuth.instance.currentUser == null) return;
      if (await CacheService.isMapFresh(building) && cached.isNotEmpty) return;

      final snap = await FirebaseFirestore.instance
          .collection('lessons')
          .where('building', isEqualTo: building)
          .get();
      final filtered = snap.docs
          .map((d) => Lesson.fromMap(d.id, d.data()))
          .where((l) => l.time.isNotEmpty &&
              !l.time.startsWith('00:00') && l.time != '-')
          .toList();
      if (mounted) setState(() => _lessons = filtered);
      // The previous implementation read the entire groups collection,
      // although the building equality query can never return legacy rows
      // with an empty/missing building.
      await CacheService.saveMapLessons(building, filtered);
    } catch (e) {
      debugPrint('Ошибка загрузки пар для карты: $e');
    }
  }

  Future<FloorPlan?> _getPlan(int f) async {
    if (_plans.containsKey(f)) return _plans[f];
    try {
      return _plans[f] = await loadFloorPlan(_asset(f));
    } catch (_) {
      return null;
    }
  }

  Future<NavGraph?> _getGraph(int f) async {
    if (_graphs.containsKey(f)) return _graphs[f];
    return _graphs[f] = await NavGraph.load(_navAsset(f));
  }

  Future<void> _setFloor(int f, {bool cancelSearch = true, bool navigating = false}) async {
    if (!mounted || !widget.floors.contains(f)) return;
    if (cancelSearch) ++_searchGeneration;
    ++_selectionGeneration;
    ++_routeGeneration;
    final generation = ++_floorGeneration;
    setState(() {
      _requestedFloor = f;
      _loading = true;
      _selected = null;
      _info = null;
      _route = null;
      if (!navigating) _steps = [];
      _routeOrigin = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _floorGeneration) _revealFloor(f);
    });
    final plan = await _getPlan(f);
    if (!mounted || generation != _floorGeneration) return;
    setState(() {
      _floor = f;
      _plan = plan;
      _error = plan == null ? 'План $f этажа пока не загружен' : null;
      _loading = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _floorGeneration) _fitCurrent();
    });
  }

  void _fitToScreen() {
    final plan = _plan;
    if (!mounted || plan == null || _viewport.isEmpty) return;
    final availableWidth = (_viewport.width - 32).clamp(1.0, double.infinity);
    final availableHeight = (_viewport.height - 32).clamp(1.0, double.infinity);
    final s = (availableWidth / plan.size.width)
        .clamp(0.01, (availableHeight / plan.size.height).clamp(0.01, 8.0))
        .toDouble();
    _fitScale = s;
    final dx = (_viewport.width - plan.size.width * s) / 2;
    final dy = (_viewport.height - plan.size.height * s) / 2;
    _transform.value = Matrix4.identity()..translate(dx, dy)..scale(s);
  }

  void _fitCurrent() {
    _fitToScreen();
    if (_route != null && _route!.isNotEmpty) {
      _fitRoute();
    } else if (_selected != null) {
      _centerOn(_selected!.center);
    }
  }

  void _centerOn(Offset c, {double? scale}) {
    if (_viewport.isEmpty) return;
    final s = (scale ?? (_fitScale * 3.2)).clamp(0.01, 8.0).toDouble();
    _transform.value = Matrix4.identity()
      ..translate(_viewport.width / 2, _viewport.height / 2)
      ..scale(s)
      ..translate(-c.dx, -c.dy);
  }

  void _fitBounds(Rect r) {
    final w = (_viewport.width - 64).clamp(1.0, double.infinity);
    final h = (_viewport.height - 64).clamp(1.0, double.infinity);
    final s = (w / (r.width + 32))
        .clamp(0.01, (h / (r.height + 32)).clamp(0.01, 8.0))
        .clamp(_fitScale.clamp(0.01, 4.0), 4.0).toDouble();
    _centerOn(r.center, scale: s);
  }

  Future<void> _onTapRoom(RoomShape? room) async {
    ++_searchGeneration;
    _searchFocus.unfocus();
    if (room != null && _routeStart != null) {
      if (room.number != _routeStart || _startFloor != _floor) {
        await _buildRoute(_routeStart!, room.number);
      }
      return;
    }
    await _select(room);
  }

  RoomInfo _localInfo(RoomShape r) {
    final entry = _catalog?.find(r.number, floor: _floor);
    return RoomInfo(
      title: entry?.displayTitle ?? 'Аудитория ${r.number}',
      description: entry?.description ?? '',
      department: entry?.department ?? '',
    );
  }

  Future<void> _select(RoomShape? r, {bool keepRoute = false}) async {
    if (!mounted) return;
    final request = ++_selectionGeneration;
    if (!keepRoute) ++_routeGeneration;
    final generation = _floorGeneration;
    final key = '$_floor:${r?.number ?? ''}';
    setState(() {
      _selected = r;
      _info = r == null ? null : _roomInfo[key] ?? _localInfo(r);
      if (!keepRoute) {
        _steps = [];
        _route = null;
        _routeOrigin = null;
      }
    });
    if (r == null) return;

    // The bundled metadata makes selection work offline; remote data is an
    // optional enrichment, cached for the lifetime of this building screen.
    await _catalogFuture;
    if (!mounted || generation != _floorGeneration ||
        request != _selectionGeneration || _selected != r) return;
    final local = _localInfo(r);
    if (_roomInfo.containsKey(key)) {
      if (keepRoute && _roomInfo[key]!.closed) {
        _clearRoute();
        _toast('Помещение временно закрыто');
      }
      return;
    }
    setState(() => _info = local);
    try {
      final docs = mapDocs(widget.buildingId);
      final scoped = await docs.doc(roomDoc(_floor,r.number)).get();
      final d = scoped.exists ? scoped : await docs.doc(r.number).get();
      if (!mounted || generation != _floorGeneration ||
          request != _selectionGeneration || _selected != r) return;
      final m = d.data();
      final info = RoomInfo(
        closed: m?['closed'] == true,
        title: (m?['title'] ?? local.title).toString(),
        description: (m?['description'] ?? local.description).toString(),
        department: (m?['department'] ?? local.department).toString(),
      );
      _roomInfo[key] = info;
      setState(() => _info = info);
      if (info.closed && keepRoute) {
        _clearRoute();
        _toast('Помещение временно закрыто');
      }
    } catch (_) {
      // Preserve bundled metadata if Firestore is unavailable.
    }
  }

  Future<void> _findRoom(String raw, {int? floor}) async {
    final request = ++_searchGeneration;
    ++_routeGeneration;
    final catalog = await _catalogFuture;
    if (!mounted || request != _searchGeneration) return;
    final exact = catalog.find(raw, floor: floor ?? _floor) ??
        catalog.find(raw, floor: floor);
    final number = exact?.number ?? normRoom(raw) ?? raw.trim();
    if (number.isEmpty) return;
    final targetFloor = floor ?? exact?.floor;
    final guess = floorOfRoom(number);
    final order = <int>{
      if (targetFloor != null && widget.floors.contains(targetFloor)) targetFloor,
      if (floor == null && guess != null && widget.floors.contains(guess)) guess,
      if (floor == null) _floor,
      if (floor == null) ...widget.floors,
    };
    for (final f in order) {
      final plan = await _getPlan(f);
      if (!mounted || request != _searchGeneration) return;
      final room = plan?.byNumber(number);
      if (room == null) continue;
      if (_routeStart != null && (f != _startFloor || _stepFree)) {
        _searchFocus.unfocus();
        await _guidedRoute(_routeStart!,room.number,f);
        return;
      }
      if (f != _floor || _loading) {
        await _setFloor(f, cancelSearch: false);
        if (!mounted || request != _searchGeneration || _floor != f) return;
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!mounted || request != _searchGeneration || _floor != f) return;
      _searchFocus.unfocus();
      if (_routeStart != null) {
        if (_routeStart != room.number) await _buildRoute(_routeStart!, room.number);
        return;
      }
      _centerOn(room.center);
      _select(room);
      return;
    }
    if (mounted && request == _searchGeneration) _toast('Кабинет $number не найден');
  }

  Future<void> _guidedRoute(String from, String to, int destination) async {
    final token = ++_routeGeneration;
    final start = (_startFloor,from);
    final end = (destination,to);
    final accessible = _stepFree;
    try {
      final docs = mapDocs(widget.buildingId);
      final settings = await docs.doc('_paths').get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 8));
      if (!mounted || token != _routeGeneration) return;
      final links = MapLink.decode(settings.data()?['links']);
      final target = await docs.doc(roomDoc(destination,to)).get(
          const GetOptions(source:Source.server)).timeout(const Duration(seconds:8));
      if (!mounted || token != _routeGeneration) return;
      if (target.data()?['closed'] == true) return _toast('Помещение временно закрыто');
      final graphs = <int,NavGraph>{};
      for (final floor in widget.floors) {
        final graph = await _getGraph(floor);
        if (!mounted || token != _routeGeneration) return;
        if (graph != null) graphs[floor] = graph;
      }
      final legs = campusPath(graphs,links,start,end,stepFree:accessible);
      if (legs == null) {
        return _toast(accessible ? 'Нет подтверждённого пути без ступеней' :
            'Для этих этажей пока нет подтверждённого перехода');
      }
      final steps = <({int floor,List<Offset> line,String hint})>[];
      var points = <Offset>[];
      for (final leg in legs) {
        if (leg.from.$1 == leg.to.$1) {
          points.addAll(leg.line);
        } else {
          final p = graphs[leg.from.$1]!.nodes[leg.from.$2]!;
          steps.add((floor:leg.from.$1,line:[...points,p,p],hint:leg.instruction));
          points = [graphs[leg.to.$1]!.nodes[leg.to.$2]!];
        }
      }
      final tip = graphs[destination]!.nodes[to]!;
      steps.add((floor:destination,line:[...points,tip,tip],hint:'Назначение · $to'));
      _steps = steps;
      _destination = to;
      _routeStart = null;
      await _showStep(0);
    } catch (_) {
      if (mounted && token == _routeGeneration) _toast('Не удалось проверить переходы. Проверьте соединение');
    }
  }

  Future<void> _showStep(int index) async {
    final steps = _steps;
    if (index < 0 || index >= steps.length) return;
    final step = steps[index];
    _step = index;
    await _setFloor(step.floor, navigating:true);
    if (!mounted || _steps != steps || _step != index || _plan == null) return;
    _applyRoute(step.line,step.hint);
    if (index == steps.length-1) {
      await _select(_plan!.byNumber(_destination),keepRoute:true);
    }
  }

  Future<void> _buildRoute(String from, String to) async {
    if (_floor != _startFloor || _stepFree) {
      await _guidedRoute(from,to,_floor);
      return;
    }
    final floor = _floor;
    final generation = _floorGeneration;
    final request = ++_routeGeneration;
    final g = await _getGraph(floor);
    if (!mounted || generation != _floorGeneration || request != _routeGeneration) return;
    final plan = _plan;
    if (g == null || plan == null) return _toast('Для этого этажа ещё нет графа маршрутов');
    final path = g.route(from, to);
    if (path == null) return _toast('Маршрут между $from и $to пока недоступен');
    final target = plan.byNumber(to);
    if (target == null) return;
    _applyRoute([
      if (plan.byNumber(from) != null) plan.byNumber(from)!.center,
      ...path, target.center,
    ], 'Кабинет $from');
    setState(() => _routeStart = null);
    await _select(target, keepRoute: true);
  }

  Future<void> _routeFromStairs() async {
    final r = _selected;
    if (r == null) return;
    final generation = _floorGeneration;
    final request = ++_routeGeneration;
    final g = await _getGraph(_floor);
    if (!mounted || generation != _floorGeneration ||
        request != _routeGeneration || _selected != r) return;
    if (g == null) return _toast('Для этого этажа ещё нет графа маршрутов');
    final path = g.routeFromNearestStairs(r.number);
    if (path == null) return _toast('Для кабинета ${r.number} маршрут пока недоступен');
    _steps = [];
    _applyRoute([...path, r.center], 'Ближайшая лестница / выход');
  }

  void _applyRoute(List<Offset> pts, String origin) {
    if (pts.isEmpty) return;
    setState(() {
      _route = pts;
      _routeOrigin = origin;
    });
    _fitRoute();
  }

  void _fitRoute() {
    final pts = _route;
    if (pts == null || pts.isEmpty) return;
    var rect = Rect.fromPoints(pts.first, pts.first);
    for (final p in pts) { rect = rect.expandToInclude(Rect.fromPoints(p, p)); }
    _fitBounds(rect);
  }

  void _clearRoute() {
    ++_routeGeneration;
    setState(() {
      _steps = [];
      _routeStart = null;
      _routeOrigin = null;
      _route = null;
    });
  }

  void _startRoute(RoomShape room) {
    ++_selectionGeneration;
    ++_routeGeneration;
    setState(() {
      _steps = [];
      _startFloor = _floor;
      _routeStart = room.number;
      _route = null;
      _routeOrigin = null;
      _selected = null;
      _info = null;
    });
    _fitToScreen();
  }

  void _toast(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  List<Suggestion> _suggest(String q) {
    q = mapRoomKey(q);
    if (q.isEmpty) return const [];
    final out = <Suggestion>[];
    final catalog = _catalog;
    final roomResults = catalog?.search(q, currentFloor: _floor, limit: 8) ?? [];
    for (final r in roomResults) {
      final isNumber = RegExp(r'^\d').hasMatch(r.number);
      out.add(Suggestion(isNumber ? r.number : r.displayTitle,
          isNumber ? '${r.floor} этаж · ${r.displayTitle}' : '${r.floor} этаж',
          r.number, floor: r.floor));
    }
    // Fallback while the local catalog is loading / when metadata is absent.
    if (out.isEmpty) {
      for (final e in _plans.entries) {
        for (final r in e.value.rooms) {
          if (mapRoomKey(r.number).startsWith(q)) {
            out.add(Suggestion(r.number, '${e.key} этаж', r.number, floor: e.key));
          }
        }
      }
    }
    final seen = <String>{};
    for (final l in _lessons) {
      final room = normRoom(l.room);
      if (room == null || l.teacher.isEmpty) continue;
      if (mapRoomKey(l.teacher).contains(q) && seen.add('${l.teacher}|$room')) {
        final entry = catalog?.find(room);
        out.add(Suggestion(l.teacher, 'ауд. $room', room,
            isTeacher: true, floor: entry?.floor));
      }
    }
    return out.take(12).toList();
  }

  List<Lesson> _upcoming(String room) {
    final today = DateTime.now().weekday - 1;
    final list = _lessons.where((l) => normRoom(l.room) == room).toList();
    list.sort((a, b) {
      final da = (a.dayIndex - today) % 7, db = (b.dayIndex - today) % 7;
      return da != db ? da.compareTo(db) : a.time.compareTo(b.time);
    });
    return list.take(5).toList();
  }

  @override
  void dispose() {
    _transform.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    _floorScroll.dispose();
    super.dispose();
  }

  // ───────────────────────── UI ─────────────────────────
  Color get _surface => Theme.of(context).colorScheme.surface;
  Color get _ink => Theme.of(context).colorScheme.onSurface;
  Color get _muted => Theme.of(context).brightness == Brightness.dark
      ? AppTheme.darkTextMuted : AppTheme.textMuted;
  Color get _border => Theme.of(context).brightness == Brightness.dark
      ? AppTheme.darkDivider : AppTheme.divider;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, constraints) {
          final wide = constraints.maxWidth >= 700;
          final compact = constraints.maxHeight < 220;
          return Column(
            children: [
              _buildHeader(wide: wide || (compact && constraints.maxWidth >= 540)),
              if (!compact) _buildFloorSwitcher(),
              if (_routeStart != null || _route != null) _buildRouteStatus(),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: LayoutBuilder(builder: (_, area) {
                    final showDetails = _selected != null &&
                        (wide ? area.maxHeight >= 100 : area.maxHeight >= 230);
                    final map = _buildMapSurface();
                    if (!showDetails) return map;
                    if (wide) {
                      return Row(crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: map),
                          const SizedBox(width: 12),
                          SizedBox(width: 312, child: _buildSheet()),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        Expanded(child: map),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: (area.maxHeight * 0.46).clamp(0.0, 280.0).toDouble(),
                          child: _buildSheet(),
                        ),
                      ],
                    );
                  }),
                ),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildHeader({required bool wide}) {
    final building = mapBuildingById(widget.buildingId);
    final selector = Row(children: [
      _mapButton(Icons.arrow_back, 'Назад', () {
        if (widget.onBack != null) {
          widget.onBack!();
        } else {
          Navigator.maybePop(context);
        }
      }),
      const SizedBox(width: 8),
      Expanded(
        child: Material(
          color: _surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            side: BorderSide(color: _border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _pickBuilding,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(children: [
                const Icon(Icons.apartment_outlined, color: MapStyle.signal, size: 22),
                const SizedBox(width: 10),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(widget.buildingName, maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: _ink, fontSize: 14, fontWeight: FontWeight.w700)),
                    if (building != null)
                      Text(building.address, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: _muted, fontSize: 11)),
                  ],
                )),
                Icon(Icons.expand_more, color: _muted),
              ]),
            ),
          ),
        ),
      ),
    ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: wide
          ? Row(children: [
              Expanded(child: selector),
              const SizedBox(width: 12),
              Expanded(child: _buildSearch()),
            ])
          : Column(children: [
              selector,
              const SizedBox(height: 8),
              _buildSearch(),
            ]),
    );
  }

  Future<void> _pickBuilding() async {
    final picked = await showModalBottomSheet<MapBuilding>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.72),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                child: Text('Корпуса кампуса', style: Theme.of(ctx).textTheme.titleLarge),
              ),
              for (final b in kMapBuildings)
                ListTile(
                  key: ValueKey('map-building-${b.id}'),
                  selected: b.id == widget.buildingId,
                  leading: Icon(Icons.apartment_outlined,
                      color: b.id == widget.buildingId ? MapStyle.signal : null),
                  title: Text(b.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(b.address),
                  trailing: b.id == widget.buildingId
                      ? const Icon(Icons.check_circle, color: MapStyle.signal)
                      : const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(ctx, b),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || picked == null || picked.id == widget.buildingId) return;
    if (widget.onBuildingSelected != null) {
      widget.onBuildingSelected!(picked);
      return;
    }
    Navigator.pushReplacement(context, MaterialPageRoute(
      builder: (_) => IndoorMapScreen(buildingId: picked.id,
          buildingName: picked.name, floors: picked.floors),
    ));
  }

  void _zoom(double factor) {
    if (_loading || _plan == null || _viewport.isEmpty) return;
    final center = Offset(_viewport.width / 2, _viewport.height / 2);
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(0.01, 8.0).toDouble();
    final m = Matrix4.identity()
      ..translate(center.dx, center.dy)
      ..scale(next / current)
      ..translate(-center.dx, -center.dy);
    _transform.value = m * _transform.value;
  }

  Widget _mapButton(IconData icon, String label, VoidCallback? onTap) {
    return Material(
        color: _surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _border),
        ),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          tooltip: label,
          onPressed: onTap,
          icon: Icon(icon, color: onTap == null ? _muted : _ink, size: 23),
          constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        ),
    );
  }

  _ViewMode _mode = _ViewMode.flat;

  void _changeMode(_ViewMode mode){
    setState(()=>_mode=mode);
    if(mode==_ViewMode.flat){
      WidgetsBinding.instance.addPostFrameCallback((_){if(mounted) _fitCurrent();});
    }
  }

  Widget _buildMapSurface() {
    return LayoutBuilder(builder: (_, area) {
      final horizontalControls = area.maxHeight < 190;
      final controls = [
        _mapButton(Icons.add, 'Приблизить', () => _zoom(1.4)),
        horizontalControls ? const SizedBox(width: 6) : const SizedBox(height: 6),
        _mapButton(Icons.remove, 'Отдалить', () => _zoom(1 / 1.4)),
        horizontalControls ? const SizedBox(width: 6) : const SizedBox(height: 6),
        _mapButton(Icons.fit_screen_outlined, 'Показать весь этаж', _fitToScreen),
      ];
      return ClipRRect(
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: ColoredBox(
        color: MapStyle.canvas,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_mode == _ViewMode.flat || _loading || _plan == null)
              _buildMap()
            else
              _Volume(plan:_plan!,floor:_floor,floors:widget.floors,
                asset:_asset,mode:_mode,route:_route,
                active:_selected ?? (_routeStart!=null && _startFloor==_floor
                  ? _plan!.byNumber(_routeStart!) : null),
                select:_onTapRoom,switchFloor:_setFloor,
                fallback:(){
                  _changeMode(_ViewMode.flat);
                  _toast('Объёмный план недоступен. Открыт 2D');
                }),
            if (!_loading && _plan != null) ...[
              Positioned(top:8,left:8,child:Material(
                color:_surface,borderRadius:BorderRadius.circular(14),
                child:PopupMenuButton<_ViewMode>(
                  key:const ValueKey('map-mode'),
                  tooltip:'Режим карты',initialValue:_mode,onSelected:_changeMode,
                  itemBuilder:(_)=>[
                    for(final mode in _ViewMode.values)
                      PopupMenuItem(value:mode,child:Text(switch(mode){
                        _ViewMode.flat=>'2D · План',
                        _ViewMode.axon=>'2.5D · Изометрия',
                        _ViewMode.orbit=>'3D · Вращение',
                      })),
                  ],
                  child:Padding(padding:const EdgeInsets.symmetric(horizontal:12),
                    child:SizedBox(height:48,child:Row(mainAxisSize:MainAxisSize.min,children:[
                      Text('$_floor этаж · ${_mode.label}',style:TextStyle(color:_ink,
                        fontWeight:FontWeight.w700,fontSize:12)),
                      const Icon(Icons.expand_more,size:19),
                    ]))),
                ))),
              if (_mode == _ViewMode.flat) Positioned(
                right: 10, bottom: 10,
                child: horizontalControls
                    ? Row(mainAxisSize: MainAxisSize.min, children: controls)
                    : Column(mainAxisSize: MainAxisSize.min, children: controls),
              ),
            ],
          ],
        ),
      ),
      );
    });
  }

  Widget _buildMap() {
    return LayoutBuilder(builder: (context, c) {
      final viewport = Size(c.maxWidth, c.maxHeight);
      if (_viewport != viewport) {
        _viewport = viewport;
        // Standalone PWA / screen rotation / keyboard: let Flutter own
        // layout, then fit using the new viewport rather than an old size.
        if (_plan != null && !_loading) {
          final generation = _floorGeneration;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && generation == _floorGeneration &&
                _viewport == viewport) _fitCurrent();
          });
        }
      }
      if (_loading) return const Center(child: CircularProgressIndicator());
      final plan = _plan;
      if (plan == null) return Center(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error ?? 'Нет плана', style: const TextStyle(color: MapStyle.ink)),
          TextButton(onPressed: () => _setFloor(_requestedFloor), child: const Text('Повторить')),
        ],
      ));

      // Tap details belong to the *viewport*, not to an SVG layer.
      // Apply the inverse transform once (never manually apply devicePixelRatio).
      return SizedBox.fromSize(
        key: const ValueKey('map-viewport'),
        size: viewport,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            if (_loading || _plan != plan) return;
            _onTapRoom(plan.roomAtViewport(_transform, details.localPosition));
          },
          child: InteractiveViewer(
            transformationController: _transform,
            alignment: Alignment.topLeft,
            constrained: false,
            minScale: 0.01,
            maxScale: 8,
            boundaryMargin: const EdgeInsets.all(2000),
            child: SizedBox(
              width: plan.size.width,
              height: plan.size.height,
              child: Stack(children: [
                RepaintBoundary(
                  child: SvgPicture.string(plan.svg, width: plan.size.width,
                      height: plan.size.height, fit: BoxFit.fill),
                ),
                IgnorePointer(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _transform,
                      builder: (_, __) {
                        final scale = _transform.value.getMaxScaleOnAxis();
                        // Repaint vector overlays only when the scale bucket changes.
                        final bucket = (scale * 32).round().clamp(1, 256) / 32;
                        final activeRoom = _selected ??
                            (_routeStart == null || _startFloor != _floor ? null : plan.byNumber(_routeStart!));
                        return Stack(children: [
                          CustomPaint(size: plan.size,
                              painter: _HighlightPainter(activeRoom?.path, bucket)),
                          if (_route != null)
                            CustomPaint(size: plan.size,
                                painter: _RoutePainter(_route!, bucket)),
                          if (scale >= _fitScale * 1.6)
                            CustomPaint(size: plan.size,
                                painter: _LabelPainter(plan.labels, bucket)),
                        ]);
                      },
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildSearch() {
    return LayoutBuilder(builder: (context, constraints) {
      return RawAutocomplete<Suggestion>(
        textEditingController: _searchController,
        focusNode: _searchFocus,
        optionsBuilder: (value) async {
          if (value.text.trim().isEmpty) return const <Suggestion>[];
          await _catalogFuture;
          return _suggest(value.text);
        },
        displayStringForOption: (s) => s.label,
        onSelected: (s) => _findRoom(s.room, floor: s.floor),
        fieldViewBuilder: (ctx, ctrl, focus, onSubmit) => Material(
          color: _surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16), side: BorderSide(color: _border)),
          child: TextField(
            key: const ValueKey('map-search'),
            controller: ctrl,
            focusNode: focus,
            textInputAction: TextInputAction.search,
            style: TextStyle(fontSize: 15, color: _ink),
            onSubmitted: (value) async {
              final q = value.trim();
              if (q.isEmpty) return;
              await _catalogFuture;
              if (!mounted || ctrl.text.trim() != q) return;
              final options = _suggest(q);
              if (options.isNotEmpty) {
                await _findRoom(options.first.room, floor: options.first.floor);
              } else {
                await _findRoom(q);
              }
              if (mounted) focus.unfocus();
            },
            decoration: InputDecoration(
              hintText: 'Аудитория или преподаватель',
              hintStyle: TextStyle(color: _muted, fontSize: 13),
              prefixIcon: Icon(Icons.search, color: _muted),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: ctrl,
                builder: (_, value, __) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: 'Очистить поиск',
                        icon: Icon(Icons.close, color: _muted),
                        onPressed: () {
                          ++_searchGeneration;
                          ctrl.clear();
                        },
                      ),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 12),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
            ),
          ),
        ),
        optionsViewBuilder: (ctx, onSelected, options) {
          return Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              color: _surface,
              child: SizedBox(
                width: constraints.maxWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight:
                      (MediaQuery.sizeOf(ctx).height * 0.32).clamp(100.0, 280.0).toDouble()),
                  child: ListView(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    children: [
                      for (final s in options)
                        ListTile(
                          leading: Icon(s.isTeacher ? Icons.person_outline
                              : Icons.meeting_room_outlined, color: MapStyle.signal),
                          title: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(s.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => onSelected(s),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    });
  }

  void _revealFloor(int f) {
    if (!_floorScroll.hasClients) return;
    final floors = [...widget.floors]..sort();
    final index = floors.indexOf(f);
    if (index < 0) return;
    final pos = _floorScroll.position;
    final start = index * 54.0;
    final end = start + 48;
    final target = start < pos.pixels
        ? start
        : end > pos.pixels + pos.viewportDimension
            ? end - pos.viewportDimension
            : pos.pixels;
    _floorScroll.jumpTo(target.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble());
  }

  Widget _buildFloorSwitcher() {
    final floors = [...widget.floors]..sort();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Row(children: [
        Text('Этаж', style: TextStyle(color: _muted, fontWeight: FontWeight.w600, fontSize: 13)),
        const SizedBox(width: 8),
        Expanded(
          child: SingleChildScrollView(
            controller: _floorScroll,
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in floors)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Semantics(
                    label: '$f этаж',
                    selected: f == _requestedFloor,
                    button: true,
                    child: Material(
                      color: f == _requestedFloor ? MapStyle.signal : _surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                        side: BorderSide(color: f == _requestedFloor ? MapStyle.signal : _border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('map-floor-$f'),
                        onTap: () {
                          if (f != _requestedFloor || _error != null) {
                            _searchFocus.unfocus();
                            _setFloor(f);
                          }
                        },
                        child: SizedBox(
                          width: 48, height: 48,
                          child: Center(child: Text('$f', style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700,
                              fontFeatures: MapStyle.tabular,
                              color: f == _requestedFloor ? Colors.white : _ink))),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _buildRouteStatus() {
    final selected = _selected;
    final message = _routeStart != null
        ? 'Из $_routeStart · $_startFloor эт. · ${_stepFree ? "без ступеней" : "выберите цель"}'
        : _steps.isNotEmpty ? '${_step+1}/${_steps.length} · ${_steps[_step].hint}'
        : '${_routeOrigin ?? 'Маршрут'} → ${selected?.number ?? ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: _surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14), side: BorderSide(color: _border)),
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(children: [
            if (_routeStart != null)
              IconButton(tooltip: _stepFree ? 'Без ступеней включено' : 'Искать без ступеней',
                icon: Icon(Icons.accessible, color:_stepFree ? MapStyle.signal : _muted),
                onPressed:()=>setState(() { ++_routeGeneration; _stepFree = !_stepFree; }))
            else if (_step > 0 && _steps.isNotEmpty)
              IconButton(tooltip:'Назад по маршруту',icon:const Icon(Icons.chevron_left),onPressed:()=>_showStep(_step-1))
            else const Icon(Icons.route_outlined, color: MapStyle.signal),
            const SizedBox(width: 8),
            Expanded(child: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _ink, fontWeight: FontWeight.w600, fontSize: 13))),
            if (_step+1 < _steps.length)
              IconButton(tooltip:'Следующий этаж',icon:const Icon(Icons.chevron_right),onPressed:()=>_showStep(_step+1)),
            IconButton(tooltip: 'Сбросить маршрут', icon: const Icon(Icons.close), onPressed: _clearRoute),
          ]),
        ),
      ),
    );
  }

  Widget _buildSheet() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? const Color(0xFF1E1E1E) : Colors.white;
    final titleColor = isDark ? Colors.white : MapStyle.ink;
    final subtitleColor = isDark ? Colors.white70 : MapStyle.slate;
    final hintColor = isDark ? Colors.white54 : MapStyle.mute;

    final r = _selected!;
    final lessons = _upcoming(r.number);
    final teachers = { for (final l in _lessons.where((l) => normRoom(l.room) == r.number)) if (l.teacher.isNotEmpty) l.teacher }.toList();
    final title = _info?.title ?? 'Аудитория ${r.number}';
    final hasOwnTitle = title != 'Аудитория ${r.number}';
    final isNumber = RegExp(r'^\d').hasMatch(r.number);

    return Material(
      key: ValueKey('map-room-${r.number}'),
      color: sheetBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        side: BorderSide(color: _border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  constraints: const BoxConstraints(maxWidth: 116),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: MapStyle.signal.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: isNumber
                      ? Text(r.number, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 24, height: 1.15, fontWeight: FontWeight.w700,
                              color: MapStyle.signal, fontFeatures: [FontFeature.tabularFigures()]))
                      : const Icon(Icons.place_outlined, color: MapStyle.signal, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(hasOwnTitle ? title : 'Аудитория', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: subtitleColor)),
                        Text('$_floor этаж', style: TextStyle(fontSize: 14, color: hintColor)),
                      ],
                    ),
                  ),
                ),
                IconButton(tooltip: 'Закрыть карточку', icon: Icon(Icons.close, color: hintColor), onPressed: () => _select(null)),
              ],
            ),
            if (_info?.closed == true)
              Text('Временно закрыто',style:TextStyle(color:Theme.of(context).colorScheme.error)),
            if ((_info?.department ?? '').isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(_info!.department, style: TextStyle(fontSize: 15, color: subtitleColor)),
            ],
            if ((_info?.description ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(_info!.description, style: TextStyle(fontSize: 15, color: subtitleColor)),
            ],
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(children: [
                Expanded(child: FilledButton(style: FilledButton.styleFrom(backgroundColor: MapStyle.signal, minimumSize: const Size.fromHeight(48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))), onPressed: _info?.closed == true ? null : _routeFromStairs, child: const Text('Как дойти', style: TextStyle(color: Colors.white)))),
                const SizedBox(width: 10),
                Expanded(child: OutlinedButton(style: OutlinedButton.styleFrom(foregroundColor: titleColor, minimumSize: const Size.fromHeight(48), side: const BorderSide(color: MapStyle.lake, width: 1.5), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))), onPressed: () => _startRoute(r), child: const Text('Отсюда'))),
              ]),
            ),
            if (teachers.isNotEmpty) ...[
              const SizedBox(height: 22),
              Text('Преподаватели', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: titleColor)),
              const SizedBox(height: 6),
              for (final t in teachers) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(t, style: TextStyle(fontSize: 15, color: subtitleColor))),
            ],
            const SizedBox(height: 22),
            Text('Ближайшие пары', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: titleColor)),
            const SizedBox(height: 6),
            if (lessons.isEmpty) Text('Нет доступных данных о занятиях', style: TextStyle(fontSize: 14, color: hintColor))
            else
              for (final l in lessons)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 92, child: Text(l.time, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: titleColor, fontFeatures: const [FontFeature.tabularFigures()]))),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.subject, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: subtitleColor)),
                            Text('${_dayNames[l.dayIndex.clamp(0, 5)]}, ${l.group}', style: TextStyle(fontSize: 13, color: hintColor)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ],
      ),
    );
  }
}

// ───────────────────────── Painters ─────────────────────────
class _HighlightPainter extends CustomPainter {
  final Path? path;
  final double scale;
  _HighlightPainter(this.path, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    if (path == null) return;
    canvas.drawPath(path!, Paint()..color = MapStyle.selected.withValues(alpha: 0.65));
    canvas.drawPath(path!, Paint()..color = MapStyle.signal
      ..style = PaintingStyle.stroke..strokeWidth = 2.0 / scale);
  }

  @override
  bool shouldRepaint(_HighlightPainter old) => old.path != path || old.scale != scale;
}

class _RoutePainter extends CustomPainter {
  final List<Offset> pts;
  final double scale;
  _RoutePainter(this.pts, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    if (pts.length < 2) return;
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) { path.lineTo(p.dx, p.dy); }
    Paint line(Color c, double w) => Paint()..color = c..style = PaintingStyle.stroke..strokeWidth = w..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    // Keep the route and endpoints legible at both overview and zoom levels.
    canvas.drawPath(path, line(Colors.white, 8 / scale));
    canvas.drawPath(path, line(MapStyle.signal, 4 / scale));
    canvas.drawCircle(pts.first, 9 / scale, Paint()..color = MapStyle.signal.withValues(alpha: 0.22));
    canvas.drawCircle(pts.first, 6 / scale, Paint()..color = Colors.white);
    canvas.drawCircle(pts.first, 4 / scale, Paint()..color = MapStyle.signal);

    final tip = pts.last;
    final head = tip + Offset(0, -19 / scale);
    final pin = Path()..moveTo(tip.dx, tip.dy)
      ..lineTo(head.dx - 6 / scale, head.dy + 4 / scale)
      ..lineTo(head.dx + 6 / scale, head.dy + 4 / scale)..close();
    canvas.drawPath(pin, Paint()..color = MapStyle.pin);
    canvas.drawCircle(head, 9 / scale, Paint()..color = Colors.white);
    canvas.drawCircle(head, 7 / scale, Paint()..color = MapStyle.pin);
    canvas.drawCircle(head, 2.5 / scale, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_RoutePainter old) => old.pts != pts || old.scale != scale;
}

class _LabelPainter extends CustomPainter {
  final List<MapLabel> labels;
  final double scale;
  _LabelPainter(this.labels, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    final fs = (13 / scale).clamp(6.0, 20.0);
    for (final l in labels) {
      final tp = TextPainter(text: TextSpan(text: l.text, style: TextStyle(fontSize: fs, color: MapStyle.ink, fontWeight: FontWeight.w700)), textDirection: TextDirection.ltr)..layout();
      canvas.save();
      canvas.translate(l.pos.dx, l.pos.dy);
      canvas.rotate(l.rotation);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      tp.dispose();
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_LabelPainter old) => old.scale != scale || old.labels != labels;
}