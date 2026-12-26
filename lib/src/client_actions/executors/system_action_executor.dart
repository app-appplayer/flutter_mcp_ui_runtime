/// System actions: device facts, the clipboard and notifications.
///
/// Each is performed by a host part ([DeviceFactsPort], [ClipboardPort],
/// [NotificationPort]); this file holds parameters and result shapes.
library system_action_executor;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionChecker;

import '../../actions/action_result.dart';
import '../../capabilities/runtime_capabilities.dart';
import '../../host/host_parts.dart';
import '../../renderer/render_context.dart';
import '../host_action.dart';

/// Executes system-related client actions
class SystemActionExecutor {
  /// The items an action asks for; null for all the host hands out.
  static List<String>? itemsOf(Map<String, dynamic> action) {
    final properties = action['properties'] ?? action['items'];
    if (properties is! List || properties.isEmpty) return null;
    return properties.map((item) => item.toString()).toList();
  }

  /// Get system information
  Future<ActionResult> getSystemInfo(
    Map<String, dynamic> action,
    DeviceFactsPort? facts,
    HostAction host,
  ) =>
      host.through(facts, 'Failed to get system info', (facts, request) async {
        final items = itemsOf(action);
        final info = await facts.info(request, items);
        if (items == null) return ActionResult.success(data: info);
        return ActionResult.success(data: {
          for (final item in items)
            if (info.containsKey(item)) item: info[item],
        });
      });

  /// Read from clipboard
  Future<ActionResult> clipboardRead(
    Map<String, dynamic> action,
    ClipboardPort? clipboard,
    HostAction host,
  ) =>
      host.through(clipboard, 'Failed to read clipboard', (clipboard, request) async {
        final format = action['format'] as String? ?? 'text';
        if (format == 'image') {
          // `hasContent: false` would read as "the clipboard is empty", which
          // is a different fact from "an image cannot be read".
          return ActionResult.error(
            'client.clipboard cannot read images',
            errorCode: HostErrorCodes.unsupported,
            errorDetails: <String, dynamic>{'format': 'image'},
          );
        }
        final text = await clipboard.read(request);
        return ActionResult.success(data: {
          'text': text,
          'hasContent': text != null,
          'format': format == 'html' ? 'html' : 'text',
          if (format == 'html')
            'note': 'HTML clipboard read returns the text flavour',
        });
      });

  /// Write to clipboard
  Future<ActionResult> clipboardWrite(
    Map<String, dynamic> action,
    ClipboardPort? clipboard,
    HostAction host,
  ) =>
      host.through(clipboard, 'Failed to write to clipboard', (clipboard, request) async {
        final format = action['format'] as String? ?? 'text';
        if (format == 'image') {
          return ActionResult.error(
            'client.clipboard cannot write images',
            errorCode: HostErrorCodes.unsupported,
            errorDetails: <String, dynamic>{'format': 'image'},
          );
        }
        // `content`; `text` and `value` are other spellings of it.
        final given = action['content'] ?? action['text'] ?? action['value'];
        if (given == null) {
          return host.invalid('Content parameter is required');
        }
        final content = PermissionChecker.textOfContent(given);
        if (content == null) {
          return ActionResult.error('Content has no JSON form',
              errorCode: 'INVALID_CONTENT');
        }
        await clipboard.write(request, content);
        return ActionResult.success(data: {
          'success': true,
          'text': content,
          'format': format == 'html' ? 'html' : 'text',
          if (format == 'html')
            'note': 'HTML clipboard write stores the text flavour only',
        });
      });

  /// Post a notification outside the app through the host's
  /// [NotificationPort] (spec §4.12.9).
  /// Accepts both spec naming ('body') and the CA-05 alias ('message'), plus
  /// an optional 'icon' and 'severity'.
  Future<ActionResult> showNotification(
    Map<String, dynamic> action,
    RenderContext context,
    HostAction host,
  ) async {
    // A notification with no `title` takes the host's word for one (spec
    // 12 §12.11), or none.
    final title = action['title']?.toString() ??
        context.word('notification.info');
    final body =
        action['body']?.toString() ?? action['message']?.toString() ?? '';
    final icon = action['icon']?.toString();
    final severity = action['severity']?.toString();
    final details = <String, dynamic>{
      'title': title,
      'body': body,
      if (icon != null) 'icon': icon,
      if (severity != null) 'severity': severity,
      'shown': false,
    };

    // With no part the action fails: success would claim a notification
    // nobody posted, and a document that reads it as "the user was told"
    // does not fall back to its in-app `notification`.
    final result = await host.through(
        context.capabilities.notification, 'Failed to post notification',
        (port, request) async {
      NotificationFailure? failure;
      try {
        failure = await port.post(NotificationRequest(
          title: title,
          body: body,
          icon: icon,
          severity: severity,
          host: request,
        ));
      } on HostError {
        rethrow;
      } catch (e) {
        // Nothing is known to have been posted, so nothing is claimed.
        failure = NotificationFailure.failed;
        details['reason'] = e.toString();
      }
      if (failure == null) {
        return ActionResult.success(data: <String, dynamic>{'shown': true});
      }
      return ActionResult.error(
        switch (failure) {
          NotificationFailure.permissionDenied =>
            'the operating system refused notification permission',
          NotificationFailure.disabled =>
            "this app's notifications are turned off",
          NotificationFailure.failed =>
            'the host could not post the notification',
        },
        errorCode: failure.code,
      );
    });
    if (result.success) return result;
    return ActionResult.error(
      context.capabilities.notification == null
          ? 'client.notification is not available: the host provides no part '
              'for it, so nothing was posted. Use the in-app `notification` '
              'instead.'
          : result.error ?? 'the host could not post the notification',
      errorCode: result.errorCode,
      errorDetails: {...details, ...?result.errorDetails},
    );
  }
}
