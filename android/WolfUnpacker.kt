package com.gametranslator.game_translator_ai

import android.util.Log

/**
 * JNI bridge to the `fenriir_jni` native library, which unpacks WOLF RPG
 * `.wolf` archives (DXA containers) into a plain `Data/` directory.
 */
object WolfUnpacker {
    init {
        try {
            System.loadLibrary("fenriir_jni")
        } catch (error: Throwable) {
            Log.e("WolfUnpacker", "failed to load libfenriir_jni.so", error)
        }
    }

    external fun unpack(gameDir: String, outDir: String): String
}
