import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart' hide fail;
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:nae_mo/app.dart';
import 'package:nae_mo/core/errors/failure.dart';
import 'package:nae_mo/core/providers/selected_date_provider.dart';
import 'package:nae_mo/core/router/app_router.dart';
import 'package:nae_mo/core/utils/result.dart';
import 'package:nae_mo/features/auth/auth_providers.dart';
import 'package:nae_mo/features/auth/domain/entities/auth_session.dart';
import 'package:nae_mo/features/auth/domain/repositories/auth_session_repository.dart';
import 'package:nae_mo/features/calendar/domain/entities/today_overview.dart';
import 'package:nae_mo/features/calendar/domain/usecases/get_today_overview_use_case.dart';
import 'package:nae_mo/features/calendar/presentation/viewmodels/today_view_model.dart';
import 'package:nae_mo/features/category/data/repositories/category_repository_provider.dart';
import 'package:nae_mo/features/category/domain/entities/category.dart';
import 'package:nae_mo/features/category/domain/repositories/category_repository.dart';
import 'package:nae_mo/features/routine/data/repositories/routine_repository_impl.dart';
import 'package:nae_mo/features/routine/domain/entities/routine_definition.dart';
import 'package:nae_mo/features/routine/domain/repositories/routine_repository.dart';
import 'package:nae_mo/features/task/data/repositories/task_repository_provider.dart';
import 'package:nae_mo/features/task/domain/entities/task.dart' as domain;
import 'package:nae_mo/features/task/domain/repositories/task_repository.dart';
import 'package:nae_mo/features/task/domain/usecases/params/create_task_params.dart';
import 'package:nae_mo/features/task/domain/usecases/params/update_task_params.dart';

