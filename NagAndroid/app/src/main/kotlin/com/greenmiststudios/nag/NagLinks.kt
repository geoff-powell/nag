package com.greenmiststudios.nag

import android.net.Uri
import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagLink
import kotlinx.datetime.TimeZone

/** The link's query values by name, first value wins, as Android decodes them. */
internal fun Uri.query(): Map<String, String?> = queryParameterNames.associateWith { getQueryParameter(it) }

internal fun nagFromLink(uri: Uri, now: Long, existing: List<Nag>, zone: TimeZone = TimeZone.currentSystemDefault()) =
    NagLink.nagFrom(uri.query(), now, zone, existing)
