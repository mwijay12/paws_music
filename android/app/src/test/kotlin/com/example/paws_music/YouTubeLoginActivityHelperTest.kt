package com.example.paws_music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class YouTubeLoginActivityHelperTest {
    @Test
    fun isAllowedLoginHostAcceptsAllowlistedAndRegionalGoogleAuthHosts() {
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("accounts.google.com"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("MUSIC.YOUTUBE.COM"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("accounts.youtube.com"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("gds.google.com"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("www.google.com"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("accounts.google.com.vn"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("www.google.com.vn"))
        assertTrue(YouTubeLoginActivity.isAllowedLoginHost("accounts.google.co.uk"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("evil-youtube.com"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("music.youtube.com.evil.org"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("accounts.google.com.evil.org"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("accounts.google.evil.com"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("evil.accounts.google.com"))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost(null))
        assertFalse(YouTubeLoginActivity.isAllowedLoginHost("   "))
    }

    @Test
    fun hasRequiredAuthCookiesDetectsNonEmptySessionTokens() {
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("VISITOR_INFO1_LIVE=x; SAPISID=abc123"))
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("__Secure-3PAPISID=xyz"))
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("__Secure-1PAPISID=tok"))
        assertFalse(YouTubeLoginActivity.hasRequiredAuthCookies("SAPISID=; YSC=123"))
        assertFalse(YouTubeLoginActivity.hasRequiredAuthCookies("PREF=tz=UTC; YSC=123"))
        assertFalse(YouTubeLoginActivity.hasRequiredAuthCookies(""))
        assertFalse(YouTubeLoginActivity.hasRequiredAuthCookies(null))
    }

    @Test
    fun mergeCookieHeadersPrefersPrimaryAndSkipsEmptyValues() {
        val merged = YouTubeLoginActivity.mergeCookieHeaders(
            "SAPISID=primary_sapi; PREF=tz=UTC; EMPTY=",
            "SAPISID=secondary_sapi; __Secure-3PAPISID=sec_3p; YSC=abc"
        )
        assertEquals(
            "SAPISID=primary_sapi; PREF=tz=UTC; __Secure-3PAPISID=sec_3p; YSC=abc",
            merged
        )
        assertEquals(
            "SID=s1",
            YouTubeLoginActivity.mergeCookieHeaders(null, "SID=s1")
        )
        assertEquals("", YouTubeLoginActivity.mergeCookieHeaders("", "  "))
    }

    @Test
    fun normalizeAuthUserAcceptsNumericSessionIndexAndFallsBackToZero() {
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser("0"))
        assertEquals("2", YouTubeLoginActivity.normalizeAuthUser(" 2 "))
        assertEquals("12", YouTubeLoginActivity.normalizeAuthUser("12"))
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser(""))
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser("   "))
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser(null))
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser("abc"))
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser("-1"))
    }

    @Test
    fun isAllowedLoginHostAcceptsAllAllowlistedDomainsAndRegionalCcTlds() {
        val allowlisted = listOf(
            "google.com",
            "www.google.com",
            "accounts.google.com",
            "gds.google.com",
            "myaccount.google.com",
            "consent.google.com",
            "ogs.google.com",
            "signin.google.com",
            "play.google.com",
            "families.google.com",
            "youtube.com",
            "www.youtube.com",
            "m.youtube.com",
            "music.youtube.com",
            "accounts.youtube.com",
            "consent.youtube.com",
            "gstatic.com",
            "ssl.gstatic.com",
            "accounts.gstatic.com"
        )
        for (host in allowlisted) {
            assertTrue("Expected allowlisted host '$host'", YouTubeLoginActivity.isAllowedLoginHost(host))
            assertTrue(
                "Expected trimmed uppercase allowlisted host '$host'",
                YouTubeLoginActivity.isAllowedLoginHost("  ${host.uppercase()}  ")
            )
        }

        val regional = listOf(
            "accounts.google.de",
            "consent.google.co.jp",
            "myaccount.google.com.br",
            "gds.google.fr",
            "www.google.co.in"
        )
        for (host in regional) {
            assertTrue("Expected regional host '$host'", YouTubeLoginActivity.isAllowedLoginHost(host))
        }
    }

    @Test
    fun isAllowedLoginHostRejectsLookalikesIpLiteralsSchemesTrailingDotsAndControlChars() {
        val rejected = listOf(
            // Evil lookalikes & subdomain spoofs
            "accounts.google.com.evil.com",
            "notyoutube.com",
            "fakeyoutube.com",
            "youtube.com.attacker.net",
            "google.com.evil.io",
            "music-youtube.com",
            "evil.google.co.uk",
            "accounts.google.comm",
            "accounts.google.12",
            "accounts.google.co.uk.evil.com",
            "play.google.co.uk",
            // IP literals
            "127.0.0.1",
            "192.168.1.1",
            "10.0.0.1",
            "[::1]",
            "::1",
            "0x7f000001",
            // Schemes & full URLs instead of bare host
            "javascript:",
            "javascript:alert(1)",
            "file://",
            "file:///etc/passwd",
            "data:text/html,hi",
            "about:blank",
            "http://accounts.google.com",
            "https://accounts.google.com",
            // Trailing dots, ports, paths, userinfo, CRLF, empty
            "accounts.google.com.",
            "music.youtube.com.",
            "accounts.google.com:443",
            "accounts.google.com/ServiceLogin",
            "user@accounts.google.com",
            "accounts.google.com\r\nevil.com",
            ""
        )
        for (host in rejected) {
            assertFalse(
                "Expected rejected host '$host'",
                YouTubeLoginActivity.isAllowedLoginHost(host)
            )
        }
    }

    @Test
    fun mergeCookieHeadersMergesMultipleDomainsPreservesEqualsInValuesAndDeduplicates() {
        // Mirrors tryCompleteLogin chaining music.youtube.com -> youtube.com -> accounts.youtube.com.
        val ytmCookies = "  SAPISID = sapi_ytm ; PREF = tz=Asia.Ho_Chi_Minh&f6=400 ; TOKEN = abc123== "
        val youtubeCookies = "SAPISID=sapi_yt; SID=sid_yt; MULTI=a=b=c; SID=sid_yt_duplicate"
        val accountsCookies = "SID=sid_acc; __Secure-3PAPISID=3p_acc; ; ; =orphan; NOEQUALS; BLANK=   "

        val merged = YouTubeLoginActivity.mergeCookieHeaders(
            YouTubeLoginActivity.mergeCookieHeaders(ytmCookies, youtubeCookies),
            accountsCookies
        )

        assertEquals(
            "SAPISID=sapi_ytm; PREF=tz=Asia.Ho_Chi_Minh&f6=400; TOKEN=abc123==; SID=sid_yt; MULTI=a=b=c; __Secure-3PAPISID=3p_acc",
            merged
        )

        // Later value in primary overwrites earlier primary value; primary always beats secondary.
        val primaryDedup = YouTubeLoginActivity.mergeCookieHeaders(
            "SAPISID=old; SAPISID=new",
            "SAPISID=from_secondary"
        )
        assertEquals("SAPISID=new", primaryDedup)

        // Blank/null handling in both positions.
        assertEquals("SAPISID=only_primary", YouTubeLoginActivity.mergeCookieHeaders("SAPISID=only_primary", null))
        assertEquals("SAPISID=only_primary", YouTubeLoginActivity.mergeCookieHeaders("SAPISID=only_primary", "   "))
        assertEquals("", YouTubeLoginActivity.mergeCookieHeaders(null, null))
    }

    @Test
    fun hasRequiredAuthCookiesValidatesCombinationsAndRejectsPartialOrMalformedCookies() {
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("SID=sid_val; __Secure-3PAPISID=p3_val"))
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("SID=sid_val; SAPISID=sapi_val"))
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("SID=sid_val; __Secure-1PAPISID=p1=val=="))
        assertTrue(YouTubeLoginActivity.hasRequiredAuthCookies("  SAPISID = trimmed_token  "))

        val invalidHeaders = listOf(
            "SID=only_sid_without_papisid",
            "HSID=1; SSID=2; APISID=3; SID=4",
            "sapisid=lowercase_name_must_fail",
            "__secure-3papisid=lowercase_name_must_fail",
            "SAPISID=   ; __Secure-3PAPISID=  ",
            "FAKE_SAPISID=abc; SAPISID2=xyz",
            "SAPISID",
            "=SAPISID",
            ";;;",
            "   "
        )
        for (header in invalidHeaders) {
            assertFalse(
                "Expected rejection for cookie header '$header'",
                YouTubeLoginActivity.hasRequiredAuthCookies(header)
            )
        }
    }

    @Test
    fun normalizeAuthUserRejectsInjectionAndMalformedInputs() {
        assertEquals("0", YouTubeLoginActivity.normalizeAuthUser("0"))
        assertEquals("1", YouTubeLoginActivity.normalizeAuthUser("1"))
        assertEquals("2", YouTubeLoginActivity.normalizeAuthUser(" 2 "))
        assertEquals("3", YouTubeLoginActivity.normalizeAuthUser("\t3\n"))

        val invalidInputs = listOf(
            "-1",
            "+1",
            "1.0",
            "abc",
            "0;drop",
            "0; DROP TABLE users",
            "0\r\nX-Goog-AuthUser: 1",
            "0 1",
            "0/1",
            "1a",
            "",
            "   ",
            null
        )
        for (raw in invalidInputs) {
            assertEquals(
                "Expected fallback '0' for authUser '$raw'",
                "0",
                YouTubeLoginActivity.normalizeAuthUser(raw)
            )
        }
    }
}
