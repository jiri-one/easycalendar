import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/app_localizations.dart';
import '../platform/desktop_window.dart';
import 'presentation.dart';

const headerControlExtent = 36.0;

class DesktopWindowFrame extends StatefulWidget {
  const DesktopWindowFrame({
    super.key,
    required this.window,
    required this.child,
  });

  final DesktopWindow window;
  final Widget child;

  @override
  State<DesktopWindowFrame> createState() => _DesktopWindowFrameState();
}

class _DesktopWindowFrameState extends State<DesktopWindowFrame>
    with WindowListener {
  bool _maximized = false;
  bool _fullScreen = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    final (maximized, fullScreen) = await (
      windowManager.isMaximized(),
      windowManager.isFullScreen(),
    ).wait;
    if (!mounted) return;
    setState(() {
      _maximized = maximized;
      _fullScreen = fullScreen;
    });
  }

  @override
  void onWindowClose() => unawaited(widget.window.finishClosing());
  @override
  void onWindowMaximize() => unawaited(_refresh());
  @override
  void onWindowUnmaximize() => unawaited(_refresh());
  @override
  void onWindowEnterFullScreen() => unawaited(_refresh());
  @override
  void onWindowLeaveFullScreen() => unawaited(_refresh());

  @override
  Widget build(BuildContext context) => _WindowState(
    window: widget.window,
    maximized: _maximized,
    child: DragToResizeArea(
      resizeEdgeSize: 4,
      enableResizeEdges: _maximized || _fullScreen ? const [] : null,
      child: widget.child,
    ),
  );
}

class _WindowState extends InheritedWidget {
  const _WindowState({
    required this.window,
    required this.maximized,
    required super.child,
  });

  final DesktopWindow window;
  final bool maximized;

  @override
  bool updateShouldNotify(_WindowState oldWidget) =>
      maximized != oldWidget.maximized;
}

DesktopWindow? desktopWindowOf(BuildContext context) =>
    context.getInheritedWidgetOfExactType<_WindowState>()?.window;

Future<T> trackWindowWork<T>(BuildContext context, Future<T> work) =>
    desktopWindowOf(context)?.trackWrite(work) ?? work;

bool hasWindowHeader(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_WindowState>() != null;

Widget windowDragArea(BuildContext context, Widget child) =>
    hasWindowHeader(context) ? DragToMoveArea(child: child) : child;

class WindowControls extends StatelessWidget {
  const WindowControls({super.key, this.buttonWidth});

  final double? buttonWidth;

  @override
  Widget build(BuildContext context) {
    final window = context.dependOnInheritedWidgetOfExactType<_WindowState>();
    if (window == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final height = scaledExtent(context, headerControlExtent);
    final size = Size(buttonWidth ?? height, height);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _button(Icons.remove, l.minimizeWindow, windowManager.minimize, size),
        _button(
          window.maximized ? Icons.filter_none : Icons.crop_square,
          window.maximized ? l.restoreWindow : l.maximizeWindow,
          window.maximized ? windowManager.unmaximize : windowManager.maximize,
          size,
        ),
        _button(
          Icons.close,
          withKeys(l.closeWindow, 'Ctrl+Q'),
          windowManager.close,
          size,
        ),
      ],
    );
  }

  Widget _button(IconData icon, String label, VoidCallback action, Size size) =>
      calendarTooltip(
        label,
        control: true,
        child: IconButton(
          onPressed: action,
          style:
              IconButton.styleFrom(
                foregroundColor: ink,
                padding: EdgeInsets.zero,
                fixedSize: size,
                minimumSize: size,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ).copyWith(
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
                side: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.hovered)
                      ? const BorderSide(color: ink)
                      : BorderSide.none,
                ),
              ),
          icon: Icon(icon, size: 18),
        ),
      );
}

AppBar? windowHeader(BuildContext context, {Widget? leading, Widget? title}) {
  if (!hasWindowHeader(context)) return null;
  final height = scaledExtent(context, headerControlExtent);
  return AppBar(
    automaticallyImplyLeading: false,
    leading: leading,
    leadingWidth: height,
    title: title == null ? null : windowDragArea(context, title),
    toolbarHeight: height + 16,
    flexibleSpace: windowDragArea(context, const SizedBox.expand()),
    actions: const [WindowControls(), SizedBox(width: 12)],
  );
}
