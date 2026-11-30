package center.breuer.app.e2ee

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import center.breuer.crypto.generateStateKey
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Device state in the app's private files (`files/e2ee/<user id>/`). The
 * 32-byte state key is random and stored only wrapped (AES-GCM) by a
 * non-exportable Android Keystore key, so the files are useless off the
 * phone. Backups of app data are off (allowBackup=false and the data
 * extraction rules), which also keeps these files on this phone.
 */
class AndroidDeviceStore(context: Context, userId: String) : DeviceStore {
    private val dir = File(File(context.filesDir, "e2ee"), userId).apply { mkdirs() }

    @Volatile private var cachedKey: ByteArray? = null

    @Synchronized
    override fun stateKey(): ByteArray {
        cachedKey?.let { return it.copyOf() }
        val wrapped = read(WRAPPED_KEY_FILE)
        val key = if (wrapped != null) {
            unwrap(wrapped)
        } else {
            generateStateKey().also { write(WRAPPED_KEY_FILE, wrap(it)) }
        }
        cachedKey = key
        return key.copyOf()
    }

    override fun read(name: String): ByteArray? = try {
        AtomicFile(File(dir, name)).readFully()
    } catch (_: FileNotFoundException) {
        null
    }

    override fun write(name: String, data: ByteArray) {
        val file = AtomicFile(File(dir, name))
        val out = file.startWrite()
        try {
            out.write(data)
            file.finishWrite(out)
        } catch (e: Exception) {
            file.failWrite(out)
            throw e
        }
    }

    override fun delete(name: String) {
        AtomicFile(File(dir, name)).delete()
    }

    private fun keystoreKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    private fun wrap(key: ByteArray): ByteArray {
        val c = Cipher.getInstance(TRANSFORMATION)
        c.init(Cipher.ENCRYPT_MODE, keystoreKey())
        val iv = c.iv
        require(iv.size == IV_SIZE)
        return iv + c.doFinal(key)
    }

    private fun unwrap(wrapped: ByteArray): ByteArray {
        val c = Cipher.getInstance(TRANSFORMATION)
        c.init(Cipher.DECRYPT_MODE, keystoreKey(), GCMParameterSpec(128, wrapped, 0, IV_SIZE))
        return c.doFinal(wrapped, IV_SIZE, wrapped.size - IV_SIZE)
    }

    private companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val ALIAS = "breuer_device_state"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_SIZE = 12
        const val WRAPPED_KEY_FILE = "state.key"
    }
}
