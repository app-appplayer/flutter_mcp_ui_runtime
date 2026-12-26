/// A host for this package's tests: operations, a consent window, a
/// confirmation window and English words. The runtime package supplies none
/// of these (MCP UI DSL 06 §6.6); a host does, and this one stands in for
/// it wherever a test needs the whole path from a document to a result.
library built_in_host_parts;

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';

import 'built_in_operations.dart';
import 'permission_prompt.dart';

export 'package:flutter_mcp_ui_runtime/src/host/built_in/built_in_policy.dart';
export 'built_in_operations.dart';
export 'permission_prompt.dart';

abstract final class BuiltInHostParts {
  /// File bytes and choosers, file watching, HTTP, sockets, the clipboard,
  /// device facts, commands and storage, added to [base]. A part [base]
  /// already carries is kept.
  static RuntimeCapabilities operations({
    RuntimeCapabilities base = RuntimeCapabilities.none,
  }) =>
      base.copyWith(
        files: base.files ?? const BuiltInFilePort(),
        http: base.http ?? const BuiltInHttpPort(),
        sockets: base.sockets ?? const BuiltInSocketPort(),
        clipboard: base.clipboard ?? const BuiltInClipboardPort(),
        deviceFacts: base.deviceFacts ?? BuiltInDeviceFactsPort(),
        processes: base.processes ?? const BuiltInProcessPort(),
        storage: base.storage ?? BuiltInStoragePort(),
      );

  /// [operations] under [policy] (the standard policy where none is given),
  /// with this host's windows and words. The policy asks through
  /// [consentWindow] unless a test registered a window of its own.
  static RuntimeCapabilities all({
    RuntimeCapabilities base = RuntimeCapabilities.none,
    BuiltInPolicy? policy,
  }) {
    final standard = policy ?? BuiltInPolicy();
    if (!standard.manager.hasPromptHandler) {
      standard.manager.registerPromptHandler(consentWindow);
    }
    const windows = HostWindows();
    final parts = standard.over(operations(base: base));
    return parts.copyWith(
      confirm: parts.confirm ?? windows,
      words: parts.words ?? windows,
    );
  }

  /// A standard policy that asks through [consentWindow].
  static BuiltInPolicy policy({PermissionManager? manager}) {
    final standard = BuiltInPolicy(manager: manager);
    standard.manager.registerPromptHandler(consentWindow);
    return standard;
  }

  /// This host's consent window.
  static Future<PermissionDecision?> consentWindow(
      BuildContext context, String actionType, Map<String, dynamic> params) {
    // A category asked for as a whole carries no target.
    if (params.isEmpty) {
      final permission =
          ClientPermissions.getRequiredPermission(actionType) ?? 'unknown';
      return PermissionPrompt.show(
        context: context,
        permissionType: permission,
        title: 'Permission Required',
        description: 'This application requires "$permission" permission.',
      );
    }
    switch (actionType) {
      case ClientActionTypes.readFile:
      case ClientActionTypes.selectFile:
        return PermissionPrompt.showFileAccess(
          context: context,
          path: params['path'] as String? ?? 'Unknown',
          isWrite: false,
        );
      case ClientActionTypes.writeFile:
        return PermissionPrompt.showFileAccess(
          context: context,
          path: params['path'] as String? ?? 'Unknown',
          isWrite: true,
        );
      case ClientActionTypes.httpRequest:
        return PermissionPrompt.showHttpAccess(
          context: context,
          url: params['url'] as String? ?? 'Unknown',
          method: params['method'] as String?,
        );
      case ClientActionTypes.exec:
        return PermissionPrompt.showShellExec(
          context: context,
          command: params['command'] as String? ?? 'Unknown',
          workingDir: params['workingDir'] as String?,
        );
      default:
        return PermissionPrompt.show(
          context: context,
          permissionType:
              ClientPermissions.getRequiredPermission(actionType) ?? 'unknown',
          title: 'Permission Required',
          description: 'This action requires your permission.',
        );
    }
  }
}

/// This host's confirmation window and its words.
class HostWindows implements ConfirmPort, WordsPort {
  const HostWindows();

