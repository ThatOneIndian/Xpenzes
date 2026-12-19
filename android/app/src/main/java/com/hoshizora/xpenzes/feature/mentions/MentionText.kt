package com.hoshizora.xpenzes.feature.mentions

import java.util.Locale

/** A member the composer can mention (specs/reactions-mentions.md M2). */
data class MentionCandidate(val userId: String, val fullName: String, val username: String?) {
    /** The text inserted after "@": the first word of the full name. */
    val firstName: String get() = MentionText.firstWord(fullName) ?: fullName
}

/** A user picked from the suggestions, with the name that was inserted for them. */
data class MentionPick(val userId: String, val name: String)

/** Pure @mention text rules, golden-tested by shared/fixtures/mentions.json. */
object MentionText {
    const val MAX_QUERY_LENGTH = 30
    const val MAX_MENTIONS = 20

    /** The comment trim set without the zero-width characters (all single UTF-16 units). */
    private val WHITESPACE: Set<Char> = buildSet {
        for (c in 0x09..0x0D) add(c.toChar())
        addAll(listOf(0x20, 0x85, 0xA0, 0x1680).map { it.toChar() })
        for (c in 0x2000..0x200A) add(c.toChar())
        addAll(listOf(0x2028, 0x2029, 0x202F, 0x205F, 0x3000).map { it.toChar() })
    }

    fun isWhitespace(c: Char): Boolean = c in WHITESPACE

    /** A letter, number or "_": what may not follow a mention token. */
    private fun isWordCodePoint(cp: Int): Boolean {
        if (cp == '_'.code) return true
        return when (Character.getType(cp).toByte()) {
            Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER,
            Character.MODIFIER_LETTER, Character.OTHER_LETTER,
            Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
            else -> false
        }
    }

    private fun words(text: String): List<String> {
        val out = ArrayList<String>()
        val sb = StringBuilder()
        for (c in text) {
            if (isWhitespace(c)) { if (sb.isNotEmpty()) { out += sb.toString(); sb.clear() } } else sb.append(c)
        }
        if (sb.isNotEmpty()) out += sb.toString()
        return out
    }

    fun firstWord(text: String): String? = words(text).firstOrNull()

    /** The text after the last "@" when that "@" starts a token and what follows is a short word; else null. */
    fun query(text: String): String? {
        val at = text.lastIndexOf('@')
        if (at < 0) return null
        if (at > 0 && !isWhitespace(text[at - 1])) return null
        val rest = text.substring(at + 1)
        if (rest.any(::isWhitespace) || rest.codePointCount(0, rest.length) > MAX_QUERY_LENGTH) return null
        return rest
    }

    /** Replaces the trailing "@query" with "@name ". Call only when [query] is not null. */
    fun insert(text: String, name: String): String {
        val at = text.lastIndexOf('@')
        val head = if (at >= 0) text.substring(0, at) else text
        return "$head@$name "
    }

    /** UTF-16 start offsets of every whole-token "@name" in [text]. */
    private fun occurrences(name: String, text: String): List<Int> {
        if (name.isEmpty()) return emptyList()
        val token = "@$name"
        val out = ArrayList<Int>()
        var i = text.indexOf(token)
        while (i >= 0) {
            val end = i + token.length
            val before = i == 0 || isWhitespace(text[i - 1])
            val after = end == text.length || !isWordCodePoint(text.codePointAt(end))
            if (before && after) out += i
            i = text.indexOf(token, i + 1)
        }
        return out
    }

    /** The picked users whose "@name" is still in the text, in pick order, each once, at most 20 (M3). */
    fun resolve(text: String, picked: List<MentionPick>): List<String> {
        val out = ArrayList<String>()
        for (p in picked) {
            if (p.userId in out || out.size >= MAX_MENTIONS) continue
            if (occurrences(p.name, text).isNotEmpty()) out += p.userId
        }
        return out
    }

    /** (start, length) in UTF-16 units of every whole-token "@name" for the given names, sorted by start. */
    fun ranges(body: String, names: List<String>): List<IntRange> =
        names.toSet().flatMap { n -> occurrences(n, body).map { it until it + n.length + 1 } }
            .distinct().sortedBy { it.first }

    /** Empty query, or (ignoring case) a word of the full name or the username starts with it (M2). */
    fun matches(query: String, fullName: String, username: String?): Boolean {
        if (query.isEmpty()) return true
        val q = query.lowercase(Locale.ROOT)
        if (words(fullName).any { it.lowercase(Locale.ROOT).startsWith(q) }) return true
        return username?.lowercase(Locale.ROOT)?.startsWith(q) == true
    }

    /** Up to [limit] candidates for the current draft; empty when no "@query" is being typed. */
    fun suggestions(draft: String, candidates: List<MentionCandidate>, limit: Int = 5): List<MentionCandidate> {
        val q = query(draft) ?: return emptyList()
        return candidates.filter { matches(q, it.fullName, it.username) }.take(limit)
    }
}
