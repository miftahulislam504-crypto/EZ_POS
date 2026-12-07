import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/branch_switcher.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/surfaces.dart';
import '../auth/auth_pages.dart';
import '../notifications/notification_bell.dart';
import '../sync/offline_banner.dart';
import 'app_directory.dart';
import 'command_center.dart';

/// Layout for wide screens. No sidebar: three floating glass capsules sit above the page.
/// Left is the shop, centre is the navigation island, right is search, location, alerts and the account.
class DesktopFrame extends ConsumerStatefulWidget {
  const DesktopFrame({super.key, required this.user, required this.location, required this.child});

  final AppUser user;
  final String location;
  final Widget child;

  @override
  ConsumerState<DesktopFrame> createState() => _DesktopFrameState();
}

class _DesktopFrameState extends ConsumerState<DesktopFrame> {
  bool _commandOpen = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// Ctrl + / or Cmd + / opens the command centre from anywhere. (Ctrl + K stays with POS search.)
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.slash) return false;
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed && !keys.isMetaPressed) return false;
    _openCommandCenter();
    return true;
  }

  Future<void> _openCommandCenter() async {
    if (_commandOpen || !mounted) return;
    _commandOpen = true;
    await showCommandCenter(context, entries: appDirectory(widget.user), location: widget.location);
    _commandOpen = false;
  }

  @override
  Widget build(BuildContext context) {
    final entries = appDirectory(widget.user);
    return Column(
      children: [
        _TopChrome(user: widget.user, location: widget.location, entries: entries, onOpenCommands: _openCommandCenter),
        Expanded(child: widget.child),
        const OfflineBanner(),
      ],
    );
  }
}

class _TopChrome extends StatelessWidget {
  const _TopChrome({required this.user, required this.location, required this.entries, required this.onOpenCommands});

  final AppUser user;
  final String location;
  final List<AppEntry> entries;
  final VoidCallback onOpenCommands;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < 1120;
          final roomy = box.maxWidth >= 1280;
          final brand = _BrandCapsule(user: user, compact: compact);
          final island = _NavIsland(entries: entries, location: location, onApps: onOpenCommands);
          final tools = _UtilityCapsule(user: user, compact: compact, onSearch: onOpenCommands);
          return SizedBox(
            height: 56,
            // With room to spare the island sits in the true centre of the window. Otherwise it takes what is left.
            child: roomy
                ? Row(
                    children: [
                      Expanded(child: Align(alignment: Alignment.centerLeft, child: brand)),
                      island,
                      Expanded(child: Align(alignment: Alignment.centerRight, child: tools)),
                    ],
                  )
                : Row(
                    children: [
                      brand,
                      Expanded(child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: island))),
                      tools,
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _BrandCapsule extends StatelessWidget {
  const _BrandCapsule({required this.user, required this.compact});

  final AppUser user;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: 'Home',
      child: GlassPanel(
        radius: 28,
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: () => context.go('/dashboard'),
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: EdgeInsets.fromLTRB(8, 0, compact ? 8 : 20, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandMark(size: 40),
                  if (!compact) ...[
                    const SizedBox(width: 12),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('EZ POS', style: TextStyle(color: c.text, fontWeight: FontWeight.w800, fontSize: 14.5, letterSpacing: -0.2)),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 170),
                          child: Text(user.business.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The centre capsule. Icons only; the page you are on grows into a dark pill with its name.
/// Everything that does not fit here lives behind the last button, in the command centre.
class _NavIsland extends StatelessWidget {
  const _NavIsland({required this.entries, required this.location, required this.onApps});

  static const _pinned = ['/dashboard', '/pos', '/transactions', '/inventory', '/customers', '/reports'];

  final List<AppEntry> entries;
  final String location;
  final VoidCallback onApps;

  @override
  Widget build(BuildContext context) {
    final items = [for (final p in _pinned) ...entries.where((e) => e.path == p)];
    final here = currentEntryPath(entries, location);
    final onPinned = here != null && items.any((e) => e.path == here);
    final hereEntry = entries.where((e) => e.path == here).firstOrNull;

    return GlassPanel(
      radius: 28,
      strong: true,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: SizedBox(
        height: 56,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in items)
              _IslandItem(icon: e.icon, label: e.label, selected: e.path == here, onTap: () => context.go(e.path)),
            Container(width: 1, height: 22, margin: const EdgeInsets.symmetric(horizontal: 6), color: Glass.hairline),
            _IslandItem(
              icon: Icons.apps_rounded,
              label: onPinned ? 'All apps' : (hereEntry?.label ?? 'All apps'),
              selected: !onPinned && hereEntry != null,
              onTap: onApps,
            ),
          ],
        ),
      ),
    );
  }
}

class _IslandItem extends StatelessWidget {
  const _IslandItem({required this.icon, required this.label, required this.selected, required this.onTap});

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final duration = reduce ? Duration.zero : const Duration(milliseconds: 220);
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 500),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: selected ? c.sidebar : Colors.transparent,
          animationDuration: duration,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: selected ? const Color.fromRGBO(255, 255, 255, 0.08) : Glass.hairline,
            child: AnimatedSize(
              duration: duration,
              curve: Curves.easeOutCubic,
              alignment: Alignment.centerLeft,
              child: SizedBox(
                height: 44,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: selected ? 16 : 13),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 21, color: selected ? Colors.white : c.text.withValues(alpha: 0.72)),
                      if (selected) ...[
                        const SizedBox(width: 9),
                        Text(label, maxLines: 1, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13.5)),
                      ],
                    ],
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

class _UtilityCapsule extends StatelessWidget {
  const _UtilityCapsule({required this.user, required this.compact, required this.onSearch});

