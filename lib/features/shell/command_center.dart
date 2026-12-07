import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/surfaces.dart';
import 'app_directory.dart';

/// Opens the command centre: one sheet that lists every screen by group, and filters as you type.
/// Used by the "All apps" button, the search pill and the Ctrl or Cmd + / shortcut.
Future<void> showCommandCenter(
  BuildContext context, {
  required List<AppEntry> entries,
  required String location,
}) {
  final reduce = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: const Color.fromRGBO(10, 31, 28, 0.28),
    transitionDuration: reduce ? Duration.zero : const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) => _CommandCenter(entries: entries, location: location),
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      if (reduce) return child;
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved), child: child),
      );
    },
  );
}

class _CommandCenter extends StatefulWidget {
  const _CommandCenter({required this.entries, required this.location});

  final List<AppEntry> entries;
  final String location;

  @override
  State<_CommandCenter> createState() => _CommandCenterState();
}

class _CommandCenterState extends State<_CommandCenter> {
  final _query = TextEditingController();
  int _hi = 0;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  String get _q => _query.text.trim();

  List<AppEntry> _matches() => _q.isEmpty ? widget.entries : widget.entries.where((e) => e.matches(_q)).toList();

  int _highlight(int count) => count == 0 ? 0 : (_hi >= count ? count - 1 : _hi);

  void _open(AppEntry e) {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.go(e.path);
  }

  void _move(int delta) {
    if (_q.isEmpty) return;
    final n = _matches().length;
    if (n == 0) return;
    setState(() => _hi = (_highlight(n) + delta + n) % n);
  }

  void _submit() {
    final m = _matches();
    if (m.isEmpty) return;
    _open(m[_highlight(m.length)]);
  }

  List<Widget> _section(AppGroup g, AppColors c, String? here) {
    final items = widget.entries.where((e) => e.group == g).toList();
    if (items.isEmpty) return const <Widget>[];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 8, left: 2),
        child: Text(g.label, style: TextStyle(color: c.textMuted, fontWeight: FontWeight.w800, fontSize: 13)),
      ),
      LayoutBuilder(
        builder: (context, box) {
          final cols = box.maxWidth >= 720 ? 3 : (box.maxWidth >= 460 ? 2 : 1);
          const gap = 10.0;
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final e in items) SizedBox(width: w, child: _Tile(entry: e, current: e.path == here, onTap: () => _open(e))),
            ],
          );
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final size = MediaQuery.sizeOf(context);
    final matches = _matches();
    final searching = _q.isNotEmpty;
    final hi = _highlight(matches.length);
    final here = currentEntryPath(widget.entries, widget.location);

    final Widget body;
    if (searching) {
      body = matches.isEmpty
          ? Padding(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
              child: Text(
                'Nothing matches “$_q”. Try a shorter word, like “stock” or “cash”.',
                style: TextStyle(color: c.textMuted, fontSize: 14, fontWeight: FontWeight.w600),
              ),
            )
          : ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(10),
              children: [
                for (var i = 0; i < matches.length; i++)
                  _ResultRow(entry: matches[i], highlighted: i == hi, onTap: () => _open(matches[i])),
              ],
            );
    } else {
      body = ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 22),
        children: [for (final g in AppGroup.values) ..._section(g, c, here)],
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
      },
      child: Align(
        alignment: const Alignment(0, -0.5),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 880, maxHeight: size.height * 0.78),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                boxShadow: const [BoxShadow(color: Color.fromRGBO(14, 31, 28, 0.18), blurRadius: 48, offset: Offset(0, 18))],
              ),
              child: Material(
                color: c.surface,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: c.border)),
                clipBehavior: Clip.antiAlias,
                child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 10, 10, 10),
                    child: Row(
                      children: [
                        Icon(Icons.search_rounded, color: c.textMuted, size: 22),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _query,
                            autofocus: true,
                            cursorColor: c.primary,
                            onChanged: (_) => setState(() => _hi = 0),
                            onSubmitted: (_) => _submit(),
                            style: TextStyle(color: c.text, fontSize: 17, fontWeight: FontWeight.w600),
                            decoration: InputDecoration.collapsed(
                              hintText: 'Search pages and tools',
                              hintStyle: TextStyle(color: c.textMuted.withValues(alpha: 0.8), fontSize: 17, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          icon: Icon(Icons.close_rounded, color: c.textMuted),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: c.border),
                  Flexible(child: body),
                ],
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A screen shown as a tile in the grouped view. The tile for the page you are on has a green edge.
class _Tile extends StatelessWidget {
  const _Tile({required this.entry, required this.current, required this.onTap});

  final AppEntry entry;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: current ? c.primarySoft : c.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: current ? c.primary.withValues(alpha: 0.55) : c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: c.surfaceMuted,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
          child: Row(
            children: [
              IconBadge(entry.icon, tone: entry.tone, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(entry.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.text, fontWeight: FontWeight.w800, fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(entry.hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A screen shown as a row while typing. Enter opens the highlighted row.
class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.entry, required this.highlighted, required this.onTap});

  final AppEntry entry;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: highlighted ? c.primarySoft : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              IconBadge(entry.icon, tone: entry.tone, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(entry.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.text, fontWeight: FontWeight.w800, fontSize: 14)),
                    Text(entry.hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
              if (highlighted) Icon(Icons.keyboard_return_rounded, size: 18, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}
