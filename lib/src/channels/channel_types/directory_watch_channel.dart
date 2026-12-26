/// Directory watch channel: lifecycle and event shape.
///
/// The watching itself is the host's (`FilePort.watch`).
library directory_watch_channel;

import '../../host/host_parts.dart';
import 'host_stream_channel.dart';

/// Channel that reports changes inside a directory
class DirectoryWatchChannel extends HostStreamChannel<FileChange> {
  DirectoryWatchChannel({
    required this.path,
    required super.open,
    this.recursive = false,
  });

  final String path;
  final bool recursive;

  @override
  DirectoryWatchEvent eventOf(FileChange event) => DirectoryWatchEvent(
        type: DirectoryWatchEventType.of(event.type),
        path: event.path,
        timestamp: DateTime.now(),
      );
}

/// Event emitted when a directory changes
class DirectoryWatchEvent {
  final DirectoryWatchEventType type;
  final String path;
  final DateTime timestamp;

  DirectoryWatchEvent({
    required this.type,
    required this.path,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'path': path,
        'timestamp': timestamp.toIso8601String(),
      };

  @override
  String toString() => 'DirectoryWatchEvent($type, $path)';
}

/// Types of directory watch events
enum DirectoryWatchEventType {
  created,
  modified,
  renamed,
  deleted;

  /// The event type for a host's change word.
  static DirectoryWatchEventType of(String change) => switch (change) {
        'create' => created,
        'move' => renamed,
        'delete' => deleted,
        _ => modified,
      };
}
