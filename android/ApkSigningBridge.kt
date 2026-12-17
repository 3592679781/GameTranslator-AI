package com.gametranslator.game_translator_ai

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.android.apksig.ApkSigner
import com.android.apksig.ApkVerifier
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.AlgorithmParameterSpec
import java.security.cert.X509Certificate
import java.util.Date
import java.util.concurrent.Executors
import javax.security.auth.x500.X500Principal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

class ApkSigningBridge(private val activity: Activity) {
    private val executor = Executors.newSingleThreadExecutor()
    private val keyAlias = "game_translator_ai_apk_signer_v2"

    fun signAndVerify(inputPath: String?, outputPath: String?, result: MethodChannel.Result) {
        if (inputPath.isNullOrBlank() || outputPath.isNullOrBlank()) {
            result.error("INVALID_PATH", "APK 输入或输出路径为空", null)
            return
        }
        executor.execute {
            try {
                val report = signAndVerifyInternal(File(inputPath), File(outputPath))
                activity.runOnUiThread { result.success(report) }
            } catch (error: Throwable) {
                val stageError = error as? ApkSigningStageException
                val message = error.message ?: error.javaClass.simpleName
                activity.runOnUiThread {
                    result.error(stageError?.code ?: "APK_SIGNING_FAILED", message, error.stackTraceToString())
                }
            }
        }
    }

