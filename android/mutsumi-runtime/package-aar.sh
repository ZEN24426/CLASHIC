#!/bin/sh
# Lightweight AAR packaging helper. It does not invoke Gradle or cross-compile
# anything; it only assembles already-built local artifacts into a single AAR.
set -eu

if [ "$#" -lt 2 ]; then
    echo "usage: $0 <classes.jar> <jniLibs-dir> [output.aar]" >&2
    exit 2
fi
CLASSES_JAR="$1"
JNI_LIBS="$2"
OUT="${3:-mutsumi-runtime.aar}"
WORK="$(mktemp -d)"

if [ ! -f "$CLASSES_JAR" ]; then
    echo "missing classes.jar: $CLASSES_JAR" >&2
    rm -rf "$WORK"
    exit 1
fi
if [ ! -d "$JNI_LIBS" ]; then
    echo "missing jniLibs dir: $JNI_LIBS" >&2
    rm -rf "$WORK"
    exit 1
fi

cp src/main/AndroidManifest.xml "$WORK/AndroidManifest.xml"
cp "$CLASSES_JAR" "$WORK/classes.jar"
mkdir -p "$WORK/jni"
cp -R "$JNI_LIBS"/. "$WORK/jni/"
(cd "$WORK" && zip -qr - .) > "$OUT"
rm -rf "$WORK"
echo "packaged $OUT"
