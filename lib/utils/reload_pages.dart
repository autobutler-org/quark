import 'dart:math' as math;

/// Fetches again the first [loaded] items of a paged list, [pageSize] at a
/// time, and at least one page.
///
/// A refresh that fetched only the first page would drop the ones loaded
/// since, and the reader's place in the list with them. [fetch] returns the
/// page at an offset, holding at most the limit it is given.
Future<List<T>> reloadPages<T>({
  required int loaded,
  required int pageSize,
  required Future<List<T>> Function(int offset, int limit) fetch,
}) async {
  final want = math.max(loaded, pageSize);
  final items = <T>[];
  while (items.length < want) {
    final limit = math.min(pageSize, want - items.length);
    final page = await fetch(items.length, limit);
    items.addAll(page);
    if (page.length < limit) break;
  }
  return items;
}
