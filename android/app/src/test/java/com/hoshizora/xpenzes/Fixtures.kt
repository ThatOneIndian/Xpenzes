package com.hoshizora.xpenzes

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import java.io.File

/**
 * Loads the golden test files from `shared/fixtures/` in the repo (path passed by Gradle).
 * Logic ports read the file they need and assert against its cases.
 *
 * Money values are strings in the fixtures: read them with `.jsonPrimitive.content` and build a
 * `BigDecimal`. Never go through `Double`.
 */
object Fixtures {
    val directory: File = File(
        System.getProperty("fixtures.dir") ?: error("fixtures.dir is not set; run tests through Gradle"),
    )

    /** Every `*.json` fixture file name, sorted. */
    val fileNames: List<String>
        get() = directory.listFiles { file -> file.extension == "json" }.orEmpty().map { it.name }.sorted()

    fun load(fileName: String): JsonObject =
        Json.parseToJsonElement(File(directory, fileName).readText()).jsonObject
}
