import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'models.dart';
import 'screens/login_screen.dart';
import 'services/app_startup.dart';
import 'services/login_help.dart';
import 'services/sas_auto_sync.dart';
import 'theme/app_theme.dart';

class _ImmediatePageTransitionsBuilder extends PageTransitionsBuilder {
  const _ImmediatePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

const _immediatePageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: _ImmediatePageTransitionsBuilder(),
    TargetPlatform.iOS: _ImmediatePageTransitionsBuilder(),
    TargetPlatform.windows: _ImmediatePageTransitionsBuilder(),
    TargetPlatform.macOS: _ImmediatePageTransitionsBuilder(),
    TargetPlatform.linux: _ImmediatePageTransitionsBuilder(),
  },
);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(AppStartup.initialize());

  if (kDebugMode) {
    debugPrintSynchronously(
      '[SAS DEBUG][TERMINAL PROBE] logger_output_visible=true '
      'network_request=false activation_request=false',
    );
  }

  WidgetsBinding.instance.addObserver(LoginGraceObserver());
  runApp(const MyApp());
}

final _sasAutoSyncObserver = SasAutoSyncObserver();

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppStore.themeModeChange,
      builder: (context, isDark, child) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          // المزامنة مع الساس تبدأ تلقائياً عند التنقل بين الصفحات.
          navigatorObservers: [_sasAutoSyncObserver],
          title: 'وكيل نت',
          themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
          theme: AppTheme.light(transitions: _immediatePageTransitions),
          darkTheme: AppTheme.dark(transitions: _immediatePageTransitions),
          home: const LoginScreen(),
        );
      },
    );
  }
}
