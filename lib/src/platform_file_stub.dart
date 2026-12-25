/// Minimal [File] reference for platforms without `dart:io` (such as Web/Wasm).
///
/// On IO platforms (Android, iOS, macOS, Windows), `dart:io`'s [File] is
/// exported directly via conditional import.
class File {
  /// The path or filename associated with the generated PDF.
  final String path;

  /// Creates a [File] reference pointing to [path].
  File(this.path);

  @override
  String toString() => "File: '$path'";
}
