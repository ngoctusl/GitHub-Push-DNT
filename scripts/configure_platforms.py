#!/usr/bin/env python3
"""
Lightweight Android build-config patcher for GitHub Push - DNT.
All Kotlin sources, AndroidManifest.xml, XML resources, mipmap icons,
keystore, and gradle.properties already live directly in android/.
This script only patches the Flutter-generated Gradle skeleton (idempotently)
and legacy pub-cache Android plugins for AGP 8+/9+ compatibility.
"""
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ANDROID_DIR = os.path.join(ROOT, "android")
APP_DIR = os.path.join(ANDROID_DIR, "app")
MAIN_DIR = os.path.join(APP_DIR, "src", "main")
KOTLIN_PKG_DIR = os.path.join(MAIN_DIR, "kotlin", "com", "dnt", "github_push_dnt")


def write_text(path: str, content: str):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)
    print(f"Wrote: {os.path.relpath(path, ROOT)}")


def clean_old_kotlin_activities():
    kotlin_root = os.path.join(MAIN_DIR, "kotlin")
    if not os.path.exists(kotlin_root):
        return
    expected = os.path.abspath(os.path.join(KOTLIN_PKG_DIR, "MainActivity.kt"))
    for dirpath, _, filenames in os.walk(kotlin_root):
        for fn in filenames:
            if fn == "MainActivity.kt":
                full = os.path.join(dirpath, fn)
                if os.path.abspath(full) != expected:
                    os.remove(full)
                    print(f"Removed duplicate default MainActivity.kt: {full}")


def patch_pub_cache_plugins():
    """Patch legacy pub-cache Android plugins for Flutter 3.30+ / AGP 8+/9+."""
    pub_cache = os.environ.get("PUB_CACHE") or os.path.expanduser("~/.pub-cache")
    hosted_root = os.path.join(pub_cache, "hosted")
    if not os.path.isdir(hosted_root):
        return
    patched = 0
    for dirpath, _, filenames in os.walk(hosted_root):
        for fn in filenames:
            if fn not in ("build.gradle", "build.gradle.kts"):
                continue
            full = os.path.join(dirpath, fn)
            try:
                with open(full, "r", encoding="utf-8", errors="ignore") as f:
                    text = f.read()
                new_text = re.sub(
                    r"\bcompileSdk(?:Version)?\s*(?:=|\s)\s*(?:[12]\d|3[0-5])\b",
                    lambda m: re.sub(r"\d+$", "36", m.group(0)),
                    text,
                )
                new_text = new_text.replace("proguard-android.txt", "proguard-android-optimize.txt")
                if new_text != text:
                    with open(full, "w", encoding="utf-8", newline="\n") as f:
                        f.write(new_text)
                    patched += 1
            except Exception:
                pass
    if patched:
        print(f"Patched {patched} legacy pub-cache plugin Gradle file(s)")


def patch_root_gradle_mirror():
    """Add Google/MavenCentral fallback mirrors in android/build.gradle.kts if missing."""
    root_kts = os.path.join(ANDROID_DIR, "build.gradle.kts")
    if not os.path.exists(root_kts):
        return
    with open(root_kts, "r", encoding="utf-8") as f:
        rg = f.read()
    if "maven-central.storage-download.googleapis.com" in rg:
        return
    if "mavenCentral()" in rg:
        rg = rg.replace(
            "mavenCentral()",
            'mavenCentral()\n        maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2/") }',
        )
        write_text(root_kts, rg)


def ensure_signing_files():
    jks_src = os.path.join(ROOT, "keys", "dnt_release.jks")
    jks_dst = os.path.join(APP_DIR, "dnt_release.jks")
    if os.path.exists(jks_src) and not os.path.exists(jks_dst):
        os.makedirs(APP_DIR, exist_ok=True)
        shutil.copy2(jks_src, jks_dst)
        print("Copied permanent release keystore to android/app/dnt_release.jks")

    key_props_path = os.path.join(ANDROID_DIR, "key.properties")
    if not os.path.exists(key_props_path):
        key_props = (
            "storePassword=DntGitHubPush2026!\n"
            "keyPassword=DntGitHubPush2026!\n"
            "keyAlias=dnt_github_push\n"
            "storeFile=dnt_release.jks\n"
        )
        write_text(key_props_path, key_props)


