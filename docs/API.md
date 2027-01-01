# HTTP API

The web interface uses this JSON API. It is not versioned and can change in any
release.

State-changing calls (POST, PUT, DELETE) must show that they come from the app:
send a JSON `Content-Type` or the header `X-Requested-With: Arya`.

## Calling it with curl

Every `/api` route needs a signed-in session (or trusted LAN access), so `curl`
has to sign in first and reuse the cookie. Use a cookie jar file:

```bash
BASE=http://localhost:8080

# 1. Log in, saving the session cookie to cookies.txt
curl -s -c cookies.txt -d "password=YOUR_APP_PASSWORD" $BASE/login -o /dev/null

# 2. Use the cookie on subsequent calls
# Search:
curl -s -b cookies.txt "$BASE/api/search?q=the+matrix&type=movie" | jq

# Image metadata for a movie (id 603):
curl -s -b cookies.txt "$BASE/api/images/movie/603" | jq

# Current settings and library mappings:
curl -s -b cookies.txt "$BASE/api/settings" | jq
curl -s -b cookies.txt "$BASE/api/settings/libraries" | jq

# List Plex libraries (to find your section IDs):
curl -s -b cookies.txt "$BASE/api/plex/libraries" | jq
```

(`jq` just pretty-prints JSON; drop it if you don't have it installed.)

### Endpoint summary

| Method | Path | Purpose |
|--------|------|---------|
| GET | `/api/search?q=&type=tv\|movie\|collection` | Search TMDB |
| GET | `/api/images/:type/:id` | Posters/backdrops/logos for an item |
| GET | `/api/thumb?path=&size=w342` | Proxy a TMDB thumbnail |
| POST | `/api/download` | Download + optional flip, save under ASSET_PATH |
| GET | `/api/plex/status` | Whether Plex is configured, and its server URL |
| GET | `/api/plex/libraries` | List Plex libraries |
| POST | `/api/plex/scan` | Resolve + scan assets, return upload task list |
| POST | `/api/plex/upload` | Upload selected tasks, remove Overlay label. Progress is streamed (see below) |
| GET | `/api/local/assets?tmdbId=&title=&year=&mediaType=` | List artwork already on disk for a title (Show Local) |
| GET | `/api/local/thumb?path=&w=` | Downscaled preview of an on-disk file |
| GET | `/api/local/file?path=` | Original on-disk file |
| POST | `/api/local/delete` | Delete selected on-disk images (`{"paths": [...]}`) |
| GET | `/api/settings/connection` | Effective TMDB / Plex / Silo / log-level values and their source (secrets masked) |
| PUT | `/api/settings/connection` | Set or reset overrides, e.g. `{"plexToken": {"set": "..."}, "logLevel": {"reset": true}}` |
| POST | `/api/settings/test/tmdb` | Check the effective TMDB API key |
| GET/PUT | `/api/settings` | Preferences + cache knobs |
| GET/PUT | `/api/settings/libraries` | Plex library mappings |
| GET/DELETE | `/api/history` | Search history |
| DELETE | `/api/history/:id` | Remove one history item |
| GET | `/api/mediux/status` | Whether Mediux is on and reachable |
| GET | `/api/mediux/languages` | Mediux's language list |
| GET | `/api/mediux/title/:type/:tmdbId` | Mediux record and set headers for a TMDB id |
| GET | `/api/mediux/set/:type/:setId` | One set with all its artwork |
| GET | `/api/mediux/artwork/:type/:tmdbId` | Every poster / backdrop / logo / square art |
| GET | `/api/mediux/season/:tmdbId/:seasonId/:n` | One season's posters, backdrops and title cards |
| GET | `/api/mediux/availability/:type/:tmdbId` | Counts for Show Local's "On Mediux" tiles |
| POST | `/api/mediux/download` | Save one Mediux image under ASSET_PATH (optional `flip`) |
| GET | `/api/tpdb/status[?check=1]` | ThePosterDB flags (and whether theposterdb.com answers) |
| GET | `/api/tpdb/title/:type/:tmdbId?title=&year=` | The ThePosterDB title for a TMDB item, or search candidates |
| POST / DELETE | `/api/tpdb/link` · `/api/tpdb/link/:type/:tmdbId` | Remember or forget which ThePosterDB title a TMDB item is |
| GET | `/api/tpdb/media/:mediaId?page=N` | One page (24) of a title's posters |
| GET | `/api/tpdb/set/:setId` | A set, its additional posters and additional sets |
| GET | `/api/tpdb/resolve?url=` | What a pasted theposterdb.com address points at |
| GET | `/api/tpdb/thumb?url=` | Thumbnail fallback (images.theposterdb.com only) |
| GET | `/api/tpdb/poster/:posterId` | One full-size ThePosterDB poster, to look at before saving |
| POST | `/api/tpdb/download` | Save one ThePosterDB poster under ASSET_PATH (optional `flip`) |
| POST | `/api/tpdb/zip?name=` | Upload a ThePosterDB set ZIP (raw body, up to 1 GB) |
| GET / POST / DELETE | `/api/tpdb/zip/:id/:index` · `/api/tpdb/zip/save` · `/api/tpdb/zip/:id` | Preview, save from (optional `flip`), or discard an uploaded ZIP |
| GET | `/api/library/:type[?refresh=1\|cached=1]` | Titles for the poster grid, from the mapped Plex libraries and from Silo. Read again when older than `gridRefreshMinutes`; `refresh=1` always reads, `cached=1` takes a cached list of any age (`ageSeconds`). `servers` lists what was read, `warnings` what could not be |
| GET | `/api/library-poster?src=&w=&h=` | A title's poster from Plex or Silo (`src` is an item's `thumb`) |
| GET | `/api/tmdb/:type/:id` | One TMDB title as a search result |
| GET | `/api/crossapp/plex-item/:ratingKey` | Type, TMDB id, title and year of a Plex item (`/?plex=` links) |
| GET | `/api/crossapp/plex-keys/:type/:tmdbId` | A title's ratingKeys in the standard and 4K libraries (Check files) |
| GET | `/api/tags/:type/:tmdbId?title=&year=[&searchTitle=&searchYear=]` | Genres, collections and labels of a movie or show, per copy (`plex`, `plex4k`, `silo`) |
| GET | `/api/tags/suggestions/:type` | Tags already in use on the servers |
| POST | `/api/tags/apply` | Add and remove tags: `{"mediaType": "tv", "targets": [{"id": "plex", "itemId": "123"}], "add": {"genres": ["Foreign Language"], "collections": [], "labels": []}, "remove": {...}}` |
| GET | `/api/silo/status` | Whether Silo is configured, and its server URL |
| POST | `/api/silo/scan` | Find the title or collection in Silo and list the local assets to send. Optional `searchTitle` / `searchYear` find it by name instead of TMDB id |
| POST | `/api/silo/upload` | Send the selected assets to Silo. Progress is streamed (see below) |
| GET | `/api/library-scan` · `/api/library-scan/:server` | Full library scan: both servers, or one server's progress (`plex` / `silo`) |
| GET | `/api/library-scan/:server/libraries` · `/history?library=&status=&q=` | Libraries to choose from; titles scanned |
| POST | `/api/library-scan/:server/start` · `/resume` · `/stop` | Start (`{"libraryIds": [...], "onlyChanged": true, "delaySeconds": 1}`), resume or cancel |
| POST | `/api/settings/test/silo` | Check the Silo server URL and API key |

