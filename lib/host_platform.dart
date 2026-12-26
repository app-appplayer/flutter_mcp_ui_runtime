/// The platform the runtime reads, for a host's operation parts to read the
/// same one.
///
/// A library of its own: the name is a common one, and a host that imports
/// the main library alongside another package's `HostPlatform` is not made
/// to choose between them.
library;

export 'src/platform/host_platform.dart' show HostPlatform;