def patch_gradle_kts(path: str):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    if "keystoreProperties" not in src:
        imports_header = (
            "import java.util.Properties\n"
            "import java.io.FileInputStream\n\n"
            "val keystoreProperties = Properties()\n"
            'val keystorePropertiesFile = rootProject.file("key.properties")\n'
            "if (keystorePropertiesFile.exists()) {\n"
            "    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n"
            "}\n"
        )
        m = re.search(r"plugins\s*\{.*?\}", src, flags=re.S)
        if m:
            src = src[: m.end()] + "\n\n" + imports_header + src[m.end() :]
        else:
            src = imports_header + src

    src = re.sub(r"minSdk\s*=\s*[^\n]+", "minSdk = 24", src)
    src = src.replace("proguard-android.txt", "proguard-android-optimize.txt")
    src = re.sub(r"targetSdk\s*=\s*[^\n]+", "targetSdk = 34", src)

    if 'create("release")' not in src:
        signing_block = """
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = file(keystoreProperties.getProperty("storeFile", "dnt_release.jks"))
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }
"""
        src = src.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)

    if 'signingConfigs.getByName("debug")' in src:
        src = src.replace(
            'signingConfig = signingConfigs.getByName("debug")',
            'signingConfig = signingConfigs.getByName("release")\n            isMinifyEnabled = false\n            isShrinkResources = false',
        )

    if "checkReleaseBuilds" not in src and "buildTypes {" in src:
        src = src.replace(
            "buildTypes {",
            "lint {\n        checkReleaseBuilds = false\n        abortOnError = false\n    }\n\n    buildTypes {",
            1,
        )

    write_text(path, src)


def patch_gradle_groovy(path: str):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    if "keystoreProperties" not in src:
        header = (
            "def keystoreProperties = new Properties()\n"
            "def keystorePropertiesFile = rootProject.file('key.properties')\n"
            "if (keystorePropertiesFile.exists()) {\n"
            "    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n"
            "}\n\n"
        )
        src = header + src

    src = re.sub(r"minSdk\s+[^\n]+", "minSdk 24", src)
    src = re.sub(r"minSdkVersion\s+[^\n]+", "minSdkVersion 24", src)
    src = re.sub(r"targetSdk\s+[^\n]+", "targetSdk 34", src)
    src = re.sub(r"targetSdkVersion\s+[^\n]+", "targetSdkVersion 34", src)

    if "signingConfigs {" not in src:
        signing_block = """
    signingConfigs {
        release {
            keyAlias keystoreProperties['keyAlias']
            keyPassword keystoreProperties['keyPassword']
            storeFile file(keystoreProperties['storeFile'] ?: 'dnt_release.jks')
            storePassword keystoreProperties['storePassword']
        }
    }
"""
        src = src.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)

    src = src.replace(
        "signingConfig = signingConfigs.debug",
        "signingConfig = signingConfigs.release\n            minifyEnabled false\n            shrinkResources false",
    )
    src = src.replace(
        "signingConfig signingConfigs.debug",
        "signingConfig signingConfigs.release\n            minifyEnabled false\n            shrinkResources false",
    )
    if "checkReleaseBuilds" not in src and "buildTypes {" in src:
        src = src.replace(
            "buildTypes {",
            "lint {\n        checkReleaseBuilds false\n        abortOnError false\n    }\n\n    buildTypes {",
            1,
        )

    write_text(path, src)


def ensure_turbo_gradle_properties():
    props_path = os.path.join(ANDROID_DIR, "gradle.properties")
    existing = ""
    if os.path.exists(props_path):
        with open(props_path, "r", encoding="utf-8") as f:
            existing = f.read()
    required = {
        "org.gradle.jvmargs": "-Xmx4G -XX:MaxMetaspaceSize=1G -XX:+HeapDumpOnOutOfMemoryError -XX:+UseParallelGC",
        "org.gradle.daemon": "true",
        "org.gradle.parallel": "true",
        "org.gradle.caching": "true",
        "org.gradle.configureondemand": "true",
        "org.gradle.vfs.watch": "false",
        "android.useAndroidX": "true",
        "android.enableJetifier": "true",
        "kotlin.incremental": "true",
        "kotlin.compiler.execution.strategy": "in-process",
        "android.enableDexingArtifactTransform": "true",
    }
    lines = [l for l in existing.splitlines() if l.strip()]
    updated = False
    for k, v in required.items():
        if not any(l.startswith(f"{k}=") for l in lines):
            lines.append(f"{k}={v}")
            updated = True
    if updated or not os.path.exists(props_path):
        write_text(props_path, "\n".join(lines) + "\n")


def main():
    if not os.path.exists(ANDROID_DIR):
        print("Error: android/ directory not found.", file=sys.stderr)
        sys.exit(1)

    clean_old_kotlin_activities()
    ensure_signing_files()
    ensure_turbo_gradle_properties()
    patch_pub_cache_plugins()
    patch_root_gradle_mirror()

    kts = os.path.join(APP_DIR, "build.gradle.kts")
    groovy = os.path.join(APP_DIR, "build.gradle")
    if os.path.exists(kts):
        patch_gradle_kts(kts)
    elif os.path.exists(groovy):
        patch_gradle_groovy(groovy)
    else:
        print("Warning: neither build.gradle.kts nor build.gradle found!")

    print("Android platform configuration completed successfully.")


if __name__ == "__main__":
    main()
