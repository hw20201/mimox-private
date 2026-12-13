import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

/// Clearance inside a scrolling viewport, rather than padding outside it.
/// Resolve this from a Builder below the chrome (or a scrolling widget's build).
/// Existing safe-bottom padding belongs to the caller and is not added twice.
class MimoPageInsets extends InheritedWidget {
  const MimoPageInsets({
    super.key,
    required this.top,
    this.bottom = 0,
    required super.child,
  });

  final double top;
  final double bottom;

  static EdgeInsets padding(
    BuildContext context, [
    EdgeInsetsGeometry original = EdgeInsets.zero,
  ]) {
    final scope = context.dependOnInheritedWidgetOfExactType<MimoPageInsets>();
    final pad = original.resolve(Directionality.of(context));
    return pad +
        EdgeInsets.only(top: scope?.top ?? 0, bottom: scope?.bottom ?? 0);
  }

  @override
  bool updateShouldNotify(MimoPageInsets oldWidget) =>
      top != oldWidget.top || bottom != oldWidget.bottom;
}

/// Local backdrop blur whose radius and surface tint ease out toward the page.
/// Bands share a backdrop input, so Gaussian samples near their boundaries do
/// not read a preceding band's filtered output. The last radius is nearly zero
/// before the clip ends. At rest no filter is built.
class MimoEdgeBlur extends StatelessWidget {
  const MimoEdgeBlur({
    super.key,
    this.bottom = false,
    this.tint,
    this.tintAlpha = .86,
    this.strength = 1,
    this.hold = 0,
    this.sigma = 16,
    this.blur = true,
  }) : assert(tintAlpha >= 0 && tintAlpha <= 1),
       assert(hold >= 0 && hold < 1),
       assert(sigma >= 0);

  final bool bottom;
  final Color? tint;
  final double tintAlpha;

  /// 0 hides the effect entirely, 1 is the full edge treatment. Scroll-linked
  /// headers drive this from their offset.
  final double strength;

  /// Share of the height kept at the full scrim before the falloff starts.
  /// A tall header holds a short band near the status bar; a short list edge
  /// fades across its whole band.
  final double hold;

  /// Backdrop blur radius at full strength.
  final double sigma;

  /// Whether the backdrop is filtered. Scrolling text uses tint only.
  final bool blur;

  static const bands = 8;
  static const _steps = 8;

