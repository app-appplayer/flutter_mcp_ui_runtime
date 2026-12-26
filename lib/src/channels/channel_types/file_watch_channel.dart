/// File watch channel: lifecycle and event shape.
///
/// The watching itself is the host's (`FilePort.watch`).
library file_watch_channel;

import '../../host/host_parts.dart';
import 'host_stream_channel.dart';

/// Channel that reports changes to a single file
class FileWatchChannel extends HostStreamChannel<FileChange> {
  FileWatchChannel({required this.path, required super.open});

  final String path;

  @override
  FileWatchEvent eventOf(FileChange event) => FileWatchEvent(
        type: FileWatchEventType.of(event.type),
        path: event.path,
        timestamp: DateTime.now(),
      );
}

/// Event emitted when a file changes
class FileWatchEvent {
  final FileWatchEventType type;
  final String path;
  final DateTime timestamp;

  FileWatchEvent({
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
  String toString() => 'FileWatchEvent($type, $path)';
}

/// Types of file watch events
enum FileWatchEventType {
  created,
  modified,
  renamed,
  deleted;

  /// The event type for a host's change word.
  static FileWatchEventType of(String change) => switch (change) {
        'create' => created,
        'move' => renamed,
        'delete' => deleted,
        _ => modified,
      };
}
