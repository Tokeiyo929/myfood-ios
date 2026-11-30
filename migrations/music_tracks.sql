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
VALUES ('金玉良缘 DJ 降调版', '守家老锤石', '国风大慢摇', 'https://www.bilibili.com/video/BV1d6Et6WE8E', 'BV1d6Et6WE8E', 38935396652, 'https://i0.hdslb.com/bfs/archive/867de4ade1db0354563a0177204fcf6080a283ae.jpg', 'https://api.bilibili.com/x/player/v2?bvid=BV1d6Et6WE8E&cid=38935396652', E'[00:00.00]就算是天定的良缘\n[00:08.00]也会有辛苦\n[00:16.00]和错\n[00:24.00]都不必太在乎\n[00:32.00]为爱退让并不是输\n[00:40.00]抓紧你的手走过\n[00:48.00]我的朝朝暮暮', 181)
ON CONFLICT (bvid) DO UPDATE SET title = EXCLUDED.title, artist = EXCLUDED.artist, album = EXCLUDED.album, cover_url = EXCLUDED.cover_url, subtitle_url = EXCLUDED.subtitle_url, lyrics_text = EXCLUDED.lyrics_text, duration_seconds = EXCLUDED.duration_seconds, updated_at = now();