  final AppUser user;
  final bool compact;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      radius: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: SizedBox(
        height: 56,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SearchButton(compact: compact, onTap: onSearch),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 2), child: BranchSwitcher()),
            const NotificationBell(),
            _AccountMenu(user: user),
          ],
        ),
      ),
    );
  }
}

class _SearchButton extends StatelessWidget {
  const _SearchButton({required this.compact, required this.onTap});

  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final apple = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
    final hint = apple ? '⌘ /' : 'Ctrl /';
    if (compact) {
      return IconButton(tooltip: 'Search ($hint)', icon: const Icon(Icons.search_rounded), onPressed: onTap);
    }
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Material(
        color: Glass.hairline,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
            child: SizedBox(
              height: 40,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.search_rounded, size: 19, color: c.textMuted),
                  const SizedBox(width: 8),
                  Text('Search or jump to', style: TextStyle(color: c.textMuted, fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 22),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color.fromRGBO(255, 255, 255, 0.85),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(hint, style: TextStyle(color: c.textMuted, fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountMenu extends ConsumerWidget {
  const _AccountMenu({required this.user});

  final AppUser user;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return PopupMenuButton<String>(
      tooltip: 'Account',
      offset: const Offset(0, 54),
      color: Colors.white,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: c.border)),
      onSelected: (value) {
        if (value == 'settings') context.go('/settings');
        if (value == 'signout') ref.read(supabaseProvider).auth.signOut();
      },
      itemBuilder: (_) => [
        PopupMenuItem<String>(
          enabled: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(user.fullName, style: TextStyle(color: c.text, fontWeight: FontWeight.w800, fontSize: 14)),
              Text(user.roleLabel, style: TextStyle(color: c.textMuted, fontWeight: FontWeight.w600, fontSize: 12)),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'settings',
          child: Row(children: [Icon(Icons.settings_outlined, size: 20, color: c.textMuted), const SizedBox(width: 12), const Text('Settings')]),
        ),
        PopupMenuItem<String>(
          value: 'signout',
          child: Row(children: [Icon(Icons.logout_rounded, size: 20, color: c.textMuted), const SizedBox(width: 12), const Text('Sign out')]),
        ),
      ],
      child: Padding(padding: const EdgeInsets.all(4), child: Avatar(user.fullName, size: 38)),
    );
  }
}