    private fun signingIdentity(): Pair<PrivateKey, X509Certificate> {
        val keyStore = KeyStore.getInstance("AndroidKeyStore")
        keyStore.load(null)
        if (!keyStore.containsAlias(keyAlias)) {
            val generator = KeyPairGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_RSA,
                "AndroidKeyStore"
            )
            val now = System.currentTimeMillis()
            val spec: AlgorithmParameterSpec = KeyGenParameterSpec.Builder(
                keyAlias,
                KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
            )
                .setKeySize(2048)
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
                .setCertificateSubject(X500Principal("CN=GameTranslator AI"))
                .setCertificateSerialNumber(BigInteger.ONE)
                .setCertificateNotBefore(Date(now - 24L * 60L * 60L * 1000L))
                .setCertificateNotAfter(Date(now + 3650L * 24L * 60L * 60L * 1000L))
                .build()
            generator.initialize(spec)
            generator.generateKeyPair()
        }
        val privateKey = keyStore.getKey(keyAlias, null) as? PrivateKey
            ?: throw IllegalStateException("Android Keystore 中没有可用的签名私钥")
        val certificate = keyStore.getCertificate(keyAlias) as? X509Certificate
            ?: throw IllegalStateException("Android Keystore 中没有有效的签名证书")
        return Pair(privateKey, certificate)
    }

    private class ApkSigningStageException(
        val stage: String,
        val code: String,
        cause: Throwable
    ) : Exception(
        "阶段[$stage]失败：${cause.message ?: cause.javaClass.simpleName}；根因：${generateSequence(cause) { it.cause }.last().let { "${it.javaClass.simpleName}: ${it.message ?: "无详细信息"}" }}",
        cause
    )

    /** Confirms that the Android Keystore private key really matches its X.509 certificate. */
    private fun verifySigningIdentity(privateKey: PrivateKey, certificate: X509Certificate) {
        if (!privateKey.algorithm.equals(certificate.publicKey.algorithm, ignoreCase = true)) {
            throw IllegalStateException(
                "私钥算法 ${privateKey.algorithm} 与证书公钥算法 ${certificate.publicKey.algorithm} 不一致"
            )
        }
        val challenge = "GameTranslatorAI APK signing preflight".toByteArray(Charsets.UTF_8)
        val signer = Signature.getInstance("SHA256withRSA")
        signer.initSign(privateKey)
        signer.update(challenge)
        val signed = signer.sign()
        val verifier = Signature.getInstance("SHA256withRSA")
        verifier.initVerify(certificate.publicKey)
        verifier.update(challenge)
        if (!verifier.verify(signed)) {
            throw IllegalStateException("签名私钥与证书公钥不匹配")
        }
    }

    private fun signAndVerifyInternal(input: File, output: File): Map<String, Any> {
        var stage = "检查输入 APK"
        var stageCode = "INPUT_INVALID"
        try {
            if (!input.isFile || input.length() < 22L) {
                throw IllegalArgumentException("待签名 APK 不存在或文件不完整")
            }
            if (input.canonicalFile == output.canonicalFile) {
                throw IllegalArgumentException("签名输出不能覆盖输入 APK")
            }
            output.parentFile?.mkdirs()
            if (output.exists() && !output.delete()) {
                throw IllegalStateException("无法清理旧的签名输出文件")
            }

            stage = "读取 Android Keystore 签名身份"
            stageCode = "KEYSTORE_FAILED"
            val (privateKey, certificate) = signingIdentity()
            stage = "验证签名密钥与证书"
            stageCode = "SIGNING_KEY_INVALID"
            verifySigningIdentity(privateKey, certificate)

            stage = "执行 APK V2 签名"
            stageCode = "SIGN_FAILED"
            val signer = ApkSigner.SignerConfig.Builder(
                "GameTranslatorAI",
                privateKey,
                listOf(certificate)
            ).build()
            ApkSigner.Builder(listOf(signer))
                .setInputApk(input)
                .setOutputApk(output)
                .setV1SigningEnabled(false)
                .setV2SigningEnabled(true)
                .setV3SigningEnabled(false)
                .setV4SigningEnabled(false)
                .setOtherSignersSignaturesPreserved(false)
                .setAlignmentPreserved(false)
                .setLibraryPageAlignmentBytes(16384)
                .build()
                .sign()

            stage = "验证 APK 签名结构"
            stageCode = "VERIFY_FAILED"
            val verification = ApkVerifier.Builder(output).build().verify()
            // V2-only APKs intentionally omit META-INF/MANIFEST.MF (V1).
            // Accept only when the V2 signature itself verifies successfully.
            if (!verification.isVerifiedUsingV2Scheme) {
                val details = verification.errors.joinToString("; ") { it.toString() }
                throw IllegalStateException(
                    "APK 未通过 V2 签名验证；验证器错误：${details.ifBlank { "未提供详细错误" }}"
                )
            }

            stage = "核对签名证书"
            stageCode = "CERTIFICATE_MISMATCH"
            // ApkVerifier exposes certificates per signing scheme. On V2-only APKs
            // signerCertificates may be empty on some apksig versions even though
            // the V2 block was successfully verified. Prefer the V2 signer list.
            val verifiedCertificate = verification.v2SchemeSigners.firstOrNull()?.certificate
                ?: verification.signerCertificates.firstOrNull()
                ?: throw IllegalStateException(
                    "V2 签名验证通过，但验证器未返回 V2 签名者证书；" +
                    "请检查 apksig 版本及 APK Signing Block"
                )
            if (!MessageDigest.isEqual(certificate.encoded, verifiedCertificate.encoded)) {
                throw IllegalStateException("签名验证证书与本机签名身份不一致")
            }

            stage = "检查签名输出文件"
            stageCode = "OUTPUT_INVALID"
            if (!output.isFile || output.length() < 22L) {
                throw IllegalStateException("签名后的 APK 文件不存在或不完整")
            }
            val fingerprint = MessageDigest.getInstance("SHA-256")
                .digest(verifiedCertificate.encoded)
                .joinToString("") { "%02X".format(it) }
            @Suppress("DEPRECATION")
            val packageName = activity.packageManager.getPackageArchiveInfo(output.absolutePath, 0)?.packageName
                ?: throw IllegalStateException("签名后的 APK 无法读取游戏包名")
            return mapOf(
                "verified" to true,
                "packageName" to packageName,
                "outputPath" to output.absolutePath,
                "outputBytes" to output.length(),
                "certificateSha256" to fingerprint,
                "v1Verified" to verification.isVerifiedUsingV1Scheme,
                "v2Verified" to verification.isVerifiedUsingV2Scheme,
                "v3Verified" to verification.isVerifiedUsingV3Scheme
            )
        } catch (error: Throwable) {
            if (output.exists()) output.delete()
            throw ApkSigningStageException(stage, stageCode, error)
        }
    }

    fun inspectApk(apkPath: String?): Map<String, Any?> {
        if (apkPath.isNullOrBlank()) throw IllegalArgumentException("APK 路径为空")
        val apk = File(apkPath)
        if (!apk.isFile || apk.length() < 22L) throw IllegalArgumentException("APK 不存在或文件不完整")
        @Suppress("DEPRECATION")
        val info = activity.packageManager.getPackageArchiveInfo(
            apk.absolutePath,
            android.content.pm.PackageManager.GET_META_DATA
        ) ?: throw IllegalStateException("Android 无法解析该 APK，文件可能损坏或不是有效安装包")
        val appInfo = info.applicationInfo
            ?: throw IllegalStateException("APK 缺少有效的 ApplicationInfo")
        appInfo.sourceDir = apk.absolutePath
        appInfo.publicSourceDir = apk.absolutePath
        val label = activity.packageManager.getApplicationLabel(appInfo).toString()
        @Suppress("DEPRECATION")
        val versionCode = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        return mapOf(
            "label" to label,
            "packageName" to info.packageName,
            "versionName" to info.versionName,
            "versionCode" to versionCode,
            "minSdk" to if (Build.VERSION.SDK_INT >= 24) appInfo.minSdkVersion else null,
            "targetSdk" to appInfo.targetSdkVersion
        )
    }

    fun installApk(apkPath: String?): Map<String, String> {
        if (apkPath.isNullOrBlank()) throw IllegalArgumentException("APK 路径为空")
        val apk = File(apkPath)
        if (!apk.isFile) throw IllegalArgumentException("找不到已签名 APK")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !activity.packageManager.canRequestPackageInstalls()
        ) {
            val settingsIntent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${activity.packageName}")
            )
            activity.startActivity(settingsIntent)
            return mapOf("status" to "permission_required")
        }
        // Preflight the package and signing identity before launching Android's
        // installer. A rebuilt Ren'Py APK is re-signed with this app's local
        // certificate, so it cannot update an already-installed original APK.
        val signingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            android.content.pm.PackageManager.GET_SIGNATURES
        }
        @Suppress("DEPRECATION")
        val archiveInfo = activity.packageManager.getPackageArchiveInfo(
            apk.absolutePath,
            signingFlags
        ) ?: throw IllegalStateException("Android 无法解析已签名 APK；文件可能损坏或签名结构不受支持")
        val installedInfo = try {
            @Suppress("DEPRECATION")
            activity.packageManager.getPackageInfo(archiveInfo.packageName, signingFlags)
        } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
            null
        }
        if (installedInfo != null) {
            val apkCertificates = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                archiveInfo.signingInfo?.apkContentsSigners?.map { it.toByteArray() } ?: emptyList()
            } else {
                @Suppress("DEPRECATION")
                archiveInfo.signatures?.map { it.toByteArray() } ?: emptyList()
            }
            val installedCertificates = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                installedInfo.signingInfo?.apkContentsSigners?.map { it.toByteArray() } ?: emptyList()
            } else {
                @Suppress("DEPRECATION")
                installedInfo.signatures?.map { it.toByteArray() } ?: emptyList()
            }
            val sameSigner = apkCertificates.isNotEmpty() &&
                installedCertificates.isNotEmpty() &&
                apkCertificates.any { apkCert ->
                    installedCertificates.any { installedCert ->
                        MessageDigest.isEqual(apkCert, installedCert)
                    }
                }
            if (!sameSigner) {
                throw IllegalStateException(
                    "安装被阻止：手机中已安装同包名游戏 ${archiveInfo.packageName}，" +
                    "但它的签名证书与重建 APK 不同。Android 不允许用新证书覆盖旧应用。" +
                    "请先备份存档，再卸载原版后安装；如果不想卸载，请勿继续安装。"
                )
            }
        }
        // Flutter's application documents directory may resolve to app_flutter/
        // directly under the app data root, which is intentionally outside the
        // configured files-path. Stage a private copy under cacheDir instead;
        // only this installer subdirectory is exposed by FileProvider.
        val installerDir = File(activity.cacheDir, "installer").apply {
            if (!exists() && !mkdirs()) {
                throw IllegalStateException("无法创建 APK 安装临时目录：${absolutePath}")
            }
        }
        // Android's installer may retain a pending content:// URI after the
        // first confirmation screen. Reusing a fixed cache filename gives a
        // different APK the exact same FileProvider URI, which can make the
        // installer reopen the previous APK. Key the staged filename by the
        // APK bytes so every distinct build gets a distinct immutable URI.
        val sourceDigest = sha256File(apk)
        val stagedApk = File(installerDir, "install-${sourceDigest}.apk")
        if (stagedApk.exists() && sha256File(stagedApk) != sourceDigest) {
            if (!stagedApk.delete()) {
                throw IllegalStateException("无法清理校验失败的 APK 安装临时副本")
            }
        }
        if (!stagedApk.exists()) apk.copyTo(stagedApk, overwrite = false)
        if (!stagedApk.isFile ||
            stagedApk.length() != apk.length() ||
            sha256File(stagedApk) != sourceDigest
        ) {
            stagedApk.delete()
            throw IllegalStateException("APK 安装临时副本校验失败：文件大小或 SHA-256 不一致")
        }
        val uri = FileProvider.getUriForFile(
            activity,
            "${activity.packageName}.fileprovider",
            stagedApk
        )
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        activity.startActivity(installIntent)
        return mapOf(
            "status" to "installer_opened",
            "packageName" to archiveInfo.packageName,
            "apkSha256" to sourceDigest,
            "stagedPath" to stagedApk.absolutePath
        )
    }

    private fun sha256File(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    fun launchInstalledGame(apkPath: String?): Map<String, String> {
        if (apkPath.isNullOrBlank()) throw IllegalArgumentException("APK 路径为空")
        val apk = File(apkPath)
        if (!apk.isFile) throw IllegalArgumentException("找不到已签名 APK")
        @Suppress("DEPRECATION")
        val archiveInfo = activity.packageManager.getPackageArchiveInfo(apk.absolutePath, 0)
            ?: throw IllegalStateException("无法读取 APK 包信息")
        val packageName = archiveInfo.packageName
        val launchIntent = activity.packageManager.getLaunchIntentForPackage(packageName)
            ?: throw IllegalStateException("游戏尚未安装，或 APK 没有可启动的桌面入口")
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(launchIntent)
        return mapOf("status" to "launched", "packageName" to packageName)
    }

    fun close() {
        executor.shutdown()
    }
}
