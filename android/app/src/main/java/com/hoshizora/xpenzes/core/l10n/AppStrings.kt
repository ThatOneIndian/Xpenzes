package com.hoshizora.xpenzes.core.l10n

import android.content.Context
import android.content.res.Resources
import androidx.annotation.PluralsRes
import androidx.annotation.StringRes
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Strings built outside composables (view models, errors, labels) in the app's current language
 * (specs/localization.md). [MainActivity] points this at its own resources on every create, so a
 * language change (which recreates the activity) is picked up without a restart.
 *
 * JVM unit tests have no Android resources: they get the English text from `values/strings.xml`.
 */
object AppStrings {
    @Volatile private var resources: Resources? = null

    fun use(context: Context) {
        // An application-context copy with the activity's configuration: right language, no leak.
        resources = context.applicationContext.createConfigurationContext(context.resources.configuration).resources
    }

    /** The language strings and dates are shown in. */
    val locale: Locale get() = resources?.configuration?.locales?.get(0) ?: Locale.US

    fun get(@StringRes id: Int, args: Array<out Any?>): String =
        resources?.getString(id, *args) ?: EnglishStrings.string(id, args)

    fun plural(@PluralsRes id: Int, count: Int): String =
        resources?.getQuantityString(id, count, count) ?: EnglishStrings.plural(id, count)
}

fun str(@StringRes id: Int, vararg args: Any?): String = AppStrings.get(id, args)

fun strPlural(@PluralsRes id: Int, count: Int): String = AppStrings.plural(id, count)

/** English text read straight from `values/strings.xml`, for JVM unit tests. */
private object EnglishStrings {
    private val names: Map<Int, String> by lazy { resourceNames("string") + resourceNames("plurals") }

    private val xml by lazy {
        val file = System.getProperty("strings.file")?.let(::File)?.takeIf { it.exists() }
            ?: return@lazy null
        DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).documentElement
    }

    private val strings: Map<String, String> by lazy {
        val root = xml ?: return@lazy emptyMap()
        val list = root.getElementsByTagName("string")
        (0 until list.length).associate { i ->
            val e = list.item(i) as org.w3c.dom.Element
            e.getAttribute("name") to unescape(e.textContent)
        }
    }

    private val plurals: Map<String, Map<String, String>> by lazy {
        val root = xml ?: return@lazy emptyMap()
        val list = root.getElementsByTagName("plurals")
        (0 until list.length).associate { i ->
            val e = list.item(i) as org.w3c.dom.Element
            val items = e.getElementsByTagName("item")
            e.getAttribute("name") to (0 until items.length).associate { j ->
                val item = items.item(j) as org.w3c.dom.Element
                item.getAttribute("quantity") to unescape(item.textContent)
            }
        }
    }

    fun string(id: Int, args: Array<out Any?>): String {
        val name = names[id] ?: return "#$id"
        val text = strings[name] ?: return name
        return String.format(Locale.US, text, *args)
    }

    fun plural(id: Int, count: Int): String {
        val name = names[id] ?: return "#$id"
        val forms = plurals[name] ?: return name
        val text = (if (count == 1) forms["one"] else null) ?: forms["other"] ?: return name
        return String.format(Locale.US, text, count)
    }

    private fun resourceNames(type: String): Map<Int, String> = runCatching {
        Class.forName("com.hoshizora.xpenzes.R\$$type").fields.associate { it.getInt(null) to it.name }
    }.getOrDefault(emptyMap())

    private fun unescape(s: String): String = s.replace("\\'", "'").replace("\\\"", "\"").replace("\\n", "\n")
        .replace("\\@", "@").replace("\\?", "?").replace("\\\\", "\\")
}
