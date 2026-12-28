package com.hoshizora.xpenzes.core

import android.content.Context
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import java.io.File
import java.math.BigDecimal
import java.time.Instant

/**
 * What Home and Groups last loaded, one file per screen, so they can open with it (specs/saved-data.md).
 * Holds one account's data: [clear] on sign-out deletes everything.
 */
class SavedScreens(private val dir: File, private val io: CoroutineDispatcher = Dispatchers.IO) {
    data class Saved<T>(val data: T, val savedAt: Instant)

    @Serializable
    private data class Stored<T>(val user: String, val savedAt: Long, val data: T)

    private val json = Json { ignoreUnknownKeys = true }
    private var generation = 0

    /** Take one before loading and pass it to [save]: a sign-out in between makes it void (rule 5). */
    @get:Synchronized
    val ticket: Int get() = generation

    /** null when nothing is saved for this account or it can't be read. */
    @Synchronized
    fun <T> read(screen: String, userId: String, serializer: KSerializer<T>): Saved<T>? = runCatching {
        json.decodeFromString(Stored.serializer(serializer), file(screen).readText())
            .takeIf { it.user == userId }
            ?.let { Saved(it.data, Instant.ofEpochMilli(it.savedAt)) }
    }.getOrNull()

    /** Best effort: a full disk must not break the screen that just loaded. */
    suspend fun <T> save(screen: String, userId: String, serializer: KSerializer<T>, data: T, ticket: Int, at: Instant = Instant.now()) {
        withContext(io) {
            runCatching {
                write(screen, json.encodeToString(Stored.serializer(serializer), Stored(userId, at.toEpochMilli(), data)), ticket)
            }
        }
    }

    @Synchronized
    private fun write(screen: String, text: String, ticket: Int) {
        if (ticket != generation) return
        dir.mkdirs()
        // Written beside and renamed, so a killed app never leaves half a file.
        val temp = File(dir, "$screen.tmp")
        temp.writeText(text)
        temp.renameTo(file(screen))
    }

    @Synchronized
    fun clear() {
        generation++
        dir.deleteRecursively()
    }

    private fun file(screen: String) = File(dir, "$screen.json")

    companion object {
        lateinit var shared: SavedScreens
            private set

        fun init(context: Context) {
            shared = SavedScreens(File(context.noBackupFilesDir, "saved_screens"))
        }
    }
}

/** Money is stored as text so it never passes through Double. */
object BigDecimalAsText : KSerializer<BigDecimal> {
    override val descriptor = PrimitiveSerialDescriptor("BigDecimalAsText", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: BigDecimal) = encoder.encodeString(value.toPlainString())
    override fun deserialize(decoder: Decoder) = BigDecimal(decoder.decodeString())
}

object InstantAsText : KSerializer<Instant> {
    override val descriptor = PrimitiveSerialDescriptor("InstantAsText", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: Instant) = encoder.encodeString(value.toString())
    override fun deserialize(decoder: Decoder): Instant = Instant.parse(decoder.decodeString())
}
