package com.greenmiststudios.nag.rules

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
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlin.test.fail
import kotlin.time.Instant

/** The prototype's slice of fixtures/core-conformance: escalation and snooze. */
class ConformanceTest {
    @Test
    fun escalation() = run("escalation") { input ->
        val escalation = Escalation.entries.single { it.name.equals(input.string("escalation"), ignoreCase = true) }
        val base = input.getValue("baseSeconds").jsonPrimitive.double
        val overdue = input.getValue("overdueSeconds").jsonPrimitive.double
        mapOf(
            "intervalSeconds" to EscalationRules.intervalSeconds(escalation, base, overdue),
            "nextTighteningSeconds" to EscalationRules.nextTighteningSeconds(escalation, base, overdue),
        )
    }

    @Test
    fun snooze() = run("snooze") { input ->
        val now = input.time("now")!!
        val state = SnoozeState(
            startAt = input.time("startAt")!!,
            finished = input.getValue("finished").jsonPrimitive.boolean,
            archived = input.getValue("archived").jsonPrimitive.boolean,
            maxSnoozes = input.getValue("maxSnoozes").jsonPrimitive.intOrNull,
            snoozeCount = input.getValue("snoozeCount").jsonPrimitive.int,
            snoozedUntil = input.time("snoozedUntil"),
        )
        val after = if (input.string("action") == "snooze") {
            SnoozeRules.snooze(state, now, input.getValue("snoozeMinutes").jsonPrimitive.int) ?: state
        } else {
            SnoozeRules.completed(state)
        }
        mapOf("canSnooze" to SnoozeRules.canSnooze(state, now), "snoozeCount" to after.snoozeCount, "snoozedUntil" to after.snoozedUntil)
    }

    @Test
    fun invalidSnoozeLengthsThrow() {
        val state = SnoozeState(startAt = 0)
        assertFailsWith<IllegalArgumentException> { SnoozeRules.snooze(state, 0, 0) }
        assertFailsWith<IllegalArgumentException> { SnoozeRules.snooze(state, 0, SnoozeRules.MAX_SNOOZE_MINUTES + 1) }
    }

    @Test
    fun jsonApiReportsErrorsInsteadOfThrowing() {
        assertEquals("""{"allowed":true,"state":{"startAt":0,"snoozeCount":1,"snoozedUntil":600000}}""",
            JsonApi.snooze("""{"state":{"startAt":0},"now":0,"minutes":10,"future":true}"""))
        assertTrue(JsonApi.snooze("""{"state":{"startAt":0},"now":0,"minutes":0}""").contains("\"error\""))
        assertTrue(JsonApi.snooze("not json").contains("\"error\""))
        assertTrue(JsonApi.snooze("not json").contains("\"allowed\":false"))
    }

    @Test
    fun jsonApiRefusedSnoozeReportsAllowedFalse() {
        val output = JsonApi.snooze("""{"state":{"startAt":0,"finished":true},"now":0,"minutes":10}""")
        assertTrue(output.contains("\"allowed\":false"), output)
    }

    private fun run(name: String, evaluate: (JsonObject) -> Map<String, Any?>) {
        val file = Json.parseToJsonElement(File("../../fixtures/core-conformance/$name.json").readText()).jsonObject
        val failures = mutableListOf<String>()
        for (case in file.getValue("cases").jsonArray.map { it.jsonObject }) {
            val caseName = case.string("name")
            if (case["skip"]?.jsonObject?.containsKey(IMPLEMENTATION) == true) continue
            val actual = evaluate(case.getValue("input").jsonObject)
            val expect = case.getValue("expect").jsonObject
            // This slice computes every expect key, so a missing one is a mismatch.
            val mismatched = expect.keys.filter { key -> key !in actual || !matches(expect.getValue(key), actual[key]) }.toSet()
            fun detail(key: String) =
                if (key in actual) "$key: expected ${expect.getValue(key)}, got ${actual[key]}" else "$key: not produced"
            val divergence = case["divergence"]?.jsonObject?.get(IMPLEMENTATION)?.jsonObject
            val declared = divergence?.get("fields")?.jsonArray?.map { it.jsonPrimitive.content }?.toSet().orEmpty()
            val pinned = divergence?.get("actual")?.jsonObject.orEmpty()
            val unpinned = pinned.keys.filter { key -> key !in actual || !matches(pinned.getValue(key), actual[key]) }
            when {
                divergence == null && mismatched.isEmpty() -> println("PASS $name: $caseName")
                divergence == null -> failures += "$name: $caseName: ${mismatched.sorted().joinToString("; ", transform = ::detail)}"
                mismatched == declared && unpinned.isEmpty() -> println("KNOWN $name: $caseName")
                mismatched == declared ->
                    failures += "$name: $caseName: known divergence changed: ${unpinned.sorted().joinToString("; ") { "$it: pinned ${pinned.getValue(it)}, got ${actual[it]}" }}"
                else -> failures += "$name: $caseName: declared ${declared.sorted()} but mismatched ${mismatched.sorted()}"
            }
        }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    private fun matches(expected: JsonElement, actual: Any?): Boolean = when {
        expected is JsonNull || actual == null -> expected is JsonNull && actual == null
        actual is Boolean -> expected.jsonPrimitive.booleanOrNull == actual
        actual is Long -> Instant.parse(expected.jsonPrimitive.content).toEpochMilliseconds() == actual
        actual is Int -> expected.jsonPrimitive.intOrNull == actual
        actual is Double -> expected.jsonPrimitive.doubleOrNull?.let { abs(it - actual) < 1e-9 } == true
        else -> false
    }

    private companion object {
        const val IMPLEMENTATION = "kmp"
    }
}

private fun JsonObject.string(key: String) = getValue(key).jsonPrimitive.content
private fun JsonObject.time(key: String) =
    (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content?.let { Instant.parse(it).toEpochMilliseconds() }
