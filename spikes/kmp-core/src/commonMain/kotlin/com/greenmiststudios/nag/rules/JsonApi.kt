package com.greenmiststudios.nag.rules

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * A JSON-in, JSON-out entry point for bridges that pass strings, such as the C ABI. Errors come back as
 * `{"error": ...}` instead of exceptions, which can't cross a C boundary.
 */
object JsonApi {
    @Serializable
    data class SnoozeRequest(val state: SnoozeState, val now: Long, val minutes: Int)

    @Serializable
    data class SnoozeResponse(val allowed: Boolean, val state: SnoozeState? = null, val error: String? = null)

    private val json = Json { ignoreUnknownKeys = true }

    fun snooze(request: String): String {
        val response = try {
            val parsed = json.decodeFromString<SnoozeRequest>(request)
            val next = SnoozeRules.snooze(parsed.state, parsed.now, parsed.minutes)
            SnoozeResponse(allowed = next != null, state = next ?: parsed.state)
        } catch (error: Exception) {
            SnoozeResponse(allowed = false, error = error.message ?: error::class.simpleName)
        }
        return json.encodeToString(response)
    }
}
