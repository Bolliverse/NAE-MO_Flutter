import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nae_mo/core/database/app_database.dart';
import 'package:nae_mo/core/errors/app_exception.dart';
import 'package:nae_mo/core/errors/failure.dart';
import 'package:nae_mo/features/calendar/domain/usecases/get_month_overview_use_case.dart';
import 'package:nae_mo/features/calendar/domain/usecases/get_today_overview_use_case.dart';
import 'package:nae_mo/features/calendar/domain/usecases/get_week_overview_use_case.dart';
import 'package:nae_mo/features/category/data/datasources/category_local_data_source_impl.dart';
import 'package:nae_mo/features/category/data/mappers/category_mapper.dart';
import 'package:nae_mo/features/category/data/repositories/category_repository_impl.dart';
import 'package:nae_mo/features/routine/data/repositories/routine_repository_impl.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_definition.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_rule.dart';
import 'package:nae_mo/features/routine/domain/usecases/routine_use_cases.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:nae_mo/features/task/domain/usecases/params/create_task_params.dart';
import 'package:nae_mo/features/task/data/datasources/task_local_data_source_impl.dart';
import 'package:nae_mo/features/task/data/mappers/task_mapper.dart';
import 'package:nae_mo/features/task/data/repositories/task_repository_impl.dart';

