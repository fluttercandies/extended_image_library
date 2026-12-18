/// Final failure to load a network image.
///
/// Thrown only after cache and network attempts finish without a codec.
/// [message] keeps the original error text, for example
/// `Failed to load https://example.com/a.png.`.
class ExtendedNetworkImageLoadError extends StateError {
  /// Creates an error for [url] with the original [message].
  ExtendedNetworkImageLoadError(this.url, String message) : super(message);

  /// Image URL that failed to load.
  final String url;
}
