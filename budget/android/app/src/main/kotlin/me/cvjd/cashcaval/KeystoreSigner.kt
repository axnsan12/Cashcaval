package me.cvjd.cashcaval

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.cert.Certificate
import java.security.interfaces.RSAKey
import java.security.interfaces.RSAPrivateKey
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Calendar
import java.util.Date
import javax.security.auth.x500.X500Principal
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Holds the key of the user's Enable Banking application and signs with it
 * (docs/features/external-accounts.md §5.4, §6.6).
 *
 * Enable Banking authenticates each API call with a JWT that the application key signs with
 * SHA256withRSA. The key either lives in the Android Keystore, which generates it and never lets it
 * out, or comes from a PEM file the user imported. Dart keeps an imported PEM and passes it with
 * each `signWithPem` call.
 *
 * Methods on [CHANNEL]:
 * - `generateKey({alias, bits, preferStrongBox})` returns `{certificatePem, strongBox, bits}`.
 * - `certificate({alias})` returns the certificate as PEM, or null without a key.
 * - `hasKey({alias})` returns a bool. `deleteKey({alias})` returns null.
 * - `sign({alias, data})` and `signWithPem({pem, data})` return the signature bytes.
 * - `checkPem({pem})` returns `{bits}`.
 *
 * Failures reach Dart as PlatformExceptions with the code [NO_KEY], [BAD_KEY], [ENCRYPTED_KEY],
 * [KEYSTORE] or [BAD_ARGS]. Key work runs off the main thread, one call at a time across every
 * engine, so a key generation and a signature never overlap. Replies go back on the main thread.
 */
