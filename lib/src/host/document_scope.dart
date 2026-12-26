/// Whose call it is: the place in a document an operation comes from.
library document_scope;

import '../resources/resource_set.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionsConfig;

import '../channels/channel_manager.dart' show ChannelManager;
import '../models/state_protection.dart';
import '../state/state_manager.dart' show StateManager;
import 'host_parts.dart' show PermissionScope;

/// A place in a document: the application, one of its pages, or a
/// definition embedded in either.
///
/// Every request to the host carries the scope it was made in, and a
/// permission is weighed, a decision kept and a run ended by it. The engine
/// makes the application's, a page its own, a `view` the embedded one;
/// nothing else makes a scope or a [PermissionScope].
class DocumentScope {
  DocumentScope._({
    this.serverId,
    this.route,
    this.dslVersion,
    this.declaration,
    this.enclosing = const [],
    this.embedder,
    this.origin,
    this.stateProtection = StateProtection.none,
    this.channels,
    this.owner,
    this.state,
    this.resources,
    DocumentScope? document,
  }) : _document = document;

  /// The application of a runtime.
  factory DocumentScope.application({
    String? serverId,
    String? dslVersion,
    PermissionsConfig? declaration,
    StateProtection stateProtection = StateProtection.none,
    ChannelManager? channels,
    ResourceSet? resources,
  }) =>
      DocumentScope._(
        serverId: serverId,
        dslVersion: dslVersion,
        declaration: declaration,
        stateProtection: stateProtection,
        channels: channels,
        resources: resources,
      );

  /// The scope of a runtime that holds no document.
  static final DocumentScope none = DocumentScope._();

  /// Server identity the host gave the runtime.
  final String? serverId;

  /// Route of the page; null outside one.
  final String? route;

  /// The version the page declares, else its document's.
  final String? dslVersion;

  /// The `permissions` in effect here (08 §8.4.2).
  final PermissionsConfig? declaration;

  /// The declaration in effect in each scope above, outermost first.
  final List<PermissionsConfig?> enclosing;

  /// The scope whose declaration bounds this one's (08 §8.8.2): the one a
  /// definition of another origin, or one with a declaration of its own, is
  /// embedded in. Null where nothing does.
  final DocumentScope? embedder;

  /// Who serves the embedded definition; null in the application's own tree.
  final Map<String, dynamic>? origin;

  /// `security.state` of the document (07 §7.4.1).
  final StateProtection stateProtection;

  /// The channels the document holds.
  final ChannelManager? channels;

  /// The page instance or view the runs of this place end with; null for
  /// the application's.
  final Object? owner;

  /// The state of the page, where it has one of its own (01 §1.6.1); null
  /// for the application's and for a page that shares it.
  final StateManager? state;

  /// The declared resources read here (03 §3.5.6): the page's, which read
  /// through to its document's, or the document's.
  final ResourceSet? resources;

  final DocumentScope? _document;

  /// A page of this document: what it declares laid over what the document
  /// does.
  DocumentScope page({
    String? route,
    String? dslVersion,
    PermissionsConfig? declaration,
    Object? owner,
    StateManager? state,
    ResourceSet? resources,
  }) {
    final document = _document ?? this;
    return DocumentScope._(
      serverId: document.serverId,
      route: route ?? document.route,
      dslVersion: dslVersion ?? document.dslVersion,
      declaration: PermissionsConfig.inEffect(document.declaration, declaration),
      enclosing: document.enclosing,
      embedder: document.embedder,
      origin: document.origin,
      stateProtection: document.stateProtection,
      channels: document.channels,
      owner: owner ?? document.owner,
      state: state,
      resources: resources ?? document.resources,
      document: document,
    );
  }

  /// A definition embedded here. One of another [origin] has the declaration
  /// it carries and no other (08 §8.8.2); one with none is part of the
  /// document around it, and what it declares cannot reach past it.
  DocumentScope embed({
    Map<String, dynamic>? origin,
    String? dslVersion,
    PermissionsConfig? declaration,
    StateProtection? stateProtection,
    ChannelManager? channels,
    ResourceSet? resources,
    Object? owner,
  }) {
    final foreign = origin != null;
    return DocumentScope._(
      serverId: serverId,
      route: route,
      dslVersion: dslVersion ?? this.dslVersion,
      declaration: foreign
          ? declaration
          : PermissionsConfig.inEffect(this.declaration, declaration),
      enclosing: foreign || declaration != null
          ? [...enclosing, this.declaration]
          : enclosing,
      embedder: foreign || declaration != null ? this : embedder,
      origin: origin ?? this.origin,
      stateProtection:
          stateProtection ?? (foreign ? StateProtection.none : this.stateProtection),
      channels: channels ?? this.channels,
      owner: owner ?? this.owner,
      // An embedded definition reads the resources it declares itself.
      resources: resources,
    );
  }

  /// What a request to the host carries.
  late final PermissionScope permission = PermissionScope(
    serverId: serverId,
    page: route,
    declaration: declaration,
    enclosing: enclosing,
    embedder: embedder?.permission,
    origin: origin == null ? null : Map<String, Object?>.from(origin!),
    dslVersion: dslVersion,
  );
}
