import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

class PeachDatabase extends GeneratedDatabase {
  PeachDatabase([QueryExecutor? executor])
    : super(
        executor ??
            LazyDatabase(() async {
              final dir = await getApplicationSupportDirectory();
              return NativeDatabase.createInBackground(
                File('${dir.path}/app.peachcine.android.sqlite'),
              );
            }),
      );

  @override
  int get schemaVersion => 10;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => const [];

  static const baseSchema = [
    "CREATE TABLE server_config (id INTEGER PRIMARY KEY CHECK(id=1), host TEXT NOT NULL, port INTEGER NOT NULL, scheme TEXT NOT NULL CHECK(scheme IN ('http','https')), created_at INTEGER NOT NULL)",
    'CREATE TABLE library_cache (asset_id INTEGER PRIMARY KEY, code TEXT, title TEXT NOT NULL, cover_code TEXT, has_cover INTEGER NOT NULL, cover_version TEXT, duration_ms INTEGER, width INTEGER, height INTEGER, release_date TEXT, raw_json TEXT NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE item_detail_cache (asset_id INTEGER PRIMARY KEY, raw_json TEXT NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE playback_progress (asset_id INTEGER PRIMARY KEY, position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL, finished INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE play_history (asset_id INTEGER NOT NULL, played_at INTEGER NOT NULL, position_ms INTEGER NOT NULL, PRIMARY KEY(asset_id, played_at))',
    'CREATE TABLE search_history (keyword TEXT PRIMARY KEY, searched_at INTEGER NOT NULL)',
    'CREATE TABLE subtitle_cache (asset_id INTEGER NOT NULL, track_id TEXT NOT NULL, name TEXT NOT NULL, vtt_content TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(asset_id, track_id))',
    'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  ];
  static const secondSchema = [
    'CREATE TABLE catalog_pages (query TEXT PRIMARY KEY, raw_json TEXT NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE saved_works (kind TEXT NOT NULL, work_key TEXT NOT NULL, title TEXT NOT NULL, PRIMARY KEY(kind,work_key))',
  ];
  static const fourthSchema = [
    'CREATE INDEX IF NOT EXISTS image_lru ON image_cache(accessed_at)',
    'CREATE TABLE IF NOT EXISTS play_titles(asset_id INTEGER PRIMARY KEY,title TEXT NOT NULL)',
    'INSERT OR IGNORE INTO play_titles SELECT asset_id,title FROM library_cache WHERE asset_id IN (SELECT asset_id FROM playback_progress UNION SELECT asset_id FROM play_history)',
    'DELETE FROM search_history WHERE rowid NOT IN (SELECT rowid FROM search_history ORDER BY searched_at DESC,rowid DESC LIMIT 50)',
  ];
  static const images =
      'CREATE TABLE IF NOT EXISTS image_cache (cache_key TEXT PRIMARY KEY, bytes BLOB NOT NULL, stored_at INTEGER NOT NULL, accessed_at INTEGER NOT NULL)';
  static const fifthSchema = [
    'CREATE TABLE IF NOT EXISTS sync_outbox (domain TEXT NOT NULL, entity_key TEXT NOT NULL, payload TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(domain, entity_key))',
  ];
  static const sixthSchema = [
    'CREATE TABLE IF NOT EXISTS asset_climax (asset_id INTEGER PRIMARY KEY, count INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL)',
  ];
  static const seventhSchema = [
    '''
    CREATE TABLE IF NOT EXISTS asset_watch_stats (
      server_key TEXT NOT NULL,
      asset_id INTEGER NOT NULL,
      remote_play_count INTEGER NOT NULL DEFAULT 0,
      remote_play_seconds REAL NOT NULL DEFAULT 0,
      remote_seek_count INTEGER NOT NULL DEFAULT 0,
      remote_max_reached REAL NOT NULL DEFAULT 0,
      remote_leave_ratio REAL,
      local_play_count INTEGER NOT NULL DEFAULT 0,
      local_play_seconds REAL NOT NULL DEFAULT 0,
      local_seek_count INTEGER NOT NULL DEFAULT 0,
      local_max_reached REAL NOT NULL DEFAULT 0,
      local_leave_ratio REAL,
      duration_seconds REAL NOT NULL DEFAULT 0,
      last_played_at INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (server_key, asset_id)
    )
    ''',
  ];
  static const seventhBackfill = [
    '''
    INSERT OR IGNORE INTO asset_watch_stats
      (server_key, asset_id, remote_play_count, remote_play_seconds, remote_seek_count, remote_max_reached, remote_leave_ratio,
       local_play_count, local_play_seconds, local_seek_count, local_max_reached, local_leave_ratio,
       duration_seconds, last_played_at, updated_at)
    SELECT
      COALESCE((SELECT host || ':' || port FROM server_config WHERE id=1), ''),
      asset_id,
      0, 0, 0, 0, NULL,
      0, 0, 0,
      CASE
        WHEN duration_ms > 0 THEN MIN(1.0, MAX(0.0, CAST(position_ms AS REAL) / duration_ms))
        ELSE 0.0
      END,
      CASE
        WHEN duration_ms > 0 THEN MIN(1.0, MAX(0.0, CAST(position_ms AS REAL) / duration_ms))
        ELSE NULL
      END,
      CASE WHEN duration_ms > 0 THEN CAST(duration_ms AS REAL) / 1000.0 ELSE 0.0 END,
      updated_at,
      updated_at
    FROM playback_progress
    ''',
  ];
  static const eighthSchema = [
    'ALTER TABLE playback_progress ADD COLUMN checkpoint_finished INTEGER NOT NULL DEFAULT 0',
    'UPDATE playback_progress SET checkpoint_finished = CASE WHEN finished = 1 AND position_ms <= 0 THEN 1 ELSE 0 END',
  ];
  static const ninthSchema = [
    '''
    CREATE TABLE IF NOT EXISTS asset_feedback (
      server_key TEXT NOT NULL,
      asset_id INTEGER NOT NULL,
      liked INTEGER NOT NULL DEFAULT 0,
      disliked INTEGER NOT NULL DEFAULT 0,
      rating INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (server_key, asset_id)
    )
    ''',
  ];
  static const tenthSchema = [
    "CREATE TABLE IF NOT EXISTS server_config_v10 (id INTEGER PRIMARY KEY CHECK(id=1), host TEXT NOT NULL, port INTEGER NOT NULL, scheme TEXT NOT NULL CHECK(scheme IN ('http','https')), created_at INTEGER NOT NULL)",
    "INSERT OR REPLACE INTO server_config_v10 (id, host, port, scheme, created_at) SELECT id, host, port, CASE WHEN scheme IN ('http','https') THEN scheme ELSE 'http' END, created_at FROM server_config",
    'DROP TABLE server_config',
    'ALTER TABLE server_config_v10 RENAME TO server_config',
  ];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (_) async {
      await customSelect('PRAGMA journal_mode=WAL').get();
    },
    onCreate: (_) async {
      for (final sql in [
        ...baseSchema,
        ...secondSchema,
        images,
        ...fourthSchema,
        ...fifthSchema,
        ...sixthSchema,
        ...seventhSchema,
        ...eighthSchema,
        ...ninthSchema,
      ]) {
        await customStatement(sql);
      }
    },
    onUpgrade: (_, from, to) async {
      if (from < 3 && to >= 3) await customStatement(images);
      if (from < 4 && to >= 4) {
        for (final sql in fourthSchema) {
          await customStatement(sql);
        }
      }
      if (from < 2 && to >= 2) {
        for (final sql in secondSchema) {
          await customStatement(sql);
        }
      }
      if (from < 5 && to >= 5) {
        for (final sql in fifthSchema) {
          await customStatement(sql);
        }
      }
      if (from < 6 && to >= 6) {
        for (final sql in sixthSchema) {
          await customStatement(sql);
        }
      }
      if (from < 7 && to >= 7) {
        for (final sql in [...seventhSchema, ...seventhBackfill]) {
          await customStatement(sql);
        }
      }
      if (from < 8 && to >= 8) {
        for (final sql in eighthSchema) {
          await customStatement(sql);
        }
      }
      if (from < 9 && to >= 9) {
        for (final sql in ninthSchema) {
          await customStatement(sql);
        }
      }
      if (from < 10 && to >= 10) {
        await transaction(() async {
          for (final sql in tenthSchema) {
            await customStatement(sql);
          }
        });
      }
    },
  );

