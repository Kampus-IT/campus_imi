// lib/screens/schedule_screen.dart
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import '../models/lesson.dart';
import 'indoor_map_screen.dart';
import '../services/cache_service.dart';
import '../services/schedule_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_ui.dart';
import '../widgets/lesson_widgets.dart';

class ScheduleScreen extends StatefulWidget {
  final bool embedded;
  const ScheduleScreen({super.key, this.embedded = false});

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen>
    with AutomaticKeepAliveClientMixin {
  static const List<String> _dayNames = ['ПН', 'ВТ', 'СР', 'ЧТ', 'ПТ', 'СБ'];

  int _selectedDay = 0;
  int _selectedWeek = 0;
  String _userGroup = '';
  int? _userSubgroup;
  bool _loading = true;
  bool _loadFailed = false;
  List<DateTime> _oddWeeks = [];
  Timer? _ticker;

  List<Lesson>? _cachedLessons;
  bool _isRefreshing = false;
  int _loadGeneration = 0;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _userStream;

  void _setUserStream() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    _userStream = uid == null ? null :
        FirebaseFirestore.instance.collection('users').doc(uid).snapshots();
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _setUserStream();
    _pickInitialDay();
    _initialize();
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && TickerMode.of(context)) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _pickInitialDay() {
    final now = DateTime.now();
    if (now.weekday == DateTime.sunday) {
      _selectedWeek = 1;
      _selectedDay = 0;
    } else {
      _selectedWeek = 0;
      _selectedDay = now.weekday - 1;
    }
  }

