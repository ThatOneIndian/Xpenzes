package com.hoshizora.xpenzes.feature.notifications

import com.hoshizora.xpenzes.R
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Reads a language's real `strings.xml` of a values folder so JVM tests can render notifications in all
 * four languages. Usable as the renderer's `strings` lookup.
 */
class StringsXmlLookup(folder: String) : (Int, Array<out Any?>) -> String {
    private val strings: Map<String, String>

    init {
        val resDir = File(System.getProperty("strings.file")).parentFile.parentFile
        val root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File(resDir, "$folder/strings.xml")).documentElement
        val list = root.getElementsByTagName("string")
        strings = (0 until list.length).associate {
            val e = list.item(it) as org.w3c.dom.Element
            e.getAttribute("name") to e.textContent.replace("\\'", "'").replace("\\\"", "\"").replace("\\n", "\n").replace("\\\\", "\\")
        }
    }

    override fun invoke(id: Int, args: Array<out Any?>): String {
        val name = names[id] ?: error("no R.string for id $id")
        return String.format(Locale.US, strings[name] ?: error("$name missing in strings.xml"), *args)
    }

    companion object {
        private val names: Map<Int, String> = R.string::class.java.fields.associate { it.getInt(null) to it.name }
        val EN = StringsXmlLookup("values")
        val JA = StringsXmlLookup("values-ja")
        val ZH_HANS = StringsXmlLookup("values-b+zh+Hans")
        val ZH_HANT = StringsXmlLookup("values-b+zh+Hant")
    }
}
