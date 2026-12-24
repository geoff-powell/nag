package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.fail
import kotlin.time.Instant

/**
 * Runs the language-neutral cases in `fixtures/core-conformance`, shared with the Swift and C# cores.
 * Results are epoch milliseconds for times and seconds for durations.
 */
class ConformanceTest {
    @Test
    fun everyFixtureFileHasAnEvaluator() {
        val found = fixtures.listFiles { file -> file.extension == "json" }.orEmpty().map { it.nameWithoutExtension }.toSet()
        if (found != RULES) {
            fail("fixtures without an evaluator: ${(found - RULES).sorted()}; evaluators without a fixture: ${(RULES - found).sorted()}")
        }
    }

    @Test
    fun escalation() = run("escalation", unproduced = setOf("nextTighteningSeconds")) { input, _ ->
        val start = 0L
        val nag = Nag(
            id = "conformance",
            title = "Conformance",
            schedule = Schedule(start),
            interval = input.int("baseSeconds") / 60,
            escalation = escalation(input.string("escalation")),
            lastAlert = start + (input.double("overdueSeconds") * 1000).toLong(),
        )
        // reminder() returns lastAlert plus the escalated delay.
        val next = nag.reminder(start, null, TimeZone.UTC)!!
        mapOf("intervalSeconds" to (next - nag.lastAlert!!) / 1000.0)
    }

    @Test
    fun snooze() = run("snooze") { input, zone ->
        val now = input.time("now")
        val startAt = input.time("startAt")
        val nag = Nag(
            id = "conformance",
            title = "Conformance",
            schedule = Schedule(startAt, repeat(input.string("repeat"))),
            snoozeMinutes = input.int("snoozeMinutes"),
            snoozeLimit = input.optionalInt("maxSnoozes"),
            snoozes = input.int("snoozeCount"),
            snoozed = input.optionalTime("snoozedUntil"),
            completed = input.boolean("finished"),
            archived = input.boolean("archived"),
        )
        val after = if (input.string("action") == "snooze") nag.snooze(now) else nag.complete(now, zone)
        mapOf("canSnooze" to nag.canSnooze(now), "snoozeCount" to after.snoozes, "snoozedUntil" to after.snoozed)
    }

    @Test
    fun quietHours() = run("quiet-hours") { input, zone ->
        val at = input.time("at")
        val next = QuietHours(input.int("startMinute"), input.int("endMinute")).defer(at, zone)
        mapOf("quiet" to (next != at), "nextAllowed" to next)
    }

    @Test
    fun recurrence() = run("recurrence") { input, zone ->
        val startAt = input.time("startAt")
        var nag = Nag("conformance", "Conformance", Schedule(startAt, repeat(input.string("repeat"))))
        nag = nag.complete(input.time("completeAt"), zone)
        input.optionalTime("thenCompleteAt")?.let { nag = nag.complete(it, zone) }
        mapOf("finished" to nag.completed, "startAt" to nag.due)
    }

