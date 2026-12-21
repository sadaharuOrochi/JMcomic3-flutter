import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'fk_list_cache.dart';
import 'fk_list_identity.dart';

/// Debug entry for one list: shows the page the list is currently showing and
/// paints a ring around it that reflects the preload engine.
///
/// * preload running: the ring rotates;
/// * last request failed: the ring is red, otherwise blue;
/// * nothing requested yet: the ring is the neutral outline colour.
class FkListDebugButton extends StatefulWidget {
  const FkListDebugButton({
    super.key,
    required this.identity,
    required this.currentPage,
    required this.pager,
    required this.onPressed,
    this.dense = false,
  });

  final FkListIdentity identity;

  /// Current list page, read on every repaint.
  final int Function() currentPage;

  /// Pager notification source, merged with the cache revision for repaints.
  final Listenable pager;

  final VoidCallback onPressed;

  /// Smaller variant for the compact category bar.
  final bool dense;

  @override
  State<FkListDebugButton> createState() => _FkListDebugButtonState();
}

class _FkListDebugButtonState extends State<FkListDebugButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  late Listenable _repaint;

  @override
  void initState() {
    super.initState();
    _attach();
    _syncSpin(_isRunning());
  }

  @override
  void didUpdateWidget(covariant FkListDebugButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pager, widget.pager)) {
      _detach();
      _attach();
    }
    if (oldWidget.identity.key != widget.identity.key) {
      _syncSpin(_isRunning());
    }
  }

  @override
  void dispose() {
    _detach();
    _spin.dispose();
    super.dispose();
  }

  void _attach() {
    _repaint = Listenable.merge([FkListCache.instance.revision, widget.pager])
      ..addListener(_onRepaint);
  }

  void _detach() {
    _repaint.removeListener(_onRepaint);
  }

  bool _isRunning() =>
      FkListCache.instance.preloadState(widget.identity)?.running ?? false;

  void _onRepaint() {
    if (!mounted) {
      return;
    }
    _syncSpin(_isRunning());
    setState(() {});
  }

  void _syncSpin(bool running) {
    if (running) {
      if (!_spin.isAnimating) {
        _spin.repeat();
      }
    } else if (_spin.isAnimating) {
      _spin.stop();
      _spin.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preload = FkListCache.instance.preloadState(widget.identity);
    final running = preload?.running ?? false;

    final lastOk = preload?.lastRequestOk;
    final color = switch (lastOk) {
      false => const Color(0xFFD32F2F),
      true => const Color(0xFF1976D2),
      null => theme.colorScheme.outline,
    };

    final size = widget.dense ? 28.0 : 30.0;
    final page = widget.currentPage();
    return Tooltip(
      message: '列表缓存 · 第$page页',
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: SizedBox(
            width: size,
            height: size,
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onPressed,
                child: AnimatedBuilder(
                  animation: _spin,
                  builder: (context, _) => CustomPaint(
                    painter: _FkDebugRingPainter(
                      color: color,
                      spin: running ? _spin.value : null,
                    ),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$page',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: widget.dense ? 9 : 10,
                              fontWeight: FontWeight.w600,
                              height: 1,
                              color: color,
                            ),
                          ),
                        ),
                      ),
                    ),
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

class _FkDebugRingPainter extends CustomPainter {
  const _FkDebugRingPainter({required this.color, required this.spin});

  final Color color;

  /// Rotation progress 0..1 while the preload runs, null when idle.
  final double? spin;

  @override
  void paint(Canvas canvas, Size size) {
    final ring = (Offset.zero & size).deflate(2);
    canvas.drawOval(
      ring,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = color.withValues(alpha: .28),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..color = color;
    final progress = spin;
    if (progress == null) {
      canvas.drawOval(ring, paint);
    } else {
      canvas.drawArc(
        ring,
        progress * 2 * math.pi,
        math.pi * 1.15,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FkDebugRingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.spin != spin;
}
