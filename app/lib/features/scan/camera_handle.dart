import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Seam between the scan screen and the camera plugin (P3a close-out, B4).
///
/// Two verified facts about mobile_scanner 7.5.1 drive this design:
///
/// * `_MobileScannerState` only registers its `WidgetsBindingObserver` when
///   it OWNS the controller (`if (widget.controller == null)` in
///   `mobile_scanner.dart`) — an app-owned controller is never stopped by
///   the plugin when the app is backgrounded (B2);
/// * a pushed route leaves this screen mounted (`maintainState`), so the
///   plugin keeps previewing and detecting behind it unless the app stops
///   it (B1).
///
/// Encoding the screen's camera use as a [CameraHandle] — instead of a raw
/// [MobileScannerController] — pins both behaviours in widget tests against
/// a fake: navigation stops the feed, app pause stops it, resume restarts
/// it, and no second resolution starts while a route is on top.
abstract class CameraHandle {
  /// Plugin camera state (torch availability); drives the torch button only.
  ValueListenable<MobileScannerState> get cameraState;

  /// The live preview subtree the scan body stacks its overlays on.
  ///
  /// [onDetect] and [onError] are the screen's callbacks; the real
  /// implementation reports plugin errors on a post-frame callback so the
  /// screen can ignore one that arrives after it is gone (B3).
  Widget buildPreview({
    required void Function(BarcodeCapture capture) onDetect,
    required void Function(MobileScannerException error) onError,
  });

  /// (Re)start the feed. Idempotent; never throws into the caller.
  Future<void> start();

  /// Stop the feed while keeping the handle restartable. Idempotent.
  Future<void> stop();

  /// Toggle the torch when the device exposes one.
  Future<void> toggleTorch();

  /// Release the underlying controller.
  Future<void> dispose();
}

/// The mobile_scanner-backed handle used on device.
class MobileScannerCameraHandle implements CameraHandle {
  MobileScannerCameraHandle()
    : _controller = MobileScannerController(
        autoStart: true,
        // Plugin-side echo suppression beside a steady frame; the
        // controller's own dedupe window stays the normatively pinned one.
        detectionTimeoutMs: 2000,
      );

  final MobileScannerController _controller;

  @override
  ValueListenable<MobileScannerState> get cameraState => _controller;

  @override
  Widget buildPreview({
    required void Function(BarcodeCapture capture) onDetect,
    required void Function(MobileScannerException error) onError,
  }) {
    return MobileScanner(
      controller: _controller,
      onDetect: onDetect,
      errorBuilder: (context, error) {
        // Reported once; the screen then swaps to the keyboard entry. The
        // deferral is deliberate — the error arrives DURING build — and the
        // callback lands in the screen's mounted-guarded handler (B3).
        WidgetsBinding.instance.addPostFrameCallback((_) => onError(error));
        return ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerLowest,
          child: const Center(child: CircularProgressIndicator()),
        );
      },
      placeholderBuilder: (context) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Starting camera…'),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Future<void> start() => _quietly(_controller.start);

  @override
  Future<void> stop() => _quietly(_controller.stop);

  @override
  Future<void> toggleTorch() => _quietly(_controller.toggleTorch);

  @override
  Future<void> dispose() => _quietly(_controller.dispose);

  /// Starting/stopping/toggling races a camera mid-restart or a disposal.
  /// None of those states has anything the UI could act on — the plugin
  /// reports real problems through the error stream instead — so the
  /// exceptions are swallowed at the seam that knows they are expected.
  static Future<void> _quietly(Future<void> Function() operation) async {
    try {
      await operation();
    } on Object {
      // Deliberately ignored; see the doc comment.
    }
  }
}
