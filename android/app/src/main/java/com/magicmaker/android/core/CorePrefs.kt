package com.magicmaker.android.core

// Where core logic keeps the few settings it owns (the iOS files use UserDefaults.standard for
// these). Core stays free of Android classes: the app installs a SharedPreferences-backed store at
// start (MagicMakerApp: "magicmaker" as [CorePrefs.main], "magicmaker_ui" as [CorePrefs.ui]); unit
// tests and anything that runs before that get a store in memory.

/** A small key-value store: what core needs of SharedPreferences / UserDefaults. */
interface KeyValueStore {
    /** The value as text, or null when the key is not set (a number or a flag reads as its text). */
    fun getString(key: String): String?
    fun putString(key: String, value: String)
    /** The value as a flag; a text "true" (any case) counts. null when not set or not a flag. */
    fun getBoolean(key: String): Boolean?
    fun putBoolean(key: String, value: Boolean)
    /** The value as a whole number, or null when not set or not a number. */
    fun getInt(key: String): Int?
    fun putInt(key: String, value: Int)
    /** A list of texts in order, or empty when not set. */
    fun getStrings(key: String): List<String>
    fun putStrings(key: String, value: List<String>)
    fun remove(key: String)
}

/** A [KeyValueStore] in memory (the default until the app installs its own; also for tests). */
class MemoryKeyValueStore : KeyValueStore {
    private val values = HashMap<String, Any>()

    @Synchronized override fun getString(key: String): String? = when (val v = values[key]) {
        null -> null
        is List<*> -> null
        else -> v.toString()
    }
    @Synchronized override fun putString(key: String, value: String) { values[key] = value }
    @Synchronized override fun getBoolean(key: String): Boolean? = when (val v = values[key]) {
        is Boolean -> v
        is Number -> v.toInt() != 0
        is String -> v.lowercase() == "true"
        else -> null
    }
    @Synchronized override fun putBoolean(key: String, value: Boolean) { values[key] = value }
    @Synchronized override fun getInt(key: String): Int? = when (val v = values[key]) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull()
        else -> null
    }
    @Synchronized override fun putInt(key: String, value: Int) { values[key] = value }
    @Suppress("UNCHECKED_CAST")
    @Synchronized override fun getStrings(key: String): List<String> = (values[key] as? List<String>) ?: emptyList()
    @Synchronized override fun putStrings(key: String, value: List<String>) { values[key] = value.toList() }
    @Synchronized override fun remove(key: String) { values.remove(key) }
}

object CorePrefs {
    /** The app's main settings (SharedPreferences "magicmaker"; iOS UserDefaults.standard). */
    @Volatile var main: KeyValueStore = MemoryKeyValueStore()
    /** The UI settings (SharedPreferences "magicmaker_ui": the theme lives here on Android). */
    @Volatile var ui: KeyValueStore = MemoryKeyValueStore()
}