  int get now => DateTime.now().millisecondsSinceEpoch;

  Future<String?> setting(String key) async => (await customSelect(
    'SELECT value FROM settings WHERE key=?',
    variables: [Variable(key)],
  ).getSingleOrNull())?.read<String>('value');

  Future<void> setSetting(String key, String value) => customStatement(
    'INSERT OR REPLACE INTO settings VALUES (?,?)',
    [key, value],
  );

  Future<void> recordPlay(int id, int initial, String title) =>
      transaction(() async {
        await customStatement(
          'INSERT OR IGNORE INTO play_history VALUES (?,?,?)',
          [id, now, initial],
        );
        if (title.trim().isNotEmpty) {
          await customStatement(
            'INSERT OR REPLACE INTO play_titles VALUES (?,?)',
            [id, title],
          );
        }
      });

  Future<void> rememberSearch(String keyword) => transaction(() async {
    await customStatement(
      'INSERT OR REPLACE INTO search_history VALUES (?,?)',
      [keyword, now],
    );
    await customStatement(
      'DELETE FROM search_history WHERE rowid NOT IN (SELECT rowid FROM search_history ORDER BY searched_at DESC,rowid DESC LIMIT 50)',
    );
  });

  Future<int> cacheBytes() async {
    final row = await customSelect('''
      SELECT
        COALESCE((SELECT SUM(length(bytes)) FROM image_cache),0) +
        COALESCE((SELECT SUM(
          LENGTH(CAST(raw_json AS BLOB)) +
          LENGTH(CAST(title AS BLOB)) +
          COALESCE(LENGTH(CAST(code AS BLOB)), 0) +
          COALESCE(LENGTH(CAST(cover_code AS BLOB)), 0)
        ) FROM library_cache), 0) +
        COALESCE((SELECT SUM(LENGTH(CAST(raw_json AS BLOB))) FROM item_detail_cache), 0) +
        COALESCE((SELECT SUM(
          LENGTH(CAST(vtt_content AS BLOB)) +
          LENGTH(CAST(name AS BLOB))
        ) FROM subtitle_cache), 0) +
        COALESCE((SELECT SUM(
          LENGTH(CAST(query AS BLOB)) +
          LENGTH(CAST(raw_json AS BLOB))
        ) FROM catalog_pages), 0) AS total
    ''').getSingle();
    return row.read<int>('total');
  }

  Future<void> clearCache() => transaction(() async {
    await customStatement('DELETE FROM image_cache');
    await customStatement('DELETE FROM library_cache');
    await customStatement('DELETE FROM item_detail_cache');
    await customStatement('DELETE FROM subtitle_cache');
    await customStatement('DELETE FROM catalog_pages');
  });
}
