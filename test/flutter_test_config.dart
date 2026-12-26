import 'dart:async';

import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/prefs_decision_store.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The tests run as a host that keeps decisions in shared preferences.
  // Each test is a session of its own: what the managers of one session
  // hold in memory for a store is not there for the next.
  SharedPreferences.setMockInitialValues({});
  PermissionStorage.store = PrefsDecisionStore();
  setUp(() => PermissionStorage.store = PrefsDecisionStore());

  await testMain();
}
