// Offline search over the existing room metadata, independent of SVG loading.
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

String mapRoomKey(String value) => value
    .trim()
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAllMapped(RegExp(r'(\d)а(?=$|[-\s])'), (m) => '${m[1]}a');

class MapRoomEntry {
  final String number;
  final int floor;
  final String title;
  final String description;
  final String department;
  final String type;

  const MapRoomEntry({
    required this.number,
    required this.floor,
    required this.title,
    this.description = '',
    this.department = '',
    this.type = '',
  });

  String get displayTitle {
    // The imported metadata labels these Figma service areas as classrooms.
    // Preserve the underlying IDs, but use the actual human-readable labels.
    const serviceTitles = {
      'wc-west': 'Туалет',
      'cloakroom': 'Гардероб',
      'mal-cloakroom': 'Малый гардероб',
      'east-hall': 'Восточный холл',
      'west-hall': 'Западный холл',
      'greenhouse': 'Оранжерея',
      'amphitheater': 'Амфитеатр',
    };
    return serviceTitles[mapRoomKey(number)] ?? (title.isEmpty ? number : title);
  }
}

class MapRoomCatalog {
  final List<MapRoomEntry> entries;

  MapRoomCatalog(Iterable<MapRoomEntry> entries)
      : entries = List.unmodifiable(entries);

  static String assetFor(String buildingId, int floor) =>
      buildingId == 'ammosov'
          ? 'assets/maps/rooms/rooms_f$floor.json'
          : 'assets/maps/rooms/rooms_${buildingId}_f$floor.json';

  static Future<MapRoomCatalog> load(String buildingId, List<int> floors) async {
    final lists = await Future.wait(floors.map((floor) async {
      try {
        final raw = await rootBundle.loadString(assetFor(buildingId, floor));
        final data = jsonDecode(raw) as Map<String, dynamic>;
        return [
          for (final e in data.entries)
            if (e.value is Map<String, dynamic>)
              MapRoomEntry(
                number: e.key,
                floor: floor,
                title: (e.value['title'] ?? '').toString(),
                description: (e.value['description'] ?? '').toString(),
                department: (e.value['department'] ?? '').toString(),
                type: (e.value['type'] ?? '').toString(),
              ),
        ];
      } catch (_) {
        // The map itself remains usable if a metadata file is unavailable.
        return <MapRoomEntry>[];
      }
    }));
    return MapRoomCatalog(lists.expand((e) => e));
  }

  MapRoomEntry? find(String number, {int? floor}) {
    final key = mapRoomKey(number);
    for (final e in entries) {
      if ((floor == null || e.floor == floor) && mapRoomKey(e.number) == key) {
        return e;
      }
    }
    return null;
  }

  List<MapRoomEntry> search(String query, {int? currentFloor, int limit = 12}) {
    final q = mapRoomKey(query);
    if (q.isEmpty || limit <= 0) return const [];
    int rank(MapRoomEntry r) {
      final n = mapRoomKey(r.number);
      final t = mapRoomKey(r.displayTitle);
      if (n == q) return 0;
      if (n.startsWith(q)) return 1;
      if (t.startsWith(q)) return 2;
      if (t.contains(q) || n.contains(q)) return 3;
      return 99;
    }
    final found = entries.where((r) => rank(r) < 99).toList();
    found.sort((a, b) {
      final priority = rank(a).compareTo(rank(b));
      if (priority != 0) return priority;
      final floorPriority = (a.floor == currentFloor ? 0 : 1)
          .compareTo(b.floor == currentFloor ? 0 : 1);
      if (floorPriority != 0) return floorPriority;
      final floorOrder = a.floor.compareTo(b.floor);
      if (floorOrder != 0) return floorOrder;
      return a.number.compareTo(b.number);
    });
    return found.take(limit).toList();
  }
}
