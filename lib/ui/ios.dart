import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Badge, ColorScheme, Colors, NoSplash, PageTransitionsTheme, TargetPlatform, TextSelectionThemeData, Theme, ThemeData;

/// iOS system colours (light / dark), resolved from the current brightness.
class Ios {
  final bool dark;
  const Ios(this.dark);
  factory Ios.of(BuildContext c) => Ios(Theme.of(c).brightness == Brightness.dark);

  Color get bg => dark ? const Color(0xFF000000) : const Color(0xFFF2F2F7);
  Color get card => dark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF);
  Color get card2 => dark ? const Color(0xFF2C2C2E) : const Color(0xFFE9E9EF);
  Color get label => dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
  Color get secondary => dark ? const Color(0x99EBEBF5) : const Color(0x993C3C43);
  Color get tertiary => dark ? const Color(0x4DEBEBF5) : const Color(0x4D3C3C43);
  Color get separator => dark ? const Color(0xA6545458) : const Color(0x4A3C3C43);
  Color get blue => dark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF);
  Color get green => dark ? const Color(0xFF30D158) : const Color(0xFF34C759);
  Color get red => dark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30);
  Color get orange => dark ? const Color(0xFFFF9F0A) : const Color(0xFFFF9500);
  Color get purple => dark ? const Color(0xFFBF5AF2) : const Color(0xFFAF52DE);
  Color get gray => dark ? const Color(0xFF8E8E93) : const Color(0xFF8E8E93);
  Color get bar => dark ? const Color(0xF21C1C1E) : const Color(0xF2F9F9F9);

  static const hairline = 0.5;

  static ThemeData theme(Brightness b) {
    final i = Ios(b == Brightness.dark);
    return ThemeData(
      useMaterial3: true,
      brightness: b,
      scaffoldBackgroundColor: i.bg,
      colorScheme: ColorScheme.fromSeed(seedColor: i.blue, brightness: b).copyWith(
        primary: i.blue,
        surface: i.card,
        error: i.red,
        onSurface: i.label,
        surfaceContainerHigh: i.card,
        outlineVariant: i.separator,
      ),
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: b,
        primaryColor: i.blue,
        scaffoldBackgroundColor: i.bg,
        barBackgroundColor: i.bar,
      ),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
      }),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      textSelectionTheme: TextSelectionThemeData(cursorColor: i.blue, selectionColor: i.blue.withValues(alpha: 0.3)),
      dividerColor: i.separator,
    );
  }
}

/// Large-title page with a collapsing translucent navigation bar (like Settings / Files).
class IosPage extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final Widget? leading;
  final List<Widget> children;
  final ScrollController? controller;
  final Future<void> Function()? onRefresh;
  const IosPage({super.key, required this.title, required this.children, this.trailing, this.leading, this.controller, this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return CupertinoPageScaffold(
      backgroundColor: ios.bg,
      child: CustomScrollView(
        controller: controller,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: Text(title),
            leading: leading,
            trailing: trailing,
            automaticallyImplyLeading: false,
            backgroundColor: ios.bar,
            border: Border(bottom: BorderSide(color: ios.separator, width: Ios.hairline)),
          ),
          if (onRefresh != null) CupertinoSliverRefreshControl(onRefresh: onRefresh),
          SliverSafeArea(
            top: false,
            sliver: SliverList(delegate: SliverChildListDelegate([...children, const SizedBox(height: 24)])),
          ),
        ],
      ),
    );
  }
}

/// Inset grouped section (rounded card, hairline dividers between rows).
class IosSection extends StatelessWidget {
  final String? header, footer;
  final List<Widget> children;
  final EdgeInsets margin;
  const IosSection({super.key, this.header, this.footer, required this.children, this.margin = const EdgeInsets.fromLTRB(16, 18, 16, 0)});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i < children.length - 1) rows.add(Container(height: Ios.hairline, margin: const EdgeInsets.only(left: 16), color: ios.separator));
    }
    return Padding(
      padding: margin,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (header != null)
          Padding(padding: const EdgeInsets.only(left: 16, bottom: 6), child: Text(header!.toUpperCase(), style: TextStyle(fontSize: 13, color: ios.secondary))),
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(color: ios.card, child: Column(children: rows)),
        ),
        if (footer != null)
          Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 0), child: Text(footer!, style: TextStyle(fontSize: 13, color: ios.secondary))),
      ]),
    );
  }
}

