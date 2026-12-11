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
import 'package:nae_mo/features/task/data/mappers/task_mapper.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:nae_mo/features/task/domain/usecases/params/update_task_params.dart';
import 'package:nae_mo/features/task/domain/validation/task_validator.dart';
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
          newDates.removeAll(
            existing.map((task) => task.occurrenceDate ?? task.targetDate),
          );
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
            .write(const TaskTableCompanion(
          routineId: Value(null),
          occurrenceDate: Value(null),
        ));
        await (_db.delete(_db.routineTable)..where((row) => row.id.equals(id)))
            .go();
      });
      return success(null);
    } catch (_) {
      return fail(const CacheFailure('루틴을 삭제하지 못했습니다.'));
    }
  }

  @override
  Future<Result<Set<String>>> getClaimedRoutineIds(DateTime date) async {
    try {
      final rows = await (_db.select(_db.taskTable)
            ..where((row) =>
                row.routineId.isNotNull() &
                (row.occurrenceDate.equals(date) |
                    (row.occurrenceDate.isNull() &
                        row.targetDate.equals(date)))))
          .get();
      return success(rows.map((row) => row.routineId!).toSet());
    } catch (_) {
      return fail(const CacheFailure('루틴 후보를 불러오지 못했습니다.'));
    }
  }

  @override
  Future<Result<Task>> editRecurringItems(
    UpdateTaskParams params,
    RecurringEditScope scope,
  ) async {
    try {
      // Updating the rules and their linked tasks is atomic.
      // https://drift.simonbinder.eu/dart_api/transactions/
      return await _db.transaction(() async {
        final selected = await _taskById(params.id).getSingleOrNull();
        final routineId = selected?.routineId;
        if (selected == null || routineId == null) {
          return fail(const ValidationFailure('연결된 루틴을 찾지 못했습니다.'));
        }
        final stored = await _routineById(routineId).getSingleOrNull();
        if (stored == null) {
          return fail(const ValidationFailure('연결된 루틴을 찾지 못했습니다.'));
        }
        if (scope == RecurringEditScope.thisItem ||
            (params.targetDate != null &&
                params.targetDate != selected.targetDate) ||
            params.kind != null ||
            params.isCompleted != null) {
          return fail(
              const ValidationFailure('여러 항목을 수정할 때는 날짜, 종류, 완료 상태를 유지합니다.'));
        }

        final edit = _OccurrenceEdit(params, selected);
        if (edit.isEmpty) return success(const TaskMapper().toEntity(selected));
        final cutoff = selected.occurrenceDate ?? selected.targetDate;
        final rule = _toEntity(stored).rule;
        final affectsRule = scope == RecurringEditScope.all ||
            rule.endDate == null ||
            !cutoff.isAfter(rule.endDate!);
        final split = affectsRule &&
            scope == RecurringEditScope.thisAndFollowing &&
            cutoff.isAfter(rule.activeFrom ?? rule.startDate);
        final newId = split ? const Uuid().v4() : routineId;
        if (affectsRule) {
          final editedRule = stored.copyWith(
            id: newId,
            activeFrom: Value(split ? cutoff : rule.activeFrom),
            title: edit.title ?? stored.title,
            categoryId: edit.categoryId,
            hasTime: edit.hasTime,
            isAllDay: edit.isAllDay,
            startMinute: edit.startMinute,
            endMinute: edit.endMinute,
          );
          final failure = _toEntity(editedRule).validate();
          if (failure != null) throw failure;
          if (split) {
            await (_db.update(_db.routineTable)
                  ..where((row) => row.id.equals(routineId)))
                .write(RoutineTableCompanion(
              endDate:
                  Value(DateTime(cutoff.year, cutoff.month, cutoff.day - 1)),
            ));
            await _db.into(_db.routineTable).insert(editedRule);
          } else {
            await _db.update(_db.routineTable).replace(editedRule);
          }
        }

        final siblings = await (_db.select(_db.taskTable)
              ..where((row) => row.routineId.equals(routineId)))
            .get();
        for (final item in siblings) {
          final originalDate = item.occurrenceDate ?? item.targetDate;
          if (scope == RecurringEditScope.thisAndFollowing &&
              originalDate.isBefore(cutoff)) {
            continue;
          }
          final changes = edit.forItem(item, newId);
          final updated = item.copyWithCompanion(changes);
          final failure = TaskValidator.validate(TaskDraft(
            kind: updated.kind,
            targetDate: updated.targetDate,
            isCompleted: updated.isCompleted,
            hasTime: updated.hasTime,
            startDateTime: updated.startDateTime,
            endDateTime: updated.endDateTime,
            isAllDay: updated.isAllDay,
          ));
          if (failure != null) throw failure;
          await (_db.update(_db.taskTable)
                ..where((row) => row.id.equals(item.id)))
              .write(changes);
        }
        return success(const TaskMapper()
            .toEntity(await _taskById(params.id).getSingle()));
      });
    } on ValidationFailure catch (failure) {
      return fail(failure);
    } catch (_) {
      return fail(const CacheFailure('반복 항목을 수정하지 못했습니다.'));
    }
  }

  SimpleSelectStatement<$TaskTableTable, TaskTableData> _taskById(String id) =>
      _db.select(_db.taskTable)..where((row) => row.id.equals(id));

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

