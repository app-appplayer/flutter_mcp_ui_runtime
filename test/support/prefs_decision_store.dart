import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The store a host on shared preferences supplies. The preferences are
/// looked up at every call, so a test that resets them is followed.
class PrefsDecisionStore implements DecisionStore {
  const PrefsDecisionStore();

  @override
  Future<String?> read(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  @override
  Future<void> write(String key, String value) async =>
      (await SharedPreferences.getInstance()).setString(key, value);

  @override
  Future<void> remove(String key) async =>
      (await SharedPreferences.getInstance()).remove(key);

  @override
  Future<Iterable<String>> keys() async =>
      (await SharedPreferences.getInstance()).getKeys();
}
