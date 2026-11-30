package center.breuer.app.e2ee

/**
 * How a signed device list is stored in `device_lists.signed_list`.
 *
 * The server has no column for a person's identity public key, yet every
 * other device needs it to verify that person's list. Until the schema has
 * one, the stored bytes carry it in front of the signed list (the same
 * format as the web app):
 *
 * ```text
 * "BRDL" || 0x01 || identity public key (32 bytes) || signed device list
 * ```
 *
 * A reader pins the key the first time it sees the person (trust on first
 * use) and verifies every later list of that person with the pinned key; a
 * different key later is refused. A bare signed list (`0x01 || ...`) is also
 * read, but it can only be verified with a key that is already pinned.
 */
object DeviceListCodec {
    private val MAGIC = "BRDL".toByteArray(Charsets.US_ASCII)
    private const val KEY_SIZE = 32

    class Published(val identityKey: ByteArray?, val signedList: ByteArray)

    fun encode(identityKey: ByteArray, signedList: ByteArray): ByteArray {
        require(identityKey.size == KEY_SIZE)
        return MAGIC + byteArrayOf(1) + identityKey + signedList
    }

    fun decode(stored: ByteArray): Published? {
        val header = MAGIC.size + 1
        if (stored.size > header + KEY_SIZE && stored.copyOfRange(0, MAGIC.size).contentEquals(MAGIC)) {
            if (stored[MAGIC.size].toInt() != 1) return null
            return Published(
                stored.copyOfRange(header, header + KEY_SIZE),
                stored.copyOfRange(header + KEY_SIZE, stored.size),
            )
        }
        if (stored.isNotEmpty() && stored[0].toInt() == 1) return Published(null, stored)
        return null
    }
}
