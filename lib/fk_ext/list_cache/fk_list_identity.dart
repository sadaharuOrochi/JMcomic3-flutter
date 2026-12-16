import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Stable, serializable identity for one browsable comic list.
///
/// Two screens can request the same list with slightly different spellings
/// (stray padding, doubled spaces), so the key is built from normalized fields.
/// The request fields themselves are only trimmed: the cache must never change
/// what is sent to the backend.
class FkListIdentity {
  const FkListIdentity._({
    required this.kind,
    required this.slug,
    required this.query,
    required this.sort,
  });

  factory FkListIdentity.browse(String slug, String sort) => FkListIdentity._(
    kind: _kindBrowse,
    slug: slug.trim(),
    query: '',
    sort: sort.trim(),
  );

  factory FkListIdentity.search(String query, String sort) => FkListIdentity._(
    kind: _kindSearch,
    slug: '',
    query: _collapse(query),
    sort: sort.trim(),
  );

  static const _kindBrowse = 'browse';
  static const _kindSearch = 'search';

  /// Expects a [key] previously produced by the factories above.
  ///
  /// Only the normalized fields are available, which is all the cache needs:
  /// lookups, labelling and the request it replays. A live screen always
  /// builds its identity from its own current text.
  static FkListIdentity? fromKey(String key) {
    final parts = key.split('|');
    if (parts.length != 4) {
      return null;
    }
    final kind = parts[0];
    if (kind != _kindBrowse && kind != _kindSearch) {
      return null;
    }
    return FkListIdentity._(
      kind: kind,
      slug: _unescape(parts[1]),
      query: _unescape(parts[2]),
      sort: _unescape(parts[3]),
    );
  }

  final String kind;
  final String slug;
  final String query;
  final String sort;

  bool get isSearch => kind == _kindSearch;

  /// Primary cache key. Request fields are stored verbatim (only characters
  /// that would break the `|` separated key are percent-encoded) so a cache hit
  /// can never be sent upstream with different casing than the screen used.
  String get key =>
      '$kind|${_escape(slug)}|${_escape(query)}|${_escape(sort)}';

  /// Payload file name; md5 keeps it short and ASCII-safe on every platform.
  String get fileName => '${md5.convert(utf8.encode(key))}.jsonl';

  /// Human readable form used by the debug dialog.
  String get label {
    final sortLabel = sort.isEmpty ? 'default' : sort;
    if (isSearch) {
      return '搜索 "$query" · $sortLabel';
    }
    final slugLabel = slug.isEmpty ? '全部' : slug;
    return '分类 "$slugLabel" · $sortLabel';
  }

  @override
  bool operator ==(Object other) =>
      other is FkListIdentity && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => label;
}

String _collapse(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Percent-encodes the key separator and the escape char itself.
///
/// Queries routinely contain `|`, and an unescaped one would turn a 4-part key
/// into a 5-part key that [FkListIdentity.fromKey] rejects.
String _escape(String value) =>
    value.replaceAll('%', '%25').replaceAll('|', '%7C');

String _unescape(String value) =>
    value.replaceAll('%7C', '|').replaceAll('%25', '%');
