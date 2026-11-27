import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/service/update/app_update_version.dart';

class AppUpdateReminderPreferences {
  AppUpdateReminderPreferences._(this._store);

  static const _enabledKey = 'breeze.appUpdate.reminderEnabled.v1';
  static const _lastCheckKey = 'breeze.appUpdate.lastAutomaticCheck.v1';
  static const _lastNotifiedKey = 'breeze.appUpdate.lastNotifiedVersion.v1';
  static const _snoozedUntilKey = 'breeze.appUpdate.snoozedUntil.v1';
  static const _availableVersionKey = 'breeze.appUpdate.availableVersion.v1';
  static const _seenVersionKey = 'breeze.appUpdate.seenVersion.v1';
  static const automaticCheckInterval = Duration(hours: 6);
  static const snoozeDuration = Duration(days: 7);

  final SharedPreferences _store;

  static Future<AppUpdateReminderPreferences> load() async =>
      AppUpdateReminderPreferences._(await SharedPreferences.getInstance());

  bool get enabled => _store.getBool(_enabledKey) ?? true;

  Future<void> setEnabled(bool value) async {
    try {
      if (!await _store.setBool(_enabledKey, value)) {
        throw StateError('Could not save app update reminder preference');
      }
    } catch (_) {
      await _store.reload();
      rethrow;
    }
  }

  Future<bool> beginAutomaticCheck(DateTime now) async {
    if (!enabled) return false;
    final previous = _store.getInt(_lastCheckKey);
    if (previous != null) {
      final elapsed = Duration(
        milliseconds: now.millisecondsSinceEpoch - previous,
      );
      if (!elapsed.isNegative && elapsed < automaticCheckInterval) return false;
    }
    return _store.setInt(_lastCheckKey, now.millisecondsSinceEpoch);
  }

  Future<bool> snooze(DateTime now) => _store.setInt(
    _snoozedUntilKey,
    now.add(snoozeDuration).millisecondsSinceEpoch,
  );

  bool canNotify(AppUpdateVersion version, {DateTime? now}) {
    final until = _store.getInt(_snoozedUntilKey);
    final current = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (!enabled || (until != null && current < until)) return false;
    final previous = _readVersion(_lastNotifiedKey);
    if (previous == null) return true;
    final comparison = version.compareTo(previous);
    return comparison > 0 || (comparison == 0 && until != null);
  }

  Future<bool> markNotified(AppUpdateVersion version, {DateTime? now}) async {
    final saved = await _store.setString(_lastNotifiedKey, version.toString());
    final until = _store.getInt(_snoozedUntilKey);
    final current = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (saved && until != null && current >= until) {
      await _store.remove(_snoozedUntilKey);
    }
    return saved;
  }

  bool hasUnreadUpdate(AppUpdateVersion installed) {
    final available = _readVersion(_availableVersionKey);
    if (available == null || available.compareTo(installed) <= 0) return false;
    final seen = _readVersion(_seenVersionKey);
    return seen == null || available.compareTo(seen) > 0;
  }

  Future<void> recordAvailable(AppUpdateVersion version) async {
    final available = _readVersion(_availableVersionKey);
    if (available == null || version.compareTo(available) > 0) {
      await _store.setString(_availableVersionKey, version.toString());
    }
  }

  Future<void> markChangelogSeen() async {
    final available = _readVersion(_availableVersionKey);
    if (available != null) {
      await _store.setString(_seenVersionKey, available.toString());
    }
  }

  AppUpdateVersion? _readVersion(String key) =>
      AppUpdateVersion.parse(_store.getString(key) ?? '');
}
