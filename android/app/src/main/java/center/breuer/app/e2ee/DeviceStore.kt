package center.breuer.app.e2ee

import kotlinx.serialization.Serializable
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Where a device keeps its state at rest. On the phone: files in the app's
 * private directory, with the 32-byte state key wrapped by an Android
 * Keystore key ([AndroidDeviceStore]). In tests: memory.
 */
interface DeviceStore {
    /** The 32-byte key that seals the device state (created on first use). */
    fun stateKey(): ByteArray

    fun read(name: String): ByteArray?

    /** Replaces [name] atomically. */
    fun write(name: String, data: ByteArray)

    fun delete(name: String)
}

/** Small per-device bookkeeping, stored sealed next to the crypto state. */
@Serializable
data class EngineMeta(
    val deviceId: String,
    /** Base64 backup key (from the recovery code or from linking). Secret. */
    val backupKey: String? = null,
    /** Group id to the last processed `mls_messages` id. */
    val lastSeen: Map<String, Long> = emptyMap(),
    /** Group id to the epoch this device joined at (older messages are skipped). */
    val minEpoch: Map<String, Long> = emptyMap(),
    /** User id to the pinned identity public key (base64), trust on first use. */
    val identityPins: Map<String, String> = emptyMap(),
    /** User id to the newest device-list version accepted. */
    val listVersions: Map<String, Long> = emptyMap(),
    /** Group id to the reason it must not be used (an unauthorized device was added). */
    val blockedGroups: Map<String, String> = emptyMap(),
    /** True when local posts changed since the last backup upload. */
    val backupDirty: Boolean = false,
    /** Posts deleted since the last backup upload (removed from the backup on the next upload). */
    val pendingDeletions: List<Long> = emptyList(),
    /** Group id to its kind (`mls_groups.kind`), learned from the server. */
    val groupKinds: Map<String, String> = emptyMap(),
    /** Good-terms entry id to its known keys, newest last. Secret. */
    val termsKeys: Map<String, List<TermsKeyRecord>> = emptyMap(),
    /** Entries deleted since the last backup upload (their keys leave the backup). */
    val pendingTermsKeyDeletions: List<String> = emptyList(),
    /** Groups where devices were added since this device last re-sent its entries' keys there. */
    val termsKeyResend: Set<String> = emptySet(),
    /** Groups where devices were removed: this person's entries there get a new key (section 9). */
    val termsRekey: Set<String> = emptySet(),
    /** Group id to the member devices when this device last sent all its keys there (sorted, comma-separated). */
    val termsKeyMembers: Map<String, String> = emptyMap(),
    /** Group id to when (epoch seconds) this device last sent all its keys there. */
    val termsKeySentAt: Map<String, Long> = emptyMap(),
)

/** AES-256-GCM for small files sealed with the device's state key. */
internal object MetaSeal {
    private const val AAD = "breuer android meta v1"
    private const val NONCE = 12

    fun seal(key: ByteArray, plain: ByteArray): ByteArray {
        val nonce = ByteArray(NONCE).also { SecureRandom().nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        c.updateAAD(AAD.toByteArray())
        return nonce + c.doFinal(plain)
    }

    fun open(key: ByteArray, sealed: ByteArray): ByteArray {
        require(sealed.size > NONCE)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, sealed, 0, NONCE))
        c.updateAAD(AAD.toByteArray())
        return c.doFinal(sealed, NONCE, sealed.size - NONCE)
    }
}

/** In-memory [DeviceStore] (tests, previews). */
class MemoryDeviceStore(private val key: ByteArray = ByteArray(32).also { SecureRandom().nextBytes(it) }) : DeviceStore {
    private val files = HashMap<String, ByteArray>()

    override fun stateKey(): ByteArray = key.copyOf()

    @Synchronized override fun read(name: String): ByteArray? = files[name]?.copyOf()

    @Synchronized override fun write(name: String, data: ByteArray) {
        files[name] = data.copyOf()
    }

    @Synchronized override fun delete(name: String) {
        files.remove(name)
    }
}
