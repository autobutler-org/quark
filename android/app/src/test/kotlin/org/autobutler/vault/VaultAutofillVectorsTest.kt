// cspell:ignore octocat
package org.autobutler.vault

import org.autobutler.VaultIntegrityHeadFile
import org.autobutler.VaultKeyFile
import org.autobutler.VaultKeystoreChannel
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class VaultAutofillVectorsTest {
    private val vectors: VaultJsonValue.Obj by lazy {
        val candidates = listOf(
            File("../../test/testdata/vault_autofill_vectors.json"),
            File("../test/testdata/vault_autofill_vectors.json"),
            File("test/testdata/vault_autofill_vectors.json"),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate test/testdata/vault_autofill_vectors.json from ${File(".").absolutePath}")
        VaultJson.parse(file.readText(Charsets.UTF_8)) as VaultJsonValue.Obj
    }

    private fun byteList(arr: VaultJsonValue): ByteArray {
        val list = (arr as VaultJsonValue.Arr).items
        return ByteArray(list.size) { i -> (list[i] as VaultJsonValue.IntNum).value.toInt().toByte() }
    }

    private fun b64(raw: String): ByteArray =
        VaultCrypto.decodeBase64(raw) ?: error("Invalid base64: $raw")

    @Test
    fun `unwrapVaultKey matches shared wrap vector and rejects invalid wraps`() {
        val wrap = vectors.fields["wrap"] as VaultJsonValue.Obj
        val wrapKey = byteList(wrap.fields.getValue("vaultWrapKey"))
        val wrapped = b64(wrap.optionalString("wrapped")!!)
        val expectedVaultKey = byteList(wrap.fields.getValue("vaultKey"))

        val opened = VaultCrypto.unwrapVaultKey(wrapped, wrapKey)
        assertNotNull(opened)
        assertArrayEquals(expectedVaultKey, opened)

        val rejections = (wrap.fields.getValue("rejections") as VaultJsonValue.Arr).items
        for (elem in rejections) {
            val rej = elem as VaultJsonValue.Obj
            val name = rej.optionalString("name")!!
            val key = byteList(rej.fields.getValue("key"))
            val badWrapped = b64(rej.optionalString("wrapped")!!)
            assertNull(name, VaultCrypto.unwrapVaultKey(badWrapped, key))
        }
    }

    @Test
    fun `openItem decrypts primary and additional items and fails closed on rejections`() {
        val item = vectors.fields["item"] as VaultJsonValue.Obj
        val key = byteList(item.fields.getValue("key"))
        val nonce = b64(item.optionalString("nonce")!!)
        val expectedSubkey = b64(item.optionalString("hChaCha20Subkey")!!)
        assertArrayEquals(expectedSubkey, VaultCrypto.hChaCha20(key, nonce.copyOfRange(0, 16)))

        val plaintext = VaultCrypto.openItem(
            ciphertext = b64(item.optionalString("ciphertext")!!),
            nonce = nonce,
            formatVersion = item.requiredExactLong("formatVersion").toInt(),
            vaultKey = key,
        )
        assertNotNull(plaintext)
        assertEquals(item.optionalString("plaintext")!!, plaintext!!.toString(Charsets.UTF_8))

        val decoded = VaultItemData.decode(plaintext)
        assertNotNull(decoded)
        assertEquals(VaultItemKind.ENTRY, decoded!!.kind)
        assertEquals("GitHub", decoded.name)
        assertEquals("https://github.com/login", decoded.url)
        assertEquals("octocat", decoded.username)
        assertEquals("hunter2", decoded.password)
        assertEquals("JBSWY3DPEHPK3PXP", decoded.totpSecret)
        assertEquals(7L, decoded.folderId)
        assertEquals(1, decoded.customFields.size)
        assertTrue(decoded.customFields[0].hidden)

        val extras = (item.fields.getValue("additionalItems") as VaultJsonValue.Arr).items
        for (elem in extras) {
            val extra = elem as VaultJsonValue.Obj
            val name = extra.optionalString("name")!!
            val extraPt = VaultCrypto.openItem(
                ciphertext = b64(extra.optionalString("ciphertext")!!),
                nonce = b64(extra.optionalString("nonce")!!),
                formatVersion = extra.requiredExactLong("formatVersion").toInt(),
                vaultKey = byteList(extra.fields.getValue("key")),
            )
            assertNotNull(name, extraPt)
            assertEquals(name, extra.optionalString("plaintext")!!, extraPt!!.toString(Charsets.UTF_8))
        }

        val rejections = (item.fields.getValue("rejections") as VaultJsonValue.Arr).items
        for (elem in rejections) {
            val rej = elem as VaultJsonValue.Obj
            val name = rej.optionalString("name")!!
            assertNull(
                name,
                VaultCrypto.openItem(
                    ciphertext = b64(rej.optionalString("ciphertext")!!),
                    nonce = b64(rej.optionalString("nonce")!!),
                    formatVersion = rej.requiredExactLong("formatVersion").toInt(),
                    vaultKey = byteList(rej.fields.getValue("key")),
                ),
            )
        }
    }

    @Test
    fun `fingerprint, accountKey, hosts, matches, and itemJson vectors match`() {
        val fingerprints = (vectors.fields.getValue("fingerprints") as VaultJsonValue.Arr).items
        for (elem in fingerprints) {
            val row = elem as VaultJsonValue.Obj
            val name = row.optionalString("name")!!
            val key = byteList(row.fields.getValue("key"))
            assertEquals(
                name,
                row.optionalString("fingerprint")!!,
                VaultCrypto.encodeBase64(VaultCrypto.fingerprint(key)),
            )
        }

        val accountKeys = (vectors.fields.getValue("accountKeys") as VaultJsonValue.Arr).items
        for (elem in accountKeys) {
            val row = elem as VaultJsonValue.Obj
            val host = row.optionalString("host")!!
            val username = row.optionalString("username")!!
            assertEquals(
                "$host / $username",
                row.optionalString("accountKey"),
                VaultCrypto.accountKey(host, username),
            )
        }

        val hosts = (vectors.fields.getValue("hosts") as VaultJsonValue.Arr).items
        for (elem in hosts) {
            val row = elem as VaultJsonValue.Obj
            val url = row.optionalString("url")!!
            assertEquals(url, row.optionalString("host")!!, VaultHosts.hostOf(url))
        }

        val matches = (vectors.fields.getValue("matches") as VaultJsonValue.Arr).items
        for (elem in matches) {
            val row = elem as VaultJsonValue.Obj
            val url = row.optionalString("url")!!
            val site = row.optionalString("site")!!
            assertEquals("$url vs $site", row.optionalBool("matches")!!, VaultHosts.matches(url, site))
        }

        val itemJson = (vectors.fields.getValue("itemJson") as VaultJsonValue.Arr).items
        for (elem in itemJson) {
            val row = elem as VaultJsonValue.Obj
            val name = row.optionalString("name")!!
            val rawBytes = row.optionalString("json")!!.toByteArray(Charsets.UTF_8)
            if (row.optionalBool("error") == true) {
                assertNull(name, VaultItemData.decode(rawBytes))
                continue
            }
            val parsed = VaultItemData.decode(rawBytes)
            assertNotNull(name, parsed)
            val expected = row.fields.getValue("item") as VaultJsonValue.Obj
            assertEquals(name, expected.optionalString("kind")!!, parsed!!.kind.jsonName)
            assertEquals(name, expected.optionalString("name")!!, parsed.name)
            assertEquals(name, expected.optionalString("url")!!, parsed.url)
            assertEquals(name, expected.optionalString("username")!!, parsed.username)
            assertEquals(name, expected.optionalString("password")!!, parsed.password)
            assertEquals(name, expected.optionalString("notes")!!, parsed.notes)
            assertEquals(name, expected.optionalString("totpSecret")!!, parsed.totpSecret)
            assertEquals(name, expected.optionalLong("folderId"), parsed.folderId)
            assertEquals(name, expected.optionalString("matchMode")!!, parsed.matchMode.jsonName)
        }
    }

    @Test
    fun `cacheSnapshot decodes current and legacy omitted formats and rejects invalid snapshots`() {
        val fixture = vectors.fields.getValue("cacheSnapshot") as VaultJsonValue.Obj
        val vaultKey = byteList(fixture.fields.getValue("vaultKey"))

        val snapshot = VaultAutofillSnapshot.decode(fixture.optionalString("json")!!)
        assertNotNull(snapshot)
        assertEquals(0L, snapshot!!.counter)
        assertNull(snapshot.manifest)

        val legacySnapshot = VaultAutofillSnapshot.decode(
            fixture.optionalString("legacyOmittedManifestJson")!!,
        )
        assertNotNull(legacySnapshot)
        assertEquals(snapshot, legacySnapshot)

        val opened = VaultAutofillReader.openSnapshot(snapshot, vaultKey)
        assertTrue(opened is VaultReadResult.Success)
        val success = opened as VaultReadResult.Success
        val expectedOpened = (fixture.fields.getValue("expectedOpenedIds") as VaultJsonValue.Arr)
            .items.map { (it as VaultJsonValue.IntNum).value }
        assertEquals(expectedOpened, success.items.map { it.id })

        val queries = (fixture.fields.getValue("matchesForUrl") as VaultJsonValue.Arr).items
        for (elem in queries) {
            val query = elem as VaultJsonValue.Obj
            val url = query.optionalString("url")!!
            val expectedIds = (query.fields.getValue("expectedIds") as VaultJsonValue.Arr)
                .items.map { (it as VaultJsonValue.IntNum).value }
            val matchResult = VaultAutofillReader.matchingEntries(snapshot, vaultKey, url)
            assertTrue(url, matchResult is VaultReadResult.Success)
            assertEquals(
                url,
                expectedIds,
                (matchResult as VaultReadResult.Success).items.map { it.id },
            )
        }

        val mismatched = VaultAutofillSnapshot.decode(
            fixture.optionalString("mismatchedFingerprintJson")!!,
        )
        assertNotNull(mismatched)
        assertEquals(
            VaultReadResult.FingerprintMismatch,
            VaultAutofillReader.openSnapshot(mismatched!!, vaultKey),
        )

        val invalid = (fixture.fields.getValue("invalidSnapshots") as VaultJsonValue.Arr).items
        for (elem in invalid) {
            val bad = elem as VaultJsonValue.Obj
            val name = bad.optionalString("name")!!
            assertNull(name, VaultAutofillSnapshot.decode(bad.optionalString("json")!!))
        }
    }

    @Test
    fun `VaultKeyFile and VaultIntegrityHeadFile unwrap and enforce account AAD isolation`() {
        val tempDir = Files.createTempDirectory("vault_android_keystore_test").toFile()
        try {
            val keyFile = vectors.fields.getValue("androidKeyFile") as VaultJsonValue.Obj
            val accountKey = keyFile.optionalString("accountKey")!!
            val aesKeyBytes = byteList(keyFile.fields.getValue("aesKey"))
            val expectedAad = b64(keyFile.optionalString("aad")!!)
            val recordBytes = b64(keyFile.optionalString("record")!!)
            val expectedVaultKey = byteList(keyFile.fields.getValue("vaultKey"))
            val expectedFp = b64(keyFile.optionalString("fingerprint")!!)

            assertArrayEquals(expectedAad, VaultKeyFile.aad(accountKey, expectedFp))

            val keyDir = File(tempDir, "vault-keystore").apply { mkdirs() }
            File(keyDir, "$accountKey.bin").writeBytes(recordBytes)
            val keyRecord = VaultKeyFile.read(keyDir, accountKey)
            assertNotNull(keyRecord)

            val aesKey = SecretKeySpec(aesKeyBytes, "AES")
            val decryptCipher = Cipher.getInstance(VaultAutofillReader.AES_GCM_TRANSFORMATION).apply {
                init(
                    Cipher.DECRYPT_MODE,
                    aesKey,
                    GCMParameterSpec(VaultAutofillReader.GCM_TAG_BITS, keyRecord!!.iv),
                )
            }
            val unwrappedKey = VaultAutofillReader.unwrapVaultKey(accountKey, keyRecord!!, decryptCipher)
            assertNotNull(unwrappedKey)
            assertArrayEquals(expectedVaultKey, unwrappedKey)

            // Verify VaultIntegrityHeadFile AAD, seal/unseal, account-swap AAD rejection, and corrupt fail-closed.
            val manifestSection = vectors.fields.getValue("manifestAutofill") as VaultJsonValue.Obj
            val headFixture = manifestSection.fields.getValue("androidHeadFile") as VaultJsonValue.Obj
            val expectedHeadAad = b64(headFixture.optionalString("aad")!!)
            val rawPin = b64(headFixture.optionalString("headPin")!!)
            assertArrayEquals(expectedHeadAad, VaultIntegrityHeadFile.aad(accountKey))

            val headDir = File(tempDir, "vault-head")
            // Absent file -> Absent (TOFU allowed).
            assertEquals(
                VaultHeadPinReadResult.Absent,
                VaultAutofillReader.readHeadPin(headDir, accountKey) { aesKey },
            )

            // Seal and write valid 65-byte head pin.
            val sealCipher = Cipher.getInstance(VaultAutofillReader.AES_GCM_TRANSFORMATION).apply {
                init(Cipher.ENCRYPT_MODE, aesKey)
                updateAAD(VaultIntegrityHeadFile.aad(accountKey))
            }
            val headCt = sealCipher.doFinal(rawPin)
            VaultIntegrityHeadFile.write(headDir, accountKey, sealCipher.iv, headCt)

            val readOk = VaultAutofillReader.readHeadPin(headDir, accountKey) { aesKey }
            assertTrue(readOk is VaultHeadPinReadResult.Present)
            assertEquals(
                VaultIntegrityPin.decode(rawPin),
                (readOk as VaultHeadPinReadResult.Present).pin,
            )

            // Swapping the encrypted file to another accountKey fails GCM AAD authentication -> Corrupt!
            val otherAccountKey = "acct_" + "e".repeat(64)
            File(headDir, "$accountKey.bin").copyTo(File(headDir, "$otherAccountKey.bin"), overwrite = true)
            assertEquals(
                VaultHeadPinReadResult.Corrupt,
                VaultAutofillReader.readHeadPin(headDir, otherAccountKey) { aesKey },
            )

            // Missing keystore key when a head-pin file exists -> Corrupt (fails closed!).
            assertEquals(
                VaultHeadPinReadResult.Corrupt,
                VaultAutofillReader.readHeadPin(headDir, accountKey) { null },
            )

            // Truncated or tampered head-pin file -> Corrupt (fails closed!).
            File(headDir, "$otherAccountKey.bin").writeBytes(ByteArray(12) { 1 })
            assertEquals(
                VaultHeadPinReadResult.Corrupt,
                VaultAutofillReader.readHeadPin(headDir, otherAccountKey) { aesKey },
            )
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `manifestAutofill primitives and all shared verification cases match`() {
        val section = vectors.fields.getValue("manifestAutofill") as VaultJsonValue.Obj
        val vaultKey = byteList(section.fields.getValue("vaultKey"))
        val expectedKeyFp = b64(section.optionalString("keyFingerprint")!!)
        val expectedManifestKey = b64(section.optionalString("manifestKey")!!)
        val matchUrl = section.optionalString("matchUrl")!!

        assertArrayEquals(expectedKeyFp, VaultCrypto.fingerprint(vaultKey))
        assertArrayEquals(expectedManifestKey, VaultCrypto.manifestKey(vaultKey))

        val itemsArr = (section.fields.getValue("items") as VaultJsonValue.Arr).items
        for (elem in itemsArr) {
            val row = elem as VaultJsonValue.Obj
            val item = VaultCiphertextItem(
                id = row.requiredExactLong("id"),
                ciphertext = b64(row.optionalString("ciphertext")!!),
                nonce = b64(row.optionalString("nonce")!!),
                formatVersion = row.requiredExactLong("formatVersion").toInt(),
            )
            val digest = VaultIntegrity.itemDigest(item)
            assertNotNull("digest for ${item.id}", digest)
            assertArrayEquals(
                "digest for ${item.id}",
                b64(row.optionalString("itemDigest")!!),
                digest,
            )
        }

        for (pinName in listOf("pinCounter5", "pinCounter6")) {
            val pinObj = section.fields.getValue(pinName) as VaultJsonValue.Obj
            val expectedCounter = pinObj.requiredExactLong("counter")
            val expectedWrittenAt = pinObj.requiredExactLong("writtenAtMillis")
            val manifestBytes = b64(pinObj.optionalString("manifest")!!)
            val expectedHeadHash = b64(pinObj.optionalString("headHash")!!)
            val encodedPinBytes = b64(pinObj.optionalString("encodedPin")!!)

            val parsedManifest = VaultIntegrity.parseAndVerify(manifestBytes, vaultKey)
            assertNotNull(pinName, parsedManifest)
            assertEquals(pinName, expectedCounter, parsedManifest!!.counter)
            assertEquals(pinName, expectedWrittenAt, parsedManifest.writtenAtMillis)
            assertArrayEquals(pinName, expectedHeadHash, parsedManifest.headHash)

            val decodedPin = VaultIntegrityPin.decode(encodedPinBytes)
            assertNotNull(pinName, decodedPin)
            assertEquals(pinName, expectedCounter, decodedPin!!.counter)
            assertEquals(pinName, expectedWrittenAt, decodedPin.writtenAtMillis)
            assertArrayEquals(pinName, expectedKeyFp, decodedPin.keyFp)
            assertArrayEquals(pinName, expectedHeadHash, decodedPin.headHash)
            assertArrayEquals(pinName, encodedPinBytes, decodedPin.encode())
        }

        val cases = (section.fields.getValue("cases") as VaultJsonValue.Arr).items
        assertTrue(cases.isNotEmpty())
        for (elem in cases) {
            val testCase = elem as VaultJsonValue.Obj
            val name = testCase.optionalString("name")!!
            val snapshot = VaultAutofillSnapshot.decode(testCase.optionalString("snapshotJson")!!)
            assertNotNull("snapshot decode: $name", snapshot)

            val rawHeadPin = testCase.optionalString("headPin")
            val headPinResult = if (rawHeadPin == null) {
                VaultHeadPinReadResult.Absent
            } else {
                val pinBytes = b64(rawHeadPin)
                val decoded = VaultIntegrityPin.decode(pinBytes)
                if (decoded == null) {
                    VaultHeadPinReadResult.Corrupt
                } else {
                    VaultHeadPinReadResult.Present(decoded)
                }
            }

            val expectOk = testCase.optionalBool("expectOk")!!
            val openResult = VaultAutofillReader.openSnapshot(snapshot!!, vaultKey, headPinResult)
            val matchResult = VaultAutofillReader.matchingEntries(
                snapshot = snapshot,
                vaultKey = vaultKey,
                url = matchUrl,
                headPinResult = headPinResult,
            )

            if (expectOk) {
                assertTrue("expected success for '$name', got $openResult", openResult is VaultReadResult.Success)
                val expectedOpenedIds = (testCase.fields.getValue("expectedOpenedIds") as VaultJsonValue.Arr)
                    .items.map { (it as VaultJsonValue.IntNum).value }
                assertEquals(
                    name,
                    expectedOpenedIds,
                    (openResult as VaultReadResult.Success).items.map { it.id },
                )

                assertTrue(name, matchResult is VaultReadResult.Success)
                val expectedGithubIds = (testCase.fields.getValue("expectedGithubMatchIds") as VaultJsonValue.Arr)
                    .items.map { (it as VaultJsonValue.IntNum).value }
                assertEquals(
                    name,
                    expectedGithubIds,
                    (matchResult as VaultReadResult.Success).items.map { it.id },
                )
            } else {
                val expectedFailure = when (val errCode = testCase.optionalString("expectedError")) {
                    "fingerprintMismatch" -> VaultReadResult.FingerprintMismatch
                    "integrityFailed" -> VaultReadResult.IntegrityFailed
                    else -> error("unexpected error code '$errCode' in '$name'")
                }
                assertEquals("openSnapshot '$name'", expectedFailure, openResult)
                assertEquals("matchingEntries '$name'", expectedFailure, matchResult)

                // If the failure is detectable pre-unlock (everything except a forged MAC),
                // verifyPreUnlock also catches it without needing vaultKey.
                val needsKeyForMac = name.contains("tampered manifest MAC")
                if (!needsKeyForMac) {
                    assertFalse(
                        "verifyPreUnlock '$name'",
                        VaultIntegrity.verifyPreUnlock(snapshot, expectedKeyFp, headPinResult),
                    )
                }
            }
        }
    }

    @Test
    fun `readAndMatch verifies disk snapshot and keystore head pin end to end`() {
        val tempDir = Files.createTempDirectory("vault_read_and_match_test").toFile()
        try {
            val keyFile = vectors.fields.getValue("androidKeyFile") as VaultJsonValue.Obj
            val accountKey = keyFile.optionalString("accountKey")!!
            val aesKey = SecretKeySpec(byteList(keyFile.fields.getValue("aesKey")), "AES")

            val keyDir = File(tempDir, "vault-keystore").apply { mkdirs() }
            File(keyDir, "$accountKey.bin").writeBytes(b64(keyFile.optionalString("record")!!))
            val keyRecord = VaultKeyFile.read(keyDir, accountKey)!!

            val section = vectors.fields.getValue("manifestAutofill") as VaultJsonValue.Obj
            val matchUrl = section.optionalString("matchUrl")!!
            val pin5 = VaultIntegrityPin.decode(
                b64((section.fields.getValue("pinCounter5") as VaultJsonValue.Obj).optionalString("encodedPin")!!),
            )!!
            val pin6 = VaultIntegrityPin.decode(
                b64((section.fields.getValue("pinCounter6") as VaultJsonValue.Obj).optionalString("encodedPin")!!),
            )!!

            val cases = (section.fields.getValue("cases") as VaultJsonValue.Arr).items
                .map { it as VaultJsonValue.Obj }
            val validCounter5Json = cases.first {
                it.optionalString("name")!!.startsWith("valid manifest matching head pin")
            }.optionalString("snapshotJson")!!

            val cacheDir = File(tempDir, "vault-autofill").apply { mkdirs() }
            File(cacheDir, "$accountKey.json").writeText(validCounter5Json, Charsets.UTF_8)

            fun newAuthCipher(): Cipher =
                Cipher.getInstance(VaultAutofillReader.AES_GCM_TRANSFORMATION).apply {
                    init(
                        Cipher.DECRYPT_MODE,
                        aesKey,
                        GCMParameterSpec(VaultAutofillReader.GCM_TAG_BITS, keyRecord.iv),
                    )
                }

            // Matching head pin (counter 5 == pin 5) -> succeeds and returns GitHub login.
            val okResult = VaultAutofillReader.readAndMatch(
                cacheDir = cacheDir,
                accountKey = accountKey,
                record = keyRecord,
                authenticatedCipher = newAuthCipher(),
                url = matchUrl,
                headPinResult = VaultHeadPinReadResult.Present(pin5),
            )
            assertTrue(okResult is VaultReadResult.Success)
            assertEquals(
                listOf(9007199254740900L),
                (okResult as VaultReadResult.Success).items.map { it.id },
            )

            // Higher stored head pin (cache 5 < pin 6) -> fails closed with IntegrityFailed!
            val rollbackResult = VaultAutofillReader.readAndMatch(
                cacheDir = cacheDir,
                accountKey = accountKey,
                record = keyRecord,
                authenticatedCipher = newAuthCipher(),
                url = matchUrl,
                headPinResult = VaultHeadPinReadResult.Present(pin6),
            )
            assertEquals(VaultReadResult.IntegrityFailed, rollbackResult)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `VaultKeystoreChannel readHeadPin distinguishes absent from corrupt and storageError`() {
        val tempDir = Files.createTempDirectory("quark_channel_head_test").toFile()
        try {
            val manifestSection = vectors.fields.getValue("manifestAutofill") as VaultJsonValue.Obj
            val headFixture = manifestSection.fields.getValue("androidHeadFile") as VaultJsonValue.Obj
            val rawPin = b64(headFixture.optionalString("headPin")!!)
            val accountKey = "acct_" + "a".repeat(64)
            val otherAccountKey = "acct_" + "b".repeat(64)
            val aesKey = SecretKeySpec(ByteArray(32) { (it * 5 + 3).toByte() }, "AES")
            val headDir = File(tempDir, "vault-head")

            // Absent file -> Absent.
            assertEquals(
                VaultKeystoreChannel.HeadPinReadOutcome.Absent,
                VaultKeystoreChannel.readHeadPin(headDir, accountKey) { aesKey },
            )

            // Invalid account key -> Corrupt.
            assertTrue(
                VaultKeystoreChannel.readHeadPin(headDir, "../escape") { aesKey }
                    is VaultKeystoreChannel.HeadPinReadOutcome.Corrupt,
            )

            // Seal and write valid 65-byte pin -> Present.
            val sealCipher = Cipher.getInstance(VaultAutofillReader.AES_GCM_TRANSFORMATION).apply {
                init(Cipher.ENCRYPT_MODE, aesKey)
                updateAAD(VaultIntegrityHeadFile.aad(accountKey))
            }
            val headCt = sealCipher.doFinal(rawPin)
            VaultIntegrityHeadFile.write(headDir, accountKey, sealCipher.iv, headCt)

            val present = VaultKeystoreChannel.readHeadPin(headDir, accountKey) { aesKey }
            assertTrue(present is VaultKeystoreChannel.HeadPinReadOutcome.Present)
            assertArrayEquals(
                rawPin,
                (present as VaultKeystoreChannel.HeadPinReadOutcome.Present).bytes,
            )

            // Missing keystore key when file exists -> Corrupt.
            assertTrue(
                VaultKeystoreChannel.readHeadPin(headDir, accountKey) { null }
                    is VaultKeystoreChannel.HeadPinReadOutcome.Corrupt,
            )

            // Keystore provider throwing an exception -> StorageError.
            assertTrue(
                VaultKeystoreChannel.readHeadPin(headDir, accountKey) {
                    throw java.security.KeyStoreException("keystore unavailable")
                } is VaultKeystoreChannel.HeadPinReadOutcome.StorageError,
            )

            // Swapped account AAD -> Corrupt.
            File(headDir, "$accountKey.bin").copyTo(
                File(headDir, "$otherAccountKey.bin"),
                overwrite = true,
            )
            assertTrue(
                VaultKeystoreChannel.readHeadPin(headDir, otherAccountKey) { aesKey }
                    is VaultKeystoreChannel.HeadPinReadOutcome.Corrupt,
            )

            // Truncated file on disk -> Corrupt.
            File(headDir, "$otherAccountKey.bin").writeBytes(ByteArray(10) { 7 })
            assertTrue(
                VaultKeystoreChannel.readHeadPin(headDir, otherAccountKey) { aesKey }
                    is VaultKeystoreChannel.HeadPinReadOutcome.Corrupt,
            )
        } finally {
            tempDir.deleteRecursively()
        }
    }
}