class _OccurrenceEdit {
  _OccurrenceEdit(UpdateTaskParams params, TaskTableData current) {
    final before = const TaskMapper().toEntity(current);
    final draft = params.resolve(before);
    final failure = TaskValidator.validate(draft);
    if (failure != null) throw failure;
    final editedTitle = params.title?.trim();
    if (editedTitle != null && editedTitle.isEmpty) {
      throw const ValidationFailure('항목 제목을 입력해 주세요.');
    }
    title = editedTitle == current.title ? null : editedTitle;
    final category =
        params.clearCategory ? null : params.categoryId ?? current.categoryId;
    if (category != current.categoryId) categoryId = Value(category);
    if (draft.hasTime != current.hasTime ||
        draft.isAllDay != current.isAllDay ||
        draft.startDateTime != current.startDateTime ||
        draft.endDateTime != current.endDateTime) {
      hasTime = draft.hasTime;
      isAllDay = draft.isAllDay;
      startMinute = Value(_minute(draft.startDateTime, current.targetDate));
      endMinute = Value(_minute(draft.endDateTime, current.targetDate));
    }
  }

  String? title;
  Value<String?> categoryId = const Value.absent();
  bool? hasTime;
  bool? isAllDay;
  Value<int?> startMinute = const Value.absent();
  Value<int?> endMinute = const Value.absent();

  bool get isEmpty => title == null && !categoryId.present && hasTime == null;

  TaskTableCompanion forItem(TaskTableData item, String routineId) =>
      TaskTableCompanion(
        title: title == null ? const Value.absent() : Value(title!),
        categoryId: categoryId,
        routineId: Value(routineId),
        occurrenceDate: Value(item.occurrenceDate ?? item.targetDate),
        hasTime: hasTime == null ? const Value.absent() : Value(hasTime!),
        isAllDay: isAllDay == null ? const Value.absent() : Value(isAllDay!),
        startDateTime: startMinute.present
            ? Value(_atMinute(item.targetDate, startMinute.value))
            : const Value.absent(),
        endDateTime: endMinute.present
            ? Value(_atMinute(item.targetDate, endMinute.value))
            : const Value.absent(),
      );

  static int? _minute(DateTime? value, DateTime date) {
    if (value == null) return null;
    final local = value.toLocal();
    if (local == DateTime(date.year, date.month, date.day + 1)) return 1440;
    if (local.year != date.year ||
        local.month != date.month ||
        local.day != date.day) {
      throw const ValidationFailure('반복 시간은 각 발생일 안에서 설정해 주세요.');
    }
    return local.hour * 60 + local.minute;
  }
}

DateTime? _atMinute(DateTime date, int? minute) => minute == null
    ? null
    : DateTime(date.year, date.month, date.day, 0, minute);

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
    activeFrom: Value(rule.activeFrom),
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
  return TaskTableCompanion.insert(
    id: const Uuid().v4(),
    title: routine.title.trim(),
    kind: Value(routine.kind),
    targetDate: Value(date),
    categoryId: Value(routine.categoryId),
    routineId: Value(routine.id),
    occurrenceDate: Value(date),
    hasTime: Value(routine.hasTime),
    isAllDay: Value(routine.isAllDay),
    startDateTime: Value(_atMinute(date, routine.startMinute)),
    endDateTime: Value(_atMinute(date, routine.endMinute)),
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
      activeFrom: row.activeFrom,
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
