import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nae_mo/core/database/app_database.dart';
import 'package:nae_mo/core/database/app_database_provider.dart';
import 'package:nae_mo/core/errors/failure.dart';
import 'package:nae_mo/core/utils/result.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_definition.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_rule.dart';
import 'package:nae_mo/features/routine/domain/repositories/routine_repository.dart';
import 'package:nae_mo/features/routine/domain/usecases/get_routine_occurrences.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:uuid/uuid.dart';

class RoutineRepositoryImpl implements RoutineRepository {
  const RoutineRepositoryImpl(this._db);
  final AppDatabase _db;

  @override
  Future<Result<List<RoutineDefinition>>> getAll() async {
    try {
      // Drift's select/orderBy API: https://drift.simonbinder.eu/dart_api/select/
      final rows = await (_db.select(_db.routineTable)
            ..orderBy([
              (t) => OrderingTerm.asc(t.createdAt),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .get();
      return success(List.unmodifiable(rows.map(_toEntity)));
    } catch (_) {
      return fail(const CacheFailure('루틴을 불러오지 못했습니다.'));
    }
  }

  @override
  Future<Result<RoutineDefinition>> create(RoutineDefinition routine) async {
    final validation = routine.validate();
    if (validation != null) return fail(validation);

    try {
      final row = await _db.transaction(() async {
        final saved = await _db.into(_db.routineTable).insertReturning(
              _definitionRow(routine).copyWith(id: Value(routine.id)),
            );
        await _insertOccurrences(routine, _automaticDates(routine.rule));
        return saved;
      });
      return success(_toEntity(row));
    } catch (_) {
      return fail(const CacheFailure('루틴을 저장하지 못했습니다.'));
    }
  }

  @override
  Future<Result<RoutineDefinition>> update(RoutineDefinition routine) async {
    final validation = routine.validate();
    if (validation != null) return fail(validation);
    try {
      // Save the rule and new occurrences together.
      // https://drift.simonbinder.eu/dart_api/transactions/
      return await _db.transaction(() async {
        final current = await _routineById(routine.id).getSingleOrNull();
        if (current == null) {
          return fail(const CacheFailure('루틴을 찾지 못했습니다.'));
        }
        final newDates = _automaticDates(routine.rule)
          ..removeAll(_automaticDates(_toEntity(current).rule));
        if (newDates.isNotEmpty) {
          final existing = await (_db.select(_db.taskTable)
                ..where((row) => row.routineId.equals(routine.id)))
              .get();
          newDates.removeAll(existing.map((task) => task.targetDate));
        }
        await (_db.update(_db.routineTable)
              ..where((row) => row.id.equals(routine.id)))
            .write(_definitionRow(routine));
        await _insertOccurrences(routine, newDates);
        return success(_toEntity(await _routineById(routine.id).getSingle()));
      });
    } catch (_) {
      return fail(const CacheFailure('루틴을 수정하지 못했습니다.'));
    }
  }

  @override
  Future<Result<void>> delete(String id) async {
    try {
      // Detach existing calendar items in the same transaction as rule deletion.
      // https://drift.simonbinder.eu/dart_api/transactions/
      await _db.transaction(() async {
        await (_db.update(_db.taskTable)
              ..where((row) => row.routineId.equals(id)))
            .write(const TaskTableCompanion(routineId: Value(null)));
        await (_db.delete(_db.routineTable)..where((row) => row.id.equals(id)))
            .go();
      });
      return success(null);
    } catch (_) {
      return fail(const CacheFailure('루틴을 삭제하지 못했습니다.'));
    }
  }

  SimpleSelectStatement<$RoutineTableTable, RoutineTableData> _routineById(
    String id,
  ) =>
      _db.select(_db.routineTable)..where((row) => row.id.equals(id));

  Future<void> _insertOccurrences(
    RoutineDefinition routine,
    Set<DateTime> dates,
  ) async {
    if (dates.isEmpty) return;
    // https://drift.simonbinder.eu/dart_api/writes/#inserts
    await _db.batch((batch) => batch.insertAll(_db.taskTable, [
          for (final date in dates) _automaticTask(routine, date),
        ]));
  }
}

Set<DateTime> _automaticDates(RoutineRule rule) {
  if (rule.creationMode != RoutineCreationMode.automatic) return {};
  final occurrences = const GetRoutineOccurrences()(
    rule,
    from: rule.startDate,
    through: rule.endDate!,
  );
  if (occurrences.failure case final failure?) throw failure;
  return occurrences.data!.map((occurrence) => occurrence.date).toSet();
}

RoutineTableCompanion _definitionRow(RoutineDefinition routine) {
  final rule = routine.rule;
  final weekdays = rule.weekdays.toList()..sort();
  return RoutineTableCompanion(
    title: Value(routine.title.trim()),
    kind: Value(routine.kind.name),
    categoryId: Value(routine.categoryId),
    startDate: Value(rule.startDate),
    endDate: Value(rule.endDate),
    frequency: Value(rule.frequency.name),
    creationMode: Value(rule.creationMode.name),
    interval: Value(rule.interval),
    customUnit: Value(rule.customUnit?.name),
    weekdays: Value(weekdays.join(',')),
    hasTime: Value(routine.hasTime),
    isAllDay: Value(routine.isAllDay),
    startMinute: Value(routine.startMinute),
    endMinute: Value(routine.endMinute),
  );
}

TaskTableCompanion _automaticTask(RoutineDefinition routine, DateTime date) {
  DateTime? atMinute(int? minute) => minute == null
      ? null
      : DateTime(date.year, date.month, date.day, 0, minute);
  return TaskTableCompanion.insert(
    id: const Uuid().v4(),
    title: routine.title.trim(),
    kind: Value(routine.kind),
    targetDate: Value(date),
    categoryId: Value(routine.categoryId),
    routineId: Value(routine.id),
    hasTime: Value(routine.hasTime),
    isAllDay: Value(routine.isAllDay),
    startDateTime: Value(atMinute(routine.startMinute)),
    endDateTime: Value(atMinute(routine.endMinute)),
  );
}

RoutineDefinition _toEntity(RoutineTableData row) {
  final weekdays = row.weekdays.isEmpty
      ? <int>{}
      : row.weekdays.split(',').map(int.parse).toSet();
  return RoutineDefinition(
    rule: RoutineRule(
      id: row.id,
      startDate: row.startDate,
      endDate: row.endDate,
      frequency: RoutineFrequency.values.byName(row.frequency),
      creationMode: RoutineCreationMode.values.byName(row.creationMode),
      interval: row.interval,
      customUnit: row.customUnit == null
          ? null
          : RoutineIntervalUnit.values.byName(row.customUnit!),
      weekdays: weekdays,
    ),
    title: row.title,
    kind: TaskKind.values.byName(row.kind),
    categoryId: row.categoryId,
    hasTime: row.hasTime,
    isAllDay: row.isAllDay,
    startMinute: row.startMinute,
    endMinute: row.endMinute,
  );
}

final routineRepositoryProvider = Provider.autoDispose<RoutineRepository>(
  (ref) => RoutineRepositoryImpl(ref.watch(appDatabaseProvider)),
);
