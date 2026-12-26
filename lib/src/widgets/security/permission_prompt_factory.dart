import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionStatus;

import '../../actions/dispatch_origin.dart';
import '../../host/host_gate.dart';
import '../../host/host_parts.dart';
import '../../renderer/render_context.dart';
import '../../utils/icon_resolver.dart';
import '../widget_factory.dart';

/// Factory for PermissionPrompt widgets (v1.1)
/// Renders a permission request UI that can be modal, inline, or banner style
class PermissionPromptWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // `permissionType` is the shorthand for a single permission.
    final permissions = listOf(properties['permissions'], context) ??
        [
          if (stringOf(properties['permissionType'], context)
              case final String single)
            single,
        ];
    final style =
        context.resolve<String>(properties['style'] ?? 'inline');
    // The document's `title`, else the host's word for it (spec 12 §12.11);
    // empty where there is neither, and the title is then not drawn.
    final title =
        context.word('permission.title', property: properties['title']);
    final description =
        context.resolve<String?>(properties['description']);
    final icon = properties['icon'] == null
        ? null
        : resolveIconRef(context.resolve<Object?>(properties['icon']));
    final onAllow = actionOf(properties['onAllow'], context);
    final onDeny = actionOf(properties['onDeny'], context);
    final allowPartial =
        context.resolve<bool>(properties['allowPartial'] ?? false);

    Widget prompt;

    switch (style) {
      case 'banner':
        prompt = _buildBannerPrompt(
          context, title, description, permissions, icon,
          onAllow, onDeny, allowPartial,
        );
        break;
      case 'modal':
      case 'inline':
      default:
        prompt = _buildInlinePrompt(
          context, title, description, permissions, icon,
          onAllow, onDeny, allowPartial,
        );
        break;
    }

    return applyCommonWrappers(prompt, properties, context);
  }

  /// The allow control asks; it does not grant (spec 02 §2.13.15). The
  /// request goes to the host's permission part, which decides as it decides
  /// any request, and the status it then reports picks the callback:
  /// `onAllow` when every permission is granted (any of them under
  /// `allowPartial`), `onDeny` otherwise. With no part nothing can be
  /// granted, so `onDeny` fires with `UNSUPPORTED`.
  Future<void> _ask(
    RenderContext context,
    List<dynamic> permissions,
    Map<String, dynamic>? onAllow,
    Map<String, dynamic>? onDeny,
    bool allowPartial,
  ) async {
    final names = [for (final p in permissions) p.toString()];
    final port = context.capabilities.permissions;
    final scope = context.documentScope.permission;

    Future<void> fire(Map<String, dynamic>? action, Map<String, dynamic> event) {
      if (action == null) return Future<void>.value();
      return DispatchOrigin.run(
        DispatchOrigin.act,
        () => context.actionHandler
            .execute(action, context.createChildContext(variables: {
          'event': event,
        })),
      );
    }

    try {
      await context.hostGate.call(
        HostOperation(
          'permissionPrompt',
          params: {'permissions': names},
          scope: context.documentScope,
          userInitiated: true,
          surface: context.liveBuildContext,
          reports: true,
          handledByDocument: onDeny != null,
        ),
        port,
        (port, request) => port.request(request, names),
      );
    } on Exception catch (error) {
      // The control is gone: there is nobody to tell.
      if (error is HostError && error.isWithdrawn) return;
      await fire(onDeny, {
        'granted': const <String>[],
        'denied': names,
        if (error is HostError) 'code': error.code,
        'message': error is HostError ? error.message : '$error',
      });
      return;
    }

    final granted = [
      for (final name in names)
        if (port!.statusOf(name, scope) == PermissionStatus.granted) name,
    ];
    final denied = [
      for (final name in names)
        if (!granted.contains(name)) name,
    ];
    final allowed = names.isNotEmpty &&
        (allowPartial ? granted.isNotEmpty : denied.isEmpty);
    await fire(allowed ? onAllow : onDeny, {
      'granted': granted,
      'denied': denied,
    });
  }

  Widget _buildInlinePrompt(
    RenderContext renderContext,
    String title,
    String? description,
    List<dynamic> permissions,
    IconData? icon,
    Map<String, dynamic>? onAllow,
    Map<String, dynamic>? onDeny,
    bool allowPartial,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon ?? Icons.lock_outline,
                  color: renderContext.themeManager.colorOr('error', Colors.orange),
                  size: 24,
                ),
                const SizedBox(width: 12),
                if (title.isNotEmpty)
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            if (description != null) ...[
              const SizedBox(height: 8),
              Text(
                description,
                style: TextStyle(
                  fontSize: 14,
                  color: (renderContext.themeManager.colorOr('onSurface', Colors.black87))
                      .withValues(alpha: 0.6),
                ),
              ),
            ],
            if (permissions.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...permissions.map((p) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      children: [
                        Icon(Icons.check_circle_outline,
                            size: 16,
                            color: renderContext.themeManager
                                    .colorOr('primary', Colors.blue)),
                        const SizedBox(width: 8),
                        Text(p.toString(),
                            style: const TextStyle(fontSize: 13)),
                      ],
                    ),
                  )),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (onDeny != null)
                  TextButton(
                    onPressed: () {
                      renderContext.actionHandler.execute(onDeny, renderContext);
                    },
                    child: Text(renderContext.word('permission.deny')),
                  ),
                const SizedBox(width: 8),
                if (onAllow != null || permissions.isNotEmpty)
                  ElevatedButton(
                    onPressed: () => _ask(renderContext, permissions, onAllow,
                        onDeny, allowPartial),
                    child: Text(renderContext.word('permission.allow')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBannerPrompt(
    RenderContext renderContext,
    String title,
    String? description,
    List<dynamic> permissions,
    IconData? icon,
    Map<String, dynamic>? onAllow,
    Map<String, dynamic>? onDeny,
    bool allowPartial,
  ) {
    return MaterialBanner(
      leading: Icon(
        icon ?? Icons.lock_outline,
        color: renderContext.themeManager.colorOr('error', Colors.orange),
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          if (description != null)
            Text(description, style: const TextStyle(fontSize: 13)),
        ],
      ),
      actions: [
        if (onDeny != null)
          TextButton(
            onPressed: () {
              renderContext.actionHandler.execute(onDeny, renderContext);
            },
            child: Text(renderContext.word('permission.deny')),
          ),
        if (onAllow != null || permissions.isNotEmpty)
          TextButton(
            onPressed: () =>
                _ask(renderContext, permissions, onAllow, onDeny, allowPartial),
            child: Text(renderContext.word('permission.allow')),
          ),
      ],
    );
  }
}
