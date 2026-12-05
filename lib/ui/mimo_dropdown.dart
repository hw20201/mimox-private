import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'theme.dart';

/// Animated replacements for [DropdownButton] / [DropdownButtonFormField].
/// The menu grows out of the button (fade + scale + slide), its rows follow
/// one after another, and it shrinks back into the button when closed.

/// What the user picked; separate from `null` = dismissed, so a `null`
/// value can still be chosen.
class _Pick<T> {
  const _Pick(this.value);
  final T value;
}

Future<_Pick<T>?> _openMenu<T>(
  BuildContext anchor,
  List<DropdownMenuItem<T>> items,
  T? selected,
) {
  final box = anchor.findRenderObject()! as RenderBox;
  final nav = Navigator.of(anchor);
  final overlay = nav.overlay!.context.findRenderObject()! as RenderBox;
  final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  return nav.push(
    _MenuRoute<T>(
      anchor: rect,
      items: items,
      selected: selected,
      theme: Theme.of(anchor),
      barrierLabel: MaterialLocalizations.of(anchor).modalBarrierDismissLabel,
    ),
  );
}

class _MenuRoute<T> extends PopupRoute<_Pick<T>> {
  _MenuRoute({
    required this.anchor,
    required this.items,
    required this.selected,
    required this.theme,
    required this.barrierLabel,
  });
  final Rect anchor;
  final List<DropdownMenuItem<T>> items;
  final T? selected;
  final ThemeData theme;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: 0.10);
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 280);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 170);

  static const _rowH = 48.0;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    const margin = 12.0;
    final width = (anchor.width < 200 ? 220.0 : anchor.width).clamp(
      0.0,
      size.width - margin * 2,
    );
    final natural = items.length * _rowH + 12;
    final below = size.height - mq.padding.bottom - anchor.bottom - margin;
    final above = anchor.top - mq.padding.top - margin;
    final down = below >= natural.clamp(0, 320) || below >= above;
    final maxH = (down ? below : above).clamp(_rowH * 2, size.height * 0.6);
    final rightSide = anchor.center.dx > size.width / 2;
    final left = (rightSide ? anchor.right - width : anchor.left).clamp(
      margin,
      size.width - width - margin,
    );
    final origin = Alignment(rightSide ? 1 : -1, down ? -1 : 1);

    final curve = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final index = items.indexWhere((i) => i.value == selected);
    final m = theme.extension<Mimo>()!;
    final cs = theme.colorScheme;

    final menu = Material(
      color: m.panel,
      elevation: 12,
      shadowColor: Colors.black.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: m.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 6),
          shrinkWrap: true,
          controller: ScrollController(
            initialScrollOffset: index > 3 ? (index - 2) * _rowH : 0,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final it = items[i];
            final sel = i == index;
            // Rows arrive one after another while the menu opens.
            final start = (0.08 + i * 0.05).clamp(0.0, 0.6);
            final rowAnim = CurvedAnimation(
              parent: animation,
              curve: Interval(
                start,
                (start + 0.4).clamp(0.0, 1.0),
                curve: Curves.easeOutCubic,
              ),
            );
            return FadeTransition(
              opacity: rowAnim,
              child: SlideTransition(
                position: Tween(
                  begin: Offset(0, down ? -0.25 : 0.25),
                  end: Offset.zero,
                ).animate(rowAnim),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: prism.PressRegion(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    overlay: prism.PressRegion.pressOverlay,
                    onTap: it.enabled
                        ? () => Navigator.pop(context, _Pick<T>(it.value as T))
                        : null,
                    child: AnimatedContainer(
                      curve: Curves.easeOutCubic,
                      duration: const Duration(milliseconds: 150),
                      height: _rowH,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: sel
                            ? cs.primary.withValues(alpha: 0.12)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: DefaultTextStyle.merge(
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: sel
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: sel ? cs.primary : cs.onSurface,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: it.child,
                              ),
                            ),
                          ),
                          if (sel)
                            Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: cs.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    return Theme(
      data: theme,
      child: Stack(
        children: [
          Positioned(
            left: left,
            width: width,
            top: down ? anchor.bottom + 4 : null,
            bottom: down ? null : size.height - anchor.top + 4,
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: const Interval(0, 0.6),
                reverseCurve: Curves.easeIn,
              ),
              child: ScaleTransition(
                alignment: origin,
                scale: Tween(begin: 0.86, end: 1.0).animate(curve),
                child: SlideTransition(
                  position: Tween(
                    begin: Offset(0, down ? -0.04 : 0.04),
                    end: Offset.zero,
                  ).animate(curve),
                  child: menu,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact dropdown for list-tile trailings (settings).
class MimoDropdown<T> extends StatefulWidget {
  const MimoDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;

  @override
  State<MimoDropdown<T>> createState() => _MimoDropdownState<T>();
}

class _MimoDropdownState<T> extends State<MimoDropdown<T>> {
  bool _open = false;

  Future<void> _tap() async {
    setState(() => _open = true);
    final pick = await _openMenu<T>(context, widget.items, widget.value);
    if (!mounted) return;
    setState(() => _open = false);
    if (pick != null && pick.value != widget.value) {
      widget.onChanged?.call(pick.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final cur = widget.items.where((i) => i.value == widget.value).firstOrNull;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: prism.PressRegion(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        overlay: prism.PressRegion.pressOverlay,
        onTap: enabled ? _tap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
          decoration: BoxDecoration(
            color: _open
                ? cs.primary.withValues(alpha: 0.12)
                : m.panelHigh.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: AnimatedSwitcher(
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    duration: const Duration(milliseconds: 200),
                    child: KeyedSubtree(
                      key: ValueKey(widget.value),
                      child: cur?.child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: Icon(
                  Icons.expand_more_rounded,
                  size: 20,
                  color: _open ? cs.primary : m.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-width dropdown inside forms, with the field's label and border.
class MimoDropdownField<T> extends StatefulWidget {
  const MimoDropdownField({
    super.key,
    this.initialValue,
    required this.items,
    required this.onChanged,
    this.decoration = const InputDecoration(),
  });
  final T? initialValue;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final InputDecoration decoration;

  @override
  State<MimoDropdownField<T>> createState() => _MimoDropdownFieldState<T>();
}

class _MimoDropdownFieldState<T> extends State<MimoDropdownField<T>> {
  late T? _value = widget.initialValue;
  bool _open = false;

  @override
  void didUpdateWidget(covariant MimoDropdownField<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValue != oldWidget.initialValue) {
      _value = widget.initialValue;
    }
  }

  Future<void> _tap() async {
    setState(() => _open = true);
    final pick = await _openMenu<T>(context, widget.items, _value);
    if (!mounted) return;
    setState(() {
      _open = false;
      if (pick != null) _value = pick.value;
    });
    if (pick != null) widget.onChanged?.call(pick.value);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cur = widget.items.where((i) => i.value == _value).firstOrNull;
    final enabled = widget.onChanged != null;
    return prism.PressRegion(
      onTap: enabled ? _tap : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      overlay: prism.PressRegion.pressOverlay,
      child: InputDecorator(
        decoration: widget.decoration.copyWith(
          enabled: enabled,
          suffixIcon: AnimatedRotation(
            turns: _open ? 0.5 : 0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: Icon(
              Icons.expand_more_rounded,
              color: _open ? cs.primary : null,
            ),
          ),
        ),
        isFocused: _open,
        isEmpty: cur == null,
        child: DefaultTextStyle.merge(
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: AnimatedSwitcher(
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            duration: const Duration(milliseconds: 200),
            layoutBuilder: (cur, prev) => Stack(
              alignment: Alignment.centerLeft,
              children: [...prev, ?cur],
            ),
            child: KeyedSubtree(
              key: ValueKey(_value),
              child: cur?.child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
