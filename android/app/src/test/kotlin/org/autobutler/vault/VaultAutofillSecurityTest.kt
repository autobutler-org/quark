// cspell:ignore assetlinks sbrowser
package org.autobutler.vault

import android.text.InputType
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class VaultAutofillSecurityTest {
    private val repoRoot: File by lazy {
        val candidates = listOf(
            File("../.."),
            File(".."),
            File("."),
        )
        candidates.firstOrNull {
            File(it, "android/app/src/main/AndroidManifest.xml").isFile &&
                File(it, "test/testdata/vault_autofill_vectors.json").isFile
        } ?: error("Could not locate repository root from ${File(".").absolutePath}")
    }

    private val sampleDigestHex =
        "146de983c5730650d8eeb9952f34fc6416a08342e61dbea88a0496b23fcf44e5"
    private val sampleDigestColon =
        "14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:" +
            "16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5"

    @After
    fun tearDown() {
        VaultAutofillSaveStore.clearAll()
    }

    @Test
    fun `VaultAutofillAppMatcher requires both package name and valid 64-hex SHA-256 cert digest`() {
        assertEquals(sampleDigestHex, VaultAutofillAppMatcher.normalizeSha256Hex(sampleDigestColon))
        assertEquals(sampleDigestColon, VaultAutofillAppMatcher.formatSha256Colon(sampleDigestHex))
        assertNull(VaultAutofillAppMatcher.normalizeSha256Hex(""))
        assertNull(VaultAutofillAppMatcher.normalizeSha256Hex("abcd"))
        assertNull(VaultAutofillAppMatcher.normalizeSha256Hex("g".repeat(64)))

        assertTrue(
            VaultAutofillAppMatcher.matchesFingerprintList(
                listOf("invalid", sampleDigestColon),
                sampleDigestHex.uppercase(),
            ),
        )
        assertFalse(VaultAutofillAppMatcher.matchesFingerprintList(emptyList(), sampleDigestHex))
        assertFalse(
            VaultAutofillAppMatcher.matchesFingerprintList(
                listOf(sampleDigestColon),
                "f".repeat(64),
            ),
        )

        val linkedItem = VaultItemData(
            kind = VaultItemKind.ENTRY,
            name = "Example Bank",
            url = "https://login.example.com",
            username = "grace",
            password = "super-secret-password",
            androidApps = listOf(
                VaultAndroidApp(
                    packageName = "com.example.bank",
                    sha256CertFingerprints = listOf(sampleDigestColon),
                    label = "Example Bank",
                ),
            ),
        )

        assertTrue(
            VaultAutofillAppMatcher.matchesStoredApp(
                item = linkedItem,
                packageName = "com.example.bank",
                signerDigestHex = sampleDigestHex,
            ),
        )
        // Package name alone or mismatched signer certificate never matches.
        assertFalse(
            VaultAutofillAppMatcher.matchesStoredApp(
                item = linkedItem,
                packageName = "com.example.bank",
                signerDigestHex = "",
            ),
        )
        assertFalse(
            VaultAutofillAppMatcher.matchesStoredApp(
                item = linkedItem,
                packageName = "com.example.bank",
                signerDigestHex = "a".repeat(64),
            ),
        )
        assertFalse(
            VaultAutofillAppMatcher.matchesStoredApp(
                item = linkedItem,
                packageName = "com.evil.phish",
                signerDigestHex = sampleDigestHex,
            ),
        )

        // DAL domain matching honors entry kind and matchMode.
        assertTrue(VaultAutofillAppMatcher.matchesDalDomain("example.com", linkedItem))
        assertFalse(
            VaultAutofillAppMatcher.matchesDalDomain(
                "example.com",
                linkedItem.copy(matchMode = VaultMatchMode.HOST),
            ),
        )
        assertTrue(
            VaultAutofillAppMatcher.matchesDalDomain(
                "login.example.com",
                linkedItem.copy(matchMode = VaultMatchMode.HOST),
            ),
        )
        assertFalse(
            VaultAutofillAppMatcher.matchesDalDomain(
                "example.com",
                linkedItem.copy(matchMode = VaultMatchMode.NEVER),
            ),
        )
        assertFalse(
            VaultAutofillAppMatcher.matchesDalDomain(
                "example.com",
                linkedItem.copy(kind = VaultItemKind.FOLDER),
            ),
        )
    }

    @Test
    fun `VaultAutofillBrowsers trusts only single-signer allowlisted browser digests`() {
        assertTrue(VaultAutofillBrowsers.ALLOWED_BROWSERS.isNotEmpty())
        val hex64 = Regex("^[0-9a-f]{64}$")
        for ((pkg, digests) in VaultAutofillBrowsers.ALLOWED_BROWSERS) {
            assertTrue("empty digest set for $pkg", digests.isNotEmpty())
            for (digest in digests) {
                assertTrue("invalid digest for $pkg: $digest", hex64.matches(digest))
            }
        }

        val chromeDigest = VaultAutofillBrowsers.ALLOWED_BROWSERS
            .getValue("com.android.chrome")
            .first()
        assertTrue(
            VaultAutofillBrowsers.isTrustedDigest(
                "com.android.chrome",
                listOf(chromeDigest.uppercase()),
            ),
        )
        // Rejects multi-signer APKs, empty signers, wrong certs, and unknown packages.
        assertFalse(
            VaultAutofillBrowsers.isTrustedDigest(
                "com.android.chrome",
                listOf(chromeDigest, chromeDigest),
            ),
        )
        assertFalse(VaultAutofillBrowsers.isTrustedDigest("com.android.chrome", emptyList()))
        assertFalse(
            VaultAutofillBrowsers.isTrustedDigest("com.android.chrome", listOf("0".repeat(64))),
        )
        assertFalse(
            VaultAutofillBrowsers.isTrustedDigest("com.evil.browser", listOf(chromeDigest)),
        )
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            VaultAutofillBrowsers.sha256Hex("abc".toByteArray(Charsets.UTF_8)),
        )
    }

    @Test
    fun `VaultAutofillDigitalAssetLinks rejects unsafe hosts and bare public suffixes`() {
        assertTrue(VaultAutofillDigitalAssetLinks.isVerifiableHost("example.com"))
        assertTrue(VaultAutofillDigitalAssetLinks.isVerifiableHost("login.bank.co.uk"))

        for (unsafe in listOf(
            "",
            "localhost",
            "app.localhost",
            "127.0.0.1",
            "192.168.1.10",
            "[::1]",
            "example.com:8443",
            "intranet",
            "co.uk",
            "com.au",
            "gov.uk",
        )) {
            assertFalse(
                "expected '$unsafe' to be rejected",
                VaultAutofillDigitalAssetLinks.isVerifiableHost(unsafe),
            )
        }

        val candidates = VaultAutofillDigitalAssetLinks.reverseDnsCandidates("uk.co.example.mobile")
        assertTrue(candidates.contains("example.co.uk"))
        assertFalse(candidates.contains("co.uk"))
    }

    @Test
    fun `VaultAutofillMatcher discards untrusted webDomain and enforces verified app resolver`() {
        val spoofed = VaultAutofillMatcher.resolveTarget(
            requestingPackage = "com.evil.phish",
            rawWebDomain = "bank.example.com",
            rawWebScheme = "https",
            isTrustedBrowser = false,
        )
        assertEquals(AutofillTarget.NativeApp("com.evil.phish"), spoofed)
        assertFalse(VaultAutofillMatcher.canMatch(spoofed))

        val trustedWeb = VaultAutofillMatcher.resolveTarget(
            requestingPackage = "com.android.chrome",
            rawWebDomain = "login.example.com",
            rawWebScheme = "https",
            isTrustedBrowser = true,
        )
        assertEquals(
            AutofillTarget.WebDomain(
                domain = "login.example.com",
                scheme = "https",
                packageName = "com.android.chrome",
            ),
            trustedWeb,
        )

        val items = listOf(
            VaultOpenedItem(
                id = 1L,
                data = VaultItemData(
                    kind = VaultItemKind.ENTRY,
                    name = "Example",
                    url = "https://example.com",
                    username = "grace",
                    password = "pw1",
                ),
            ),
            VaultOpenedItem(
                id = 2L,
                data = VaultItemData(
                    kind = VaultItemKind.ENTRY,
                    name = "Never Match",
                    url = "https://example.com",
                    username = "never",
                    password = "pw2",
                    matchMode = VaultMatchMode.NEVER,
                ),
            ),
        )

        assertEquals(listOf(1L), VaultAutofillMatcher.match(trustedWeb, items).map { it.id })
        assertTrue(VaultAutofillMatcher.match(spoofed, items).isEmpty())
    }

    @Test
    fun `VaultAutofillParser skips hidden decoy fields and fails closed on cross-origin domains`() {
        val hiddenPassword = AutofillFieldCandidate(
            index = 0,
            autofillHints = listOf("password"),
            webDomain = "evil.example",
            isVisible = false,
        )
        assertEquals(AutofillFieldKind.IGNORED, VaultAutofillParser.classify(hiddenPassword).kind)

        val crossOriginSelection = VaultAutofillParser.selectFields(
            listOf(
                AutofillFieldCandidate(
                    index = 0,
                    autofillHints = listOf("username"),
                    webDomain = "bank.example.com",
                ),
                AutofillFieldCandidate(
                    index = 1,
                    inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
                    webDomain = "attacker.example",
                ),
            ),
        )
        assertEquals(0, crossOriginSelection.usernameIndex)
        assertEquals(1, crossOriginSelection.passwordIndex)
        assertNull(crossOriginSelection.webDomain)
    }

    @Test
    fun `VaultAutofillSaveStore enforces TTL, single-entry replacement wiping, and redaction`() {
        val rawFirst = "first-secret-password".toCharArray()
        val firstId = VaultAutofillSaveStore.put(
            entryName = "example.com",
            url = "https://example.com/login",
            username = "grace@example.com",
            password = rawFirst,
            requestingPackage = "com.android.chrome",
            appLabel = "Chrome",
            isWebDomain = true,
            verifiedSignerDigest = null,
            nowElapsedMillis = 1_000L,
        )
        // Caller wiping its own buffer does not erase the pending defensive copy.
        rawFirst.fill('\u0000')

        val meta = VaultAutofillSaveStore.peekMetadata(firstId, nowElapsedMillis = 2_000L)
        assertNotNull(meta)
        val metaString = meta.toString()
        assertFalse(metaString.contains("grace@example.com"))
        assertFalse(metaString.contains("example.com"))

        val copied = VaultAutofillSaveStore.copyPassword(firstId, nowElapsedMillis = 2_000L)
        assertNotNull(copied)
        assertArrayEquals("first-secret-password".toCharArray(), copied)
        copied!!.fill('\u0000')

        // Expiry past TTL_MILLIS fails closed and wipes the stored password.
        assertNull(
            VaultAutofillSaveStore.peekMetadata(
                firstId,
                nowElapsedMillis = 1_000L + VaultAutofillSaveStore.TTL_MILLIS + 1L,
            ),
        )
        assertNull(VaultAutofillSaveStore.copyPassword(firstId, nowElapsedMillis = 2_000L))

        // Storing a second login replaces and invalidates the previous saveId.
        val secondId = VaultAutofillSaveStore.put(
            entryName = "Example Bank",
            url = "",
            username = "grace",
            password = "second-secret".toCharArray(),
            requestingPackage = "com.example.bank",
            appLabel = "Example Bank",
            isWebDomain = false,
            verifiedSignerDigest = sampleDigestHex,
            nowElapsedMillis = 5_000L,
        )
        val thirdId = VaultAutofillSaveStore.put(
            entryName = "Third",
            url = "https://third.example",
            username = "grace",
            password = "third-secret".toCharArray(),
            requestingPackage = "com.android.chrome",
            appLabel = "Chrome",
            isWebDomain = true,
            verifiedSignerDigest = null,
            nowElapsedMillis = 6_000L,
        )
        assertNull(VaultAutofillSaveStore.copyPassword(secondId, nowElapsedMillis = 6_000L))
        assertNotNull(VaultAutofillSaveStore.copyPassword(thirdId, nowElapsedMillis = 6_000L))

        VaultAutofillSaveStore.discard(thirdId)
        assertNull(VaultAutofillSaveStore.copyPassword(thirdId, nowElapsedMillis = 6_000L))

        // ParsedAutofillSave and VaultItemData redact toString() and wipe CharArray secrets.
        val parsedSave = ParsedAutofillSave(
            requestingPackage = "com.android.chrome",
            webDomain = "example.com",
            webScheme = "https",
            username = "grace@example.com",
            password = "submitted-secret".toCharArray(),
        )
        assertFalse(parsedSave.toString().contains("grace@example.com"))
        assertFalse(parsedSave.toString().contains("submitted-secret"))
        assertFalse(parsedSave.toString().contains("example.com"))
        parsedSave.wipe()
        assertTrue(parsedSave.password.all { it == '\u0000' })

        val item = VaultItemData(
            kind = VaultItemKind.ENTRY,
            name = "My Bank",
            url = "https://bank.example",
            username = "grace",
            password = "top-secret-password",
            notes = "secret-note",
            totpSecret = "JBSWY3DPEHPK3PXP",
            customFields = listOf(VaultCustomField("PIN", "9876", hidden = true)),
        )
        val itemStr = item.toString() + " " + item.customFields.single().toString()
        for (secret in listOf(
            "My Bank",
            "bank.example",
            "grace",
            "top-secret-password",
            "secret-note",
            "JBSWY3DPEHPK3PXP",
            "PIN",
            "9876",
        )) {
            assertFalse("leaked '$secret' in toString", itemStr.contains(secret))
        }
    }

    @Test
    fun `native Android vault and autofill sources enforce security and privacy guardrails`() {
        val vaultDir = File(repoRoot, "android/app/src/main/kotlin/org/autobutler/vault")
        val vaultKotlinFiles = vaultDir.listFiles { f -> f.isFile && f.name.endsWith(".kt") }
            ?.sortedBy { it.name }
            ?: emptyList()
        assertTrue("expected native autofill Kotlin files", vaultKotlinFiles.size >= 15)

        val keystoreFiles = listOf(
            File(repoRoot, "android/app/src/main/kotlin/org/autobutler/VaultKeystoreChannel.kt"),
            File(repoRoot, "android/app/src/main/kotlin/org/autobutler/VaultKeyFile.kt"),
            File(repoRoot, "android/app/src/main/kotlin/org/autobutler/VaultIntegrityHeadFile.kt"),
        )
        val allGuardedKotlin = vaultKotlinFiles + keystoreFiles

        // Detector self-tests: catches active logging and FLAG_SECURE removal while ignoring comments.
        assertTrue(hasForbiddenKotlinLogging("fun leak(pw: String) { android.util.Log.d(\"V\", pw) }"))
        assertTrue(hasForbiddenKotlinLogging("fun leak(pw: String) { Log.e(\"V\", pw) }"))
        assertTrue(hasForbiddenKotlinLogging("fun leak(pw: String) { println(pw) }"))
        assertTrue(hasForbiddenKotlinLogging("fun leak(pw: String) { print(pw) }"))
        assertTrue(hasForbiddenKotlinLogging("fun leak(e: Throwable) { e.printStackTrace() }"))
        assertFalse(
            hasForbiddenKotlinLogging(
                "// Never call android.util.Log or println(password)\n" +
                    "/* Log.d(\"tag\", \"secret\") */\n" +
                    "val fp = VaultCrypto.fingerprint(key)",
            ),
        )
        assertFalse(
            hasFlagSecure("// window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)\nclass A"),
        )
        assertFalse(
            hasFlagSecure(
                "window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)\n" +
                    "window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)",
            ),
        )

        for (file in allGuardedKotlin) {
            assertTrue("missing ${file.path}", file.isFile)
            val raw = file.readText(Charsets.UTF_8)
            assertFalse(
                "Forbidden logging call in ${file.name}",
                hasForbiddenKotlinLogging(raw),
            )
            assertFalse(
                "Third-party googleapis.com endpoint in ${file.name}",
                stripComments(raw).contains("googleapis.com"),
            )
        }

        // Activities rendering unlock or save prompts must set FLAG_SECURE and hardware biometric binding.
        for (activityName in listOf("AutofillUnlockActivity.kt", "AutofillSaveActivity.kt")) {
            val code = stripComments(File(vaultDir, activityName).readText(Charsets.UTF_8))
            assertTrue("$activityName must enforce FLAG_SECURE", hasFlagSecure(code))
            assertFalse(
                "Removing FLAG_SECURE from $activityName must fail guardrail",
                hasFlagSecure(code.replace("WindowManager.LayoutParams.FLAG_SECURE", "0")),
            )
            assertTrue("$activityName must bind BiometricPrompt.CryptoObject", code.contains("BiometricPrompt.CryptoObject"))
            assertTrue("$activityName must require BIOMETRIC_STRONG", code.contains("BIOMETRIC_STRONG"))
            assertTrue("$activityName must wipe unwrapped vaultKey", code.contains("VaultCrypto.wipe(vaultKey)"))
            assertTrue(
                "$activityName must verify single-signer APK cert digest",
                code.contains("installedSingleSignerDigest("),
            )
        }

        // QuarkAutofillService must use immutable PendingIntents, verify native certs, and wipe parsed saves.
        val serviceCode = stripComments(File(vaultDir, "QuarkAutofillService.kt").readText(Charsets.UTF_8))
        assertTrue(serviceCode.contains("PendingIntent.FLAG_IMMUTABLE"))
        assertFalse(serviceCode.contains("PendingIntent.FLAG_MUTABLE"))
        assertTrue(serviceCode.contains("installedSingleSignerDigest("))
        assertTrue(serviceCode.contains("parsed.wipe()"))

        // AutofillSaveActivity Intent carries only opaque EXTRA_SAVE_ID; save store stays in memory.
        val saveActivityCode = stripComments(File(vaultDir, "AutofillSaveActivity.kt").readText(Charsets.UTF_8))
        assertTrue(saveActivityCode.contains("EXTRA_SAVE_ID"))
        assertFalse(saveActivityCode.contains("EXTRA_PASSWORD"))
        assertFalse(saveActivityCode.contains("EXTRA_USERNAME"))

        val saveStoreCode = stripComments(File(vaultDir, "VaultAutofillSaveStore.kt").readText(Charsets.UTF_8))
        assertTrue(saveStoreCode.contains("CharArray"))
        assertTrue(saveStoreCode.contains("Arrays.fill(password"))
        assertTrue(saveStoreCode.contains("TTL_MILLIS"))
        assertFalse(saveStoreCode.contains("java.io.File"))
        assertFalse(saveStoreCode.contains("getSharedPreferences"))

        // Digital Asset Links must fetch /.well-known/assetlinks.json over HTTPS without redirects.
        val dalCode = stripComments(File(vaultDir, "VaultAutofillDigitalAssetLinks.kt").readText(Charsets.UTF_8))
        assertTrue(dalCode.contains("/.well-known/assetlinks.json"))
        assertTrue(dalCode.contains("HttpsURLConnection"))
        assertTrue(dalCode.contains("instanceFollowRedirects = false"))

        // Browser/app signer check rejects multi-signer APKs.
        val browsersCode = stripComments(File(vaultDir, "VaultAutofillBrowsers.kt").readText(Charsets.UTF_8))
        assertTrue(browsersCode.contains("if (digests.size != 1) return null"))
        assertTrue(browsersCode.contains("hasMultipleSigners()"))

        // Zero duplicated cipher primitives outside VaultCrypto and VaultAutofillReader.
        val allowedCryptoFiles = setOf("VaultCrypto.kt", "VaultAutofillReader.kt")
        for (file in vaultKotlinFiles) {
            if (file.name in allowedCryptoFiles) continue
            val code = stripComments(file.readText(Charsets.UTF_8))
            assertFalse("Duplicated ChaCha20 in ${file.name}", code.contains("ChaCha20"))
            assertFalse("Duplicated Cipher.getInstance in ${file.name}", code.contains("Cipher.getInstance"))
        }

        // Save password input disables autofill to prevent recursive autofill triggers.
        val saveLayout = File(
            repoRoot,
            "android/app/src/main/res/layout/autofill_save_activity.xml",
        ).readText(Charsets.UTF_8)
        assertTrue(saveLayout.contains("android:importantForAutofill=\"no\""))
        assertTrue(saveLayout.contains("android:inputType=\"textPassword\""))
    }

    companion object {
        private val BLOCK_COMMENT = Regex("/\\*[\\s\\S]*?\\*/")
        private val LINE_COMMENT = Regex("//.*")
        private val FORBIDDEN_KOTLIN_LOGGING = Regex(
            "\\b(?:android\\.util\\.Log|Log\\.(?:v|d|i|w|e|wtf)|println|printStackTrace)\\b|" +
                "\\bprint\\s*\\(|\\bSystem\\.(?:out|err)\\b",
        )
        private val ADD_FLAG_SECURE = Regex(
            "window\\.(?:addFlags|setFlags)\\s*\\([^)]*WindowManager\\.LayoutParams\\.FLAG_SECURE",
        )
        private val CLEAR_FLAG_SECURE = Regex(
            "window\\.clearFlags\\s*\\([^)]*WindowManager\\.LayoutParams\\.FLAG_SECURE",
        )

        fun stripComments(source: String): String =
            source.replace(BLOCK_COMMENT, "").replace(LINE_COMMENT, "")

        fun hasForbiddenKotlinLogging(source: String): Boolean =
            FORBIDDEN_KOTLIN_LOGGING.containsMatchIn(stripComments(source))

        fun hasFlagSecure(source: String): Boolean {
            val code = stripComments(source)
            return ADD_FLAG_SECURE.containsMatchIn(code) && !CLEAR_FLAG_SECURE.containsMatchIn(code)
        }
    }
}
