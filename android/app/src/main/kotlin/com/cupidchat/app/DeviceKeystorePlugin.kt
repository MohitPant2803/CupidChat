package com.cupidchat.app

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * Hardware-backed device signing identity using Android Keystore (ECDSA P-256).
 *
 * Security hierarchy:
 *   1. StrongBox Keymaster (API 28+ dedicated secure element, if present)
 *   2. TEE-backed Android Keystore
 *   3. Software-backed Android Keystore fallback (reported honestly via securityLevel)
 *
 * Private key material NEVER leaves the Keystore.
 */
class DeviceKeystorePlugin(private val context: Context) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.cupidchat.app/device_keystore"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "cupidchat_device_signing_key_v1"
        private const val SIGNATURE_ALG = "SHA256withECDSA"
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "hasIdentity" -> result.success(hasKey())
                "generateIdentity" -> {
                    val overwrite = call.argument<Boolean>("overwrite") ?: false
                    result.success(generateKey(overwrite))
                }
                "getPublicIdentity" -> result.success(getPublicKeyInfo())
                "signPayload" -> {
                    val payload = call.argument<String>("payload")
                    if (payload.isNullOrEmpty()) {
                        result.error("INVALID_ARGUMENT", "payload is required", null)
                        return
                    }
                    result.success(sign(payload))
                }
                "deleteIdentity" -> {
                    deleteKey()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("KEYSTORE_ERROR", e.message ?: "Android Keystore operation failed", null)
        }
    }

    private fun loadKeyStore(): KeyStore =
        KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }

    private fun hasKey(): Boolean = loadKeyStore().containsAlias(KEY_ALIAS)

    private fun deleteKey() {
        val ks = loadKeyStore()
        if (ks.containsAlias(KEY_ALIAS)) {
            ks.deleteEntry(KEY_ALIAS)
        }
    }

    private fun generateKey(overwrite: Boolean): Map<String, Any> {
        if (hasKey()) {
            if (!overwrite) {
                return getPublicKeyInfo()
                    ?: throw IllegalStateException("Existing Keystore key unreadable")
            }
            deleteKey()
        }

        val hasStrongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)

        var generated = false
        if (hasStrongBox) {
            try {
                generateWithSpec(useStrongBox = true)
                generated = true
            } catch (_: StrongBoxUnavailableException) {
                generated = false
            } catch (_: Exception) {
                generated = false
            }
        }
        if (!generated) {
            generateWithSpec(useStrongBox = false)
        }

        return getPublicKeyInfo()
            ?: throw IllegalStateException("Generated Keystore key unreadable")
    }

    private fun generateWithSpec(useStrongBox: Boolean) {
        val kpg = KeyPairGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_EC,
            KEYSTORE_PROVIDER,
        )
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY,
        )
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)

        if (useStrongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setIsStrongBoxBacked(true)
        }

        kpg.initialize(builder.build())
        kpg.generateKeyPair()
    }

    private fun getPublicKeyInfo(): Map<String, Any>? {
        val ks = loadKeyStore()
        if (!ks.containsAlias(KEY_ALIAS)) return null
        val cert = ks.getCertificate(KEY_ALIAS) ?: return null
        val priv = ks.getKey(KEY_ALIAS, null) as? PrivateKey ?: return null
        val spkiB64 = Base64.encodeToString(cert.publicKey.encoded, Base64.NO_WRAP)

        var hardwareBacked = false
        var securityLevel = "unknown"
        try {
            val kf = KeyFactory.getInstance(priv.algorithm, KEYSTORE_PROVIDER)
            val info = kf.getKeySpec(priv, KeyInfo::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                when (info.securityLevel) {
                    KeyProperties.SECURITY_LEVEL_STRONGBOX -> {
                        hardwareBacked = true
                        securityLevel = "strongbox"
                    }
                    KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> {
                        hardwareBacked = true
                        securityLevel = "tee"
                    }
                    KeyProperties.SECURITY_LEVEL_SOFTWARE -> {
                        hardwareBacked = false
                        securityLevel = "software"
                    }
                    else -> {
                        hardwareBacked = false
                        securityLevel = "unknown"
                    }
                }
            } else {
                @Suppress("DEPRECATION")
                hardwareBacked = info.isInsideSecureHardware
                securityLevel = if (hardwareBacked) "tee" else "software"
            }
        } catch (_: Exception) {
            securityLevel = "unknown"
        }

        return mapOf(
            "publicKeySpkiBase64" to spkiB64,
            "hardwareBacked" to hardwareBacked,
            "securityLevel" to securityLevel,
        )
    }

    private fun sign(payload: String): String {
        val ks = loadKeyStore()
        val priv = ks.getKey(KEY_ALIAS, null) as? PrivateKey
            ?: throw IllegalStateException("Device identity key is missing")
        val signer = Signature.getInstance(SIGNATURE_ALG)
        signer.initSign(priv)
        signer.update(payload.toByteArray(Charsets.UTF_8))
        val derSignature = signer.sign()
        return Base64.encodeToString(derSignature, Base64.NO_WRAP)
    }
}
