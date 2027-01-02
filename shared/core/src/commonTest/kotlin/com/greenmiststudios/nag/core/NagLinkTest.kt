package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Instant

class NagLinkTest {
    private val utc = TimeZone.UTC
    private val newYork = TimeZone.of("America/New_York")
    private fun at(text: String) = Instant.parse(text).toEpochMilliseconds()
    private val now = at("2026-01-15T12:00:00Z")

    private fun parse(vararg query: Pair<String, String?>, existing: List<Nag> = emptyList(), zone: TimeZone = utc) =
        NagLink.nagFrom(query.toMap(), now, zone, existing) { "new-id" }

    @Test
    fun readsMinutesOfDay() {
        assertEquals(9 * 60 + 5, minuteOfDay("9:05"))
        assertEquals(21 * 60 + 30, minuteOfDay(" 2130 "))
        assertEquals("Enter a time as HH:mm", assertFailsWith<IllegalArgumentException> { minuteOfDay("9") }.message)
        assertEquals("Enter a valid time", assertFailsWith<IllegalArgumentException> { minuteOfDay("24:00") }.message)
    }

    @Test
    fun formatsTimesAndLocalDateTimes() {
        assertEquals("09:05", timeText(9 * 60 + 5))
        assertEquals("00:00", timeText(0))
        assertEquals("2026-01-15 07:00", localTime(now, newYork))
    }

    @Test
    fun readsStartTimesInEveryFormat() {
        assertEquals(at("2026-02-01T08:30:00Z"), startTime("2026-02-01T08:30:00Z", now, utc))
        assertEquals(at("2026-02-01T07:30:00Z"), startTime("2026-02-01T08:30:00+01:00", now, utc))
        assertEquals(at("2026-02-01T07:30:00Z"), startTime("2026-02-01T08:30+01:00", now, utc))
        assertEquals(at("2026-02-01T08:30:00Z"), startTime("2026-02-01T08:30Z", now, newYork))
        assertEquals(at("2026-02-01T13:30:00Z"), startTime("2026-02-01 08:30", now, newYork))
        assertEquals(at("2026-02-01T13:30:00Z"), startTime("2026-02-01T08:30", now, newYork))
        assertEquals(at("2026-02-01T14:00:00Z"), startTime("2026-02-01", now, newYork))
        // A time of day is its next occurrence, allowing a minute in the past.
        assertEquals(at("2026-01-15T13:00:00Z"), startTime("13:00", now, utc))
        assertEquals(at("2026-01-15T11:59:00Z"), startTime("11:59", now - 30_000, utc))
        assertEquals(at("2026-01-16T11:00:00Z"), startTime("11:00", now, utc))
    }

    @Test
    fun readsWeekdaysAndDelays() {
        assertEquals(setOf(1, 3), parseDays("Mon, wednesday"))
        assertEquals((1..5).toSet(), parseDays("weekdays"))
        assertEquals(setOf(6, 7, 1), parseDays("weekends,mon"))
        assertEquals("Unknown weekday: Funday", assertFailsWith<IllegalArgumentException> { parseDays("Funday") }.message)
        assertEquals("Mon,Wed,Sun", weekdayCodes(setOf(7, 3, 1)))
        assertEquals(90 * 60_000L, delayMillis("90"))
        assertEquals(5_400_000L + 30_000, delayMillis("1h 30m 30s"))
        assertEquals(2 * 86_400_000L, delayMillis("2d"))
        assertFailsWith<IllegalArgumentException> { delayMillis("-5") }
        assertFailsWith<IllegalArgumentException> { delayMillis("5x") }
        assertFailsWith<ArithmeticException> { delayMillis("${Long.MAX_VALUE / 1000}d") }
    }

    @Test
    fun checksNumberRanges() {
        assertEquals(30, number("30", NagLimits.MINUTES, "every"))
        assertEquals("every must be between 1 and 1440",
            assertFailsWith<IllegalArgumentException> { number("0", NagLimits.MINUTES, "every") }.message)
    }

