import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'camera_handle.dart';
import 'scan_provider.dart';

/// Payload handed to the barcode-miss prefill screen (D2).
class ScanMissPayload {
  const ScanMissPayload(this.code, {this.typedName, this.pick = false});

  final String code;
  final String? typedName;

  /// True when the scan was started FROM the composer (P6b pick mode): the
  /// miss screen's final rung pops a ComposerMissCustom back there instead
  /// of logging through the legacy prefill path.
  final bool pick;
}

/// The scan journey entry: camera on Android, keyboard-only on web (D1/N5 —
/// no camera in the browser target), and keyboard ALWAYS available
/// (permission denial routes there automatically).
///
/// All ladder decisions live in [ScanController]; this screen renders the
/// phase and performs the two navigations (`hit` → review, `miss` → prefill).
/// That is the invariant "every path ends in a logged meal": no phase here
/// dead-ends — denied explains and hands over the keyboard, error offers
/// retry while staying in the scanner.
///
/// The screen OWNS the camera through a [CameraHandle] and with it owns the
/// two lifecycle duties the plugin does NOT provide for app-owned
/// controllers (verified against mobile_scanner 7.5.1):
///
/// * pushing review/prefill keeps this screen mounted, so the feed is
///   stopped BEFORE the push and restarted after the pop (B1);
/// * backgrounding never stops an app-owned controller by itself, so the
///   screen observes `AppLifecycleState` and stops/restarts the feed
///   (B2, the same shape as the plugin's own example app).
class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({
    super.key,
    this.startWithKeyboard = false,
    this.cameraHandleFactory,
    this.pick = false,
  });

  /// P6b composer re-route: in pick mode a barcode HIT pops with the [Food]
  /// (the composer adds it as a primed line) instead of opening the review
  /// card; the miss ladder stays intact.
  final bool pick;

  /// Web and the "enter code" shortcut enter the form directly; tests use it
  /// to keep the camera plugin out of the widget tree.
  final bool startWithKeyboard;

  /// Testability seam (P3a B4): tests inject a fake handle and assert the
  /// stop/start/gating contract off-device. Null keeps the device default.
  final CameraHandle Function()? cameraHandleFactory;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen>
    with WidgetsBindingObserver {
  CameraHandle? _camera;
  bool _cameraReported = false;

  /// B1: one pushed route at a time — while a review/prefill is on top, no
  /// second navigation may stack behind it.
  bool _navigating = false;

  /// B2: the feed is stopped because the app went to the background; resume
  /// re-arms it once nothing else holds it stopped.
  bool _cameraPausedByLifecycle = false;

  /// Whether the camera body (not the keyboard form) is in the tree.
  bool _cameraBodyVisible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (kIsWeb || widget.startWithKeyboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(scanControllerProvider.notifier).openKeyboard();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final camera = _camera;
    if (camera != null) unawaited(camera.dispose());
    super.dispose();
  }

  CameraHandle _ensureCamera() => _camera ??=
      (widget.cameraHandleFactory ?? MobileScannerCameraHandle.new)();

  void _onDetect(BarcodeCapture capture) {
    // B1 gating: a detection that arrives while a route is on top — the
    // pushed review, or any screen above this one — is dropped. The feed is
    // already stopped for the push, but a capture can still be in flight,
    // and feeding it to the controller would push ANOTHER review while the
    // user fills the first one.
    if (_navigating || ModalRoute.of(context)?.isCurrent != true) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw != null && raw.isNotEmpty) {
        unawaited(ref.read(scanControllerProvider.notifier).scan(raw));
        return;
      }
    }
  }

  /// mobile_scanner reports failures through the error builder; permission
  /// denial must route to the keyboard, never dead-end the journey.
  void _onCameraError(MobileScannerException error) {
    // B3: the plugin reports on a post-frame callback, which can land after
    // the screen is gone — touching `ref` from there throws.
    if (!mounted || _cameraReported) return;
    _cameraReported = true;
    final notifier = ref.read(scanControllerProvider.notifier);
    if (error.errorCode == MobileScannerErrorCode.permissionDenied) {
      notifier.permissionDenied();
    } else {
      notifier.cameraUnavailable(
        'The camera could not be started (${error.errorCode.name}). '
        'Type the digits under the bars instead — it works exactly the same.',
      );
    }
  }

  Future<void> _navigate(String route, Object? extra) async {
    if (_navigating) return; // B1: no stacked reviews/prefills
    _navigating = true;
    // Stop BEFORE the push: the screen stays mounted behind the new route,
    // so only an explicit stop takes the camera (and its privacy indicator)
    // away from the still-running preview.
    await _camera?.stop();
    if (!mounted) return;
    final popped = await context.push<Object?>(route, extra: extra);
    if (!mounted) return;
    if (widget.pick && popped != null) {
      // PICK mode has no scanner to re-arm: whatever the child screen ended
      // with (the ComposerMissCustom sentinel today; any payload later) is
      // forwarded to the composer exactly, and this screen exits. (B2: the
      // old code DISCARDED the result and re-armed, dead-ending the ladder.)
      await _camera?.stop();
      if (!mounted) return;
      Navigator.of(context).pop(popped);
      return;
    }
    // Returning from review/prefill re-arms the scanner.
    _navigating = false;
    _cameraReported = false;
    ref.read(scanControllerProvider.notifier).resumeScanning();
    if (_cameraBodyVisible) {
      // A pop can only happen in the foreground, so a stale lifecycle pause
      // is cleared here; the keyboard path has no feed to restart.
      _cameraPausedByLifecycle = false;
      await _camera?.start();
    }
  }

  /// B2: the plugin ignores lifecycle for app-owned controllers, so the
  /// screen stops the feed on background and re-arms it on resume — guarded
  /// so a resume never fights a route on top or a resolution in flight.
  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (kIsWeb) return;
    switch (lifecycle) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
        final camera = _camera;
        if (camera == null) return;
        _cameraPausedByLifecycle = true;
        unawaited(camera.stop());
      case AppLifecycleState.resumed:
        _resumeCameraIfIdle();
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        break;
    }
  }

  /// Restart the feed after a lifecycle pause only when nothing else keeps
  /// it stopped: no route on top, camera body in the tree, and no
  /// resolution in flight or landed (`hit`/`miss` push a route, and
  /// `decoding` may land on either at any moment).
  void _resumeCameraIfIdle() {
    final camera = _camera;
    if (camera == null || !_cameraPausedByLifecycle) return;
    if (!mounted || _navigating || !_cameraBodyVisible) return;
    final phase = ref.read(scanControllerProvider).phase;
    if (phase == ScanPhase.decoding ||
        phase == ScanPhase.hit ||
        phase == ScanPhase.miss) {
      return;
    }
    _cameraPausedByLifecycle = false;
    unawaited(camera.start());
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(scanControllerProvider);

    // Navigation on terminal ladder states — fired on the transition only.
    ref.listen<ScanState>(scanControllerProvider, (_, next) {
      switch (next.phase) {
        case ScanPhase.hit:
          final food = next.food;
          if (food != null) {
            if (widget.pick) {
              _navigating = true;
              Navigator.of(context).pop(food);
            } else {
              _navigate('/scan/review', food);
            }
          }
        case ScanPhase.miss:
          _navigate(
            '/scan/manual',
            ScanMissPayload(
              next.code ?? '',
              typedName: next.typedName,
              pick: widget.pick,
            ),
          );
        case ScanPhase.error:
        case ScanPhase.invalid:
          // A lookup that failed while the feed was stopped for the
          // lifecycle (B2) lands back on the scanner UI: bring the live
          // preview back instead of leaving a frozen frame under the
          // retry banner.
          _resumeCameraIfIdle();
        case ScanPhase.idle:
        case ScanPhase.denied:
        case ScanPhase.keyboard:
        case ScanPhase.decoding:
          break;
      }
    });

    final showKeyboard =
        kIsWeb ||
        state.fromKeyboard ||
        state.phase == ScanPhase.keyboard ||
        state.phase == ScanPhase.denied;
    // Feeds the B2 resume guard: only restart after a background pause
    // when the camera body is actually the visible path.
    _cameraBodyVisible = !showKeyboard;

    return Scaffold(
      key: TestKeys.scanScreen,
      appBar: AppBar(title: const Text('Scan barcode')),
      body: showKeyboard
          ? _KeyboardEntry(
              canUseCamera: !kIsWeb,
              onUseCamera: () {
                // Re-arm the error report: a fresh camera attempt must be
                // able to fall back again (no permanent spinner dead end).
                _cameraReported = false;
                ref.read(scanControllerProvider.notifier).closeKeyboard();
              },
            )
          : _CameraBody(
              state: state,
              handle: _ensureCamera(),
              onDetect: _onDetect,
              onCameraError: _onCameraError,
              onOpenKeyboard: () =>
                  ref.read(scanControllerProvider.notifier).openKeyboard(),
              onRetry: () =>
                  unawaited(ref.read(scanControllerProvider.notifier).retry()),
            ),
    );
  }
}

