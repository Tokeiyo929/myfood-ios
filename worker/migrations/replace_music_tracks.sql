BEGIN;

CREATE TABLE IF NOT EXISTS public.music_play_counts (
    video_id TEXT PRIMARY KEY CHECK (video_id ~ '^BV[0-9A-Za-z]{10}$'),
    play_count BIGINT NOT NULL CHECK (play_count > 0)
);

DROP TABLE IF EXISTS public.music_tracks RESTRICT;

COMMIT;