void main() {
  setUpAll(() => initializeDateFormatting('ko', null));

  testWidgets('shows login when no persisted session exists', (tester) async {
    final authRepository = _FakeAuthSessionRepository();

    await _pumpApp(tester, authRepository);

    expect(find.text('NAE MO'), findsOneWidget);
    expect(find.byKey(const Key('googleSignInButton')), findsOneWidget);
    expect(find.byKey(const Key('appleSignInButton')), findsOneWidget);
  });

  testWidgets('protects a direct calendar route while signed out',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository();
    await _pumpApp(tester, authRepository);

    _routerOf(tester).go(AppRoutes.today);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('googleSignInButton')), findsOneWidget);
    expect(find.byKey(const Key('todayContent')), findsNothing);
  });

  for (final provider in AuthProviderType.values) {
    testWidgets('${provider.name} login opens Today', (tester) async {
      final authRepository = _FakeAuthSessionRepository();
      await _pumpApp(tester, authRepository);

      await tester.tap(
        find.byKey(
          Key('${provider.name}SignInButton'),
        ),
      );
      await tester.pumpAndSettle();

      expect(authRepository.storedProvider, provider);
      expect(find.byKey(const Key('todayContent')), findsOneWidget);
      expect(_routerOf(tester).routeInformationProvider.value.uri.path,
          AppRoutes.today);
      expect(find.byKey(const Key('googleSignInButton')), findsNothing);
    });
  }

  testWidgets('restores a saved session without flashing login',
      (tester) async {
    final restoreCompleter = Completer<Result<AuthSession>>();
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.google,
      restoreCompleter: restoreCompleter,
    );

    await _pumpApp(tester, authRepository, settle: false);
    await tester.pump();

    expect(find.bySemanticsLabel('로그인 정보 확인 중'), findsOneWidget);
    expect(find.text('NAE MO'), findsNothing);

    restoreCompleter.complete(
      success(
        const AuthenticatedSession(
          uid: 'google-user',
          provider: AuthProviderType.google,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('googleSignInButton')), findsNothing);
  });

  testWidgets('redirects an authenticated login route to Today',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.apple,
    );
    await _pumpApp(tester, authRepository);

    _routerOf(tester).go(AppRoutes.login);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('googleSignInButton')), findsNothing);
  });

  testWidgets('logout inside Settings clears the session and returns to login',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.google,
    );
    await _pumpApp(tester, authRepository);

    await _openSettingsAndTapLogout(tester);

    expect(authRepository.storedProvider, isNull);
    expect(find.byKey(const Key('googleSignInButton')), findsOneWidget);
    expect(find.byKey(const Key('todayContent')), findsNothing);
  });

  testWidgets('failed login remains on login and shows the error',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(
      signInFailure: const AuthFailure('로그인 실패'),
    );
    await _pumpApp(tester, authRepository);

    await tester.tap(find.byKey(const Key('googleSignInButton')));
    await tester.pumpAndSettle();

    expect(find.text('NAE MO'), findsOneWidget);
    expect(find.text('로그인 실패'), findsOneWidget);
  });

  testWidgets('cancelled Google login stays ready without an error',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(cancelSignIn: true);
    final semantics = tester.ensureSemantics();
    await _pumpApp(tester, authRepository);

    await tester.tap(find.byKey(const Key('googleSignInButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('todayContent')), findsNothing);
    expect(find.byKey(const Key('googleSignInButton')), findsOneWidget);
    expect(
      find.text('로그인하지 못했습니다. 잠시 후 다시 시도해 주세요.'),
      findsNothing,
    );
    expect(
      tester.getSemantics(find.byKey(const Key('googleSignInButton'))),
      matchesSemantics(
        label: 'Google로 로그인',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('failed Settings logout stays signed in and shows a SnackBar',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.apple,
      signOutFailure: const AuthFailure('로그아웃 실패'),
    );
    await _pumpApp(tester, authRepository);

    await _openSettingsAndTapLogout(tester);

    expect(authRepository.storedProvider, AuthProviderType.apple);
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    expect(find.text('로그아웃 실패'), findsOneWidget);
  });

  testWidgets('legacy day route redirects an authenticated user to Today',
      (tester) async {
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.google,
    );
    await _pumpApp(tester, authRepository);

    _routerOf(tester).go(AppRoutes.day);
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
  });

  testWidgets('bottom navigation switches Today, Week, and Month routes',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0);

    await tester.tap(find.byKey(const Key('calendarWeekDestination')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.week);
    expect(find.byKey(const Key('weekDays')), findsOneWidget);
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1);

    await tester.tap(find.byKey(const Key('calendarMonthDestination')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.month);
    expect(find.byKey(const Key('monthGrid')), findsOneWidget);
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        2);

    await tester.tap(find.byKey(const Key('calendarTodayDestination')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
  });

  testWidgets('global FAB replaces the top app bar and exposes four actions',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );

    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const Key('calendarMoreMenu')), findsNothing);
    expect(find.byKey(const Key('logoutAction')), findsNothing);

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();

    expect(find.text('새 항목 추가'), findsOneWidget);
    expect(find.text('루틴 관리'), findsOneWidget);
    expect(find.text('카테고리 관리'), findsOneWidget);
    expect(find.text('설정'), findsOneWidget);
    expect(find.text('로그아웃'), findsNothing);
  });

  testWidgets('routine FAB opens management and returns to originating Week',
      (tester) async {
    final routines = _MemoryRoutineRepository();
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
      routineRepository: routines,
    );
    await tester.tap(find.byKey(const Key('calendarWeekDestination')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalRoutineAction')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.routines);
    expect(find.byKey(const Key('routineAddButton')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await tester.tap(find.byKey(const Key('routineAddButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('routineTitleField')), '출근 전 운동');
    await tester.pump();
    await tester.tap(find.byKey(const Key('routineCreateButton')));
    await tester.pumpAndSettle();
    expect(routines.created.single.title, '출근 전 운동');
    expect(find.text('출근 전 운동'), findsOneWidget);

    await tester.tap(find.byKey(const Key('routineCloseButton')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.week);
    expect(find.byKey(const Key('weekDays')), findsOneWidget);
  });

  testWidgets('category action creates a category and returns to its Daily',
      (tester) async {
    final categoryRepository = _MemoryCategoryRepository(
      categories: const [
        Category(
          id: 'research',
          name: '연구',
          color: 0xFF67C1DE,
          sortOrder: 0,
        ),
      ],
    );
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
      categoryRepository: categoryRepository,
    );
    await tester.tap(find.byKey(const Key('calendarWeekDestination')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalCategoryAction')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.categories);
    expect(find.text('카테고리 관리'), findsOneWidget);
    expect(find.byKey(const Key('categoryRow-research')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byKey(const Key('calendarGlobalMenuButton')), findsNothing);

    await tester.tap(find.byKey(const Key('categoryAddButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('categoryNameField')),
      '사이드 프로젝트',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('categoryCreateButton')));
    await tester.pumpAndSettle();

    expect(categoryRepository.createCalls, 1);
    expect(find.byKey(const Key('categoryRow-created-1')), findsOneWidget);
    expect(find.text('사이드 프로젝트'), findsOneWidget);

    await tester.tap(find.byKey(const Key('categoryRow-created-1')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('categoryNameField')), '개인 프로젝트');
    await tester.tap(find.byKey(const Key('categoryColorOption-4')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('categoryCreateButton')));
    await tester.pumpAndSettle();
    expect(find.text('사이드 프로젝트'), findsNothing);
    expect(find.text('개인 프로젝트'), findsOneWidget);
    expect(categoryRepository.categories.last.color, 0xFFFFA629);

    await tester.tap(find.byKey(const Key('categoryCloseButton')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.week);
    expect(find.byKey(const Key('weekDays')), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalAddAction')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('newItemCategoryButton')));
    await tester.pumpAndSettle();
    expect(find.text('개인 프로젝트'), findsOneWidget);
    expect(find.text('사이드 프로젝트'), findsNothing);
  });

  testWidgets('deleted categories disappear from the new item picker',
      (tester) async {
    final categories = _MemoryCategoryRepository(categories: const [
      Category(
          id: 'delete-me', name: '삭제할 카테고리', color: 0xFF67C1DE, sortOrder: 0),
      Category(
          id: 'keep-me', name: '유지할 카테고리', color: 0xFFFFA629, sortOrder: 1),
    ]);
    await _pumpApp(tester,
        _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
        categoryRepository: categories);
    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalCategoryAction')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('categoryRow-delete-me')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('categoryDeleteButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('categoryDeleteConfirmButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('categoryRow-delete-me')), findsNothing);
    expect(find.byKey(const Key('categoryRow-keep-me')), findsOneWidget);
    await tester.tap(find.byKey(const Key('categoryCloseButton')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalAddAction')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('newItemCategoryButton')));
    await tester.pumpAndSettle();
    expect(find.text('삭제할 카테고리'), findsNothing);
    expect(find.text('유지할 카테고리'), findsOneWidget);
  });

  testWidgets('new item action opens one shell and returns to the same Daily',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    container.read(selectedDateProvider.notifier).select(DateTime(2030, 4, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalAddAction')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.add);
    expect(find.text('2030년 4월 5일'), findsOneWidget);
    expect(find.byKey(const Key('newItemEventKind')), findsOneWidget);
    expect(find.byKey(const Key('newItemTodoKind')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byKey(const Key('calendarGlobalMenuButton')), findsNothing);

    await tester.tap(find.byKey(const Key('newItemCloseButton')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    expect(find.text('4/5'), findsOneWidget);
  });

  testWidgets('new item shell closes back to its originating calendar route',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );
    await tester.tap(find.byKey(const Key('calendarWeekDestination')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.week);

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalAddAction')));
    await tester.pumpAndSettle();
    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.add);

    await tester.tap(find.byKey(const Key('newItemCloseButton')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.week);
    expect(find.byKey(const Key('weekDays')), findsOneWidget);
  });

  testWidgets('saving a new item returns to refreshed Today', (tester) async {
    final restoreCompleter = Completer<Result<AuthSession>>();
    final authRepository = _FakeAuthSessionRepository(
      storedProvider: AuthProviderType.google,
      restoreCompleter: restoreCompleter,
    );
    final taskRepository = _SavingTaskRepository();
    final overviewUseCase = _RecordingTodayOverviewUseCase(taskRepository);
    await _pumpApp(
      tester,
      authRepository,
      settle: false,
      taskRepository: taskRepository,
      todayOverviewUseCase: overviewUseCase,
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    container.read(selectedDateProvider.notifier).select(DateTime(2026, 8, 3));
    restoreCompleter.complete(
      success(
        const AuthenticatedSession(
          uid: 'google-user',
          provider: AuthProviderType.google,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(overviewUseCase.calls, 1);

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalAddAction')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('newItemTodoKind')));
    await tester.enterText(
      find.byKey(const Key('newItemTitleField')),
      '리뷰 요청 보내기',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('newItemSaveButton')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(
      find.byKey(const Key('dailyTodoCompactPinned-0')),
      findsOneWidget,
    );
    expect(
      container
          .read(todayViewModelProvider)
          .valueOrNull
          ?.overview
          .untimedTodos
          .single
          .task
          .title,
      '리뷰 요청 보내기',
    );
    expect(overviewUseCase.calls, 2);
    expect(taskRepository.createdParams?.targetDate, DateTime(2026, 8, 3));
  });

  testWidgets('deleting an existing Todo returns to refreshed Today',
      (tester) async {
    final restoreCompleter = Completer<Result<AuthSession>>();
    final taskRepository = _SavingTaskRepository();
    await taskRepository.createTask(CreateTaskParams(
      title: '삭제할 Todo',
      kind: domain.TaskKind.todo,
      targetDate: DateTime(2026, 8, 3),
    ));
    final overviewUseCase = _RecordingTodayOverviewUseCase(taskRepository);
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(
        storedProvider: AuthProviderType.google,
        restoreCompleter: restoreCompleter,
      ),
      settle: false,
      taskRepository: taskRepository,
      todayOverviewUseCase: overviewUseCase,
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    container.read(selectedDateProvider.notifier).select(DateTime(2026, 8, 3));
    restoreCompleter.complete(success(const AuthenticatedSession(
      uid: 'google-user',
      provider: AuthProviderType.google,
    )));
    await tester.pumpAndSettle();
    expect(overviewUseCase.calls, 1);

    await tester.tap(find.byKey(const Key('dailyTodoCompactTapTarget')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('삭제할 Todo'));
    await tester.pumpAndSettle();
    expect(find.text('항목 수정'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('itemDeleteButton')));
    await tester.tap(find.byKey(const Key('itemDeleteButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('itemDeleteConfirmButton')));
    await tester.pumpAndSettle();

    expect(_routerOf(tester).routeInformationProvider.value.uri.path,
        AppRoutes.today);
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    expect(find.byKey(const Key('dailyTodoCompactPinned-0')), findsNothing);
    expect(taskRepository.deletedIds, ['saved-task']);
    expect(taskRepository.createdTask, isNull);
    expect(overviewUseCase.calls, 2);
  });

  testWidgets('Settings global action opens a sheet with logout inside',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );

    await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('globalSettingsAction')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('settingsSheet')), findsOneWidget);
    expect(find.text('설정'), findsOneWidget);
    expect(find.byKey(const Key('logoutAction')), findsOneWidget);
    expect(find.text('로그아웃'), findsOneWidget);
  });

  testWidgets('calendar shell resolves its primary chrome to white',
      (tester) async {
    await _pumpApp(
      tester,
      _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
    );

    final context = tester.element(find.byKey(const Key('todayContent')));
    final theme = Theme.of(context);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    final navigationBar =
        tester.widget<NavigationBar>(find.byType(NavigationBar));

    expect(
      scaffold.backgroundColor ?? theme.scaffoldBackgroundColor,
      Colors.white,
    );
    expect(
      navigationBar.backgroundColor ?? theme.navigationBarTheme.backgroundColor,
      Colors.white,
    );
  });

  for (final size in const [Size(390, 844), Size(1200, 900)]) {
    testWidgets('calendar shell fits ${size.width.toInt()}px', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(() {
        tester.view
          ..resetPhysicalSize()
          ..resetDevicePixelRatio();
      });

      await _pumpApp(
        tester,
        _FakeAuthSessionRepository(storedProvider: AuthProviderType.google),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byKey(const Key('calendarGlobalMenuButton')), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
    });
  }

  testWidgets('login remains usable with large system text', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view
        ..resetPhysicalSize()
        ..resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    await _pumpApp(tester, _FakeAuthSessionRepository());

    expect(tester.takeException(), isNull);
    expect(find.text('NAE MO'), findsOneWidget);
    expect(find.byKey(const Key('googleSignInButton')), findsOneWidget);
    expect(find.byKey(const Key('appleSignInButton')), findsOneWidget);
  });

  testWidgets('brand buttons expose semantics and lock during sign-in',
      (tester) async {
    final signInCompleter = Completer<Result<AuthSession>>();
    final authRepository = _FakeAuthSessionRepository(
      signInCompleter: signInCompleter,
    );
    final semantics = tester.ensureSemantics();
    await _pumpApp(tester, authRepository);

    expect(
      tester.getSemantics(find.byKey(const Key('googleSignInButton'))),
      matchesSemantics(
        label: 'Google로 로그인',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );

    await tester.tap(find.byKey(const Key('googleSignInButton')));
    await tester.pump();

    expect(
      tester.getSemantics(find.byKey(const Key('appleSignInButton'))),
      matchesSemantics(
        label: 'Apple로 로그인',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );

    await tester.tap(find.byKey(const Key('appleSignInButton')));
    expect(authRepository.signInCalls, 1);

    signInCompleter.complete(
      success(
        const AuthenticatedSession(
          uid: 'google-user',
          provider: AuthProviderType.google,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('todayContent')), findsOneWidget);
    semantics.dispose();
  });
}

Future<void> _pumpApp(
  WidgetTester tester,
  _FakeAuthSessionRepository authRepository, {
  bool settle = true,
  TaskRepository? taskRepository,
  GetTodayOverviewUseCase? todayOverviewUseCase,
  CategoryRepository? categoryRepository,
  RoutineRepository? routineRepository,
}) async {
  final resolvedTaskRepository = taskRepository ?? _EmptyTaskRepository();
  final resolvedOverviewUseCase =
      todayOverviewUseCase ?? _EmptyTodayOverviewUseCase();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authSessionRepositoryProvider.overrideWithValue(authRepository),
        taskRepositoryProvider.overrideWithValue(resolvedTaskRepository),
        categoryRepositoryProvider.overrideWithValue(
          categoryRepository ?? _MemoryCategoryRepository(),
        ),
        routineRepositoryProvider.overrideWithValue(
          routineRepository ?? _MemoryRoutineRepository(),
        ),
        getTodayOverviewUseCaseProvider.overrideWithValue(
          resolvedOverviewUseCase,
        ),
      ],
      child: const App(),
    ),
  );

  if (settle) await tester.pumpAndSettle();
}

GoRouter _routerOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(App)),
    listen: false,
  );
  return container.read(appRouterProvider);
}

Future<void> _openSettingsAndTapLogout(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('calendarGlobalMenuButton')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('globalSettingsAction')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('logoutAction')));
  await tester.pumpAndSettle();
}

class _FakeAuthSessionRepository implements AuthSessionRepository {
  AuthProviderType? storedProvider;
  final Completer<Result<AuthSession>>? restoreCompleter;
  final Completer<Result<AuthSession>>? signInCompleter;
  final Failure? signInFailure;
  final Failure? signOutFailure;
  final bool cancelSignIn;

  int signInCalls = 0;

  _FakeAuthSessionRepository({
    this.storedProvider,
    this.restoreCompleter,
    this.signInCompleter,
    this.signInFailure,
    this.signOutFailure,
    this.cancelSignIn = false,
  });

  @override
  Future<Result<AuthSession>> restoreSession() async {
    final completer = restoreCompleter;
    if (completer != null) return completer.future;
    return success(_sessionFor(storedProvider));
  }

  @override
  Future<Result<AuthSession>> signIn(AuthProviderType provider) async {
    signInCalls++;
    final completer = signInCompleter;
    final result = completer == null
        ? cancelSignIn
            ? success<AuthSession>(const UnauthenticatedSession())
            : signInFailure == null
                ? success<AuthSession>(AuthenticatedSession(
                    uid: '${provider.name}-user',
                    provider: provider,
                  ))
                : fail<AuthSession>(signInFailure!)
        : await completer.future;

    if (result.data case AuthenticatedSession()) {
      storedProvider = provider;
    }
    return result;
  }

  @override
  Future<Result<AuthSession>> signOut() async {
    final failure = signOutFailure;
    if (failure != null) return fail(failure);
    storedProvider = null;
    return success(const UnauthenticatedSession());
  }

  AuthSession _sessionFor(AuthProviderType? provider) {
    return provider == null
        ? const UnauthenticatedSession()
        : AuthenticatedSession(
            uid: '${provider.name}-user',
            provider: provider,
          );
  }
}

class _EmptyTaskRepository implements TaskRepository {
  @override
  Future<Result<domain.Task>> getTaskById(String id) async =>
      fail(const CacheFailure('Task not found'));

  @override
  Future<Result<List<domain.Task>>> getTasksByDate(DateTime date) async =>
      success(const []);

  @override
  Future<Result<List<domain.Task>>> getTasksByRange(
    DateTime start,
    DateTime end,
  ) async =>
      success(const []);

  @override
  Future<Result<List<domain.Task>>> getUnscheduledTasks() async =>
      success(const []);

  @override
  Future<Result<List<domain.Task>>> getTasksForTodayOverview(
    DateTime selectedDate,
  ) async =>
      success(const []);

  @override
  Future<Result<domain.Task>> createTask(CreateTaskParams params) =>
      throw UnimplementedError();

  @override
  Future<Result<domain.Task>> updateTask(UpdateTaskParams params) =>
      throw UnimplementedError();

  @override
  Future<Result<void>> deleteTask(String id) => throw UnimplementedError();

  @override
  Future<Result<domain.Task>> toggleComplete(String id) =>
      throw UnimplementedError();
}

class _SavingTaskRepository extends _EmptyTaskRepository {
  CreateTaskParams? createdParams;
  domain.Task? createdTask;
  final deletedIds = <String>[];

  @override
  Future<Result<void>> deleteTask(String id) async {
    deletedIds.add(id);
    if (createdTask?.id == id) {
      createdTask = null;
      return success(null);
    }
    return fail(const CacheFailure('Task not found'));
  }

  @override
  Future<Result<domain.Task>> createTask(CreateTaskParams params) async {
    createdParams = params;
    createdTask = domain.Task(
      id: 'saved-task',
      title: params.title,
      kind: params.kind,
      targetDate: params.targetDate,
      categoryId: params.categoryId,
      isCompleted: false,
      hasTime: params.hasTime,
      startDateTime: params.startDateTime,
      endDateTime: params.endDateTime,
      isAllDay: params.isAllDay,
      isRecurring: false,
      createdAt: DateTime(2026, 8, 3, 12),
    );
    return success(createdTask!);
  }
}

class _EmptyTodayOverviewUseCase extends GetTodayOverviewUseCase {
  _EmptyTodayOverviewUseCase()
      : super(_EmptyTaskRepository(), _UnusedCategoryRepository());

  @override
  Future<Result<TodayOverview>> call(DateTime selectedDate) async {
    final local = selectedDate.toLocal();
    return success(
      TodayOverview(
        date: DateTime(local.year, local.month, local.day),
        overdueTodos: const [],
        allDayEvents: const [],
        timelineItems: const [],
        untimedTodos: const [],
        completedTodos: const [],
      ),
    );
  }
}

class _RecordingTodayOverviewUseCase extends GetTodayOverviewUseCase {
  _RecordingTodayOverviewUseCase(this.repository)
      : super(repository, _UnusedCategoryRepository());

  final _SavingTaskRepository repository;
  int calls = 0;

  @override
  Future<Result<TodayOverview>> call(DateTime selectedDate) async {
    calls++;
    final task = repository.createdTask;
    final local = selectedDate.toLocal();
    return success(
      TodayOverview(
        date: DateTime(local.year, local.month, local.day),
        overdueTodos: const [],
        allDayEvents: const [],
        timelineItems: const [],
        untimedTodos:
            task == null ? const [] : [TodayEntry(task: task, category: null)],
        completedTodos: const [],
      ),
    );
  }
}

class _UnusedCategoryRepository extends Fake implements CategoryRepository {}

class _MemoryRoutineRepository implements RoutineRepository {
  final created = <RoutineDefinition>[];

  @override
  Future<Result<Set<String>>> getClaimedRoutineIds(DateTime date) async =>
      success(<String>{});

  @override
  Future<Result<domain.Task>> editRecurringItems(
    UpdateTaskParams params,
    RecurringEditScope scope,
  ) =>
      throw UnimplementedError();

  @override
  Future<Result<List<RoutineDefinition>>> getAll() async =>
      success(List.unmodifiable(created));

  @override
  Future<Result<RoutineDefinition>> create(RoutineDefinition routine) async {
    created.add(routine);
    return success(routine);
  }

  @override
  Future<Result<RoutineDefinition>> update(RoutineDefinition routine) async {
    final index = created.indexWhere((item) => item.id == routine.id);
    if (index < 0) return fail(const CacheFailure('루틴을 찾지 못했습니다.'));
    created[index] = routine;
    return success(routine);
  }

  @override
  Future<Result<void>> delete(String id) async {
    created.removeWhere((item) => item.id == id);
    return success(null);
  }
}

class _MemoryCategoryRepository implements CategoryRepository {
  _MemoryCategoryRepository({List<Category> categories = const []})
      : categories = List.of(categories);

  final List<Category> categories;
  int createCalls = 0;

  @override
  Future<Result<List<Category>>> getCategories() async =>
      success(List.unmodifiable(categories));

  @override
  Future<Result<Category>> createCategory({
    required String name,
    required int color,
  }) async {
    createCalls++;
    final category = Category(
      id: 'created-$createCalls',
      name: name,
      color: color,
      sortOrder: categories.length,
    );
    categories.add(category);
    return success(category);
  }

  @override
  Future<Result<void>> deleteCategory(String id) async {
    categories.removeWhere((category) => category.id == id);
    return (data: null, failure: null);
  }

  @override
  Future<Result<Category>> updateCategory({
    required String id,
    required String name,
    required int color,
  }) async {
    final index = categories.indexWhere((category) => category.id == id);
    if (index < 0) return fail(const CacheFailure('missing category'));
    final updated = Category(
        id: id,
        name: name,
        color: color,
        sortOrder: categories[index].sortOrder);
    categories[index] = updated;
    return success(updated);
  }
}