class KeystoreSigner(context: Context, messenger: BinaryMessenger) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL)
    private val scope = MainScope()

    init {
        channel.setMethodCallHandler(::onMethodCall)
    }

    /** Disconnects the channel when the engine stops. Calls still running get no reply. */
    fun detach() {
        channel.setMethodCallHandler(null)
        scope.cancel()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in METHODS) {
            result.notImplemented()
            return
        }
        scope.launch {
            val outcome = withContext(keyThread) { runCatching { perform(call) } }
            outcome.fold(
                onSuccess = { result.success(it) },
                onFailure = { e ->
                    val failure = e as? SignerException
                        ?: SignerException(KEYSTORE, e.message ?: e.javaClass.simpleName, e)
                    // Only Keystore failures carry a stack trace worth logging. The others name the
                    // problem with the input in their message.
                    val trace = if (failure.code == KEYSTORE) failure.cause else null
                    Log.w(TAG, "${call.method} failed: ${failure.code}: ${failure.message}", trace)
                    result.error(failure.code, failure.message, null)
                },
            )
        }
    }

    private fun perform(call: MethodCall): Any? = when (call.method) {
        "generateKey" -> generateKey(
            call.text("alias"),
            call.int("bits"),
            call.argument<Boolean>("preferStrongBox") == true,
        )
        "certificate" -> keyStore.getCertificate(call.text("alias"))?.let(::certificatePem)
        "hasKey" -> keyStore.isKeyEntry(call.text("alias"))
        "deleteKey" -> {
            val alias = call.text("alias")
            if (keyStore.containsAlias(alias)) keyStore.deleteEntry(alias)
            null
        }
        "sign" -> sign(call.text("alias"), call.bytes("data"))
        "signWithPem" -> signWithPem(call.text("pem"), call.bytes("data"))
        "checkPem" -> mapOf("bits" to RsaPem.privateKey(call.text("pem")).modulus.bitLength())
        else -> throw IllegalStateException("Unknown method ${call.method}")
    }

    /**
     * Generates an RSA signing key of [bits] under [alias] and replaces the key there. The key goes
     * into StrongBox when [preferStrongBox] is set, the phone has StrongBox and [bits] is 2048,
     * which is the only RSA size StrongBox must support. It goes into the TEE otherwise, and also
     * when StrongBox fails. Returns the self-signed certificate that the Keystore made for the key.
     */
    private fun generateKey(alias: String, bits: Int, preferStrongBox: Boolean): Map<String, Any> {
        if (bits < MIN_BITS) throw SignerException(BAD_ARGS, "bits must be at least $MIN_BITS")
        if (keyStore.containsAlias(alias)) keyStore.deleteEntry(alias)
        val strongBox = preferStrongBox && bits == STRONGBOX_BITS && hasStrongBox() &&
            generateInStrongBox(alias, bits)
        if (!strongBox) generate(alias, bits, strongBox = false)
        val certificate = keyStore.getCertificate(alias)
            ?: throw SignerException(KEYSTORE, "The Keystore made no certificate for $alias")
        return mapOf(
            "certificatePem" to certificatePem(certificate),
            "strongBox" to strongBox,
            "bits" to (certificate.publicKey as RSAKey).modulus.bitLength(),
        )
    }

    private fun hasStrongBox(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)

    /**
     * Tries to generate the key in StrongBox and returns whether it worked. StrongBox reports a
     * missing or busy chip with StrongBoxUnavailableException; any failure falls back to the TEE.
     */
    private fun generateInStrongBox(alias: String, bits: Int): Boolean = try {
        generate(alias, bits, strongBox = true)
        true
    } catch (e: Exception) {
        Log.w(TAG, "StrongBox could not generate the key, so the TEE generates it", e)
        false
    }

    private fun generate(alias: String, bits: Int, strongBox: Boolean) {
        val notBefore = Date()
        val notAfter = Calendar.getInstance().run {
            time = notBefore
            add(Calendar.YEAR, CERTIFICATE_YEARS)
            time
        }
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setKeySize(bits)
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
            .setCertificateSubject(X500Principal(CERTIFICATE_SUBJECT))
            .setCertificateSerialNumber(BigInteger.ONE)
            .setCertificateNotBefore(notBefore)
            .setCertificateNotAfter(notAfter)
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            spec.setIsStrongBoxBacked(true)
        }
        KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, ANDROID_KEYSTORE).run {
            initialize(spec.build())
            generateKeyPair()
        }
    }

    private fun sign(alias: String, data: ByteArray): ByteArray {
        val key = keyStore.getKey(alias, null) as? PrivateKey
            ?: throw SignerException(NO_KEY, "The Keystore holds no key under $alias")
        return signWith(key, data)
    }

    private fun signWithPem(pem: String, data: ByteArray): ByteArray {
        val key = RsaPem.privateKey(pem)
        return try {
            signWith(key, data)
        } catch (e: GeneralSecurityException) {
            throw SignerException(BAD_KEY, "The key cannot sign: ${e.message}", e)
        }
    }

    private fun signWith(key: PrivateKey, data: ByteArray): ByteArray =
        Signature.getInstance(SIGNATURE_ALGORITHM).run {
            initSign(key)
            update(data)
            sign()
        }

    private fun MethodCall.text(name: String): String =
        argument<String>(name)?.takeIf { it.isNotEmpty() }
            ?: throw SignerException(BAD_ARGS, "$method needs the string $name")

    private fun MethodCall.int(name: String): Int =
        argument<Number>(name)?.toInt()
            ?: throw SignerException(BAD_ARGS, "$method needs the int $name")

    private fun MethodCall.bytes(name: String): ByteArray =
        argument<ByteArray>(name)
            ?: throw SignerException(BAD_ARGS, "$method needs the bytes $name")

    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/keystore"

        /** The Keystore holds no key under the alias. */
        const val NO_KEY = "noKey"

        /** The PEM text holds no RSA private key that Cashcaval can read. */
        const val BAD_KEY = "badKey"

        /** The PEM text holds only a password-protected private key. */
        const val ENCRYPTED_KEY = "encryptedKey"

        /** The Keystore failed. */
        const val KEYSTORE = "keystore"

        /** An argument is missing or out of range. */
        const val BAD_ARGS = "badArgs"

        private const val TAG = "CashcavalKeystore"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val SIGNATURE_ALGORITHM = "SHA256withRSA"
        private const val CERTIFICATE_SUBJECT = "CN=Cashcaval"
        private const val CERTIFICATE_YEARS = 10
        private const val STRONGBOX_BITS = 2048
        private const val MIN_BITS = 2048
        private val METHODS = setOf(
            "generateKey", "certificate", "hasKey", "deleteKey", "sign", "signWithPem", "checkPem",
        )

        /** Runs every engine's key work, one call at a time. */
        private val keyThread = Dispatchers.IO.limitedParallelism(1)

        /** The Android Keystore. Only work on [keyThread] touches it. */
        private val keyStore: KeyStore by lazy {
            KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        }

        private fun certificatePem(certificate: Certificate): String =
            pem("CERTIFICATE", certificate.encoded)

        /** Returns [der] as a PEM block of [label], with the base64 body wrapped at 64 characters. */
        private fun pem(label: String, der: ByteArray): String {
            val body = Base64.encodeToString(der, Base64.NO_WRAP).chunked(64).joinToString("\n")
            return "-----BEGIN $label-----\n$body\n-----END $label-----\n"
        }
    }
}

