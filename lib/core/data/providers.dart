import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../errors.dart';
import '../models/app_user.dart';

final supabaseProvider = Provider<SupabaseClient>((ref) => Supabase.instance.client);

final sharedPrefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError('Overridden in main'));

/// Emits auth events (sign in, sign out, token refresh).
final authStateProvider = StreamProvider<AuthState>((ref) => ref.watch(supabaseProvider).auth.onAuthStateChange);

/// Only changes when a different user signs in or out, so token refreshes do not rebuild the app.
final userIdProvider = Provider<String?>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(supabaseProvider).auth.currentUser?.id;
});

/// The signed-in user's membership, business, branch and permissions. Null means: needs business setup.
final appUserProvider = FutureProvider<AppUser?>((ref) async {
  final userId = ref.watch(userIdProvider);
  if (userId == null) return null;
  final client = ref.watch(supabaseProvider);

  final member = await client.from('business_members').select('*, businesses(*)').eq('user_id', userId).maybeSingle();
  if (member == null) return null;
  if (member['is_active'] != true) throw const AccountDisabledException();

  final business = Business.fromJson(Map<String, dynamic>.from(member['businesses'] as Map));
  final role = member['role'] as String;

  var permissions = <String>{};
  if (role == 'owner') {
    permissions = Perm.all.toSet();
  } else {
    final rows = await client.from('role_permissions').select('permission').eq('role', role);
    permissions = {for (final r in rows) r['permission'] as String};
  }

  final branches = await client
      .from('branches')
      .select('id, name, is_default')
      .eq('business_id', business.id)
      .eq('is_active', true);
  Map<String, dynamic>? branch;
  for (final b in branches) {
    if (b['id'] == member['branch_id']) branch = Map<String, dynamic>.from(b);
  }
  branch ??= branches.isEmpty
      ? null
      : Map<String, dynamic>.from(branches.firstWhere((b) => b['is_default'] == true, orElse: () => branches.first));

  return AppUser(
    userId: userId,
    memberId: member['id'] as String,
    fullName: member['full_name'] as String,
    email: member['email'] as String?,
    role: role,
    business: business,
    branchId: (branch?['id'] as String?) ?? '',
    branchName: (branch?['name'] as String?) ?? 'Main Branch',
    permissions: permissions,
    branchRestricted: member['branch_restricted'] == true && role != 'owner',
  );
});

/// The location the person has chosen to work in (null = their assigned one). Stored on this device.
class ActiveBranchController extends Notifier<({String id, String name})?> {
  static const _kId = 'active_branch_id';
  static const _kName = 'active_branch_name';

  @override
  ({String id, String name})? build() {
    final prefs = ref.read(sharedPrefsProvider);
    final id = prefs.getString(_kId);
    final name = prefs.getString(_kName);
    return (id == null || name == null) ? null : (id: id, name: name);
  }

  Future<void> choose(String id, String name) async {
    state = (id: id, name: name);
    final prefs = ref.read(sharedPrefsProvider);
    await prefs.setString(_kId, id);
    await prefs.setString(_kName, name);
  }

  Future<void> reset() async {
    state = null;
    final prefs = ref.read(sharedPrefsProvider);
    await prefs.remove(_kId);
    await prefs.remove(_kName);
  }
}

final activeBranchProvider = NotifierProvider<ActiveBranchController, ({String id, String name})?>(ActiveBranchController.new);

/// Active locations of the business (branches and warehouses) for the switcher and pickers.
final locationsProvider = FutureProvider.autoDispose<List<({String id, String name, String kind, bool allowSales})>>((ref) async {
  final user = ref.watch(appUserProvider).valueOrNull;
  if (user == null) return const [];
  final rows = await ref
      .watch(supabaseProvider)
      .from('branches')
      .select('id, name, kind, allow_sales')
      .eq('business_id', user.business.id)
      .eq('is_active', true)
      .order('name');
  return [
    for (final r in rows) (id: r['id'] as String, name: r['name'] as String, kind: (r['kind'] as String?) ?? 'branch', allowSales: r['allow_sales'] != false),
  ];
});

AppUser? _lastKnownUser;

/// Convenience: the current user. Keeps the last known user for the single frame between sign-out and redirect.
final currentUserProvider = Provider<AppUser>((ref) {
  final u = ref.watch(appUserProvider).valueOrNull;
  if (u != null) _lastKnownUser = u;
  final user = u ?? _lastKnownUser;
  if (user == null) throw StateError('No signed-in user');
  final chosen = ref.watch(activeBranchProvider);
  if (chosen != null && !user.branchRestricted && chosen.id != user.branchId) return user.withBranch(chosen.id, chosen.name);
  return user;
});

/// Report filter on the dashboard and reports: null means all branches. Restricted users are always held to their own.
final reportBranchProvider = StateProvider<String?>((ref) => null);

class ThemeController extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  @override
  ThemeMode build() {
    final saved = ref.read(sharedPrefsProvider).getString(_key);
    return switch (saved) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
  }

  Future<void> set(ThemeMode mode) async {
    state = mode;
    await ref.read(sharedPrefsProvider).setString(_key, mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeController, ThemeMode>(ThemeController.new);