void main() {
  late AppDatabase db;
  late RoutineRepositoryImpl repository;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = RoutineRepositoryImpl(db);
  });
  tearDown(() => db.close());

  test('round-trips every rule field and canonical weekly day order', () async {
    final category = (await db.select(db.categoryTable).get()).first;
    final input =
        _routine(id: 'weekly-z', title: '  격주 운동  ', categoryId: category.id);
    final saved = await CreateRoutineUseCase(repository)(input);
    expect(saved.failure, null);
    expect(saved.data!.title, '격주 운동');
    expect(saved.data!.rule.weekdays, {1, 6, 7});

    final stored = (await db.select(db.routineTable).get()).single;
    expect(stored.weekdays, '1,6,7');
    expect(stored.interval, 2);
    expect(stored.customUnit, 'week');
    expect(stored.startMinute, 540);
    expect(stored.endMinute, 600);
    expect(stored.categoryId, category.id);

    final loadedList = (await GetRoutinesUseCase(repository)()).data!;
    final loaded = loadedList.single;
    expect(loaded.id, input.id);
    expect(loaded.title, '격주 운동');
    expect(loaded.kind, TaskKind.todo);
    expect(loaded.rule.frequency, RoutineFrequency.custom);
    expect(loaded.rule.creationMode, RoutineCreationMode.manual);
    expect(loaded.rule.customUnit, RoutineIntervalUnit.week);
    expect(loaded.rule.weekdays, {1, 6, 7});
    expect(loaded.hasTime, true);
    expect(loaded.startMinute, 540);
    expect(loaded.endMinute, 600);
    expect(loaded.rule.validate(), null);
    expect(() => loadedList.clear(), throwsUnsupportedError);
  });

  test('lists routines stably and keeps a bounded all-day event', () async {
    final event = _routine(
        id: 'z',
        kind: TaskKind.event,
        isAllDay: true,
        hasTime: false,
        startMinute: null,
        endMinute: null,
        rule: RoutineRule(
            id: 'z',
            startDate: DateTime(2026, 9, 30),
            endDate: DateTime(2026, 12, 31),
            frequency: RoutineFrequency.monthly,
            creationMode: RoutineCreationMode.automatic));
    final todo = _routine(id: 'a');
    expect((await CreateRoutineUseCase(repository)(event)).failure, null);
    expect((await CreateRoutineUseCase(repository)(todo)).failure, null);
    final loaded = (await repository.getAll()).data!;
    expect(loaded.map((routine) => routine.id), ['a', 'z']);
    expect(loaded.last.isAllDay, true);
    expect(loaded.last.rule.endDate, DateTime(2026, 12, 31));
    expect(loaded.last.rule.creationMode, RoutineCreationMode.automatic);
  });

  test('bounded automatic Todo creates linked tasks visible by date and range',
      () async {
    final rule = RoutineRule(
      id: 'daily-auto',
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 10, 3),
      frequency: RoutineFrequency.daily,
      creationMode: RoutineCreationMode.automatic,
    );
    final saved = await CreateRoutineUseCase(repository)(
      _routine(id: rule.id, title: '물 마시기', rule: rule),
    );
    expect(saved.failure, null);

    final dates = (await db.select(db.taskTable).get())
        .map((task) => task.targetDate)
        .toList();
    expect(dates, [
      DateTime(2026, 10, 1),
      DateTime(2026, 10, 2),
      DateTime(2026, 10, 3),
    ]);
    final day = await (db.select(db.taskTable)
          ..where((row) => row.targetDate.equals(DateTime(2026, 10, 2))))
        .get();
    expect(day.single.routineId, rule.id);
    expect(day.single.title, '물 마시기');
    expect(day.single.kind, TaskKind.todo);
    expect(day.single.startDateTime, DateTime(2026, 10, 2, 9));
    expect(day.single.endDateTime, DateTime(2026, 10, 2, 10));

    final tasks = TaskRepositoryImpl(
      dataSource: TaskLocalDataSourceImpl(db),
      mapper: const TaskMapper(),
    );
    final categories = CategoryRepositoryImpl(
      dataSource: CategoryLocalDataSourceImpl(db),
      mapper: const CategoryMapper(),
    );
    final today = (await GetTodayOverviewUseCase(tasks, categories)(
      DateTime(2026, 10, 2),
    ))
        .data!;
    final week = (await GetWeekOverviewUseCase(tasks, categories)(
      DateTime(2026, 10, 2),
    ))
        .data!;
    final month = (await GetMonthOverviewUseCase(tasks, categories)(
      DateTime(2026, 10, 1),
    ))
        .data!;
    expect(today.timelineItems.single.task.routineId, rule.id);
    expect(week.days[DateTime.friday - 1].todoCount, 1);
    expect(month.day(2).entries.single.task.routineId, rule.id);

    await repository.getAll();
    expect((await db.select(db.taskTable).get()), hasLength(3));
  });

  test('monthly automatic event uses clamped dates and all-day shape',
      () async {
    final rule = RoutineRule(
      id: 'monthly-auto',
      startDate: DateTime(2027, 1, 31),
      endDate: DateTime(2027, 4, 30),
      frequency: RoutineFrequency.monthly,
      creationMode: RoutineCreationMode.automatic,
    );
    final saved = await CreateRoutineUseCase(repository)(
      _routine(
        id: rule.id,
        title: '월말 점검',
        kind: TaskKind.event,
        rule: rule,
        hasTime: false,
        isAllDay: true,
        startMinute: null,
        endMinute: null,
      ),
    );
    expect(saved.failure, null);
    final rows = await db.select(db.taskTable).get();
    expect(rows.map((row) => row.targetDate), [
      DateTime(2027, 1, 31),
      DateTime(2027, 2, 28),
      DateTime(2027, 3, 31),
      DateTime(2027, 4, 30),
    ]);
    expect(rows.every((row) => row.isAllDay && !row.hasTime), isTrue);
  });

  test('manual rule persists without creating Tasks', () async {
    final saved = await CreateRoutineUseCase(repository)(
      _routine(id: 'manual'),
    );
    expect(saved.failure, null);
    expect(await db.select(db.taskTable).get(), isEmpty);
  });

  test('automatic insert failure rolls back the routine and all Tasks',
      () async {
    await db.customStatement('''CREATE TRIGGER reject_auto_task
      BEFORE INSERT ON tasks WHEN NEW.title = 'rollback' BEGIN
      SELECT RAISE(ABORT, 'simulated task failure'); END''');
    final rule = RoutineRule(
      id: 'rollback',
      startDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 10, 2),
      frequency: RoutineFrequency.daily,
      creationMode: RoutineCreationMode.automatic,
    );
    final saved = await CreateRoutineUseCase(repository)(
      _routine(id: rule.id, title: 'rollback', rule: rule),
    );
    expect(saved.failure, isA<CacheFailure>());
    expect(await db.select(db.routineTable).get(), isEmpty);
    expect(await db.select(db.taskTable).get(), isEmpty);
  });

  test('duplicate ID failure leaves the original routine unchanged', () async {
    final original = _routine(id: 'same');
    final duplicate = _routine(id: 'same', title: '다른 제목');
    expect((await CreateRoutineUseCase(repository)(original)).failure, null);
    expect((await CreateRoutineUseCase(repository)(duplicate)).failure,
        isA<CacheFailure>());
    final loaded = (await repository.getAll()).data!;
    expect(loaded.length, 1);
    expect(loaded.single.title, original.title);
  });

  test('automatic rule edits add new dates and preserve existing task edits',
      () async {
    final original = _daily('auto', title: '운동', endDay: 2);
    await repository.create(original);
    final first = (await db.select(db.taskTable).get())
        .singleWhere((item) => item.targetDate.day == 1);
    await (db.update(db.taskTable)..where((row) => row.id.equals(first.id)))
        .write(const TaskTableCompanion(
      title: Value('개별 변경'),
      isCompleted: Value(true),
    ));
    await (db.delete(db.taskTable)
          ..where((row) => row.targetDate.equals(DateTime(2026, 10, 2))))
        .go();

    final updated = _daily('auto', title: '체조', endDay: 3);
    expect((await repository.update(updated)).data!.title, '체조');
    expect((await repository.update(updated)).failure, isNull);
    final rows = await db.select(db.taskTable).get();
    expect(rows.map((item) => item.targetDate.day), unorderedEquals([1, 3]));
    final kept = rows.singleWhere((item) => item.id == first.id);
    expect(kept.title, '개별 변경');
    expect(kept.isCompleted, isTrue);
    expect(rows.singleWhere((item) => item.targetDate.day == 3).title, '체조');
  });

  test('switching to automatic avoids duplicating a confirmed manual item',
      () async {
    await repository.create(_daily('switch', title: '산책'));
    await db.into(db.taskTable).insert(TaskTableCompanion.insert(
          id: 'confirmed',
          title: '확정한 산책',
          routineId: const Value('switch'),
          targetDate: Value(DateTime(2026, 10, 1)),
        ));

    expect(
      (await repository.update(_daily('switch', title: '산책', endDay: 2)))
          .failure,
      isNull,
    );
    final rows = await db.select(db.taskTable).get();
    expect(rows.map((item) => item.targetDate.day), unorderedEquals([1, 2]));
    expect(rows.singleWhere((item) => item.id == 'confirmed').title, '확정한 산책');
  });

  test('failed rule edit rolls back and rule deletion keeps linked tasks',
      () async {
    await repository.create(_daily('auto', title: '공부', endDay: 1));
    final task = (await db.select(db.taskTable).get()).single;
    await db.customStatement('''CREATE TRIGGER reject_more_tasks
      BEFORE INSERT ON tasks WHEN NEW.title = '실패' BEGIN
      SELECT RAISE(ABORT, 'simulated task failure'); END''');

    expect(
      (await repository.update(_daily('auto', title: '실패', endDay: 2))).failure,
      isA<CacheFailure>(),
    );
    expect((await repository.getAll()).data!.single.title, '공부');
    expect((await db.select(db.taskTable).get()).single, task);

    expect((await repository.delete('auto')).failure, isNull);
    expect((await repository.getAll()).data, isEmpty);
    expect(
        (await db.select(db.taskTable).get()).single,
        task.copyWith(
          routineId: const Value(null),
          occurrenceDate: const Value(null),
        ));
  });

  test('a stale confirmation cannot add an item after its rule is deleted',
      () async {
    final rule = _daily('manual', title: '산책');
    await repository.create(rule);
    final staleCandidate = CreateTaskParams(
      title: rule.title,
      kind: rule.kind,
      targetDate: rule.rule.startDate,
      routineId: rule.id,
    );
    await repository.delete(rule.id);
    await expectLater(
      TaskLocalDataSourceImpl(db).insert('stale', staleCandidate),
      throwsA(isA<CacheException>()),
    );
    expect(await db.select(db.taskTable).get(), isEmpty);
  });

  test('deleting a category clears Task and routine links atomically',
      () async {
    final category = (await db.select(db.categoryTable).get()).first;
    expect(
        (await CreateRoutineUseCase(repository)(
                _routine(id: 'linked', categoryId: category.id)))
            .failure,
        null);
    await db.into(db.taskTable).insert(TaskTableCompanion.insert(
        id: 'instance',
        title: '운동',
        categoryId: Value(category.id),
        routineId: const Value('linked'),
        targetDate: Value(DateTime(2026, 9, 30))));

    await CategoryLocalDataSourceImpl(db).delete(category.id);
    final linkedTask = (await db.select(db.taskTable).get()).single;
    expect(linkedTask.categoryId, null);
    expect(linkedTask.routineId, 'linked');
    expect((await repository.getAll()).data!.single.categoryId, null);
    expect(
        (await db.select(db.categoryTable).get())
            .any((row) => row.id == category.id),
        false);
  });

  test('failed category delete rolls back both link updates', () async {
    final category = (await db.select(db.categoryTable).get()).first;
    expect(
        (await CreateRoutineUseCase(repository)(
                _routine(id: 'linked', categoryId: category.id)))
            .failure,
        null);
    await db.into(db.taskTable).insert(TaskTableCompanion.insert(
        id: 'instance',
        title: '운동',
        categoryId: Value(category.id),
        targetDate: Value(DateTime(2026, 9, 30))));
    await db.customStatement('''CREATE TRIGGER reject_category_delete
      BEFORE DELETE ON categories BEGIN
      SELECT RAISE(ABORT, 'simulated failure'); END''');

    await expectLater(CategoryLocalDataSourceImpl(db).delete(category.id),
        throwsA(isA<CacheException>()));
    expect(
        (await db.select(db.taskTable).get()).single.categoryId, category.id);
    expect((await repository.getAll()).data!.single.categoryId, category.id);
  });
}

