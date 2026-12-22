/// Permission binding resolver for MCP UI DSL v1.1
///
/// Resolves {{permissions.*}} bindings to permission status values.
/// Integrates with PermissionManager to check whether specific
/// permissions are configured and available.
library permission_binding_resolver;

import '../models/ui_definition.dart';
import '../permissions/permission_checker.dart';
import '../utils/mcp_logger.dart';

/// Resolves permission-related binding expressions
class PermissionBindingResolver {
  final MCPLogger _logger = MCPLogger('PermissionBindingResolver');

  /// The declaration the bare form answers from.
  PermissionsConfig? _config;

  /// Answers the status of a permission (spec 08 §8.4.5); set by the
  /// runtime to the permission manager in use.
  String? Function(String permission, PermissionsConfig? page)? statusSource;

  /// Set the permission checker
  void setChecker(PermissionChecker checker) {
    _config = checker.config;
  }

  /// Initialize with a permissions config
  void initialize(PermissionsConfig? config) {
    _config = config;
  }

  /// Check if a binding expression is a permissions binding
  ///
  /// Only a plain path is one: `{{permissions.file.read.status == 'granted'}}`
  /// is an expression that reads the path, and is evaluated as one.
  bool isPermissionBinding(String expression) {
    return expression.startsWith('{{permissions.') &&
        expression.endsWith('}}') &&
        _plainPath.hasMatch(expression.substring(2, expression.length - 2)) &&
        handles(expression.substring(14, expression.length - 2).trim());
  }

  /// Whether [path] — what follows `permissions.` — names a permission. A
  /// document's own state under `permissions` (`permissions.canEdit`) is
  /// not one, and is read as state.
  bool handles(String path) {
    final name = path.endsWith('.status')
        ? path.substring(0, path.length - '.status'.length)
        : path;
    return _categories.contains(_canonical[name] ?? name);
  }

  static const Set<String> _categories = {
    'file.read',
    'file.write',
    'network.http',
    'network.websocket',
    'system.exec',
    'system.clipboard',
    'system.notification',
    'system.info',
  };

  static final RegExp _plainPath =
      RegExp(r'^\s*[A-Za-z_]\w*(\.[A-Za-z_]\w*)*\s*$');

  /// Resolves the part of a path after `permissions.`, on a page that
  /// declares [page].
  dynamic resolvePath(String path, {PermissionsConfig? page}) =>
      _resolvePermission(path.trim(), page);

  /// Extract the permission path from an expression
  String? extractPath(String expression) {
    if (!isPermissionBinding(expression)) return null;
    return expression.substring(14, expression.length - 2).trim();
  }

  /// Resolve a permissions binding expression
  ///
  /// Supported patterns:
  /// - `permissions.file.read` -> whether file read permission is configured
  /// - `permissions.file.write` -> whether file write permission is configured
  /// - `permissions.network.http` -> whether HTTP permission is configured
  /// - `permissions.shell` -> whether shell execution is configured
  /// - `permissions.clipboard` -> whether clipboard access is configured
  /// - `permissions.notification` -> whether notification is configured
  /// - `permissions.systemInfo` -> whether system info access is configured
  dynamic resolve(String expression, {PermissionsConfig? page}) {
    final path = extractPath(expression);
    if (path == null) return null;

    return _resolvePermission(path, page);
  }

  /// Resolve a permission path: `<name>.status` to the permission's status
  /// (`granted`, `denied`, `pending`, `revoked`, `unavailable`), and a bare
  /// name to whether the document declares it.
  dynamic _resolvePermission(String path, PermissionsConfig? page) {
    if (path.endsWith('.status')) {
      final name = path.substring(0, path.length - '.status'.length);
      return statusSource?.call(_canonical[name] ?? name, page) ??
          'unavailable';
    }

    final declared = PermissionsConfig.inEffect(_config, page);
    if (declared == null) return false;
    switch (_canonical[path] ?? path) {
      case 'file.read':
        return declared.fileRead != null;
      case 'file.write':
        return declared.fileWrite != null;
      case 'network.http':
        return declared.http != null;
      case 'network.websocket':
        return declared.websocket != null;
      case 'system.exec':
        return declared.shell != null;
      case 'system.clipboard':
        return declared.clipboard == true;
      case 'system.notification':
        return declared.notification == true;
      case 'system.info':
        return declared.systemInfo == true;
      default:
        _logger.warning('Unknown permission path: $path');
        return false;
    }
  }

  /// The short names a binding may use for a category.
  static const Map<String, String> _canonical = {
    'shell': 'system.exec',
    'websocket': 'network.websocket',
    'clipboard': 'system.clipboard',
    'notification': 'system.notification',
    'systemInfo': 'system.info',
  };

  /// Get all supported permission binding paths
  static List<String> get supportedPaths => [
        'file.read',
        'file.write',
        'network.http',
        'shell',
        'system.exec',
        'clipboard',
        'system.clipboard',
        'notification',
        'systemInfo',
        'system.info',
      ];
}
