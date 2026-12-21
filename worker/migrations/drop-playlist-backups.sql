-- 2026-12-14: 歌单云备份下线 —— /api/music/playlists/backup 路由与
-- ensureSchema 里的建表语句已删; iOS 侧云端上传/恢复入口同步摘除,
-- 本地导出导入与设备播放次数同步不受影响。
-- 在维护环境通过 DATABASE_URL 执行一次:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f migrations/drop-playlist-backups.sql
-- 2026-12-20 已执行: Neon neondb 上 DROP 成功, pg_class 复查 0 行确认删净。
DROP TABLE IF EXISTS playlist_backups;
