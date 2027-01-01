# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""HTML 4.01 pages for Safari 2 on Mac OS X 10.4 Tiger.

Standard library only.
Design constraints:
- HTML 4.01 Transitional, UTF-8, tables, minimal inline CSS 2.1, no
  external assets, no modern CSS, no JSON.
- Everything except auto-advancing to the next track works without JavaScript.
- Escape ALL dynamic text with html.escape(..., quote=True).
- Player auto-refreshes every 5 s while waiting/loading (never on error or
  ready).  Shows "128 kbps" when only itag 140 was available.
"""

import html
from urllib.parse import urlencode

VALID_SEARCH_KINDS = ("songs", "videos", "albums")

DOCTYPE = (
    '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN" '
    '"http://www.w3.org/TR/html4/loose.dtd">'
)

STYLE = """
body {
  font-family: "Lucida Grande", Helvetica, Arial, sans-serif;
  font-size: 13px;
  color: #111111;
  background-color: #ffffff;
  margin: 12px 16px;
}
h1 { font-size: 18px; margin: 0 0 8px 0; }
h2 { font-size: 15px; margin: 14px 0 6px 0; }
a { color: #0044aa; }
table.list {
  border-collapse: collapse;
  width: 100%;
  margin-top: 8px;
}
table.list th, table.list td {
  border: 1px solid #cccccc;
  padding: 5px 8px;
  text-align: left;
  vertical-align: top;
}
table.list th {
  background-color: #eeeeee;
}
.topbar {
  background-color: #f2f4f8;
  border: 1px solid #ccd4e0;
  padding: 8px 10px;
  margin-bottom: 12px;
}
.notice {
  background-color: #fff3cd;
  border: 1px solid #d4a72c;
  padding: 8px 10px;
  margin: 10px 0;
}
.errbox {
  background-color: #fdecea;
  border: 1px solid #cc3333;
  padding: 10px 12px;
  margin: 10px 0;
}
.muted { color: #666666; }
.badge {
  background-color: #e8eef8;
  border: 1px solid #99b3dd;
  padding: 1px 5px;
  font-size: 11px;
}
.badge128 {
  background-color: #fff3cd;
  border: 1px solid #d4a72c;
  padding: 1px 5px;
  font-size: 11px;
}
.controls { margin: 12px 0; }
.controls a { margin-right: 14px; font-weight: bold; }
""".strip()


def esc(text):
    if text is None:
        return ""
    return html.escape(str(text), quote=True)


def format_duration(seconds):
    if seconds is None:
        return ""
    try:
        total = int(seconds)
    except (TypeError, ValueError):
        return ""
    if total < 0:
        return ""
    mins, secs = divmod(total, 60)
    hours, mins = divmod(mins, 60)
    if hours:
        return "%d:%02d:%02d" % (hours, mins, secs)
    return "%d:%02d" % (mins, secs)


def _page_shell(title, body_html, account_name=None, refresh_seconds=None):
    refresh_tag = ""
    if refresh_seconds:
        refresh_tag = (
            '\n<meta http-equiv="refresh" content="%d">' % int(refresh_seconds)
        )
    signed_in = ""
    if account_name:
        signed_in = (
            ' &nbsp;|&nbsp; Signed in as <b>%s</b>' % esc(account_name)
        )
    return (
        '%(doctype)s\n'
        '<html>\n'
        '<head>\n'
        '<meta http-equiv="Content-Type" content="text/html; charset=utf-8">'
        '%(refresh)s\n'
        '<title>%(title)s</title>\n'
        '<style type="text/css">\n%(style)s\n</style>\n'
        '</head>\n'
        '<body>\n'
        '<div class="topbar">'
        '<a href="/"><b>Sunflower</b></a>'
        ' &nbsp;|&nbsp; <a href="/drop/apps/">Get the apps</a>%(signed_in)s'
        '</div>\n'
        '%(body)s\n'
        '</body>\n'
        '</html>\n'
    ) % {
        "doctype": DOCTYPE,
        "refresh": refresh_tag,
        "title": esc(title),
        "style": STYLE,
        "signed_in": signed_in,
        "body": body_html,
    }


def _search_form(query="", kind="songs"):
    opts = []
    for value, label in (("songs", "Songs"), ("albums", "Albums"),
                         ("videos", "Videos")):
        sel = ' selected="selected"' if kind == value else ""
        opts.append('<option value="%s"%s>%s</option>' % (value, sel, label))
    return (
        '<form method="get" action="/search">\n'
        '<table><tr>\n'
        '<td><input type="text" name="q" size="36" maxlength="200" '
        'value="%(q)s"></td>\n'
        '<td><select name="kind">%(opts)s</select></td>\n'
        '<td><input type="submit" value="Search"></td>\n'
        '</tr></table>\n'
        '</form>\n'
    ) % {"q": esc(query), "opts": "".join(opts)}


def render_home(account_name, login_state, playlists, error=None):
    parts = ["<h1>YouTube Music</h1>", _search_form()]

    if error is not None:
        parts.append(
            '<div class="errbox"><b>%s:</b> %s</div>'
            % (esc(error.get("code", "error")),
               esc(error.get("message", "")))
        )
    elif login_state == "login_required":
        parts.append(
            '<div class="errbox"><b>Sign in again:</b> '
            'YouTube no longer accepts the Pi\'s login. On the Pi, '
            'run ./setup.sh login.</div>'
        )
    elif login_state == "signed_out":
        parts.append(
            '<div class="notice">Playlists need a login. Use Search above '
            'to play songs, or run ./setup.sh login on the Pi.</div>'
        )

    parts.append(
        '<h2>Playlists &nbsp; <small><a href="/?refresh=1">Reload</a>'
        '</small></h2>'
    )
    if playlists:
        rows = [
            '<table class="list">',
            '<tr><th>Playlist</th><th width="80">Tracks</th></tr>',
        ]
        for pl in playlists:
            href = "/playlist?" + urlencode({"id": pl["id"]})
            count = str(pl["count"]) if "count" in pl else ""
            rows.append(
                '<tr><td><a href="%s">%s</a></td><td>%s</td></tr>'
                % (esc(href), esc(pl["title"]), esc(count))
            )
        rows.append("</table>")
        parts.append("\n".join(rows))
    elif error is None and login_state not in ("login_required", "signed_out"):
        parts.append('<p class="muted">No playlists found.</p>')

    return _page_shell("g4music", "\n".join(parts), account_name=account_name)


def render_playlist(playlist, page=1, per_page=100, account_name=None):
    tracks = playlist.get("tracks") or []
    total = len(tracks)
    total_pages = max(1, (total + per_page - 1) // per_page)
    page = max(1, min(int(page), total_pages))
    start = (page - 1) * per_page
    end = min(total, start + per_page)
    pid = playlist["id"]

    reload_href = "/playlist?" + urlencode({"id": pid, "refresh": "1"})
    parts = [
        '<h1>%s</h1>' % esc(playlist.get("title") or pid),
        '<p><a href="/">Home</a> &nbsp;|&nbsp; '
        '<a href="%s">Reload</a> &nbsp;|&nbsp; '
        '%d track(s), page %d of %d</p>'
        % (esc(reload_href), total, page, total_pages),
    ]

    nav = _pager_html(pid, page, total_pages)
    if nav:
        parts.append(nav)

    rows = [
        '<table class="list">',
        '<tr><th width="40">#</th><th>Title</th><th>Artist</th>'
        '<th>Album</th><th width="60">Time</th><th width="60">Cache</th></tr>',
    ]
    for idx in range(start, end):
        t = tracks[idx]
        num = idx + 1
        dur = format_duration(t.get("duration"))
        cached = '<span class="badge">Ready</span>' if t.get("cached") else ""
        if t.get("playable", True):
            href = "/play?" + urlencode({
                "id": t["id"],
                "pl": pid,
                "pos": str(idx),
            })
            title_cell = '<a href="%s">%s</a>' % (esc(href), esc(t["title"]))
        else:
            title_cell = '<span class="muted">%s (unavailable)</span>' % esc(
                t["title"])
        rows.append(
            '<tr><td>%d</td><td>%s</td><td>%s</td><td>%s</td>'
            '<td>%s</td><td>%s</td></tr>'
            % (num, title_cell, esc(t.get("artist", "")),
               esc(t.get("album", "")), esc(dur), cached)
        )
    rows.append("</table>")
    parts.append("\n".join(rows))

    if nav:
        parts.append(nav)

    return _page_shell(
        playlist.get("title") or "Playlist",
        "\n".join(parts),
        account_name=account_name,
    )


def _pager_html(playlist_id, page, total_pages):
    if total_pages <= 1:
        return ""
    links = []
    if page > 1:
        prev_href = "/playlist?" + urlencode({
            "id": playlist_id, "page": str(page - 1)})
        links.append('<a href="%s">&laquo; Previous 100</a>' % esc(prev_href))
    if page < total_pages:
        next_href = "/playlist?" + urlencode({
            "id": playlist_id, "page": str(page + 1)})
        links.append('<a href="%s">Next 100 &raquo;</a>' % esc(next_href))
    return '<p>' + " &nbsp;|&nbsp; ".join(links) + '</p>'


def render_search(query, kind, results, account_name=None, error=None):
    parts = [
        '<h1>Search</h1>',
        _search_form(query=query, kind=kind),
    ]
    if error is not None:
        parts.append(
            '<div class="errbox"><b>%s:</b> %s</div>'
            % (esc(error.get("code", "error")), esc(error.get("message", "")))
        )
    elif not results:
        parts.append('<p class="muted">No results for "%s".</p>' % esc(query))
    elif kind == "albums":
        rows = [
            '<table class="list">',
            '<tr><th>Album</th><th>Artist</th><th width="60">Year</th></tr>',
        ]
        for alb in results:
            href = "/playlist?" + urlencode({"id": alb["id"]})
            rows.append(
                '<tr><td><a href="%s">%s</a></td><td>%s</td><td>%s</td></tr>'
                % (esc(href), esc(alb["title"]), esc(alb.get("artist", "")),
                   esc(alb.get("year", "")))
            )
        rows.append("</table>")
        parts.append("\n".join(rows))
    else:
        rows = [
            '<table class="list">',
            '<tr><th>Title</th><th>Artist</th><th>Album</th>'
            '<th width="60">Time</th><th width="60">Cache</th></tr>',
        ]
        for idx, t in enumerate(results):
            dur = format_duration(t.get("duration"))
            cached = ('<span class="badge">Ready</span>'
                      if t.get("cached") else "")
            if t.get("playable", True):
                next_ids = [
                    r["id"] for r in results[idx + 1:idx + 3]
                    if r.get("playable", True)
                ]
                params = {"id": t["id"]}
                if next_ids:
                    params["next"] = ",".join(next_ids)
                href = "/play?" + urlencode(params)
                title_cell = '<a href="%s">%s</a>' % (
                    esc(href), esc(t["title"]))
            else:
                title_cell = '<span class="muted">%s</span>' % esc(t["title"])
            rows.append(
                '<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td>'
                '<td>%s</td></tr>'
                % (title_cell, esc(t.get("artist", "")),
                   esc(t.get("album", "")), esc(dur), cached)
            )
        rows.append("</table>")
        parts.append("\n".join(rows))

    return _page_shell(
        "Search: %s" % query if query else "Search",
        "\n".join(parts),
        account_name=account_name,
    )


def render_player(track_state, meta=None, prev_url=None, next_url=None,
                  retry_url=None, back_url="/", back_label="Home",
                  account_name=None):
    """Render the Safari 2 player page for waiting, loading, ready, or error."""
    vid = track_state["id"]
    state = track_state.get("state", "waiting")
    info = {}
    if isinstance(meta, dict):
        info.update(meta)
    for key in ("title", "artist", "album", "duration", "itag", "kbps", "size",
                "url", "m3u_url", "cover_url"):
        if key in track_state and track_state[key] is not None:
            info[key] = track_state[key]

    title = info.get("title") or vid
    artist = info.get("artist") or ""
    album = info.get("album") or ""
    dur = format_duration(info.get("duration"))

    nav_links = ['<a href="%s">&laquo; %s</a>' % (esc(back_url), esc(back_label))]
    if prev_url:
        nav_links.append('<a href="%s">Previous</a>' % esc(prev_url))
    if next_url:
        nav_links.append('<a href="%s">Next</a>' % esc(next_url))

    parts = [
        '<p class="controls">%s</p>' % " &nbsp;|&nbsp; ".join(nav_links),
        '<h1>%s</h1>' % esc(title),
    ]
    sub_bits = [b for b in (artist, album, dur) if b]
    if sub_bits:
        parts.append('<p class="muted">%s</p>' % esc(" — ".join(sub_bits)))

    refresh_seconds = None
    if state in ("waiting", "loading"):
        refresh_seconds = 5
        if state == "loading":
            elapsed = int(track_state.get("elapsed", 0))
            parts.append(
                '<div class="notice"><b>Loading track...</b> '
                '%d s elapsed (about 45 s is normal). '
                'This page reloads automatically every 5 seconds.</div>'
                % elapsed
            )
        else:
            parts.append(
                '<div class="notice"><b>Waiting in queue...</b> '
                'This page reloads automatically every 5 seconds.</div>'
            )
    elif state == "error":
        err = track_state.get("error") or {}
        retry_html = ""
        if retry_url:
            retry_html = (
                ' <p><a href="%s"><b>Try again</b></a></p>' % esc(retry_url)
            )
        parts.append(
            '<div class="errbox"><b>%s:</b> %s%s</div>'
            % (esc(err.get("code", "error")),
               esc(err.get("message", "Could not load track.")),
               retry_html)
        )
    elif state == "ready":
        audio_url = info.get("url") or ("/media/%s.m4a" % vid)
        m3u_url = info.get("m3u_url") or ("/media/%s.m3u" % vid)
        cover_url = info.get("cover_url")
        itag = info.get("itag")
        kbps = info.get("kbps")

        quality_html = ""
        if itag == "140":
            quality_html = ' <span class="badge128">128 kbps</span>'
        elif itag == "141":
            quality_html = ' <span class="badge">256 kbps</span>'
        elif kbps:
            quality_html = ' <span class="badge">%d kbps</span>' % int(kbps)

        cover_cell = ""
        if cover_url:
            cover_cell = (
                '<td valign="top" width="212">'
                '<img src="%s" width="200" height="200" alt="Cover" border="0">'
                '</td>' % esc(cover_url)
            )
        player_cell = (
            '<td valign="top">'
            '<p>Audio:%(quality)s</p>'
            '<embed id="qtplayer" name="qtplayer" '
            'src="%(audio)s" qtsrc="%(audio)s" type="audio/x-m4a" '
            'width="320" height="24" autoplay="true" controller="true" '
            'enablejavascript="true">'
            '<p class="controls">'
            '<a href="%(m3u)s">Open in iTunes</a>'
            '</p>'
            '</td>'
        ) % {
            "quality": quality_html,
            "audio": esc(audio_url),
            "m3u": esc(m3u_url),
        }
        parts.append(
            '<table cellpadding="4" cellspacing="0"><tr>%s%s</tr></table>'
            % (cover_cell, player_cell)
        )
        if next_url:
            parts.append(_qt_autoadvance_script(next_url))

    return _page_shell(
        title,
        "\n".join(parts),
        account_name=account_name,
        refresh_seconds=refresh_seconds,
    )


def _qt_autoadvance_script(next_url):
    """ES3-compatible QuickTime 7 polling script for Safari 2."""
    # next_url is constructed solely from validated ASCII IDs/ints, still
    # escape quotes/backslashes defensively.
    safe_js = (
        next_url.replace("\\", "\\\\")
                .replace('"', '\\"')
                .replace("<", "\\x3c")
    )
    return (
        '<script type="text/javascript">\n'
        '<!--\n'
        '(function() {\n'
        '  var nextUrl = "%s";\n'
        '  var started = false;\n'
        '  var timer = null;\n'
        '  function checkEnd() {\n'
        '    var p = document.getElementById("qtplayer");\n'
        '    if (!p && document.embeds) { p = document.embeds["qtplayer"]; }\n'
        '    if (!p) { return; }\n'
        '    try {\n'
        '      var dur = p.GetDuration();\n'
        '      var cur = p.GetTime();\n'
        '      var rate = p.GetRate();\n'
        '      if (cur > 0 || rate > 0) { started = true; }\n'
        '      if (started && dur > 0 && cur >= dur && rate === 0) {\n'
        '        clearInterval(timer);\n'
        '        window.location.href = nextUrl;\n'
        '      }\n'
        '    } catch (e) {}\n'
        '  }\n'
        '  timer = setInterval(checkEnd, 1000);\n'
        '})();\n'
        '//-->\n'
        '</script>' % safe_js
    )


def render_error(code, message, title="Error", back_url="/"):
    body = (
        '<h1>%s</h1>'
        '<div class="errbox"><b>%s:</b> %s</div>'
        '<p><a href="%s">Back to Home</a></p>'
    ) % (esc(title), esc(code), esc(message), esc(back_url))
    return _page_shell(title, body)
