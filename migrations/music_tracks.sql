CREATE TABLE IF NOT EXISTS music_tracks (
  id BIGSERIAL PRIMARY KEY,
  title TEXT NOT NULL,
  artist TEXT NOT NULL DEFAULT '',
  album TEXT NOT NULL DEFAULT '',
  bilibili_url TEXT NOT NULL,
  bvid TEXT NOT NULL UNIQUE,
  page INTEGER NOT NULL DEFAULT 1,
  cid BIGINT,
  cover_url TEXT NOT NULL DEFAULT '',
  audio_url TEXT NOT NULL DEFAULT '',
  video_url TEXT NOT NULL DEFAULT '',
  lyrics_url TEXT NOT NULL DEFAULT '',
  subtitle_url TEXT NOT NULL DEFAULT '',
  lyrics_text TEXT NOT NULL DEFAULT '',
  duration_seconds INTEGER,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO music_tracks (title, artist, album, bilibili_url, bvid, cid, cover_url, subtitle_url, lyrics_text, duration_seconds)
VALUES ('Bilibili remote track', '', '', 'https://www.bilibili.com/video/BV1d6Et6WE8E', 'BV1d6Et6WE8E', 38935396652, 'https://i0.hdslb.com/bfs/archive/867de4ade1db0354563a0177204fcf6080a283ae.jpg', 'https://api.bilibili.com/x/player/v2?bvid=BV1d6Et6WE8E&cid=38935396652', '', 181)
ON CONFLICT (bvid) DO NOTHING;