/// A single row inside [IosSection].
class IosRow extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool destructive;
  final bool chevron;
  final Color? titleColor;
  final int subtitleLines;
  const IosRow({super.key, this.leading, required this.title, this.subtitle, this.trailing, this.onTap, this.destructive = false, this.chevron = false, this.titleColor, this.subtitleLines = 2});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    final c = destructive ? ios.red : (titleColor ?? ios.label);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 24),
        child: Row(children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 17, color: c)),
              if (subtitle != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(subtitle!, maxLines: subtitleLines, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: ios.secondary))),
            ]),
          ),
          if (trailing != null) trailing!,
          if (chevron) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(CupertinoIcons.chevron_forward, size: 16, color: ios.tertiary)),
        ]),
      ),
    );
    if (onTap == null) return content;
    return _Pressable(onTap: onTap!, child: content);
  }
}

class _Pressable extends StatefulWidget {
  final VoidCallback onTap;
  final Widget child;
  const _Pressable({required this.onTap, required this.child});
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: widget.onTap,
      child: Container(color: _down ? ios.card2 : Colors.transparent, child: widget.child),
    );
  }
}

/// Small rounded-square icon badge like in iOS Settings.
class IosIconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  const IosIconBadge(this.icon, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(7)),
        child: Icon(icon, size: 18, color: Colors.white),
      );
}

/// Bottom tab bar (translucent, hairline top border, small labels).
class IosTabBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  final List<({String label, IconData icon, IconData activeIcon, int badge})> items;
  const IosTabBar({super.key, required this.index, required this.onTap, required this.items});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return Container(
      decoration: BoxDecoration(color: ios.bar, border: Border(top: BorderSide(color: ios.separator, width: Ios.hairline))),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 52,
          child: Row(children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onTap(i),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Badge(
                      isLabelVisible: items[i].badge > 0,
                      label: Text('${items[i].badge}'),
                      backgroundColor: ios.red,
                      child: Icon(i == index ? items[i].activeIcon : items[i].icon, size: 26, color: i == index ? ios.blue : ios.gray),
                    ),
                    const SizedBox(height: 2),
                    Text(items[i].label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: i == index ? ios.blue : ios.gray)),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

// ---- dialogs & sheets -----------------------------------------------------------------------

Future<void> iosAlert(BuildContext context, String title, String message) => showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );

Future<bool> iosConfirm(BuildContext context, String title, String message, {String confirm = 'OK', bool destructive = false}) async {
  final r = await showCupertinoDialog<bool>(
    context: context,
    builder: (ctx) => CupertinoAlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        CupertinoDialogAction(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        CupertinoDialogAction(isDestructiveAction: destructive, isDefaultAction: !destructive, onPressed: () => Navigator.pop(ctx, true), child: Text(confirm)),
      ],
    ),
  );
  return r ?? false;
}

/// Text prompt dialog; [validate] returns an error text or null.
Future<String?> iosPrompt(BuildContext context, String title, String initial, {String confirm = 'OK', String? Function(String)? validate, String? message}) {
  final c = TextEditingController(text: initial);
  c.selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  String? err;
  return showCupertinoDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        void submit() {
          final v = validate?.call(c.text);
          if (v != null) {
            set(() => err = v);
          } else {
            Navigator.pop(ctx, c.text.trim());
          }
        }

        return CupertinoAlertDialog(
          title: Text(title),
          content: Column(children: [
            if (message != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(message)),
            const SizedBox(height: 8),
            CupertinoTextField(controller: c, autofocus: true, onChanged: (_) => set(() => err = null), onSubmitted: (_) => submit()),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(err!, style: const TextStyle(color: CupertinoColors.systemRed, fontSize: 12))),
          ]),
          actions: [
            CupertinoDialogAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            CupertinoDialogAction(isDefaultAction: true, onPressed: submit, child: Text(confirm)),
          ],
        );
      },
    ),
  );
}

typedef SheetAction = ({String label, IconData? icon, String value, bool destructive});

Future<String?> iosSheet(BuildContext context, {String? title, required List<SheetAction> actions}) => showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: title == null ? null : Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          for (final a in actions)
            CupertinoActionSheetAction(
              isDestructiveAction: a.destructive,
              onPressed: () => Navigator.pop(ctx, a.value),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text(a.label),
                if (a.icon != null) Icon(a.icon, size: 20),
              ]),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      ),
    );

/// Primary pill button (filled blue).
class IosButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool tinted;
  final bool destructive;
  const IosButton({super.key, required this.label, this.icon, this.onPressed, this.tinted = false, this.destructive = false});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    final base = destructive ? ios.red : ios.blue;
    final fg = tinted ? base : Colors.white;
    final bg = tinted ? base.withValues(alpha: 0.15) : base;
    return CupertinoButton(
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      minimumSize: const Size(0, 50),
      pressedOpacity: 0.6,
      child: Container(
        height: 50,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: onPressed == null ? ios.card2 : bg, borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 20, color: onPressed == null ? ios.gray : fg), const SizedBox(width: 8)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: onPressed == null ? ios.gray : fg))),
        ]),
      ),
    );
  }
}
