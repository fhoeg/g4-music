# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/songmatch.py (acceptance criterion A2: >=30 fixed cases)."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import songmatch


def _tr(vid, title, artist, duration=240, album="Album", playable=True):
    return {
        "id": vid,
        "title": title,
        "artist": artist,
        "album": album,
        "duration": duration,
        "playable": playable,
        "cached": False,
    }


class SongMatchFixedCasesTests(unittest.TestCase):
    """36 fixed song-matching cases covering A2."""

    def test_01_exact_match(self):
        cands = [_tr("V0000000001", "Take Five", "Dave Brubeck", 324)]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_02_invented_brubeck_song_rejected_despite_real_brubeck_hits(self):
        cands = [
            _tr("V0000000001", "Take Five", "The Dave Brubeck Quartet", 324),
            _tr("V0000000002", "Blue Rondo a la Turk", "The Dave Brubeck Quartet", 404),
            _tr("V0000000003", "Strange Meadow Lark", "Dave Brubeck", 442),
        ]
        self.assertIsNone(
            songmatch.match_track("Dave Brubeck", "Midnight Waltz in Blue", cands)
        )

    def test_03_case_insensitive(self):
        cands = [_tr("V0000000001", "SO WHAT", "MILES DAVIS", 562)]
        m = songmatch.match_track("miles davis", "so what", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_04_accents_french_and_spanish(self):
        cands = [_tr("V0000000001", "Café del Mar", "José Padilla", 310)]
        m = songmatch.match_track("Jose Padilla", "Cafe del Mar", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_05_accents_german_umlauts_and_eszett(self):
        cands = [_tr("V0000000001", "Straße der Träume", "Künstler Über", 260)]
        m = songmatch.match_track("Kunstler Uber", "Strasse der Traume", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_06_nordic_special_letters(self):
        cands = [_tr("V0000000001", "Sæglópur", "Sigur Rós", 458)]
        m = songmatch.match_track("Sigur Ros", "Saeglopur", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_07_punctuation_and_apostrophes(self):
        cands = [_tr("V0000000001", "Don\u2019t Stop Me Now!", "Queen", 209)]
        m = songmatch.match_track("Queen", "Dont Stop Me Now", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_08_brackets_remastered_ignored(self):
        cands = [_tr("V0000000001", "Take Five (2011 Remaster)", "Dave Brubeck", 324)]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_09_dash_remastered_suffix_ignored(self):
        cands = [_tr("V0000000001", "So What - Remastered 1997", "Miles Davis", 562)]
        m = songmatch.match_track("Miles Davis", "So What", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_10_square_brackets_ignored(self):
        cands = [_tr("V0000000001", "Blue in Green [Stereo Version]", "Miles Davis", 337)]
        m = songmatch.match_track("Miles Davis", "Blue in Green", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_11_feat_in_candidate_title_ignored(self):
        cands = [_tr("V0000000001", "Get Lucky (feat. Pharrell Williams)", "Daft Punk", 369)]
        m = songmatch.match_track("Daft Punk", "Get Lucky", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_12_feat_in_query_title_ignored(self):
        cands = [_tr("V0000000001", "Get Lucky", "Daft Punk, Pharrell Williams", 369)]
        m = songmatch.match_track("Daft Punk", "Get Lucky feat. Pharrell Williams", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_13_ft_dot_ignored(self):
        cands = [_tr("V0000000001", "Stan ft. Dido", "Eminem", 404)]
        m = songmatch.match_track("Eminem", "Stan", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_14_quartet_and_the_ignored_in_artist(self):
        cands = [_tr("V0000000001", "Take Five", "The Dave Brubeck Quartet", 324)]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_15_trio_ignored_in_artist(self):
        cands = [_tr("V0000000001", "Waltz for Debby", "Bill Evans Trio", 420)]
        m = songmatch.match_track("Bill Evans", "Waltz for Debby", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_16_orchestra_ignored_in_artist(self):
        cands = [_tr("V0000000001", "Take the A Train", "Duke Ellington and His Orchestra", 178)]
        m = songmatch.match_track("Duke Ellington", "Take the A Train", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_17_quartet_alone_does_not_match_different_artist(self):
        cands = [_tr("V0000000001", "Autumn Leaves", "The Miles Davis Quartet", 360)]
        self.assertIsNone(
            songmatch.match_track("The Dave Brubeck Quartet", "Autumn Leaves", cands)
        )

    def test_18_same_title_by_another_artist_rejected(self):
        cands = [_tr("V0000000001", "Take Five", "George Benson", 345)]
        self.assertIsNone(songmatch.match_track("Dave Brubeck", "Take Five", cands))

    def test_19_trio_alone_does_not_match_different_trio(self):
        cands = [_tr("V0000000001", "Someday My Prince Will Come", "Oscar Peterson Trio", 300)]
        self.assertIsNone(
            songmatch.match_track("Bill Evans Trio", "Someday My Prince Will Come", cands)
        )

    def test_20_prefer_studio_over_live_when_live_not_requested(self):
        cands = [
            _tr("V0000000001", "Take Five (Live at Carnegie Hall)", "Dave Brubeck", 430),
            _tr("V0000000002", "Take Five", "Dave Brubeck", 324),
        ]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000002")

    def test_21_prefer_live_when_live_requested(self):
        cands = [
            _tr("V0000000001", "Take Five", "Dave Brubeck", 324),
            _tr("V0000000002", "Take Five (Live)", "Dave Brubeck", 430),
        ]
        m = songmatch.match_track("Dave Brubeck", "Take Five (Live)", cands)
        self.assertEqual(m["id"], "V0000000002")

    def test_22_prefer_original_over_karaoke(self):
        cands = [
            _tr("V0000000001", "My Way (Karaoke Version)", "Frank Sinatra", 275),
            _tr("V0000000002", "My Way", "Frank Sinatra", 276),
        ]
        m = songmatch.match_track("Frank Sinatra", "My Way", cands)
        self.assertEqual(m["id"], "V0000000002")

    def test_23_prefer_original_over_cover_and_tribute(self):
        cands = [
            _tr("V0000000001", "Take Ten (Tribute)", "Paul Desmond", 190),
            _tr("V0000000002", "Take Ten (Acoustic Cover)", "Paul Desmond", 190),
            _tr("V0000000003", "Take Ten", "Paul Desmond", 190),
        ]
        m = songmatch.match_track("Paul Desmond", "Take Ten", cands)
        self.assertEqual(m["id"], "V0000000003")

    def test_24_live_in_album_name_penalized(self):
        cands = [
            _tr("V0000000001", "Waltz for Debby", "Bill Evans", 420,
                album="Live at the Village Vanguard"),
            _tr("V0000000002", "Waltz for Debby", "Bill Evans", 420,
                album="Waltz for Debby"),
        ]
        m = songmatch.match_track("Bill Evans", "Waltz for Debby", cands)
        self.assertEqual(m["id"], "V0000000002")

    def test_25_word_boundary_alive_not_treated_as_live(self):
        cands = [
            _tr("V0000000001", "Stayin' Alive", "Bee Gees", 285),
            _tr("V0000000002", "Stayin' Alive (Live)", "Bee Gees", 310),
        ]
        m = songmatch.match_track("Bee Gees", "Stayin' Alive", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_26_unplayable_track_skipped(self):
        cands = [
            _tr("V0000000001", "Take Five", "Dave Brubeck", 324, playable=False),
            _tr("V0000000002", "Take Five", "Dave Brubeck", 324, playable=True),
        ]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000002")

    def test_27_only_unplayable_returns_none(self):
        cands = [_tr("V0000000001", "Take Five", "Dave Brubeck", 324, playable=False)]
        self.assertIsNone(songmatch.match_track("Dave Brubeck", "Take Five", cands))

    def test_28_too_short_under_30s_rejected(self):
        cands = [_tr("V0000000001", "Short Interlude", "Jazz Artist", 29)]
        self.assertIsNone(songmatch.match_track("Jazz Artist", "Short Interlude", cands))

    def test_29_exact_30s_accepted(self):
        cands = [_tr("V0000000001", "Short Interlude", "Jazz Artist", 30)]
        m = songmatch.match_track("Jazz Artist", "Short Interlude", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_30_too_long_over_20min_rejected(self):
        cands = [_tr("V0000000001", "Long Jam", "Miles Davis", 1201)]
        self.assertIsNone(songmatch.match_track("Miles Davis", "Long Jam", cands))

    def test_31_exact_20min_accepted(self):
        cands = [_tr("V0000000001", "Long Jam", "Miles Davis", 1200)]
        m = songmatch.match_track("Miles Davis", "Long Jam", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_32_missing_duration_rejected(self):
        cands = [{"id": "V0000000001", "title": "Take Five",
                  "artist": "Dave Brubeck", "playable": True}]
        self.assertIsNone(songmatch.match_track("Dave Brubeck", "Take Five", cands))

    def test_33_leading_the_optional_in_title(self):
        cands = [_tr("V0000000001", "The Girl from Ipanema", "Stan Getz, Joao Gilberto", 315)]
        m = songmatch.match_track("Stan Getz", "Girl from Ipanema", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_34_ampersand_matches_and(self):
        cands = [_tr("V0000000001", "Sound of Silence", "Simon & Garfunkel", 185)]
        m = songmatch.match_track("Simon and Garfunkel", "The Sound of Silence", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_35_similar_but_different_title_rejected(self):
        cands = [_tr("V0000000001", "Take Five", "Paul Desmond", 324)]
        self.assertIsNone(songmatch.match_track("Paul Desmond", "Take Ten", cands))

    def test_36_all_brackets_title_still_matches(self):
        cands = [_tr("V0000000001", "(Sittin' On) The Dock of the Bay", "Otis Redding", 163)]
        m = songmatch.match_track("Otis Redding", "Sittin' On The Dock of the Bay", cands)
        self.assertEqual(m["id"], "V0000000001")

    def test_37_composer_surname_prefix_stripped_when_matching_artist(self):
        cands = [
            _tr("V0000000001", "Beethoven: Moonlight Sonata", "Ludwig van Beethoven", 360),
        ]
        m = songmatch.match_track("Ludwig van Beethoven", "Moonlight Sonata", cands)
        self.assertEqual(m["id"], "V0000000001")

        cands_bach = [
            _tr("V0000000002", "J.S. Bach: Goldberg Variations", "Johann Sebastian Bach", 290),
        ]
        m2 = songmatch.match_track("Johann Sebastian Bach", "Goldberg Variations", cands_bach)
        self.assertEqual(m2["id"], "V0000000002")

        cands_chopin = [
            _tr("V0000000003", "Chopin: Nocturne in E-Flat Major", "Frédéric Chopin", 270),
        ]
        m3 = songmatch.match_track("Frederic Chopin", "Nocturne in E-Flat Major", cands_chopin)
        self.assertEqual(m3["id"], "V0000000003")

        # Full-width colon prefix with non-Latin composer
        cands_cjk = [
            _tr("V0000000004", "久石譲：Summer", "久石譲", 150),
        ]
        m4 = songmatch.match_track("久石譲", "Summer", cands_cjk)
        self.assertEqual(m4["id"], "V0000000004")

        # Unrelated composer prefix must NOT be stripped
        cands_wrong = [
            _tr("V0000000005", "Mozart: Moonlight Sonata", "Ludwig van Beethoven", 360),
        ]
        self.assertIsNone(
            songmatch.match_track("Ludwig van Beethoven", "Moonlight Sonata", cands_wrong)
        )

    def test_38_non_latin_titles_and_artists_match_and_distinct_cache_keys(self):
        # Japanese (Kanji/Hiragana/Katakana + full-width brackets)
        cands_jp = [
            _tr("V0000000001", "夜に駆ける（2020 Remaster）", "YOASOBI", 261),
            _tr("V0000000002", "群青", "YOASOBI", 248),
        ]
        m = songmatch.match_track("YOASOBI", "夜に駆ける", cands_jp)
        self.assertEqual(m["id"], "V0000000001")

        # Japanese dakuten preserved (ガ != カ)
        cands_dak = [_tr("V0000000003", "カッツだぜ", "ウルフルズ", 220)]
        self.assertIsNone(songmatch.match_track("ウルフルズ", "ガッツだぜ", cands_dak))

        # Cyrillic (case-insensitive)
        cands_ru = [_tr("V0000000004", "КАЛИНКА", "Хор Александрова", 240)]
        m_ru = songmatch.match_track("Хор Александрова", "Калинка", cands_ru)
        self.assertEqual(m_ru["id"], "V0000000004")

        # Korean Hangul
        cands_ko = [_tr("V0000000005", "강남스타일", "싸이", 219)]
        m_ko = songmatch.match_track("싸이", "강남스타일", cands_ko)
        self.assertEqual(m_ko["id"], "V0000000005")

        # Greek (accents & final sigma folded)
        cands_gr = [_tr("V0000000006", "Αθήνα", "Μάνος Χατζιδάκις", 210)]
        m_gr = songmatch.match_track("Μανος Χατζιδακις", "Αθηνα", cands_gr)
        self.assertEqual(m_gr["id"], "V0000000006")

        # Devanagari (vowel marks preserved)
        cands_hi = [_tr("V0000000007", "नमस्ते", "अरिजीत सिंह", 230)]
        m_hi = songmatch.match_track("अरिजीत सिंह", "नमस्ते", cands_hi)
        self.assertEqual(m_hi["id"], "V0000000007")

        # Distinct cache keys for different non-Latin songs
        k1 = songmatch.normalize_cache_key("YOASOBI", "夜に駆ける")
        k2 = songmatch.normalize_cache_key("YOASOBI", "群青")
        self.assertNotEqual(k1, k2)
        self.assertTrue(k1[1])
        self.assertTrue(k2[1])

    def test_39_tiny_promo_cut_rejected_when_normal_length_match_exists(self):
        # 35s promo cut first, 324s full track second -> full track wins
        cands = [
            _tr("V0000000001", "Take Five", "Dave Brubeck", 35),
            _tr("V0000000002", "Take Five", "Dave Brubeck", 324),
        ]
        m = songmatch.match_track("Dave Brubeck", "Take Five", cands)
        self.assertEqual(m["id"], "V0000000002")

        # 75s cut vs 300s full song (75*2 <= 300) -> full track wins
        cands2 = [
            _tr("V0000000001", "Blue in Green", "Miles Davis", 75),
            _tr("V0000000002", "Blue in Green", "Miles Davis", 300),
        ]
        m2 = songmatch.match_track("Miles Davis", "Blue in Green", cands2)
        self.assertEqual(m2["id"], "V0000000002")

        # 40s promo cut vs 210s live track -> real song beats promo snippet
        cands3 = [
            _tr("V0000000001", "So What", "Miles Davis", 40),
            _tr("V0000000002", "So What (Live)", "Miles Davis", 210),
        ]
        m3 = songmatch.match_track("Miles Davis", "So What", cands3)
        self.assertEqual(m3["id"], "V0000000002")

        # Normal album version (180s) still beats longer version (260s) if earlier
        cands4 = [
            _tr("V0000000001", "Take Ten", "Paul Desmond", 180),
            _tr("V0000000002", "Take Ten", "Paul Desmond", 260),
        ]
        m4 = songmatch.match_track("Paul Desmond", "Take Ten", cands4)
        self.assertEqual(m4["id"], "V0000000001")

        # 40s track vs 210s karaoke (unrequested) -> does not pick karaoke
        cands5 = [
            _tr("V0000000001", "Interlude", "Dave Brubeck", 40),
            _tr("V0000000002", "Interlude (Karaoke)", "Dave Brubeck", 210),
        ]
        m5 = songmatch.match_track("Dave Brubeck", "Interlude", cands5)
        self.assertEqual(m5["id"], "V0000000001")


if __name__ == "__main__":
    unittest.main()
