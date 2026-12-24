package com.yanbinzou.livetranslator

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.util.Base64

class KeyStoreBox(context:Context) {
    private val prefs=context.getSharedPreferences("secret",Context.MODE_PRIVATE)
    private val alias="live_translator_api_key"
    private fun key():SecretKey {
        val ks=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
        return (ks.getKey(alias,null) as? SecretKey) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").run{
            init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }
    fun save(apiKey:String) {
        require(apiKey.isNotBlank())
        val c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.ENCRYPT_MODE,key())
        val payload=c.doFinal(apiKey.trim().toByteArray(Charsets.UTF_8))
        check(prefs.edit().putString("nonce",Base64.getEncoder().encodeToString(c.iv))
            .putString("cipher",Base64.getEncoder().encodeToString(payload)).commit())
    }
    fun load():String? {
        val n=prefs.getString("nonce",null)?:return null
        val x=prefs.getString("cipher",null)?:return null
        val c=Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,Base64.getDecoder().decode(n)))
        return String(c.doFinal(Base64.getDecoder().decode(x)),Charsets.UTF_8)
    }
    fun delete() {
        prefs.edit().clear().commit()
        KeyStore.getInstance("AndroidKeyStore").apply{load(null);deleteEntry(alias)}
    }
}
