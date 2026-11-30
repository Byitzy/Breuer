package center.breuer.app.e2ee

import java.util.Base64

/**
 * Text in the QR code a new device shows (same format as the web app):
 *
 * ```text
 * BRLINK1.<link_requests row id>.<base64url LinkRequest bytes>
 * ```
 *
 * The code carries the new device's key (the LinkRequest), so the approving
 * device gets it by proximity, not from the server. Plain base64 of the
 * LinkRequest bytes is also accepted when scanning; the row is then found
 * by its `new_device_public_key`.
 */
object LinkCode {
    private const val PREFIX = "BRLINK1."
    private val UUID_RE = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    class Decoded(val requestId: String?, val request: ByteArray)

    fun encode(requestId: String, request: ByteArray): String =
        PREFIX + requestId + "." + Base64.getUrlEncoder().withoutPadding().encodeToString(request)

    fun decode(text: String): Decoded? {
        val t = text.trim().replace(Regex("\\s+"), "")
        if (t.startsWith(PREFIX)) {
            val parts = t.removePrefix(PREFIX).split(".")
            if (parts.size != 2 || !UUID_RE.matches(parts[0])) return null
            val bytes = runCatching { Base64.getUrlDecoder().decode(parts[1]) }.getOrNull() ?: return null
            return if (bytes.isEmpty()) null else Decoded(parts[0].lowercase(), bytes)
        }
        val bytes = runCatching { Base64.getDecoder().decode(t) }.getOrNull() ?: return null
        return if (bytes.isEmpty() || bytes[0].toInt() != 1) null else Decoded(null, bytes)
    }
}
