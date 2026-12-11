import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nae_mo/core/errors/failure.dart';
import 'package:nae_mo/core/utils/result.dart';
import 'package:nae_mo/features/routine/domain/usecases/routine_use_cases.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart';
import 'package:nae_mo/features/task/domain/usecases/create_task_use_case.dart';
import 'package:nae_mo/features/task/domain/usecases/delete_task_use_case.dart';
import 'package:nae_mo/features/task/domain/usecases/params/create_task_params.dart';
import 'package:nae_mo/features/task/domain/usecases/params/update_task_params.dart';
import 'package:nae_mo/features/task/domain/usecases/update_task_use_case.dart';
import 'package:nae_mo/features/task/presentation/states/new_item_schedule_draft.dart';
import 'package:nae_mo/features/task/presentation/widgets/new_item_category_input.dart';

typedef NewItemTimePicker = Future<TimeOfDay?> Function(
  BuildContext context,
  TimeOfDay initialTime,
);

typedef NewItemSaver = Future<Result<Task>> Function(CreateTaskParams params);
typedef ItemUpdater = Future<Result<Task>> Function(UpdateTaskParams params);
typedef ItemDeleter = Future<Result<void>> Function(String id);

CreateTaskParams buildNewItemParams({
  required String title,
  required DateTime selectedDate,
  required NewItemScheduleDraft draft,
  required String? categoryId,
}) {
  final local = selectedDate.toLocal();
  final date = DateTime(local.year, local.month, local.day);
  final hasTime = draft.activeMode == NewItemTimeMode.timed;

  DateTime? at(TimeOfDay? value) {
    return value == null
        ? null
        : DateTime(
            date.year,
            date.month,
            date.day,
            value.hour,
            value.minute,
          );
  }

  return CreateTaskParams(
    title: title.trim(),
    kind: draft.kind == NewItemKind.event ? TaskKind.event : TaskKind.todo,
    targetDate: date,
    categoryId: categoryId,
    hasTime: hasTime,
    startDateTime: hasTime ? at(draft.startTime) : null,
    endDateTime: !hasTime
        ? null
        : draft.endsAtMidnight
            ? DateTime(date.year, date.month, date.day + 1)
            : at(draft.endTime),
    isAllDay: draft.activeMode == NewItemTimeMode.allDay,
  );
}

class NewItemPage extends ConsumerStatefulWidget {
  const NewItemPage({
    required this.selectedDate,
    required this.onClose,
    required this.onSaved,
    this.timePicker,
    this.categoryLoader,
    this.saver,
    this.initialTask,
    this.updater,
    this.deleter,
    this.onDeleted,
    super.key,
  });

  final DateTime selectedDate;
  final VoidCallback onClose;
  final VoidCallback onSaved;
  final NewItemTimePicker? timePicker;
  final NewItemCategoryLoader? categoryLoader;
  final NewItemSaver? saver;
  final Task? initialTask;
  final ItemUpdater? updater;
  final ItemDeleter? deleter;
  final VoidCallback? onDeleted;

  @override
  ConsumerState<NewItemPage> createState() => _NewItemPageState();
}

class _NewItemPageState extends ConsumerState<NewItemPage> {
  static const _navy = Color(0xFF2E4175);

  final _titleController = TextEditingController();
  NewItemScheduleDraft _draft = const NewItemScheduleDraft();
  String? _selectedCategoryId;
  bool _isSaving = false;
  bool _choosingScope = false;
  bool _saveFailed = false;
  String? _saveError;
  bool _isDeleting = false;
  bool _deleteFailed = false;
  late DateTime _date;

  bool get _canSave {
    if (_isSaving || _choosingScope || _titleController.text.trim().isEmpty) {
      return false;
    }
    if (!_draft.showsTimeFields) return true;
    return _draft.startTime != null &&
        _draft.endTime != null &&
        _draft.timeRangeError == null;
  }