/** A failure that reaches Dart as a PlatformException with [code] and the message. */
class SignerException(val code: String, message: String, cause: Throwable? = null) :
    Exception(message, cause)

/** Reads unencrypted RSA private keys from PEM text with the platform's own providers. */
internal object RsaPem {
    private val BLOCK =
        Regex("-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END \\1-----", RegexOption.DOT_MATCHES_ALL)
    private const val PKCS8 = "PRIVATE KEY"
    private const val PKCS1 = "RSA PRIVATE KEY"
    private const val ENCRYPTED_PKCS8 = "ENCRYPTED PRIVATE KEY"

    /** The AlgorithmIdentifier of rsaEncryption (1.2.840.113549.1.1.1) with NULL parameters, in DER. */
    private val RSA_ALGORITHM = bytes(
        0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00,
    )

    /**
     * Returns the first RSA private key in [pem]: a PKCS#8 `PRIVATE KEY` block or a PKCS#1
     * `RSA PRIVATE KEY` block. Other blocks, such as certificates, are skipped. Throws a
     * [SignerException] with [KeystoreSigner.ENCRYPTED_KEY] when the only key is password-protected,
     * and with [KeystoreSigner.BAD_KEY] when there is no readable RSA key.
     */
    fun privateKey(pem: String): RSAPrivateKey {
        val blocks = BLOCK.findAll(pem).map { it.groupValues[1] to it.groupValues[2] }.toList()
        if (blocks.isEmpty()) {
            throw SignerException(KeystoreSigner.BAD_KEY, "The text holds no PEM block")
        }
        val (label, text) = blocks.firstOrNull { it.first == PKCS8 || it.first == PKCS1 }
            ?: throw if (blocks.any { it.first == ENCRYPTED_PKCS8 }) {
                encrypted()
            } else {
                SignerException(
                    KeystoreSigner.BAD_KEY,
                    "The text holds no RSA private key, only " + blocks.joinToString { it.first },
                )
            }
        // RFC 1421 headers, such as the Proc-Type of a password-protected PKCS#1 key, contain a colon.
        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        val (headers, body) = lines.partition { it.contains(':') }
        if (headers.any { it.startsWith("Proc-Type:") && it.contains("ENCRYPTED") }) throw encrypted()
        val der = try {
            Base64.decode(body.joinToString(""), Base64.DEFAULT)
        } catch (e: IllegalArgumentException) {
            throw SignerException(KeystoreSigner.BAD_KEY, "The $label block is not valid base64", e)
        }
        val pkcs8 = if (label == PKCS1) pkcs8OfPkcs1(der) else der
        val notRsa = "The $label block is not an RSA private key"
        val key = try {
            KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(pkcs8))
        } catch (e: GeneralSecurityException) {
            throw SignerException(KeystoreSigner.BAD_KEY, notRsa, e)
        }
        return key as? RSAPrivateKey ?: throw SignerException(KeystoreSigner.BAD_KEY, notRsa)
    }

    /**
     * Wraps a PKCS#1 RSAPrivateKey in a PKCS#8 PrivateKeyInfo: the version 0, the rsaEncryption
     * algorithm, and the PKCS#1 bytes as an OCTET STRING.
     */
    fun pkcs8OfPkcs1(pkcs1: ByteArray): ByteArray =
        der(0x30, bytes(0x02, 0x01, 0x00) + RSA_ALGORITHM + der(0x04, pkcs1))

    private fun encrypted() = SignerException(
        KeystoreSigner.ENCRYPTED_KEY,
        "The private key is password-protected. Export it without a password.",
    )

    /** Returns a DER element of [tag] around [content], with a definite length. */
    private fun der(tag: Int, content: ByteArray): ByteArray {
        val size = content.size
        val length = if (size < 0x80) {
            bytes(size)
        } else {
            val digits = generateSequence(size) { it ushr 8 }.takeWhile { it > 0 }
                .map { it and 0xFF }.toList().reversed()
            bytes(0x80 or digits.size, *digits.toIntArray())
        }
        return bytes(tag) + length + content
    }

    private fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }
}
