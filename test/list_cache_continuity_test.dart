import 'package:flutter_test/flutter_test.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_disk.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_entry.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_identity.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_store.dart';

class _NoopDisk extends FkListDisk {
  _NoopDisk() : super(rootOverride: 'list-cache-test');

  @override
  Future<bool> write(
    FkListIdentity identity,
    List<FkListEntry> entries, {
    required int total,
    required int pageSize,
    required int nextServerPage,
    required bool complete,
    required int updatedAt,
  }) async {
    return true;
  }
}

ComicsResponse _page({
  required int startId,
  required int total,
  int count = 30,
}) {
  return ComicsResponse.fromJson(<String, dynamic>{
    'search_query': '',
    'total': total,
    'page_size': 30,
    'content': <Map<String, dynamic>>[
      for (var i = 0; i < count; i++)
        <String, dynamic>{
          'id': startId + i,
          // Higher id == newer, so the expected local order is id descending.
          'update_at': startId + i,
          'addtime': startId + i,
          'name': 'comic ${startId + i}',
          'author': 'author',
          'description': 'description',
          'image': '',
          'category': <String, dynamic>{'id': '1', 'title': 'c'},
          'category_sub': <String, dynamic>{'id': '2', 'title': 's'},
        },
    ],
  });
}

void main() {
  late FkListStore store;
  late FkListIdentity identity;

  setUp(() {
    identity = FkListIdentity.browse('all', 'latest');
    store = FkListStore(disk: _NoopDisk());
  });

  tearDown(() {
    store.clearAll();
  });

  test('head insert upserts rows without dropping the old tail', () {
    final slot = store.slot(identity);
    for (var page = 1; page <= 3; page++) {
      store.ingest(
        slot,
        _page(startId: (page - 1) * 30 + 1, total: 90),
      );
    }
    expect(slot.entryCount, 90);

    // A fresh page 1 contains two new ids plus the old head; nothing may be
    // removed and the old page 2/3 rows stay in the membership set.
    store.ingest(
      slot,
      ComicsResponse.fromJson(<String, dynamic>{
        'search_query': '',
        'total': 92,
        'page_size': 30,
        'content': <Map<String, dynamic>>[
          for (final id in <int>[1000, 1001, ...List<int>.generate(28, (i) => i + 1)])
            <String, dynamic>{
              'id': id,
              'update_at': id,
              'addtime': id,
              'name': 'comic $id',
              'author': 'author',
              'description': 'description',
              'image': '',
              'category': <String, dynamic>{'id': '1', 'title': 'c'},
              'category_sub': <String, dynamic>{'id': '2', 'title': 's'},
            },
        ],
      }),
    );

    expect(slot.entryCount, 92);
    final all = store.readRange(slot, 0, 200);
    expect(all.first.id, 1001);
    expect(all[2].id, 90);
    expect(readsIds(all).toSet().length, 92);
    expect(readsIds(all), contains(90));
  });

  test('an overlapping server page does not duplicate rows', () {
    final slot = store.slot(identity);
    store.ingest(slot, _page(startId: 1, total: 90));
    // Server page 2 starts at 25 instead of 30: ids 25..29 overlap.
    store.ingest(slot, _page(startId: 26, total: 90));

    expect(slot.entryCount, 55);
    expect(readsIds(store.readRange(slot, 0, 200)).toSet().length, 55);
  });

  test('the last local page uses the server total once complete', () {
    final slot = store.slot(identity);
    store.ingest(slot, _page(startId: 1, total: 45, count: 30));
    store.ingest(slot, _page(startId: 31, total: 45, count: 15));
    store.markServerPage(slot, 2, complete: true);

    expect(slot.expectedCount(1), 30);
    expect(slot.expectedCount(2), 15);
    expect(slot.expectedCount(3), 0);
  });
}

List<int> readsIds(List<FkListEntry> entries) {
  return <int>[for (final entry in entries) entry.id];
}
