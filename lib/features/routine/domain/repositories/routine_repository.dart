import 'package:nae_mo/core/utils/result.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_definition.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:nae_mo/features/task/domain/usecases/params/update_task_params.dart';

abstract interface class RoutineRepository {
  Future<Result<List<RoutineDefinition>>> getAll();
  Future<Result<RoutineDefinition>> create(RoutineDefinition routine);
  Future<Result<RoutineDefinition>> update(RoutineDefinition routine);
  Future<Result<void>> delete(String id);
  Future<Result<Set<String>>> getClaimedRoutineIds(DateTime date);
  Future<Result<Task>> editRecurringItems(
    UpdateTaskParams params,
    RecurringEditScope scope,
  );
}
