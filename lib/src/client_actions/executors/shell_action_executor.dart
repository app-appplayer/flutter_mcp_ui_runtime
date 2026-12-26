/// `client.exec`: parameters, command splitting and the result shape.
///
/// Running the command is the host's ([ProcessPort]).
library shell_action_executor;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule;

import '../../actions/action_result.dart';
import '../../host/host_parts.dart';
import '../host_action.dart';
import '../param_reader.dart';

/// Executes shell command client actions through the host's [ProcessPort].
class ShellActionExecutor {
  /// The executable and arguments an action names: `command` with a separate
  /// `args` list, or one command line split on unquoted spaces. Null when
  /// the action names no command.
  static ({String executable, List<String> arguments})? commandOf(
      Map<String, dynamic> action) {
    final command = action['command'] as String?;
    if (command == null || command.isEmpty) return null;
    final explicit = action['args'];
    if (explicit is List) {
      return (
        executable: command,
        arguments: explicit.map((arg) => arg.toString()).toList(),
      );
    }
    final parts = _split(command);
    if (parts.isEmpty) return null;
    return (executable: parts.first, arguments: parts.sublist(1));
  }

  /// Execute a command. [request] targets the executable and its arguments.
  Future<ActionResult> exec(
    Map<String, dynamic> action,
    ProcessPort? processes,
    HostAction host,
  ) =>
      host.through(processes, 'Failed to execute command', (processes, request) async {
        final command = action['command'] as String?;
        if (command == null || command.isEmpty) {
          return host.invalid('Command parameter is required');
        }
        if (request.target.command == null) {
          return host.invalid('Invalid command format');
        }
        final timeout = ParamReader.timeout(action['timeout'], host.scope);
        final answer = await processes.run(
          request,
          workingDirectory: action['cwd'] as String?,
          environment: _environment(action['environment']),
          timeout: timeout,
        );
        if (answer.timedOut) {
          return ActionResult.error(
              'Command execution timed out: Command timed out after '
              '${timeout?.inMilliseconds}ms',
              errorCode:
                  host.holds(DslRule.failureCodes)
                      ? HostErrorCodes.timeout
                      : null);
        }
        return ActionResult.success(data: {
          'code': answer.exitCode,
          'stdout': answer.stdout,
          'stderr': answer.stderr,
          'command': command,
          'success': answer.exitCode == 0,
        });
      });

  /// Splits a command line on spaces outside quotes.
  static List<String> _split(String command) {
    final parts = <String>[];
    final buffer = StringBuffer();
    var inQuote = false;
    var quoteChar = '';

    for (var i = 0; i < command.length; i++) {
      final char = command[i];
      if ((char == '"' || char == "'") && !inQuote) {
        inQuote = true;
        quoteChar = char;
      } else if (char == quoteChar && inQuote) {
        inQuote = false;
        quoteChar = '';
      } else if (char == ' ' && !inQuote) {
        if (buffer.isNotEmpty) {
          parts.add(buffer.toString());
          buffer.clear();
        }
      } else {
        buffer.write(char);
      }
    }
    if (buffer.isNotEmpty) parts.add(buffer.toString());
    return parts;
  }

  static Map<String, String>? _environment(dynamic env) => env is Map
      ? env.map((key, value) => MapEntry(key.toString(), value.toString()))
      : null;
}
