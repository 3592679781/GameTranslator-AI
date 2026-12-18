package com.gametranslator.game_translator_ai

import android.util.Log

/**
 * JNI bridge to the `fenriir_jni` native library, which unpacks WOLF RPG
 * `.wolf` archives (DXA containers) into a plain `Data/` directory.
 */
object WolfUnpacker {
    /** Non-null when the native library failed to load; surfaced to Dart. */
    var loadError: String? = null
        private set

    init {
        try {
            System.loadLibrary("fenriir_jni")
        } catch (error: Throwable) {
            loadError = "无法加载 libfenriir_jni.so：${error.javaClass.name}: ${error.message}"
            Log.e("WolfUnpacker", "failed to load libfenriir_jni.so", error)
        }
    }

    external fun unpack(gameDir: String, outDir: String): String

    /**
     * Rebuilds one `.wolf` archive from its loose tree: every entry whose
     * relative path exists under [looseDir] is replaced with that file's
     * bytes, everything else is copied from the source archive untouched.
     * The rebuilt archive is written to [outPath] atomically.
     */
    external fun repack(archivePath: String, looseDir: String, outPath: String): String
}