  Future<void> _initialize() async {
    if (mounted) setState(() { _loadFailed = false; _loading = true; });
    try {
      await initializeDateFormatting('ru_RU', null);
      final odd = await ScheduleService.loadOddWeeks();
      if (!mounted) return;
      setState(() {
        _oddWeeks = odd;
        _loading = false;
      });
    } catch (e) {
      debugPrint('Ошибка инициализации расписания: $e');
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  /// Загрузка расписания для конкретной группы.
  /// Сначала кэш (мгновенно, 0 чтений), затем — Firestore, если кэш устарел.
  Future<void> _loadLessons(String group, {bool forceRefresh = false}) async {
    final generation = ++_loadGeneration;
    bool active() => mounted && generation == _loadGeneration && group == _userGroup;
    // 1. Кэш (только для этой группы!)
    final cached = await CacheService.loadLessons(group);
    if (!active()) return;
    if (cached.isNotEmpty) {
      setState(() => _cachedLessons = cached);
    }

    // 2. Если кэш свежий и не просили forceRefresh — не идём в сеть
    final isFresh = await CacheService.isLessonsFresh(group);
    if (!active()) return;
    if (isFresh && cached.isNotEmpty && !forceRefresh) {
      setState(() => _isRefreshing = false);
      return;
    }

    // 3. Обновляем из Firestore
    setState(() => _isRefreshing = true);
    try {
      final snap = await FirebaseFirestore.instance
          .collection('lessons')
          .where('group', isEqualTo: group)
          .get();
      final lessons =
      snap.docs.map((d) => Lesson.fromMap(d.id, d.data())).toList();

      if (!active()) return;
      setState(() => _cachedLessons = lessons);
      await CacheService.saveLessons(group, lessons);
    } catch (e) {
      debugPrint('Ошибка загрузки пар: $e');
      if (active()) {
        _cachedLessons ??= [];
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось обновить расписание')),
        );
      }
    } finally {
      if (active()) setState(() => _isRefreshing = false);
    }
  }

  Future<void> _onRefresh() async {
    if (_userGroup.isEmpty) return;
    final group = _userGroup;
    await CacheService.invalidateLessons(group);
    if (!mounted || _userGroup != group) return;
    await _loadLessons(group, forceRefresh: true);
    if (!mounted || _userGroup != group) return;
    try {
      await ScheduleService.rescheduleReminders(
        _cachedLessons ?? [],
        _oddWeeks,
        userSubgroup: _userSubgroup,
      );
    } catch (e) {
      debugPrint('rescheduleReminders: $e');
    }
  }

  List<DateTime> _weekDates() {
    final monday = ScheduleService.mondayOf(DateTime.now());
    final start =
    DateTime(monday.year, monday.month, monday.day + _selectedWeek * 7);
    return List.generate(
        6, (i) => DateTime(start.year, start.month, start.day + i));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final bg = theme.appBarTheme.backgroundColor ?? AppTheme.primaryNavy;
    final fg = theme.appBarTheme.foregroundColor ?? Colors.white;
    return Container(
      color: bg,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              if (!widget.embedded)
                IconButton(
                  icon: Icon(Icons.arrow_back, color: fg),
                  tooltip: 'Назад',
                  onPressed: () => Navigator.pop(context),
                )
              else
                const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Расписание',
                        style: TextStyle(
                            color: fg,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                    if (_userGroup.isNotEmpty)
                      Text(
                        'Группа $_userGroup${_userSubgroup != null ? ' · ${_userSubgroup} пг' : ''}',
                        style: TextStyle(
                            color: fg.withValues(alpha: 0.8), fontSize: 12),
                      ),
                  ],
                ),
              ),
              if (_isRefreshing)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child:
                    CircularProgressIndicator(strokeWidth: 2, color: fg),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadFailed) return AppErrorState(onRetry: _initialize);

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const AppEmptyState(
        icon: Icons.person_outline,
        title: 'Вы не авторизованы',
        message: 'Войдите в аккаунт, чтобы увидеть расписание',
      );
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _userStream,
      builder: (context, userSnapshot) {
        if (userSnapshot.hasError) {
          return AppErrorState(onRetry: () => setState(_setUserStream));
        }
        if (!userSnapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final data = userSnapshot.data?.data();
        final group = ((data?['group'] as String?) ?? '').trim();
        final subgroupRaw = data?['subgroup'];
        final subgroup = subgroupRaw is int
            ? subgroupRaw
            : (subgroupRaw is num ? subgroupRaw.toInt() : null);

        if (group.isEmpty) {
          if (_userGroup.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _userGroup.isEmpty) return;
              ++_loadGeneration;
              setState(() {
                _userGroup = '';
                _userSubgroup = null;
                _cachedLessons = null;
                _isRefreshing = false;
              });
            });
          }
          return const AppEmptyState(
            icon: Icons.groups_outlined,
            title: 'Группа не указана',
            message: 'Укажите группу в профиле, и здесь появится расписание',
          );
        }

        if (group != _userGroup || subgroup != _userSubgroup) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || (group == _userGroup && subgroup == _userSubgroup)) return;
            final groupChanged = group != _userGroup;
            setState(() {
              _userGroup = group;
              _userSubgroup = subgroup;
              if (groupChanged) _cachedLessons = null;
            });
            if (groupChanged || _cachedLessons == null) _loadLessons(group);
          });
        }

        if (_cachedLessons == null || group != _userGroup) {
          return const Center(child: CircularProgressIndicator());
        }

        return RefreshIndicator(
          onRefresh: _onRefresh,
          child: _buildScheduleContent(context, group, subgroup),
        );
      },
    );
  }

  Widget _buildScheduleContent(
      BuildContext context, String group, int? subgroup) {
    final dates = _weekDates();
    final weekNum = ScheduleService.weekNumber(dates.first, _oddWeeks);
    final rangeFmt = DateFormat('d MMMM', 'ru_RU');
    final rangeText =
        '${DateFormat('d', 'ru_RU').format(dates.first)}–${rangeFmt.format(dates.last)} · ${weekNum == 1 ? 'нечётная' : 'чётная'} неделя';
    final selectedDate = dates[_selectedDay.clamp(0, dates.length - 1)];

    final all = _cachedLessons!;
    final lessons = ScheduleService.lessonsForDate(
      all,
      selectedDate,
      _oddWeeks,
      userSubgroup: subgroup,
    );

    final now = DateTime.now();
    final next = ScheduleService.next(ScheduleService.occurrences(
        all, now, _oddWeeks, userSubgroup: subgroup), now);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.zero, // Убираем дефолтные отступы списка
      children: [
        Padding(
          // Возвращаем аккуратный отступ сверху (12)
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: AppSegmented(
            labels: const ['Эта неделя', 'Следующая'],
            index: _selectedWeek,
            onChanged: (i) => setState(() => _selectedWeek = i),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(rangeText,
                style: TextStyle(
                    fontSize: 12, color: appMutedColor(context))),
          ),
        ),
        _buildDayStrip(context, dates),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              children: [
                AppBadge('Лекция', tone: AppTone.accent),
                AppBadge('Практика', tone: AppTone.success),
                AppBadge('Лабораторная', tone: AppTone.warning),
              ],
            ),
          ),
        ),
        if (next != null && next.lesson.room.trim().isNotEmpty)
          ListTile(
            leading: const Icon(Icons.near_me_outlined),
            title: Text('Следующая пара · ${next.lesson.subject}'),
            subtitle: Text("${DateFormat('dd.MM HH:mm').format(next.start)} · ${next.lesson.room}"),
            trailing: const Icon(Icons.map_outlined),
            onTap: () => IndoorMapScreen.openForRoom(context, next.lesson.room,
                building: next.lesson.building),
          ),
        if (lessons.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 48),
            child: AppEmptyState(
              icon: Icons.free_breakfast_outlined,
              title: 'Пар нет',
              message: 'Можно отдохнуть',
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              children: [
                for (int i = 0; i < lessons.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _buildLessonTile(lessons[i], selectedDate),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildLessonTile(Lesson lesson, DateTime selectedDate) {
    final now = DateTime.now();
    final isToday = ScheduleService.dateOnly(selectedDate) ==
        ScheduleService.dateOnly(now);
    bool isNow = false, isPast = false;
    if (isToday) {
      final occ = ScheduleService.occurrenceFor(lesson, selectedDate);
      if (occ != null) {
        isNow = occ.isActiveAt(now);
        isPast = !isNow && occ.end.isBefore(now);
      }
    }
    return LessonTile(lesson: lesson, isNow: isNow, isPast: isPast);
  }

  Widget _buildDayStrip(BuildContext context, List<DateTime> dates) {
    final dark = appIsDark(context);
    final today = ScheduleService.dateOnly(DateTime.now());
    final selectedBg = dark ? AppTheme.accentOnDark : AppTheme.primaryNavy;
    final selectedFg = dark ? const Color(0xFF0B1230) : Colors.white;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: List.generate(dates.length, (i) {
          final selected = i == _selectedDay;
          final isToday = ScheduleService.dateOnly(dates[i]) == today;
          return Expanded(
            child: Semantics(
              button: true,
              selected: selected,
              label: '${_dayNames[i]}, ${dates[i].day}',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _selectedDay = i),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  constraints: const BoxConstraints(minHeight: 56),
                  decoration: BoxDecoration(
                    color: selected ? selectedBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(_dayNames[i],
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: selected
                                  ? selectedFg
                                  : appMutedColor(context))),
                      const SizedBox(height: 2),
                      Text('${dates[i].day}',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: selected
                                  ? selectedFg
                                  : Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color)),
                      const SizedBox(height: 2),
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isToday
                              ? (selected
                              ? selectedFg
                              : appAccentColor(context))
                              : Colors.transparent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}