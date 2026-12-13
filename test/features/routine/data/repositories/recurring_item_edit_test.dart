import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nae_mo/core/database/app_database.dart';
import 'package:nae_mo/features/routine/data/repositories/routine_repository_impl.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_definition.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_rule.dart';
import 'package:nae_mo/features/routine/domain/usecases/get_routine_occurrences.dart';
import 'package:nae_mo/features/task/data/datasources/task_local_data_source_impl.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:nae_mo/features/task/domain/usecases/params/create_task_params.dart';
import 'package:nae_mo/features/task/domain/usecases/params/update_task_params.dart';

void main() {
  late AppDatabase db;
  late RoutineRepositoryImpl routines;
  late TaskLocalDataSourceImpl tasks;
  final jan = DateTime(2027, 1, 31);
  final feb = DateTime(2027, 2, 28);
  final mar = DateTime(2027, 3, 31);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    routines = RoutineRepositoryImpl(db);
    tasks = TaskLocalDataSourceImpl(db);
  });
  tearDown(() => db.close());

  Future<void> create({bool manual = false}) async {
    final result = await routines.create(RoutineDefinition(
      title: '월말 정리',
      kind: TaskKind.todo,
      rule: RoutineRule(
        id: 'monthly',
        startDate: jan,
        endDate: manual ? null : mar,
        frequency: RoutineFrequency.monthly,
        creationMode:
            manual ? RoutineCreationMode.manual : RoutineCreationMode.automatic,
      ),
    ));
    expect(result.failure, isNull);
  }

  test('following splits dates without changing the month-end anchor',
      () async {
    await create();
    final selected = (await tasks.getByDate(feb)).single;
    final later = (await tasks.getByDate(mar)).single;
    await tasks.toggleComplete(later.id);
    await tasks.update(UpdateTaskParams(
      id: later.id,
      targetDate: DateTime(2027, 4, 1),
    ));

    final result = await routines.editRecurringItems(
      UpdateTaskParams(
        id: selected.id,
        title: '새 월말 정리',
        hasTime: true,
        startDateTime: DateTime(2027, 2, 28, 21),
        endDateTime: DateTime(2027, 3, 1),
      ),
      RecurringEditScope.thisAndFollowing,
    );
    expect(result.failure, isNull);
    expect((await tasks.getByDate(jan)).single.title, '월말 정리');
    final moved = await tasks.getById(later.id);
    expect(moved.targetDate, DateTime(2027, 4, 1));
    expect(moved.occurrenceDate, mar);
    expect(moved.title, '새 월말 정리');
    expect(moved.startDateTime, DateTime(2027, 4, 1, 21));
    expect(moved.endDateTime, DateTime(2027, 4, 2));
    expect(moved.isCompleted, isTrue);
    expect(moved.routineId, result.data!.routineId);
    final rules = (await routines.getAll()).data!;
    final following = rules.singleWhere((rule) => rule.id == moved.routineId);
    final dates = const GetRoutineOccurrences()(
      following.rule,
      from: jan,
      through: mar,
    );
    expect(dates.data!.map((item) => item.date), [feb, mar]);
    expect(rules.singleWhere((rule) => rule.id == 'monthly').rule.endDate,
        DateTime(2027, 2, 27));
  });

  test(
      'moving one manual item claims its original day, then all updates its rule',
      () async {
    await create(manual: true);
    await tasks.insert(
        'one',
        CreateTaskParams(
          title: '월말 정리',
          kind: TaskKind.todo,
          targetDate: feb,
          routineId: 'monthly',
        ));
    await tasks.update(UpdateTaskParams(
      id: 'one',
      targetDate: DateTime(2027, 3, 1),
    ));
    expect((await routines.getClaimedRoutineIds(feb)).data, {'monthly'});
    expect((await routines.getClaimedRoutineIds(DateTime(2027, 3, 1))).data,
        isEmpty);
    final edit = await routines.editRecurringItems(
      const UpdateTaskParams(id: 'one', title: '새 제목'),
      RecurringEditScope.all,
    );
    expect(edit.data!.title, '새 제목');
    expect((await routines.getAll()).data!.single.title, '새 제목');
  });

  test('task write failure rolls back the split and every edit', () async {
    await create();
    final selected = (await tasks.getByDate(feb)).single;
    await db.customStatement('''CREATE TRIGGER reject_split_task
      BEFORE UPDATE OF title ON tasks WHEN NEW.title = '실패'
      BEGIN SELECT RAISE(ABORT, 'task write failed'); END''');
    final result = await routines.editRecurringItems(
      UpdateTaskParams(id: selected.id, title: '실패'),
      RecurringEditScope.thisAndFollowing,
    );
    expect(result.failure, isNotNull);
    final rule = (await routines.getAll()).data!.single;
    expect(rule.rule.endDate, mar);
    expect((await tasks.getById(selected.id)).title, '월말 정리');
  });
}