    @Test
    fun createsANagFromALink() {
        val nag = parse("Title" to " Water plants ", "at" to "2026-01-16T09:00:00Z", "repeat" to "daily",
            "every" to "20", "escalation" to "Gentle", "snooze" to "5", "snoozes" to "3", "notes" to "Balcony",
            "link" to "https://example.com")
        assertEquals("new-id", nag.id)
        assertEquals("Water plants", nag.title)
        assertEquals(Schedule(at("2026-01-16T09:00:00Z"), Repeat.Daily, 1, 16), nag.schedule)
        assertEquals(20, nag.interval)
        assertEquals(Escalation.Gentle, nag.escalation)
        assertEquals(5, nag.snoozeMinutes)
        assertEquals(3, nag.snoozeLimit)
        assertEquals("Balcony", nag.notes)
        assertEquals("https://example.com", nag.link)
    }

    @Test
    fun readsCustomTimesAndDelays() {
        val custom = parse("title" to "Stretch", "times" to "09:00,1500", "days" to "weekdays")
        assertEquals(Repeat.Custom, custom.schedule.repeat)
        assertEquals(listOf(Slot(540, (1..5).toSet()), Slot(900, (1..5).toSet())), custom.schedule.slots)

        val later = parse("title" to "Call back", "in" to "45m")
        assertEquals(now + 45 * 60_000L, later.schedule.anchor)
        assertEquals(Repeat.Once, later.schedule.repeat)
    }

    @Test
    fun updatesTheNagWithTheSameSourceAndId() {
        val existing = Nag("kept", "Old", Schedule(now - 1000, Repeat.Weekly), interval = 30, source = "jira",
            externalId = "FOO-1", link = "https://old.example", snoozeLimit = 2)
        val updated = parse("title" to "New", "source" to "jira", "external_id" to "FOO-1", existing = listOf(existing))
        assertEquals("kept", updated.id)
        assertEquals("New", updated.title)
        assertEquals(existing.schedule, updated.schedule)
        assertEquals(30, updated.interval)
        assertEquals("https://old.example", updated.link)
        assertEquals(2, updated.snoozeLimit)

        val unlimited = parse("title" to "New", "source" to "jira", "id" to "FOO-1", "snoozes" to "unlimited",
            existing = listOf(existing))
        assertNull(unlimited.snoozeLimit)
        assertEquals("new-id", parse("title" to "New", "source" to "other", "id" to "FOO-1",
            existing = listOf(existing)).id)
    }

    @Test
    fun rejectsInvalidLinks() {
        fun message(vararg query: Pair<String, String?>) = assertFailsWith<Exception> { parse(*query) }.message
        assertEquals("This Nag link needs a title", message("notes" to "x"))
        assertEquals("Unknown repeat rule", message("title" to "x", "repeat" to "hourly"))
        assertEquals("Unknown escalation", message("title" to "x", "escalation" to "loud"))
        assertEquals("every_days must be between 1 and 3650", message("title" to "x", "every_days" to "0"))
        assertEquals("Snooze limit must be between 0 and 1000", message("title" to "x", "snoozes" to "1001"))
        assertFailsWith<IllegalArgumentException> { parse("title" to "x", "link" to "no-scheme") }
    }

    @Test
    fun findsSchemesLikeAndroid() {
        assertEquals("https", NagLink.scheme("https://example.com"))
        assertEquals("", NagLink.scheme(":x"))
        assertNull(NagLink.scheme("example.com/a:b"))
        assertNull(NagLink.scheme("plain"))
    }