    private fun run(
        name: String,
        unproduced: Set<String> = emptySet(),
        evaluate: (JsonObject, TimeZone) -> Map<String, Any?>,
    ) {
        val file = Json.parseToJsonElement(fixtures.resolve("$name.json").readText()).jsonObject
        val zone = TimeZone.of(file["zone"]?.jsonPrimitive?.content ?: "UTC")
        val failures = mutableListOf<String>()
        for (case in file.getValue("cases").jsonArray.map { it.jsonObject }) {
            val caseName = case.string("name")
            case["skip"]?.jsonObject?.get(IMPLEMENTATION)?.let {
                println("SKIP $name: $caseName (${it.jsonPrimitive.content})")
                continue
            }
            val actual = evaluate(case.getValue("input").jsonObject, zone)
            val expect = case.getValue("expect").jsonObject
            // Keys this implementation can't compute are ignored; any other missing key is a mismatch.
            val mismatched = expect.keys.filter { key ->
                if (key in actual) !matches(expect.getValue(key), actual[key]) else key !in unproduced
            }.toSet()
            fun detail(key: String) =
                if (key in actual) "$key: expected ${expect.getValue(key)}, got ${describe(actual[key])}" else "$key: not produced"
            val divergence = case["divergence"]?.jsonObject?.get(IMPLEMENTATION)?.jsonObject
            val declared = divergence?.get("fields")?.jsonArray?.map { it.jsonPrimitive.content }?.toSet().orEmpty()
            val report = mismatched.sorted().joinToString("; ", transform = ::detail)
            val pinned = divergence?.get("actual")?.jsonObject.orEmpty()
            val unpinned = pinned.keys.filter { key -> key !in actual || !matches(pinned.getValue(key), actual[key]) }
            when {
                divergence == null && mismatched.isEmpty() -> println("PASS $name: $caseName")
                divergence == null -> failures += "$name: $caseName: $report"
                mismatched == declared && unpinned.isEmpty() ->
                    println("KNOWN $name: $caseName (${divergence.string("reason")}) $report")
                mismatched == declared ->
                    failures += "$name: $caseName: known divergence changed: " +
                        unpinned.sorted().joinToString("; ") { "$it: pinned ${pinned.getValue(it)}, got ${describe(actual[it])}" }
                else -> {
                    val fixed = (declared - mismatched).sorted()
                    val extra = (mismatched - declared).sorted()
                    failures += "$name: $caseName: " + listOfNotNull(
                        fixed.takeIf { it.isNotEmpty() }?.let { "now matches ${it.joinToString()}; remove from its $IMPLEMENTATION divergence" },
                        extra.takeIf { it.isNotEmpty() }?.let { "unexpected: ${it.joinToString("; ", transform = ::detail)}" },
                    ).joinToString("; ")
                }
            }
        }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    private fun matches(expected: JsonElement, actual: Any?): Boolean = when {
        expected is JsonNull || actual == null -> expected is JsonNull && actual == null
        actual is Boolean -> expected.jsonPrimitive.booleanOrNull == actual
        actual is Long -> expected.jsonPrimitive.content.let(::parseTime) == actual
        actual is Int -> expected.jsonPrimitive.intOrNull == actual
        actual is Double -> expected.jsonPrimitive.doubleOrNull?.let { abs(it - actual) < 1e-9 } == true
        else -> false
    }

    private fun describe(value: Any?) = if (value is Long) Instant.fromEpochMilliseconds(value).toString() else "$value"

    private fun escalation(name: String) = Escalation.entries.single { it.name.equals(name, ignoreCase = true) }

    private fun repeat(name: String) = Repeat.entries.single { it.name.equals(name, ignoreCase = true) }

    private companion object {
        const val IMPLEMENTATION = "kotlin"

        // Fixture files this runner evaluates; a new fixture must be added here and given a test above.
        val RULES = setOf("escalation", "snooze", "quiet-hours", "recurrence")

        // Gradle runs tests from the module directory, NagAndroid/core.
        val fixtures: File = File("../../fixtures/core-conformance").canonicalFile

        fun parseTime(text: String) = Instant.parse(text).toEpochMilliseconds()
    }
}

private fun JsonObject.string(key: String) = getValue(key).jsonPrimitive.content
private fun JsonObject.int(key: String) = getValue(key).jsonPrimitive.int
private fun JsonObject.double(key: String) = getValue(key).jsonPrimitive.double
private fun JsonObject.boolean(key: String) = getValue(key).jsonPrimitive.boolean
private fun JsonObject.optionalInt(key: String) = (get(key) as? JsonPrimitive)?.intOrNull
private fun JsonObject.time(key: String) = Instant.parse(string(key)).toEpochMilliseconds()
private fun JsonObject.optionalTime(key: String) =
    (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content?.let { Instant.parse(it).toEpochMilliseconds() }
