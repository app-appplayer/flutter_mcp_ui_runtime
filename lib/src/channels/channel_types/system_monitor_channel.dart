/// System monitor channel: lifecycle and event shape.
///
/// The readings are the host's (`DeviceFactsPort.monitor`).
library system_monitor_channel;

import 'host_stream_channel.dart';

/// Channel that reports system metrics at an interval
class SystemMonitorChannel extends HostStreamChannel<Map<String, Object?>> {
  SystemMonitorChannel({
    required super.open,
    List<String>? metrics,
    this.interval = 5000,
  }) : metrics = metrics ?? defaultMetrics;

  /// What is measured where the channel names nothing.
  static const List<String> defaultMetrics = ['memory'];

  /// Metrics to monitor (cpu, memory, platform)
  final List<String> metrics;

  /// Monitoring interval in milliseconds
  final int interval;

  @override
  SystemMetrics eventOf(Map<String, Object?> event) =>
      SystemMetrics(data: Map<String, dynamic>.from(event));
}

/// System metrics data
class SystemMetrics {
  final Map<String, dynamic> data;

  SystemMetrics({required this.data});

  Map<String, dynamic> toJson() => data;

  @override
  String toString() => 'SystemMetrics($data)';
}