  @override
  Widget build(BuildContext context) {
    final s = strength.clamp(0.0, 1.0);
    if (s <= 0) return const SizedBox.shrink();
    final surface = tint ?? Theme.of(context).scaffoldBackgroundColor;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (blur && sigma > 0)
                BackdropGroup(
                  child: LayoutBuilder(
                    builder: (context, constraints) => Stack(
                      fit: StackFit.expand,
                      children: [
                        for (var i = 0; i < bands; i++)
                          Positioned(
                            left: 0,
                            right: 0,
                            top: constraints.maxHeight * i / bands,
                            height: constraints.maxHeight / bands,
                            child: ClipRect(
                              child: BackdropFilter.grouped(
                                filter: ImageFilter.blur(
                                  sigmaX: sigma * s * _falloff(i),
                                  sigmaY: sigma * s * _falloff(i),
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: bottom
                        ? Alignment.bottomCenter
                        : Alignment.topCenter,
                    end: bottom ? Alignment.topCenter : Alignment.bottomCenter,
                    stops: [
                      for (var i = 0; i <= _steps; i++)
                        hold + (1 - hold) * i / _steps,
                    ],
                    colors: [
                      for (var i = 0; i <= _steps; i++)
                        surface.withValues(
                          alpha:
                              tintAlpha *
                              s *
                              (1 - Curves.easeInOut.transform(i / _steps)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _falloff(int band) {
    final position = (bottom ? bands - band - .5 : band + .5) / bands;
    final t = ((position - hold) / (1 - hold)).clamp(0.0, 1.0);
    return 1 - Curves.easeInOut.transform(t);
  }
}

/// Floats a measured header above a viewport. The first item rests below the
/// header, then fades into the page background. The tint follows the page
/// scroll and only strengthens over the first 24dp, so a resting page pays
/// nothing and the transition has no hard edge. Child scrollables consume
/// [MimoPageInsets.padding] exactly once. Do not wrap the viewport in a top
/// SafeArea; chrome owns that clearance.
class MimoPageChrome extends StatefulWidget {
  const MimoPageChrome({
    super.key,
    required this.header,
    required this.child,
    this.safeTop = true,
    this.headerHeight,
    this.bottomBlur = false,
  });

  final Widget header;
  final Widget child;
  final bool safeTop;

  /// Optional known height, including safe top. Root headers are measured.
  final double? headerHeight;
  final bool bottomBlur;

  @override
  State<MimoPageChrome> createState() => _MimoPageChromeState();
}

class _MimoPageChromeState extends State<MimoPageChrome> {
  double _height = 0;
  final _bodyKey = GlobalKey();

  /// 0 at the top of the page, 1 once content has slid a full [_fadeDistance]
  /// under the header. Only the tint subtree listens to it, so scrolling never
  /// rebuilds the page body.
  final _topProgress = ValueNotifier<double>(0);
  static const _fadeDistance = 24.0;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    _topProgress.dispose();
    super.dispose();
  }

  void _onMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return;
    final next = (metrics.extentBefore / _fadeDistance).clamp(0.0, 1.0);
    if ((next - _topProgress.value).abs() > .01) _topProgress.value = next;
  }

  void _focusChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealFocus());
  }

  void _revealFocus() {
    if (!mounted) return;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null ||
        !focused.mounted ||
        focused.findAncestorStateOfType<_MimoPageChromeState>() != this) {
      return;
    }
    final body = _bodyKey.currentContext?.findRenderObject();
    final target = focused.findRenderObject();
    var scrollable = Scrollable.maybeOf(focused);
    while (scrollable != null && scrollable.position.axis != Axis.vertical) {
      scrollable = Scrollable.maybeOf(scrollable.context);
    }
    if (body is! RenderBox || target is! RenderBox || scrollable == null) {
      return;
    }
    final covered =
        body.localToGlobal(Offset.zero).dy +
        (widget.headerHeight ?? _height) -
        target.localToGlobal(Offset.zero).dy;
    if (covered <= 0) return;
    final position = scrollable.position;
    final delta = axisDirectionIsReversed(position.axisDirection)
        ? covered
        : -covered;
    position.jumpTo(
      (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: CustomMultiChildLayout(
      delegate: _ChromeLayout(headerHeight: widget.headerHeight),
      children: [
        LayoutId(
          id: _ChromeSlot.body,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The delegate measures the header first, then carries its height
              // in minHeight. The viewport still expands to maxHeight, so its
              // content can scroll through the header on the very first frame.
              final height = constraints.minHeight;
              _height = height;
              return SizedBox.expand(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    MimoPageInsets(
                      top: height,
                      bottom: widget.bottomBlur ? 14 : 0,
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: true,
                        child: NotificationListener<ScrollMetricsNotification>(
                          onNotification: (n) {
                            if (n.depth == 0) _onMetrics(n.metrics);
                            return false;
                          },
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (n) {
                              if (n.depth == 0) _onMetrics(n.metrics);
                              return false;
                            },
                            child: SizedBox.expand(
                              key: _bodyKey,
                              child: widget.child,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      right: 0,
                      // Fade the ink itself, keeping glyphs sharp as they pass
                      // the title. No filter bands or tint below the header.
                      height: height,
                      child: ValueListenableBuilder<double>(
                        valueListenable: _topProgress,
                        builder: (context, progress, _) {
                          final safeTop = MediaQuery.paddingOf(context).top;
                          // Keep the title legible through the toolbar's
                          // midpoint, then ease to clear at its lower edge.
                          return MimoEdgeBlur(
                            strength: progress,
                            blur: false,
                            tintAlpha: .94,
                            hold: height > 0
                                ? (.5 + .5 * safeTop / height).clamp(.5, .99)
                                : 0,
                          );
                        },
                      ),
                    ),
                    if (widget.bottomBlur)
                      const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 14,
                        child: MimoEdgeBlur(bottom: true, blur: false),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        LayoutId(
          id: _ChromeSlot.header,
          child: widget.safeTop
              ? SafeArea(bottom: false, child: widget.header)
              : widget.header,
        ),
      ],
    ),
  );
}

/// Scaffold owns the bottom layout; its bottomNavigationBar does not move above
/// the IME by itself, so reserve the keyboard inset inside that slot. The body
/// then ends above the lifted bar through Scaffold's normal height accounting.
/// Only the app bar floats over body.
class MimoPageScaffold extends StatelessWidget {
  const MimoPageScaffold({
    super.key,
    this.appBar,
    required this.body,
    this.bottomNavigationBar,
    this.bottomSheet,
    this.floatingActionButton,
    this.floatingActionButtonLocation,
    this.backgroundColor,
    this.resizeToAvoidBottomInset,
    this.extendBody = false,
    this.bottomBlur = false,
  });

  final PreferredSizeWidget? appBar;
  final Widget body;
  final Widget? bottomNavigationBar;
  final Widget? bottomSheet;
  final Widget? floatingActionButton;
  final FloatingActionButtonLocation? floatingActionButtonLocation;
  final Color? backgroundColor;
  final bool? resizeToAvoidBottomInset;
  final bool extendBody;
  final bool bottomBlur;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: backgroundColor,
    resizeToAvoidBottomInset: resizeToAvoidBottomInset,
    extendBody: extendBody,
    bottomNavigationBar: bottomNavigationBar == null
        ? null
        : Padding(
            padding: EdgeInsets.only(
              bottom: resizeToAvoidBottomInset == false
                  ? 0
                  : MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: bottomNavigationBar,
          ),
    bottomSheet: bottomSheet,
    floatingActionButton: floatingActionButton,
    floatingActionButtonLocation: floatingActionButtonLocation,
    body: appBar == null
        ? body
        : MimoPageChrome(
            header: appBar!,
            safeTop: false, // mimoBar already owns status-bar padding.
            headerHeight:
                appBar!.preferredSize.height +
                MediaQuery.paddingOf(context).top,
            bottomBlur: bottomBlur,
            child: body,
          ),
  );
}

/// Fades a bounded list's content into its own glass surface at scroll edges.
/// No page-coloured scrim is painted over the panel. The mask stays in the tree
/// when the list reaches either end, preserving its scroll state and gestures.
class MimoScrollEdges extends StatefulWidget {
  const MimoScrollEdges({super.key, required this.child, this.bottom = true});
  final Widget child;
  final bool bottom;

  @override
  State<MimoScrollEdges> createState() => _MimoScrollEdgesState();
}

class _MimoScrollEdgesState extends State<MimoScrollEdges> {
  bool _top = false;
  bool _bottom = false;

  void _metrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return;
    final top = metrics.extentBefore > .5;
    final bottom = metrics.extentAfter > .5;
    if (_top != top || _bottom != bottom) {
      setState(() {
        _top = top;
        _bottom = bottom;
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _metrics(notification.metrics);
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification.depth == 0) _metrics(notification.metrics);
            return false;
          },
          child: ClipRect(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) {
                final height = bounds.height > 0 ? bounds.height : 1.0;
                final top = _top ? (14 / height).clamp(0.0, .5) : 0.0;
                final bottom = _bottom && widget.bottom
                    ? (12 / height).clamp(0.0, .5)
                    : 0.0;
                return LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0, top, 1 - bottom, 1],
                  colors: [
                    _top ? Colors.transparent : Colors.white,
                    Colors.white,
                    Colors.white,
                    _bottom && widget.bottom
                        ? Colors.transparent
                        : Colors.white,
                  ],
                ).createShader(bounds);
              },
              child: widget.child,
            ),
          ),
        ),
      );
}

enum _ChromeSlot { body, header }

class _ChromeLayout extends MultiChildLayoutDelegate {
  _ChromeLayout({this.headerHeight});
  final double? headerHeight;

  @override
  void performLayout(Size size) {
    final header = layoutChild(
      _ChromeSlot.header,
      BoxConstraints.tightFor(width: size.width),
    );
    positionChild(_ChromeSlot.header, Offset.zero);
    layoutChild(
      _ChromeSlot.body,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        minHeight: (headerHeight ?? header.height).clamp(0.0, size.height),
        maxHeight: size.height,
      ),
    );
    positionChild(_ChromeSlot.body, Offset.zero);
  }

  @override
  bool shouldRelayout(_ChromeLayout oldDelegate) =>
      headerHeight != oldDelegate.headerHeight;
}