  @override
  Future<bool> confirm(HostRequest request, {String? message}) async {
    final surface = request.context;
    if (surface == null || !surface.mounted) {
      throw const HostError.unsupported(
          'There is no surface to ask for confirmation on');
    }
    final locale = Localizations.maybeLocaleOf(surface) ?? const Locale('en');
    final result = await showDialog<bool>(
      context: surface,
      builder: (dialog) => AlertDialog(
        title: Text(word('confirm.title', locale) ?? ''),
        content: Text(message ?? word('confirm.message', locale) ?? ''),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(word('action.cancel', locale) ?? ''),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(word('action.confirm', locale) ?? ''),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  /// English strings for the keys of MCP UI DSL 12 §12.11.
  static const Map<String, String> english = {
    'confirm.title': 'Confirmation Required',
    'confirm.message': 'Are you sure you want to proceed?',
    'action.confirm': 'Confirm',
    'action.cancel': 'Cancel',
    'action.ok': 'OK',
    'action.close': 'Close',
    'action.dismiss': 'Dismiss',
    'action.retry': 'Retry',
    'action.reset': 'Reset',
    'action.copy': 'Copy',
    'pagination.previous': 'Previous page',
    'pagination.next': 'Next page',
    'richText.bold': 'Bold',
    'richText.italic': 'Italic',
    'richText.underline': 'Underline',
    'richText.code': 'Code',
    'richText.link': 'Link',
    'richText.heading': 'Heading',
    'richText.bulletedList': 'Bulleted list',
    'richText.numberedList': 'Numbered list',
    'richText.quote': 'Quote',
    'multiSelect.selectAll': 'Select all',
    'multiSelect.clear': 'Clear',
    'dataTable.filter': 'Filter',
    'colorPicker.alpha': 'Alpha',
    'fileInput.choose': 'Choose file',
    'form.submit': 'Submit',
    'mediaPlayer.volume': 'Volume',
    'mediaPlayer.play': 'Play',
    'mediaPlayer.pause': 'Pause',
    'mediaPlayer.back': 'Back 10 seconds',
    'mediaPlayer.forward': 'Forward 10 seconds',
    'mediaPlayer.fullscreen': 'Full screen',
    'mediaPlayer.exitFullscreen': 'Exit full screen',
    'codeEditor.fold': 'Fold',
    'codeEditor.unfold': 'Unfold',
    'calendar.previous': 'Previous month',
    'calendar.next': 'Next month',
    'number.decrease': 'Decrease',
    'number.increase': 'Increase',
    'textInput.show': 'Show',
    'textInput.hide': 'Hide',
    'mediaPlayer.mute': 'Mute',
    'mediaPlayer.unmute': 'Unmute',
    'mediaPlayer.playing': 'Playing',
    'mediaPlayer.loop': 'Loop',
    'mediaPlayer.muted': 'Muted',
    'voiceInput.listening': 'Listening',
    'voiceInput.start': 'Start voice input',
    'voiceInput.stop': 'Stop',
    'gauge.stale': 'stale',
    'trend.live': 'Live',
    'permission.title': 'Permission required',
    'permission.allow': 'Allow',
    'permission.deny': 'Deny',
    'signature.hint': 'Sign here',
    'calendar.empty': 'No events',
    'webView.inlineContent': 'HTML content',
    'a11y.page': 'page',
    'a11y.embeddedPage': 'embedded page',
    'a11y.breadcrumb': 'Breadcrumb',
    'a11y.graph': 'Graph',
    'a11y.series': 'Series',
    'a11y.diff': 'Diff',
    'a11y.spectrum': 'Spectrum',
    'a11y.progress': 'Progress',
    'a11y.errorCleared': 'Error cleared',
    'plot.min': 'min',
    'plot.max': 'max',
    'plot.alarm': 'alarm',
    'plot.stale': 'stale',
    'plot.steady': 'steady',
    'plot.rising': 'rising',
    'plot.falling': 'falling',
    'validation.required': 'This field is required',
    'validation.email': 'Invalid email address',
    'validation.url': 'Invalid URL',
    'validation.phone': 'Invalid phone number',
    'validation.number': 'Enter a number',
    'validation.integer': 'Enter a whole number',
    'validation.date': 'Enter a valid date',
    'validation.pattern': 'Invalid format',
    'validation.oneOf': 'Must be one of the allowed values',
    'validation.match': 'Fields do not match',
    'validation.failed': 'Validation failed',
    'validation.minLength': 'Minimum length is {value}',
    'validation.maxLength': 'Maximum length is {value}',
    'validation.min': 'Minimum value is {value}',
    'validation.max': 'Maximum value is {value}',
    'validation.unavailable': 'Validation could not be completed',
    'validation.pending': 'Validating…',
    'signature.clear': 'Clear',
    'datePicker.select': 'Select date',
    'timePicker.select': 'Select time',
    'chart.empty': 'No chart data',
    'tree.empty': 'No tree data',
    'notification.info': 'Information',
    'notification.success': 'Success',
    'notification.error': 'Error',
    'notification.warning': 'Warning',
    'plot.peak': 'peak',
    'plot.setpoint': 'setpoint',
    'a11y.menu': 'Menu',
    'a11y.loading': 'Loading',
    'a11y.error': 'Error',
    'a11y.skipToContent': 'Skip to main content',
  };

  @override
  String? word(String key, Locale locale) => english[key];
}
