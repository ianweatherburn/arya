# Arya

**Media server artwork manager.** Find, save and apply artwork for your Plex and Silo libraries, from any browser on your network.

Arya is a self-hosted web app that runs in Docker. It finds posters, backdrops, logos, season posters
and title cards on TMDB, Mediux and ThePosterDB, saves them to your asset folder with
[Kometa](https://kometa.wiki)-style names, and sends them to your media server.

![The library poster grid](docs/images/library.webp)

*Every title, poster and address in these screenshots is invented.*

**Contents:** [Features](#what-it-does) · [Requirements](#requirements) · [Install](#install-with-docker) ·
[`.env` reference](#env-reference) · [First run](#first-run) · [Using the app](#using-the-app) ·
[Settings](#settings) · [File names](#where-files-are-saved) · [Security](#security) ·
[Updating](#updating-and-backups) · [Troubleshooting](#troubleshooting) · [Licence](#licence)

## What it does

- **Browse your library.** Your shows, movies and collections from Plex, Silo or both as one poster grid. A title
  on both servers, or in HD and 4K, is one poster.
- **Search TMDB** for shows, movies and collections.
- **Save artwork from three sources.** TMDB, Mediux and ThePosterDB can each be turned on or off.
- **Look before you save.** Open any image large, swipe or use the arrow keys to go through the rest, and save the one
  you like.
- **See what you already have.** Each title lists the artwork saved on disk, and what Mediux has that you don't.
- **Save whole sets.** Save a full Mediux set, one creator's title cards for every season, or only the missing files.
- **Update Plex and Silo** with the saved artwork, one title at a time or both servers together.
- **Go to the source.** Open a title on TMDB, Mediux or ThePosterDB with one tap.
- **Send what you just saved** straight from the artwork gallery, without picking it out of a list.
- **Edit genres, collections and labels** of a movie or show in Plex and Silo.
- **Scan a full library** and send the saved artwork for every title, with progress, history, cancel and resume.
- **Works on a phone**, and can be added to the home screen.

<p align="center"><img src="docs/images/phone.webp" alt="The library, a title and its TMDB posters on a phone" width="820"></p>

## Requirements

- A server with Docker and Docker Compose. Everything is compiled inside Docker, so you don't need Swift or Node.
- A [TMDB API key](https://www.themoviedb.org/settings/api) (v3). It is free.
- At least one media server:
  - **Plex**, with its [X-Plex-Token](https://support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/).
  - **[Silo](https://siloserver.org)**, with an API key from a Silo admin account.
- A folder for your artwork that the server can write to, such as your Kometa asset folder.

Mediux and ThePosterDB need no account, unless you download ThePosterDB ZIP files.

## Install with Docker

Run these commands on the server.

**1. Get the code**

```bash
git clone https://github.com/ianweatherburn/arya.git
cd arya
```

**2. Create your `.env` file**

```bash
cp .env.example .env
chmod 600 .env
nano .env
```

Fill in at least these values. For Silo, set `SILO_SERVER` and `SILO_API_KEY` instead of the two Plex values, or
set all four to use both:

```dotenv
TMDB_API_KEY=your_tmdb_api_key
PLEX_SERVER=http://192.168.1.10:32400
PLEX_TOKEN=your_plex_token
APP_PASSWORD=a_long_password_you_choose
ASSET_PATH_HOST=/srv/media/assets
PUID=1000
PGID=1000
```

`PUID` and `PGID` must match the owner of your asset folder, or the app can't save files. Find them with:

```bash
ls -ldn /srv/media/assets
```

The third and fourth columns are the user ID and group ID.

**3. Build and start**

```bash
docker compose up -d --build
```

The first build compiles the server and takes several minutes. Later builds are faster.

**4. Check that it is running**

```bash
curl http://localhost:8080/health
```

This prints `{"status":"ok"}`. If you changed `HOST_PORT`, use that port instead.

**5. Open it** at `http://<server-address>:8080` and sign in with your `APP_PASSWORD`. Then follow
[First run](#first-run).

## `.env` reference

After changing `.env`, run `docker compose up -d`. No rebuild is needed.

| Setting | Required | What it does |
|---|---|---|
| `TMDB_API_KEY` | Yes * | Your TMDB v3 API key |
| `PLEX_SERVER` | For Plex * | Plex address, with scheme and port, such as `http://192.168.1.10:32400` |
| `PLEX_TOKEN` | For Plex * | Your X-Plex-Token |
| `APP_PASSWORD` | Yes | The password for signing in. There is no username. |
| `ASSET_PATH_HOST` | Yes | The folder on the server where artwork is saved |
| `CONFIG_PATH_HOST` | No | Where the app keeps its settings. Default `./config` |
| `HOST_PORT` | No | The port you browse to. Default `8080` |
| `PUID` / `PGID` | No | The user and group the app runs as. Default `1000` / `1000` |
| `LOG_LEVEL` | No * | `trace`, `debug`, `info`, `notice`, `warning` or `error`. Default `info` |
| `SILO_SERVER` | For Silo * | Silo address, such as `http://192.168.1.20:8090` |
| `SILO_API_KEY` | For Silo * | API key of a Silo admin account |
| `SILO_CALLBACK_URL` | No | The address Silo uses to reach this app. See [Silo](#silo). |
| `TRUSTED_NETWORKS` | No | Your LAN subnet, to skip the password at home. See [Security](#security). |
| `TRUSTED_NETWORKS_EXCLUDE` | No | Addresses in that subnet that must still sign in |
| `TRUSTED_HOSTNAMES` | No | Host names you use in the browser, such as `mediaserver.local` |

At least one server is required, and each needs both its values. To stop using a server set in `.env`, empty its
values there.

\* Can also be changed in the app under **Settings**. A value saved there replaces the `.env` value.

## First run

1. Open **Settings > Connections** and press **Test connection** for TMDB and for each server you use.
2. If you use Plex, open **Settings > Plex Libraries** and choose the Plex library for Shows and Movies. The 4K rows are optional.
   Set the asset folder for each, normally `shows` and `movies`.
3. Press **Save**. Your library appears as a poster grid when the search box is empty.

## Using the app

### Find a title

Tap a poster in the grid, or search. **Return** searches shows, **Shift+Return** movies and **Alt+Return**
collections. **/** clears the search box and puts the cursor in it.

![Search results with the artwork saved on disk](docs/images/search.webp)

With both servers set up, the grid joins their titles:

- A title on both is one poster, the one from Plex. A small badge marks titles that only Plex or only Silo has.
- Titles match by TMDB ID, or by exact title and year if one has no ID. Collections match by name.
- If one server can't be reached, the other's titles are still shown.
- Silo doesn't list season counts or a show's resolution, so those are missing for shows that only Silo has.

The grid refreshes itself when it is older than the **Refresh interval** in Settings, 120 minutes unless you change it.
The ↻ button refreshes it straight away.

**Back**, at the top left, returns from a title or a search to where you were, at the same place in the list. On a phone,
swipe right; on a computer, press **Esc**. The browser's own back button works too. Tapping the logo or clearing the search box starts again from the top.

Each result has a row of buttons for every artwork source, and buttons to update your servers. The folder icon
shows the artwork already saved for that title. Tap an image to view it full screen. Below the artwork, Arya lists
what Mediux has for the title that you haven't downloaded, with links to it. The row at the bottom stays on
screen as you scroll. It has the folder's name, **Select** to delete files, and **Refresh** to read the folder again.

On a phone, the sources sit side by side and one is open at a time. Tap **TMDB**, **Mediux** or **TPDb** to see its
buttons, and the arrow on the chosen one to open the title on that website. **Settings > General** has the
source to start with.

On a wider screen, the **TMDB**, **Mediux** and **TPDb** logos open the title on those websites. The `{tmdb-ID}` in a folder name
opens it on TMDB. ThePosterDB has its own IDs. If Arya may read its website, it finds the title first, which can take
a few seconds the first time. Otherwise a search there opens.

### Save artwork

![Posters on TMDB](docs/images/tmdb-gallery.webp)

Click an image to save it. In every gallery, **Flip**, or
Alt-click, saves that one image mirrored. If a file with that name already exists,
the app asks whether to overwrite it, keep both or cancel. Saves are queued, so you can close the gallery and
carry on. Each image is marked while it waits, while it is saved, and once it is saved or has failed.

The magnifying glass on an image shows it large without saving it. Swipe or use the arrow keys to see the others;
inside a set, that is the whole set. **Save** under the image does the same as clicking its thumbnail. To return without
saving, swipe down, tap **×** or press **Esc**. The arrow in the gallery's heading opens
the title on the source's website.

![A poster opened large before saving it](docs/images/image-viewer.webp)

**Mediux** shows sets and single images, credited to their creators. You can filter by language, save a whole
set, or save only what is missing.

![A Mediux set, with files already on disk marked](docs/images/mediux-gallery.webp)

**ThePosterDB** has posters and season posters, and there are two ways to get them:

- **ZIP import (on by default).** Download a set's ZIP from ThePosterDB while signed in, then choose
  **Import ZIP**.
- **Reading the website (off by default).** ThePosterDB has no public API, so this reads its web pages, one
  request at a time. It goes against ThePosterDB's terms of service. You can turn it on in
  **Settings > Connections**. Each set is then listed with one of its posters, so you can see which to open.

![ThePosterDB sets, each with a poster](docs/images/theposterdb-sets.webp)

### Update Plex and Silo

**Update Plex** and **Update Silo** send the saved artwork for a title. You see a preview of
everything that will be sent, and can untick anything first. Tap a preview to view it full screen. For Plex, you choose whether to update the 4K library too. To update both servers
with one **Update Servers** button, turn on **Combine Update Plex and Update Silo** in Settings.

![Choosing what to send to Plex and Silo](docs/images/update-servers.webp)

When a movie or show poster is replaced in Plex, its `Overlay` label is removed so that Kometa adds its overlay
again on its next run. While artwork is being sent, each image is shown as waiting, uploading, uploaded or failed, with
a progress bar for each server. If Plex or Silo lists a title under another name or year, you can search
that server with different values.

#### Send what you just saved

After you save images in a gallery, a bar at the bottom offers **Update Plex** and **Update Silo**, or **Update
Servers** if you combined them. It lists only the images you just saved, already selected, so you can check them and
upload. The update buttons on the title's search result do the same. **Show all artwork** adds the title's other files,
and with nothing new to send, everything is selected.

- The 4K library is listed too, but starts unselected unless **Always update 4K library** is on.
- Images wait in the bar until each server has them, or until you close the browser tab.
- Season backdrops, and films saved from a collection's set, are not included.

#### Silo

- Titles are found by TMDB ID, or by exact title and year if Silo has no ID for them.
- Silo locks the artwork it receives, so a metadata refresh won't replace it.
- Square art is not sent, because Silo has no place for it.
- Collections take a poster and a backdrop only. The collection must already exist in Silo, imported from the same
  TMDB collection or with the same name. A full library scan of Silo leaves collections out.
- Silo downloads title cards from this app. If that fails, set `SILO_CALLBACK_URL` to an address Silo can reach,
  such as `http://192.168.1.10:8080`.

### Edit genres, collections and labels

The tag button at the top right of a movie or show adds or removes its genres, collections and labels on your
servers. For example, add the genre `Foreign Language` to a title.

![Editing the genres, collections and labels of a show](docs/images/tag-editor.webp)

- Tick the copies to change: Plex, Plex 4K and Silo. Plex 4K starts unticked unless **Always update 4K library** is on.
- The lists show the tags the ticked copies have now. A tag marked **Plex only** or **Silo only** is missing from the
  others; click the mark to add it there too.
- Suggestions come from the tags your servers already use, and the tags you added last are offered again.
- Nothing is written until you press **Save**. The changed lists in Plex and the genres in Silo are then locked, so a
  metadata refresh keeps your edits.
- A collection that does not exist yet is created. Collections that Silo fills by itself (smart or synced lists) are
  marked **auto** and can't be changed here.
- Silo keeps labels as custom tags, in lower case. A Silo profile can be set to hide titles with certain tags.
- If Kometa manages the same genres, collections or labels, its next run can change them again.

### Scan a full library

The scan button beside Settings sends the saved artwork for every title in the libraries you choose.

> [!CAUTION]
> A scan can take many hours on a large library and keeps your media server busy throughout.

![A library scan in progress](docs/images/scan-progress.webp)

- The scan runs on the server, so you can close the browser.
- You can cancel it and resume later, even after a restart. Images already sent are not sent again.
- **Skip artwork already sent** leaves out images from earlier scans, unless the file has changed.
- Images are sent one at a time, with pauses you can change in Settings.
- Titles are matched by the `{tmdb-ID}` in the folder name, or by an exact `Title (Year)`.
- **History** lists every title scanned, with its result.

## Settings

Open Settings with the gear icon. **Save** applies the changes on every tab.

### General

<img src="docs/images/settings-general.webp" alt="Settings, General tab" width="620">

- **Display:** grid size, TMDB IDs under posters, artwork previews before an update, whether the first result
  opens its saved artwork, and the artwork source a phone starts with.
- **Saving and updates:** overwrite without asking, always include the 4K library, and combine the two update
  buttons.
- **Library posters:** the starting order for shows, movies and collections, and the refresh interval in minutes
  (0 turns automatic refreshing off).
- **Full library scan:** the pauses between titles and between images.
- **Storage:** shows your asset folder. To change it, edit `ASSET_PATH_HOST` in `.env`.
- **Access:** shows whether you signed in with the password or came from a trusted network without one, and this
  device's address. **Sign out** is here too.

### Connections

<img src="docs/images/settings-connections.webp" alt="Settings, Connections tab" width="620">

- **Plex, Silo and TMDB:** addresses and keys. Set up Plex, Silo or both; the last one can't be removed. Each field shows whether its value comes from `.env` or was set
  here. Saved keys are never shown in full.
- **Test connection** checks the saved values, so save first.
- **Artwork sources:** turn TMDB, Mediux and ThePosterDB on or off. At least one must stay on. Turning TMDB off
  hides its artwork only, because search still uses it.
- **Mediux languages:** sets in your preferred languages are listed first.
- **Plex Unavailable Manager:** the address of that companion app, if you use it. It adds a **Check files** button
  to results. It needs Plex.

### Plex Libraries

<img src="docs/images/settings-plex-libraries.webp" alt="Settings, Plex Libraries tab" width="620">

Matches each kind of title to a Plex library and to a folder inside your asset folder. Silo needs no library settings.

### Advanced

<img src="docs/images/settings-advanced.webp" alt="Settings, Advanced tab" width="620">

Cache sizes and the log level.

### About

<img src="docs/images/settings-about.webp" alt="Settings, About tab" width="620">

The version you are running, what's new, and credits. Tapping the version number in the title bar opens it too.

## Where files are saved

Names follow Kometa's asset folder layout:

```text
assets/
├── movies/
│   ├── Example Film (2024) {tmdb-12345}/
│   │   ├── poster.jpg
│   │   ├── backdrop.jpg
│   │   └── logo.png
│   └── Example Film Collection/
│       └── poster.jpg
└── shows/
    └── Example Show (2023) {tmdb-67890}/
        ├── poster.jpg
        ├── squareArt.jpg
        ├── Season01.jpg
        ├── Season01_background.jpg
        └── Season 01/
            └── S01E01.jpg
```

- `Season00` holds specials.
- TMDB backdrops are saved as `background`, and TMDB images can be `.png` or `.jpg`. Both names and types work.
- If two files fit the same place, such as `poster.png` and `poster.jpg`, the newest one is used.
- Collection folders use the collection's name only. A collection must already exist on the server before it can be updated.
- Season backdrops are saved for Kometa, but are not sent to Plex or Silo.

## Security

**This app is meant for a home network. Don't expose it to the internet.** It uses plain HTTP and one shared
password. For access away from home, use a VPN.

- Your keys stay on your server, in `.env` and in the config folder. Keep both private.
- Each address gets 10 sign-in attempts every 15 minutes. Behind Docker, several devices can share one address.
- You stay signed in for 30 days. Changing `APP_PASSWORD` signs everyone out.

### Skip the password at home

```dotenv
TRUSTED_NETWORKS=192.168.1.0/24
TRUSTED_NETWORKS_EXCLUDE=192.168.1.10
TRUSTED_HOSTNAMES=mediaserver,mediaserver.local
```

Browsers on that subnet then skip the sign-in page. Put the server's own address in `TRUSTED_NETWORKS_EXCLUDE`.
The router (the first address in the subnet) is always excluded.

- Everyone on the subnet gets full access, including guests if your guest Wi-Fi shares it.
- **Don't use this behind a reverse proxy.** Every visitor would appear to come from the proxy's address and skip
  the password.
- `localhost`, other Docker containers and VPN clients such as Tailscale still need the password.

## Updating and backups

```bash
git pull
docker compose up -d --build
```

Back up `.env` and the config folder (`./config` unless you changed it). The config folder holds your settings,
library choices, search history and scan history.

To see the logs, run `docker compose logs -f`. To stop the app, run `docker compose down`.

## Troubleshooting

| Problem | What to try |
|---|---|
| The page doesn't open | Run `docker compose ps`, check `HOST_PORT`, and check the server's firewall |
| "Required environment variable ... is missing" | Fill in that value in `.env`, then run `docker compose up -d` |
| "not writable" in the logs | Set `PUID` and `PGID` to the owner of the asset folder |
| "Too many attempts" when signing in | Wait 15 minutes, or run `docker compose restart` |
| The password is still asked for at home | Open the app by IP address, or add its name to `TRUSTED_HOSTNAMES` |
| "No media server is set up" in the logs | Set both values for Plex or for Silo in `.env`, then run `docker compose up -d` |
| Update Plex or Update Silo is missing | Set both the address and the token or key for that server |
| A title isn't found in Plex or Silo | In the update dialog, search that server with a different title or year |
| Plex shows no change after an update | If Plex has two copies of the title, empty the library's trash and update again |

## For developers

- **Server:** Swift with [Vapor](https://vapor.codes), in `Sources/App`. Images are processed with libvips.
- **Frontend:** [Svelte 5](https://svelte.dev) and Vite, in `frontend`.
- **HTTP API:** see [docs/API.md](docs/API.md).
- **Version:** set in `VERSION`, with its release notes in `frontend/src/lib/about.js`.

## Credits

<a href="https://www.themoviedb.org"><img src="frontend/public/tmdb-logo.svg" alt="TMDB" width="220"></a>

This product uses the TMDB API but is not endorsed or certified by TMDB.

Artwork also comes from [Mediux](https://mediux.io) and [ThePosterDB](https://theposterdb.com) and belongs to its
creators. The ThePosterDB integration follows the approach of
[artwork-curator](https://github.com/NakedRoboticCore/artwork-curator). Some icons are from
[Lucide](https://lucide.dev). This is an independent project, not affiliated with Plex, Silo or any of these services.

## Licence

Copyright (C) 2026 Ian Weatherburn.

Arya is free software under the [GNU Affero General Public License v3.0](LICENSE). You can use, change and share
it. If you share a changed version, or let others use one over a network, you must offer them its source code under the
same licence. By contributing, you agree that your contribution is licensed under the same terms.

Material from other projects is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