### Upload progress

`/api/plex/upload` and `/api/silo/upload` reply with one JSON object per line (`application/x-ndjson`) while they
run. `done` is always the last line. If the connection drops, the server still sends the remaining images.

```json
{"event":"preparing"}
{"event":"start","taskId":"..."}
{"event":"result","result":{"taskId":"...","displayName":"Show Poster","success":true}}
{"event":"done","completed":1,"failed":0,"overlayRemoved":true}
```

`preparing` is Plex only: the `Overlay` label is being removed before a movie or show poster is sent.

### Setting your Plex library mappings

Only needed with Plex. Settings > Plex Libraries does this for you. To do it by hand, get your section IDs from
`/api/plex/libraries` (the `key` field is the section ID), then PUT them:

```bash
curl -s -b cookies.txt -X PUT "$BASE/api/settings/libraries" \
  -H "Content-Type: application/json" \
  -H "X-Requested-With: Arya" \
  -d '{
    "shows":    {"sectionId":"2","name":"TV Shows","assetFolder":"shows"},
    "shows4K":  {"sectionId":"","name":"","assetFolder":"shows"},
    "movies":   {"sectionId":"1","name":"Movies","assetFolder":"movies"},
    "movies4K": {"sectionId":"","name":"","assetFolder":"movies"}
  }' | jq
```

Leave a slot's `sectionId` empty if you don't have that library.