RoutineDefinition _daily(String id, {required String title, int? endDay}) =>
    RoutineDefinition(
      rule: RoutineRule(
        id: id,
        startDate: DateTime(2026, 10, 1),
        endDate: endDay == null ? null : DateTime(2026, 10, endDay),
        frequency: RoutineFrequency.daily,
        creationMode: endDay == null
            ? RoutineCreationMode.manual
            : RoutineCreationMode.automatic,
      ),
      title: title,
      kind: TaskKind.todo,
    );

RoutineDefinition _routine({
  required String id,
  String title = '격주 운동',
  TaskKind kind = TaskKind.todo,
  String? categoryId,
  bool hasTime = true,
  bool isAllDay = false,
  int? startMinute = 540,
  int? endMinute = 600,
  RoutineRule? rule,
}) =>
    RoutineDefinition(
      rule: rule ??
          RoutineRule(
              id: id,
              startDate: DateTime(2026, 9, 30),
              frequency: RoutineFrequency.custom,
              creationMode: RoutineCreationMode.manual,
              interval: 2,
              customUnit: RoutineIntervalUnit.week,
              weekdays: {7, 1, 6}),
      title: title,
      kind: kind,
      categoryId: categoryId,
      hasTime: hasTime,
      isAllDay: isAllDay,
      startMinute: startMinute,
      endMinute: endMinute,
    );