class _CameraBody extends StatelessWidget {
  const _CameraBody({
    required this.state,
    required this.handle,
    required this.onDetect,
    required this.onCameraError,
    required this.onOpenKeyboard,
    required this.onRetry,
  });

  final ScanState state;
  final CameraHandle handle;
  final void Function(BarcodeCapture) onDetect;
  final void Function(MobileScannerException) onCameraError;
  final VoidCallback onOpenKeyboard;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        handle.buildPreview(onDetect: onDetect, onError: onCameraError),
        // Framing guide: a quiet rounded window, no busywork overlays.
        IgnorePointer(
          child: Center(
            child: Container(
              width: 260,
              height: 160,
              decoration: BoxDecoration(
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.85),
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(AppColors.radius),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Column(
            children: [
              const Spacer(),
              // Torch only when the device exposes one.
              ValueListenableBuilder<MobileScannerState>(
                valueListenable: handle.cameraState,
                builder: (context, camera, _) {
                  if (camera.torchState == TorchState.unavailable) {
                    return const SizedBox.shrink();
                  }
                  final on = camera.torchState == TorchState.on;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Center(
                      child: IconButton.filledTonal(
                        key: TestKeys.scanTorch,
                        tooltip: on ? 'Turn light off' : 'Turn light on',
                        onPressed: () => unawaited(handle.toggleTorch()),
                        icon: Icon(on ? Icons.flash_on : Icons.flash_off),
                      ),
                    ),
                  );
                },
              ),
              if (state.phase == ScanPhase.decoding)
                _ScanBanner(
                  key: TestKeys.scanDecoding,
                  icon: Icons.hourglass_top,
                  text: 'Looking up ${state.code}…',
                ),
              if (state.phase == ScanPhase.error)
                _ScanBanner(
                  key: TestKeys.scanError,
                  icon: Icons.cloud_off,
                  text: state.error ?? 'The lookup failed.',
                  action: TextButton(
                    key: TestKeys.scanRetry,
                    onPressed: onRetry,
                    child: const Text('Retry'),
                  ),
                ),
              if (state.phase == ScanPhase.invalid)
                _ScanBanner(
                  key: TestKeys.scanInvalid,
                  icon: Icons.qr_code_scanner,
                  text: state.error ?? 'That is not a product code.',
                ),
              // The always-available equal path (Android keyboard entry is a
              // first-class route, not an error fallback).
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Center(
                  child: OutlinedButton.icon(
                    key: TestKeys.scanOpenKeyboard,
                    onPressed: onOpenKeyboard,
                    icon: const Icon(Icons.keyboard),
                    label: const Text('Enter code'),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: scheme.surface.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ScanBanner extends StatelessWidget {
  const _ScanBanner({
    super.key,
    required this.icon,
    required this.text,
    this.action,
  });

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Card(
        color: scheme.surface.withValues(alpha: 0.95),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            children: [
              Icon(icon, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: AppText.ui(size: 13))),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}

/// Barcode-by-keyboard: the web entry point and the Android equal path. The
/// optional name field seeds the miss→prefill screen; a camera-detected code
/// never fills it — the product is unknown precisely because it missed.
class _KeyboardEntry extends ConsumerStatefulWidget {
  const _KeyboardEntry({required this.canUseCamera, required this.onUseCamera});

  final bool canUseCamera;
  final VoidCallback onUseCamera;

  @override
  ConsumerState<_KeyboardEntry> createState() => _KeyboardEntryState();
}

class _KeyboardEntryState extends ConsumerState<_KeyboardEntry> {
  final _code = TextEditingController();
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    final state = ref.read(scanControllerProvider);
    _code.text = state.code ?? '';
    _name.text = state.typedName ?? '';
  }

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    unawaited(
      ref
          .read(scanControllerProvider.notifier)
          .scan(
            _code.text,
            typedName: name.isEmpty ? null : name,
            fromKeyboard: true,
          ),
    );
  }

  /// Settings shortcut (Android): the `package:` URI routes to the app
  /// details screen via a standard ACTION_VIEW intent; when no handler
  /// answers, spell out the manual path instead of failing silently.
  Future<void> _openAppSettings() async {
    // Keep in sync with android/app/build.gradle.kts applicationId.
    final uri = Uri.parse('package:com.dietapp.dietapp_mobile');
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (opened) return;
    } on Object {
      // fall through to the instructions toast
    }
    if (mounted) {
      showAppSnackBar(
        context,
        'Enable the camera in system settings: '
        'Apps → Diet Tracker → Permissions → Camera',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(scanControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final decoding = state.phase == ScanPhase.decoding;
    final denied = state.phase == ScanPhase.denied;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        if (denied)
          AppCard(
            key: TestKeys.scanDenied,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.no_photography_outlined,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Camera not available',
                        style: AppText.ui(size: 14, weight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  state.error ??
                      'The camera cannot be used — the code works without it.',
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: TestKeys.scanSettings,
                    onPressed: _openAppSettings,
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: const Text('Camera settings'),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Text(
          'Product code',
          style: AppText.ui(size: 13, weight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        TextField(
          key: TestKeys.scanCodeField,
          controller: _code,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          maxLength: 14,
          decoration: const InputDecoration(
            hintText: 'e.g. 5901234500001',
            counterText: '',
            prefixIcon: Icon(Icons.qr_code),
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 12),
        Text(
          'Product name (optional)',
          style: AppText.ui(size: 13, weight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        TextField(
          key: TestKeys.scanNameField,
          controller: _name,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Seeds the manual entry if the code is unknown',
          ),
          onSubmitted: (_) => _submit(),
        ),
        if (state.phase == ScanPhase.invalid ||
            state.phase == ScanPhase.error) ...[
          const SizedBox(height: 12),
          Text(
            state.error ?? 'Something went wrong.',
            key: state.phase == ScanPhase.invalid
                ? TestKeys.scanInvalid
                : TestKeys.scanError,
            style: AppText.ui(size: 13, color: scheme.error),
          ),
        ],
        const SizedBox(height: 20),
        FilledButton.icon(
          key: TestKeys.scanSubmit,
          onPressed: decoding ? null : _submit,
          icon: decoding
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.search),
          label: Text(decoding ? 'Looking up…' : 'Find product'),
        ),
        if (widget.canUseCamera) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: widget.onUseCamera,
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('Use the camera instead'),
          ),
        ],
      ],
    );
  }
}
