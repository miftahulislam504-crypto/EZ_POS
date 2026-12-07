import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/branch_switcher.dart';
import '../../core/widgets/surfaces.dart';
import '../auth/auth_pages.dart';
import '../notifications/notification_bell.dart';
import '../sync/offline_banner.dart';
import 'app_directory.dart';
import 'command_center.dart';

/// Layout for wide screens. No left sidebar. Three floating capsules sit above the page:
/// the shop on the left, the navigation island in the centre, search and account on the right.
/// A slim rail on the right edge holds every tool from the phone's More menu, as icons only.
/// Colours come from the same [AppColors] the phone uses, so both look alike.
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
        Expanded(
          child: Row(
            children: [
              Expanded(child: widget.child),
              _QuickRail(entries: entries, location: widget.location),
            ],
          ),
        ),
        const OfflineBanner(),
      ],
    );
  }
}

const List<BoxShadow> _floatShadow = [
  BoxShadow(color: Color.fromRGBO(14, 31, 28, 0.06), blurRadius: 20, offset: Offset(0, 6)),
];

/// A rounded white capsule with the app's border and a soft shadow. Hosts ink for the buttons inside it.
class _Capsule extends StatelessWidget {
  const _Capsule({required this.child, this.padding, this.radius = 28});

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius), boxShadow: _floatShadow),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: padding == null ? child : Padding(padding: padding!, child: child),
      ),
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
      child: _Capsule(
        child: InkWell(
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

/// The centre capsule. Icons only; the page you are on grows into a green-tinted pill with its name,
/// the same selected look as the phone's bottom bar. Everything else is in the rail and the command centre.
class _NavIsland extends StatelessWidget {
  const _NavIsland({required this.entries, required this.location, required this.onApps});

  static const _pinned = ['/dashboard', '/pos', '/transactions', '/inventory', '/customers', '/reports'];

  final List<AppEntry> entries;
  final String location;
  final VoidCallback onApps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final items = [for (final p in _pinned) ...entries.where((e) => e.path == p)];
    final here = currentEntryPath(entries, location);
    final onPinned = here != null && items.any((e) => e.path == here);
    final hereEntry = entries.where((e) => e.path == here).firstOrNull;

    return _Capsule(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: SizedBox(
        height: 56,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in items)
              _IslandItem(icon: e.icon, label: e.label, selected: e.path == here, onTap: () => context.go(e.path)),
            Container(width: 1, height: 22, margin: const EdgeInsets.symmetric(horizontal: 6), color: c.border),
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
          color: selected ? c.primarySoft : Colors.transparent,
          animationDuration: duration,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: c.surfaceMuted,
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
                      Icon(icon, size: 22, color: selected ? c.primary : c.textMuted),
                      if (selected) ...[
                        const SizedBox(width: 9),
                        Text(label, maxLines: 1, style: TextStyle(color: c.primary, fontWeight: FontWeight.w800, fontSize: 13.5)),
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
    return _Capsule(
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
        color: c.surfaceMuted,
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
                      color: c.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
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
      color: c.surface,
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

/// The quick rail on the right edge: every tool from the phone's More menu, icons only, top to bottom.
/// Hover an icon for its name. The page you are on is tinted. It scrolls when the window is short.
class _QuickRail extends StatelessWidget {
  const _QuickRail({required this.entries, required this.location});

  /// What the phone shows on its bottom bar. Everything else is a "more" tool.
  static const _onBottomBar = {'/dashboard', '/pos', '/transactions', '/inventory'};

  final List<AppEntry> entries;
  final String location;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tools = entries.where((e) => !_onBottomBar.contains(e.path)).toList();
    if (tools.isEmpty) return const SizedBox.shrink();
    final here = currentEntryPath(entries, location);

    final children = <Widget>[];
    for (var i = 0; i < tools.length; i++) {
      // A thin line between groups keeps 22 identical icons easy to scan.
      if (i > 0 && tools[i].group != tools[i - 1].group) {
        children.add(Center(child: Container(width: 24, height: 1, margin: const EdgeInsets.symmetric(vertical: 6), color: c.border)));
      }
      children.add(_RailButton(entry: tools[i], selected: tools[i].path == here));
    }

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 24, 16),
        child: SizedBox(
          width: 60,
          child: _Capsule(
            radius: 24,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  const _RailButton({required this.entry, required this.selected});

  final AppEntry entry;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: entry.label,
      waitDuration: const Duration(milliseconds: 350),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: selected ? c.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => context.go(entry.path),
            hoverColor: c.surfaceMuted,
            child: SizedBox(
              height: 42,
              child: Center(child: Icon(entry.icon, size: 22, color: selected ? c.primary : c.textMuted)),
            ),
          ),
        ),
      ),
    );
  }
}
