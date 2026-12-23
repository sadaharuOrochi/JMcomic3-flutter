import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

/// Android power state that decides whether a backgrounded app may use the
/// network at all.
///
/// While Battery Saver is on, the system denies network access to background
/// apps that are not on the power-save allowlist, so requests fail before they
/// are even sent. [requestIgnoreBatteryOptimizations] adds the app to that same
/// allowlist (the "no restrictions" entry in the system battery settings), and
/// that state survives reboots until the app is uninstalled or the list is
/// reset.
class FkBatteryStatus {
  const FkBatteryStatus({
    required this.powerSaveMode,
    required this.ignoringOptimizations,
    required this.supported,
  });

  final bool powerSaveMode;
  final bool ignoringOptimizations;
  final bool supported;

  /// Battery saver is on and the app is not exempt: the system blocks network
  /// requests coming from the background.
  bool get blocksBackgroundNetwork =>
      supported && powerSaveMode && !ignoringOptimizations;

  static const unknown = FkBatteryStatus(
    powerSaveMode: false,
    ignoringOptimizations: true,
    supported: false,
  );
}

final ValueNotifier<FkBatteryStatus> fkBatteryStatus =
    ValueNotifier<FkBatteryStatus>(FkBatteryStatus.unknown);

/// Reads the platform power state and publishes it to [fkBatteryStatus].
Future<FkBatteryStatus> refreshFkBatteryStatus() async {
  FkBatteryStatus next;
  try {
    final raw = await methods.androidPowerStatus();
    next = FkBatteryStatus(
      powerSaveMode: raw['powerSaveMode'] == true,
      ignoringOptimizations: raw['ignoringBatteryOptimizations'] == true,
      supported: true,
    );
  } catch (error) {
    debugPrient('battery status unavailable: $error');
    next = FkBatteryStatus.unknown;
  }
  final current = fkBatteryStatus.value;
  if (current.powerSaveMode != next.powerSaveMode ||
      current.ignoringOptimizations != next.ignoringOptimizations ||
      current.supported != next.supported) {
    fkBatteryStatus.value = next;
  }
  return next;
}

/// Opens the system prompt that exempts the app from battery optimizations.
Future<void> requestIgnoreBatteryOptimizations() async {
  await methods.androidRequestIgnoreBatteryOptimizations();
}