    @Test
    fun encodesLikeAndroidUriBuilder() {
        assertEquals("a%20b%26c%3Dd_-!.~'()*", NagLink.encode("a b&c=d_-!.~'()*"))
        assertEquals("%C3%A9%E2%98%91%EF%B8%8F", NagLink.encode("é☑️"))
        assertEquals("nag://nag?id=a%2Fb", NagLink.nag("a/b"))
        assertEquals("nag://list?id=x", NagLink.list("x"))
        val nag = Nag("n", "T", Schedule(now), revision = 3, lastAlert = null)
        assertEquals("nag://nag?id=n&revision=3&alert=null&list=l&item=i", NagLink.action(nag, "l", "i"))
        assertEquals("nag://nag?id=n&revision=3&alert=7", NagLink.action(nag.copy(lastAlert = 7)))
    }

    @Test
    fun sharesALinkThatReadsBackTheSameNag() {
        val nag = Nag("n", "Stretch & move", Schedule(at("2026-01-16T14:00:00Z"), Repeat.Custom,
            slots = listOf(Slot(540, setOf(1, 3)), Slot(900, setOf(1, 3)))), notes = "Daily", interval = 20,
            escalation = Escalation.Relentless, snoozeMinutes = 5, snoozeLimit = null, link = "https://example.com/x?y=1")
        val link = NagLink.share(nag, newYork)!!
        assertEquals("nag://add?title=Stretch%20%26%20move&notes=Daily&at=2026-01-16T09%3A00&every=20" +
            "&escalation=relentless&snooze=5&snoozes=unlimited&repeat=custom&times=09%3A00%2C15%3A00&days=Mon%2CWed" +
            "&link=https%3A%2F%2Fexample.com%2Fx%3Fy%3D1", link)

        val query = link.substringAfter('?').split('&').associate {
            it.substringBefore('=') to decode(it.substringAfter('='))
        }
        val read = NagLink.nagFrom(query, now, newYork, emptyList()) { "n" }
        assertEquals(nag.copy(schedule = nag.schedule.copy(monthDay = 16)), read)
    }

    @Test
    fun sharesEveryDaysAndMonthlyFields() {
        val every = Nag("n", "T", Schedule(now, Repeat.EveryDays, intervalDays = 3))
        assertTrue(NagLink.share(every, utc)!!.contains("&repeat=every_days&every_days=3"))
        val monthly = Nag("n", "T", Schedule(now, Repeat.Monthly, monthDay = 31))
        assertTrue(NagLink.share(monthly, utc)!!.contains("&repeat=monthly&month_day=31"))
    }

    @Test
    fun refusesToShareWhatALinkCantCarry() {
        val windowed = Nag("n", "T", Schedule(now), window = NagWindow(540, 600))
        assertEquals(ShareProblem.TimeWindow, NagLink.shareProblem(windowed))
        assertNull(NagLink.share(windowed, utc))
        val mixed = Nag("n", "T", Schedule(now, Repeat.Custom, slots = listOf(Slot(540, setOf(1)), Slot(600, setOf(2)))))
        assertEquals(ShareProblem.MixedWeekdays, NagLink.shareProblem(mixed))
        assertNull(NagLink.shareProblem(Nag("n", "T", Schedule(now))))
    }

    @Test
    fun routesByHostOrPath() {
        assertEquals(NagRoute.Nag("x"), NagRoute.of("NAG", null, "x"))
        assertEquals(NagRoute.NewNag, NagRoute.of(null, "/new-nag/", null))
        assertEquals(NagRoute.Add, NagRoute.of("new", null, null))
        assertEquals(NagRoute.List("l"), NagRoute.of("list", null, "l"))
        assertEquals(NagRoute.Locks, NagRoute.of("unlock", null, null))
        assertEquals(NagRoute.Scan, NagRoute.of("scan", null, null))
        assertEquals(NagRoute.Unknown, NagRoute.of(null, null, null))
    }

    private fun decode(value: String): String {
        val bytes = mutableListOf<Byte>()
        var index = 0
        while (index < value.length) {
            if (value[index] == '%') {
                bytes += value.substring(index + 1, index + 3).toInt(16).toByte()
                index += 3
            } else bytes += value[index++].code.toByte()
        }
        return bytes.toByteArray().decodeToString()
    }
}
