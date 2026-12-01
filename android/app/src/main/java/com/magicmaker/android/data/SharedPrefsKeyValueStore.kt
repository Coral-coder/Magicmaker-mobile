package com.magicmaker.android.data

import android.content.SharedPreferences
import com.magicmaker.android.core.KeyValueStore

/**
 * [KeyValueStore] over a SharedPreferences file, for the settings core logic owns
 * (CorePrefs.main = "magicmaker", CorePrefs.ui = "magicmaker_ui"). A value is read whatever type
 * it was stored with (a library file from the iPhone app can restore a key with another type).
 * A list of texts is kept in order as one string, its items parted by line feeds; a string set
 * under the key (restored from an iPhone library file) is read too, sorted.
 */
class SharedPrefsKeyValueStore(private val prefs: SharedPreferences) : KeyValueStore {
    private fun raw(key: String): Any? = runCatching { prefs.all[key] }.getOrNull()

    override fun getString(key: String): String? = when (val v = raw(key)) {
        null -> null
        is Set<*> -> null
        else -> v.toString()
    }

    override fun putString(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }

    override fun getBoolean(key: String): Boolean? = when (val v = raw(key)) {
        is Boolean -> v
        is Number -> v.toInt() != 0
        is String -> v.lowercase() == "true"
        else -> null
    }

    override fun putBoolean(key: String, value: Boolean) {
        prefs.edit().putBoolean(key, value).apply()
    }

    override fun getInt(key: String): Int? = when (val v = raw(key)) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull()
        else -> null
    }

    override fun putInt(key: String, value: Int) {
        prefs.edit().putInt(key, value).apply()
    }

    override fun getStrings(key: String): List<String> = when (val v = raw(key)) {
        is String -> if (v.isEmpty()) emptyList() else v.split("\n")
        is Set<*> -> v.filterIsInstance<String>().sorted()
        else -> emptyList()
    }

    override fun putStrings(key: String, value: List<String>) {
        prefs.edit().putString(key, value.joinToString("\n") { it.replace("\n", " ") }).apply()
    }

    override fun remove(key: String) {
        prefs.edit().remove(key).apply()
    }
}