  @override
  void initState() {
    super.initState();
    final task = widget.initialTask;
    _date = (task?.targetDate ?? widget.selectedDate).toLocal();
    if (task != null) {
      _titleController.text = task.title;
      _selectedCategoryId = task.categoryId;
      _draft = NewItemScheduleDraft(
        kind: task.isEvent ? NewItemKind.event : NewItemKind.todo,
        eventMode:
            task.isAllDay ? NewItemTimeMode.allDay : NewItemTimeMode.timed,
        todoMode:
            task.hasTime ? NewItemTimeMode.timed : NewItemTimeMode.untimed,
        startTime: task.startDateTime == null
            ? null
            : TimeOfDay.fromDateTime(task.startDateTime!.toLocal()),
        endTime: task.endDateTime == null
            ? null
            : TimeOfDay.fromDateTime(task.endDateTime!.toLocal()),
        endsAtMidnight: task.endDateTime ==
            DateTime(_date.year, _date.month, _date.day + 1),
      );
    }
    _titleController.addListener(_onTitleChanged);
  }

  @override
  void dispose() {
    _titleController.removeListener(_onTitleChanged);
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final date = _date;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_isSaving) widget.onClose();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                children: [
                  _Header(
                    title: widget.initialTask == null ? '새 항목 추가' : '항목 수정',
                    onClose: _isSaving ? null : widget.onClose,
                    canSave: _canSave,
                    isSaving: _isSaving,
                    isDeleting: _isDeleting,
                    onSave: _save,
                  ),
                  const Divider(height: 1, color: Color(0xFFE4E7EC)),
                  if (_saveFailed)
                    Semantics(
                      key: const Key('newItemSaveError'),
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                        child: Text(
                          _saveError ?? '항목을 저장하지 못했습니다. 다시 시도해 주세요.',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: const Color(0xFFB42318),
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                      ),
                    ),
                  if (_deleteFailed)
                    Semantics(
                      key: const Key('itemDeleteError'),
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                        child: Text(
                          '항목을 삭제하지 못했습니다. 다시 시도해 주세요.',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: const Color(0xFFB42318),
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: AbsorbPointer(
                      absorbing: _isSaving,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const _FieldLabel('날짜'),
                            const SizedBox(height: 8),
                            if (widget.initialTask == null)
                              _FixedDate(date: date)
                            else
                              InkWell(
                                key: const Key('editItemDateButton'),
                                onTap: _selectDate,
                                child: _FixedDate(date: date, readOnly: false),
                              ),
                            const SizedBox(height: 28),
                            const _FieldLabel('종류'),
                            const SizedBox(height: 8),
                            if (widget.initialTask != null)
                              Text(_draft.kind == NewItemKind.event
                                  ? '일정'
                                  : 'Todo')
                            else
                              _KindSelector(
                                selected: _draft.kind,
                                onSelected: (kind) => _updateForm(
                                  () => _draft = _draft.withKind(kind),
                                ),
                              ),
                            const SizedBox(height: 28),
                            const _FieldLabel('제목'),
                            const SizedBox(height: 8),
                            Semantics(
                              key: const Key('newItemTitleSemantics'),
                              label: '제목',
                              textField: true,
                              child: TextField(
                                key: const Key('newItemTitleField'),
                                controller: _titleController,
                                autofocus: false,
                                textInputAction: TextInputAction.done,
                                decoration: InputDecoration(
                                  hintText: _draft.kind == NewItemKind.event
                                      ? '일정 제목'
                                      : 'Todo 제목',
                                  filled: true,
                                  fillColor: Colors.white,
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: Color(0xFFD0D5DD),
                                    ),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: _navy,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 28),
                            const _FieldLabel('카테고리'),
                            const SizedBox(height: 8),
                            NewItemCategoryInput(
                              loader: widget.categoryLoader,
                              selectedId: _selectedCategoryId,
                              onSelected: (id) => _updateForm(
                                () => _selectedCategoryId = id,
                              ),
                            ),
                            const SizedBox(height: 28),
                            const _FieldLabel('시간'),
                            const SizedBox(height: 8),
                            _TimeModeSelector(
                              kind: _draft.kind,
                              selected: _draft.activeMode,
                              onSelected: (mode) => _updateForm(
                                () => _draft = _draft.withMode(mode),
                              ),
                            ),
                            if (_draft.showsTimeFields) ...[
                              const SizedBox(height: 12),
                              _TimeRangeFields(
                                startTime: _draft.startTime,
                                endTime: _draft.endTime,
                                endsAtMidnight: _draft.endsAtMidnight,
                                error: _draft.timeRangeError,
                                onSelectStart: () => _selectTime(isStart: true),
                                onSelectEnd: () => _selectTime(isStart: false),
                              ),
                            ],
                            if (widget.initialTask != null) ...[
                              const SizedBox(height: 32),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  key: const Key('itemDeleteButton'),
                                  onPressed: _isSaving ? null : _confirmDelete,
                                  style: TextButton.styleFrom(
                                    foregroundColor: const Color(0xFFB42318),
                                  ),
                                  child: _isDeleting
                                      ? const Text('삭제 중')
                                      : const Text('항목 삭제'),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _selectTime({required bool isStart}) async {
    final current = isStart ? _draft.startTime : _draft.endTime;
    final initial = current ??
        (isStart ? TimeOfDay.now() : _draft.startTime ?? TimeOfDay.now());
    final selected = await (widget.timePicker ?? _showTimePicker)(
      context,
      initial,
    );
    if (!mounted || selected == null) return;

    setState(() {
      _draft = isStart
          ? _draft.withStartTime(selected)
          : _draft.withEndTime(selected);
      _saveFailed = false;
    });
  }

  Future<void> _selectDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(_date.year - 100),
      lastDate: DateTime(_date.year + 100, 12, 31),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme.copyWith(
              primary: _navy,
              surface: Colors.white,
              surfaceTint: Colors.transparent),
        ),
        child: child!,
      ),
    );
    if (!mounted || selected == null) return;
    _updateForm(() => _date = selected);
  }

  void _onTitleChanged() {
    if (!mounted) return;
    setState(() {
      _saveFailed = false;
      _saveError = null;
      _deleteFailed = false;
    });
  }

  void _updateForm(VoidCallback update) {
    setState(() {
      update();
      _saveFailed = false;
      _deleteFailed = false;
    });
  }

  Future<void> _save() async {
    if (!_canSave) return;
    final task = widget.initialTask;
    final params = buildNewItemParams(
      title: _titleController.text,
      selectedDate: _date,
      draft: _draft,
      categoryId: _selectedCategoryId,
    );
    var scope = RecurringEditScope.thisItem;
    if (task?.routineId != null) {
      setState(() => _choosingScope = true);
      final picked = await _chooseRecurringScope(
        dateChanged: params.targetDate != task!.targetDate,
      );
      if (!mounted) return;
      setState(() => _choosingScope = false);
      if (picked == null) return;
      scope = picked;
    }
    setState(() {
      _isSaving = true;
      _saveFailed = false;
      _deleteFailed = false;
    });

    Result<Task> result;
    try {
      if (task == null) {
        result = await (widget.saver ??
            ref.read(createTaskUseCaseProvider).call)(params);
      } else {
        final update = UpdateTaskParams(
          id: task.id,
          title: params.title,
          targetDate: params.targetDate,
          categoryId: params.categoryId,
          clearCategory: params.categoryId == null,
          hasTime: params.hasTime,
          startDateTime: params.startDateTime,
          endDateTime: params.endDateTime,
          isAllDay: params.isAllDay,
          clearTime: !params.hasTime,
        );
        result = scope == RecurringEditScope.thisItem
            ? await (widget.updater ??
                ref.read(updateTaskUseCaseProvider).call)(
                update,
              )
            : await ref.read(editRecurringItemsProvider)(update, scope);
      }
    } catch (_) {
      result = fail(const CacheFailure('new item save failed'));
    }
    if (!mounted) return;

    if (result.isSuccess) {
      widget.onSaved();
      return;
    }

    setState(() {
      _isSaving = false;
      _saveFailed = true;
      _saveError =
          result.failure is ValidationFailure ? result.failure!.message : null;
    });
  }

  Future<RecurringEditScope?> _chooseRecurringScope({
    required bool dateChanged,
  }) {
    // Resolve the scope before writing any changes.
    // https://api.flutter.dev/flutter/material/showDialog.html
    return showDialog<RecurringEditScope>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Text('어느 항목에 적용할까요?'),
        children: [
          if (dateChanged)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text('날짜 이동은 이 항목에만 적용할 수 있어요.'),
            ),
          for (final scope in RecurringEditScope.values)
            SimpleDialogOption(
              key: Key('recurringEditScope-${scope.name}'),
              onPressed: dateChanged && scope != RecurringEditScope.thisItem
                  ? null
                  : () => Navigator.of(dialogContext).pop(scope),
              child: Text(
                switch (scope) {
                  RecurringEditScope.thisItem => '이 항목만',
                  RecurringEditScope.thisAndFollowing => '이 항목과 이후',
                  RecurringEditScope.all => '전체 반복',
                },
                style: dateChanged && scope != RecurringEditScope.thisItem
                    ? TextStyle(color: Theme.of(dialogContext).disabledColor)
                    : null,
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('취소'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final task = widget.initialTask;
    if (task == null || _isSaving) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: Text(task.isEvent ? '일정을 삭제할까요?' : 'Todo를 삭제할까요?'),
        content: Text('‘${task.title}’ 항목을 삭제합니다.\n삭제한 항목은 복구할 수 없습니다.'),
        actions: [
          TextButton(
            key: const Key('itemDeleteCancelButton'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            style: TextButton.styleFrom(foregroundColor: _navy),
            child: const Text('취소'),
          ),
          TextButton(
            key: const Key('itemDeleteConfirmButton'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style:
                TextButton.styleFrom(foregroundColor: const Color(0xFFB42318)),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    setState(() {
      _isSaving = true;
      _isDeleting = true;
      _saveFailed = false;
      _deleteFailed = false;
    });

    Result<void> result;
    try {
      result = await (widget.deleter ??
          ref.read(deleteTaskUseCaseProvider).call)(task.id);
    } catch (_) {
      result = fail(const CacheFailure('item delete failed'));
    }
    if (!mounted) return;

    // Successful Result<void> has null data, so inspect the failure field.
    if (result.failure == null) {
      widget.onDeleted?.call();
      return;
    }
    setState(() {
      _isSaving = false;
      _isDeleting = false;
      _deleteFailed = true;
    });
  }

  Future<TimeOfDay?> _showTimePicker(
    BuildContext context,
    TimeOfDay initialTime,
  ) {
    return showTimePicker(context: context, initialTime: initialTime);
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.onClose,
    required this.canSave,
    required this.isSaving,
    required this.isDeleting,
    required this.onSave,
  });

  final VoidCallback? onClose;
  final String title;
  final bool canSave;
  final bool isSaving;
  final bool isDeleting;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    const navy = Color(0xFF2E4175);

    return SizedBox(
      height: 64,
      child: Row(
        children: [
          IconButton(
            key: const Key('newItemCloseButton'),
            onPressed: onClose,
            tooltip: '닫기',
            constraints: const BoxConstraints.tightFor(width: 56, height: 56),
            icon: const Icon(Icons.close_rounded),
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: const Color(0xFF202124),
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          TextButton(
            key: const Key('newItemSaveButton'),
            onPressed: canSave ? onSave : null,
            style: TextButton.styleFrom(
              foregroundColor: navy,
              disabledForegroundColor: isSaving && !isDeleting ? navy : null,
            ),
            child: isSaving && !isDeleting
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        key: Key('newItemSaveProgress'),
                        dimension: 14,
                        child: CircularProgressIndicator(
                          color: navy,
                          strokeWidth: 2,
                        ),
                      ),
                      SizedBox(width: 8),
                      Text('저장 중'),
                    ],
                  )
                : const Text('저장'),
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

class _FixedDate extends StatelessWidget {
  const _FixedDate({required this.date, this.readOnly = true});

  final DateTime date;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '선택 날짜 ${date.year}년 ${date.month}월 ${date.day}일',
      readOnly: readOnly,
      button: !readOnly,
      child: ExcludeSemantics(
        child: Container(
          key: const Key('newItemSelectedDate'),
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFFD0D5DD)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.calendar_today_outlined,
                size: 20,
                color: Color(0xFF667085),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${date.year}년 ${date.month}월 ${date.day}일',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: const Color(0xFF202124),
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KindSelector extends StatelessWidget {
  const _KindSelector({required this.selected, required this.onSelected});

  final NewItemKind selected;
  final ValueChanged<NewItemKind> onSelected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _KindButton(
            key: const Key('newItemEventKind'),
            label: '일정',
            selected: selected == NewItemKind.event,
            onTap: () => onSelected(NewItemKind.event),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _KindButton(
            key: const Key('newItemTodoKind'),
            label: 'Todo',
            selected: selected == NewItemKind.todo,
            onTap: () => onSelected(NewItemKind.todo),
          ),
        ),
      ],
    );
  }
}

class _KindButton extends StatelessWidget {
  const _KindButton({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const navy = Color(0xFF2E4175);

    return Semantics(
      label: label,
      button: true,
      selected: selected,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: selected ? navy : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? navy : const Color(0xFFD0D5DD),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Center(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color:
                            selected ? Colors.white : const Color(0xFF344054),
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TimeModeSelector extends StatelessWidget {
  const _TimeModeSelector({
    required this.kind,
    required this.selected,
    required this.onSelected,
  });

  final NewItemKind kind;
  final NewItemTimeMode selected;
  final ValueChanged<NewItemTimeMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final options = switch (kind) {
      NewItemKind.event => const [
          _TimeModeOption(
            key: Key('newItemTimedMode'),
            label: '시간 지정',
            mode: NewItemTimeMode.timed,
          ),
          _TimeModeOption(
            key: Key('newItemAllDayMode'),
            label: '종일',
            mode: NewItemTimeMode.allDay,
          ),
        ],
      NewItemKind.todo => const [
          _TimeModeOption(
            key: Key('newItemUntimedMode'),
            label: '시간 없음',
            mode: NewItemTimeMode.untimed,
          ),
          _TimeModeOption(
            key: Key('newItemTimedMode'),
            label: '시간 지정',
            mode: NewItemTimeMode.timed,
          ),
        ],
    };

    return Row(
      children: [
        for (var index = 0; index < options.length; index++) ...[
          if (index > 0) const SizedBox(width: 10),
          Expanded(
            child: _KindButton(
              key: options[index].key,
              label: options[index].label,
              selected: selected == options[index].mode,
              onTap: () => onSelected(options[index].mode),
            ),
          ),
        ],
      ],
    );
  }
}

@immutable
class _TimeModeOption {
  const _TimeModeOption({
    required this.key,
    required this.label,
    required this.mode,
  });

  final Key key;
  final String label;
  final NewItemTimeMode mode;
}

class _TimeRangeFields extends StatelessWidget {
  const _TimeRangeFields({
    required this.startTime,
    required this.endTime,
    required this.endsAtMidnight,
    required this.error,
    required this.onSelectStart,
    required this.onSelectEnd,
  });

  final TimeOfDay? startTime;
  final TimeOfDay? endTime;
  final bool endsAtMidnight;
  final String? error;
  final VoidCallback onSelectStart;
  final VoidCallback onSelectEnd;

  @override
  Widget build(BuildContext context) {
    final startButton = _TimePickerButton(
      key: const Key('newItemStartTimeButton'),
      label: '시작',
      value: startTime,
      onTap: onSelectStart,
    );
    final endButton = _TimePickerButton(
      key: const Key('newItemEndTimeButton'),
      label: '종료',
      value: endTime,
      displayValue: endsAtMidnight ? '24:00' : null,
      onTap: onSelectEnd,
    );
    final useColumn = MediaQuery.textScalerOf(context).scale(1) > 1.4;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (useColumn) ...[
          startButton,
          const SizedBox(height: 10),
          endButton,
        ] else
          Row(
            children: [
              Expanded(child: startButton),
              const SizedBox(width: 10),
              Expanded(child: endButton),
            ],
          ),
        if (error != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              error!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFFB42318),
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TimePickerButton extends StatelessWidget {
  const _TimePickerButton({
    required this.label,
    required this.value,
    required this.onTap,
    this.displayValue,
    super.key,
  });

  final String label;
  final TimeOfDay? value;
  final String? displayValue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = displayValue ?? (value == null ? '선택' : _formatTime(value!));

    return Semantics(
      label: '$label 시간 $text',
      button: true,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFFD0D5DD)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: const Color(0xFF667085),
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      text,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            color: const Color(0xFF202124),
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatTime(TimeOfDay time) {
    final period = time.hour < 12 ? '오전' : '오후';
    final hour = time.hourOfPeriod == 0 ? 12 : time.hourOfPeriod;
    final minute = time.minute.toString().padLeft(2, '0');
    return '$period $hour:$minute';
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: const Color(0xFF475467),
            fontWeight: FontWeight.w700,
          ),
    );
  }
}
